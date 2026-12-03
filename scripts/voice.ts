import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { WebSocketServer } from 'ws';
import { loadPackFromFile } from '../src/loader.js';
import { scoreCall } from '../src/score.js';
import { SIMULATION_NOTICE } from '../src/server.js';
import { DEFAULT_VOICE, DEFAULT_VOICE_MODEL, VoiceDispatcher } from '../src/voice.js';
import type { ProtocolPack, SessionEvent } from '../src/types.js';
import type { VoiceEvent } from '../src/voice.js';

/**
 * npm run voice -- [--port 4181] [--pack us-openises-emd] [--no-notice]
 *
 * Talk to the dispatcher out loud. Opens a page on this machine that sends your
 * microphone to a voice dispatcher and plays its voice back. Needs an OpenAI API
 * key with access to the Live model, in OPENAI_API_KEY (a git-ignored `.env`
 * file in the repo root is read automatically). Every minute of a call is paid
 * usage on that key.
 *
 * Each call is saved under `voice-calls/` (git-ignored): the transcript, the
 * engine's events, the result, the score, and how faithfully each line was said.
 *
 * Loopback only and unauthenticated, because it is a test fixture.
 */
const argv = process.argv.slice(2);
const flag = (name: string) => {
  const i = argv.indexOf(`--${name}`);
  return i >= 0 ? argv[i + 1] : undefined;
};

const port = Number(flag('port') ?? 4181);
const host = '127.0.0.1';
const apiKey = process.env.OPENAI_API_KEY ?? '';
const model = process.env.ODS_VOICE_MODEL ?? DEFAULT_VOICE_MODEL;
const voice = process.env.ODS_VOICE ?? DEFAULT_VOICE;
const spokenNotice = !argv.includes('--no-notice');

const root = fileURLToPath(new URL('..', import.meta.url));
const packsDir = join(root, 'packs');
const packs = new Map<string, ProtocolPack>(
  readdirSync(packsDir)
    .map((d) => loadPackFromFile(join(packsDir, d, 'pack.json')))
    .map((p) => [p.id, p]),
);
const defaultPack = flag('pack') ?? 'us-openises-emd';
if (!packs.has(defaultPack)) {
  console.error(`✗ no pack "${defaultPack}". packs: ${[...packs.keys()].join(', ')}`);
  process.exit(2);
}
if (!apiKey) {
  console.error('✗ OPENAI_API_KEY is not set. Put it in a .env file in the repo root (see .env.example).');
  process.exit(2);
}

const page = readFileSync(join(root, 'demo', 'voice.html'), 'utf8');
const callsDir = join(root, 'voice-calls');

const server = createServer((req, res) => {
  const url = new URL(req.url ?? '/', `http://${host}`);
  if (url.pathname === '/' || url.pathname === '/voice.html') {
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    res.end(page);
    return;
  }
  if (url.pathname === '/packs') {
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    res.end(
      JSON.stringify({
        notice: SIMULATION_NOTICE,
        default: defaultPack,
        packs: [...packs.values()].filter((p) => p.locales.includes('en')).map((p) => p.id),
      }),
    );
    return;
  }
  res.writeHead(404, { 'content-type': 'text/plain' });
  res.end('not found');
});

const wss = new WebSocketServer({ server, path: '/call' });

wss.on('connection', (client, req) => {
  const url = new URL(req.url ?? '/', `http://${host}`);
  const pack = packs.get(url.searchParams.get('pack') ?? defaultPack);
  const tell = (msg: unknown) => {
    if (client.readyState === client.OPEN) client.send(JSON.stringify(msg));
  };
  if (!pack) {
    tell({ type: 'error', message: 'unknown pack' });
    client.close();
    return;
  }

  const startedAt = new Date();
  const engineEvents: SessionEvent[] = [];
  const log: (VoiceEvent & { at: number })[] = [];
  let saved = false;

  const dispatcher = new VoiceDispatcher({
    pack,
    apiKey,
    model,
    voice,
    format: 'pcm24k',
    spokenNotice,
    session: { locale: 'en' },
    onAudio: (chunk) => {
      if (client.readyState === client.OPEN) client.send(chunk, { binary: true });
    },
    onEvent: (event) => {
      if (event.type === 'engine') engineEvents.push(event.event);
      // Interim caller text is for the screen only; it would swamp the saved record.
      if (!(event.type === 'transcript' && !event.final)) log.push({ ...event, at: Date.now() - startedAt.getTime() });
      tell(event);
      if (event.type === 'error') console.error(`[voice] ${event.message}`);
    },
  });

  const save = () => {
    if (saved) return;
    saved = true;
    const result = dispatcher.result();
    const spoken = log.filter((e) => e.type === 'spoken');
    const record = {
      notice: SIMULATION_NOTICE,
      startedAt: startedAt.toISOString(),
      seconds: Math.round((Date.now() - startedAt.getTime()) / 1000),
      pack: pack.id,
      model,
      voice,
      done: dispatcher.isDone(),
      result,
      score: dispatcher.isDone() ? scoreCall(pack, 'en', engineEvents, result) : null,
      voiceFidelity: {
        lines: spoken.length,
        exact: spoken.filter((e) => e.type === 'spoken' && e.exact).length,
        unscripted: spoken.filter((e) => e.type === 'spoken' && e.unscripted).length,
      },
      droppedCallerAudioMs: Math.round(dispatcher.droppedMs),
      events: log,
    };
    mkdirSync(callsDir, { recursive: true });
    const file = join(callsDir, `${startedAt.toISOString().replace(/[:.]/g, '-')}.json`);
    writeFileSync(file, JSON.stringify(record, null, 2));
    console.log(`[voice] call saved: ${file}`);
  };

  client.on('message', (data, isBinary) => {
    if (isBinary) dispatcher.sendAudio(data as Buffer);
  });
  client.on('close', () => {
    save();
    dispatcher.close();
  });

  dispatcher.start().catch((e: Error) => {
    console.error(`[voice] could not start: ${e.message}`);
    tell({ type: 'error', message: e.message });
    client.close();
  });
});

server.listen(port, host, () => {
  console.log(`\n⚠️  ${SIMULATION_NOTICE}\n`);
  console.log(`voice dispatcher: open http://${host}:${port} in a browser and allow the microphone`);
  console.log(`model ${model}, voice ${voice}, default pack ${defaultPack}`);
  console.log('every minute of a call is paid usage on your OpenAI key\n');
});
