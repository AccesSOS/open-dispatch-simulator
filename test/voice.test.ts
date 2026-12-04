import assert from 'node:assert/strict';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';
import {
  DispatchSession,
  loadPackFromFile,
  normalizeSpoken,
  SPOKEN_SIMULATION_NOTICE,
  VoiceDispatcher,
} from '../src/index.js';
import type { LiveSocket, VoiceEvent } from '../src/index.js';

/**
 * Keyless: the Live API is replaced by a fake socket, so these run in CI with
 * no key and no spend. They pin the one promise the voice layer makes — the
 * voice model is only ever handed the engine's own lines.
 */
const pack = loadPackFromFile(join(fileURLToPath(new URL('../packs', import.meta.url)), 'us-nhtsa-emd', 'pack.json'));

type Handler = (arg?: unknown) => void;
class FakeLive implements LiveSocket {
  sent: Record<string, unknown>[] = [];
  closed = false;
  private handlers: Record<string, Handler> = {};
  send(data: string): void {
    this.sent.push(JSON.parse(data) as Record<string, unknown>);
  }
  close(): void {
    this.closed = true;
    this.handlers.close?.();
  }
  on(event: string, cb: Handler): void {
    this.handlers[event] = cb;
  }
  open(): void {
    this.handlers.open?.();
  }
  receive(msg: Record<string, unknown>): void {
    this.handlers.message?.({ toString: () => JSON.stringify(msg) });
  }
  /** Lines handed to the model to say. */
  handed(): string[] {
    return this.sent.filter((m) => m.type === 'session.commentary.append').map((m) => String(m.content));
  }
}

const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function open(extra: { spokenNotice?: boolean; callerGapMs?: number; transcriptSettleMs?: number; resendAfterMs?: number; restartAfterMs?: number } = {}) {
  const live = new FakeLive();
  const events: VoiceEvent[] = [];
  let url = '';
  let headers: Record<string, string> = {};
  const dispatcher = new VoiceDispatcher({
    pack,
    apiKey: 'test-key',
    callerGapMs: 5,
    spokenGapMs: 5,
    openingDelayMs: 0,
    ...extra,
    onEvent: (e) => events.push(e),
    connect: (u, h) => {
      url = u;
      headers = h;
      return live;
    },
  });
  const started = dispatcher.start();
  live.open();
  live.receive({ type: 'session.started', session: { id: 'sess_1' } });
  await started;
  return { live, events, dispatcher, url, headers };
}

/** The caller says something; the model's transcript of it arrives in fragments. */
async function callerSays(live: FakeLive, text: string) {
  const words = text.split(' ');
  live.receive({ type: 'session.input_transcript.delta', delta: words.slice(0, 1).join(' ') });
  if (words.length > 1) live.receive({ type: 'session.input_transcript.delta', delta: ` ${words.slice(1).join(' ')}` });
  await wait(25);
}

test('the session is opened with the key, the model and an audio format', async () => {
  const { live, url, headers, dispatcher } = await open();
  assert.equal(url, 'wss://api.openai.com/v1/live/sessions');
  assert.equal(headers.Authorization, 'Bearer test-key');
  const start = live.sent[0] as { type: string; session: { model: string; instructions: string; audio: { format: { type: string; rate: number } } } };
  assert.equal(start.type, 'session.start');
  assert.equal(start.session.model, 'gpt-live-1.1');
  assert.deepEqual(start.session.audio.format, { type: 'audio/pcm', rate: 24000 });
  assert.match(start.session.instructions, /word for word/);
  dispatcher.close();
});

test('the opening is the simulation notice, then exactly what the engine opens with', async () => {
  const { live, dispatcher } = await open();
  const expected = new DispatchSession(pack).start().map((u) => u.text).join(' ');
  assert.deepEqual(live.handed(), [SPOKEN_SIMULATION_NOTICE, expected]);
  dispatcher.close();

  const quiet = await open({ spokenNotice: false });
  assert.deepEqual(quiet.live.handed(), [expected]);
  quiet.dispatcher.close();
});

test('every line the voice is handed is a line the engine produced, through to dispatch', async () => {
  const { live, events, dispatcher } = await open({ spokenNotice: false });
  const reference = new DispatchSession(pack);
  const expected = [reference.start().map((u) => u.text).join(' ')];
  const answers = ['12 Pine Street', '555 0100', 'my father has chest pain', 'yes', 'yes', 'no', 'sixty seven', 'yes', 'no', 'yes'];

  for (let i = 0; i < 40 && !dispatcher.isDone(); i++) {
    const said = answers[i] ?? 'yes';
    const line = reference.answer(said).map((u) => u.text).join(' ');
    if (line) expected.push(line);
    await callerSays(live, said);
  }

  assert.ok(dispatcher.isDone(), 'the call reached the end of the protocol');
  assert.deepEqual(live.handed(), expected);
  assert.deepEqual(dispatcher.result(), reference.result());
  const done = events.find((e) => e.type === 'done');
  assert.ok(done && done.type === 'done' && done.result.response, 'a done event carries the response');
  dispatcher.close();
});

test('what the model says is checked against the line it was given', async () => {
  const { live, events, dispatcher } = await open({ spokenNotice: false });
  const line = live.handed()[0]!;

  live.receive({ type: 'session.output_transcript.delta', delta: line.toUpperCase().replace(/[.,?]/g, '') });
  await wait(25);
  await callerSays(live, '12 Pine Street');
  live.receive({ type: 'session.output_transcript.delta', delta: 'Okay, got it. And what is the number there?' });
  await wait(25);
  live.receive({ type: 'session.output_transcript.delta', delta: 'Stay calm.' });
  await wait(25);

  const spoken = events.filter((e) => e.type === 'spoken');
  assert.equal(spoken.length, 3);
  assert.deepEqual(
    spoken.map((e) => (e.type === 'spoken' ? [e.exact, e.unscripted] : null)),
    [
      [true, false], // same words, different case and punctuation
      [false, false], // a paraphrase of the line it was handed
      [false, true], // spoke with nothing pending
    ],
  );
  dispatcher.close();
});

test('a line the voice skips is reported as not said', async () => {
  const { live, events, dispatcher } = await open();
  const [, greeting] = live.handed();
  live.receive({ type: 'session.output_transcript.delta', delta: greeting! });
  await wait(25);
  const spoken = events.filter((e) => e.type === 'spoken');
  assert.deepEqual(
    spoken.map((e) => (e.type === 'spoken' ? [e.expected, e.heard, e.exact] : null)),
    [
      [SPOKEN_SIMULATION_NOTICE, '', false],
      [greeting, greeting, true],
    ],
  );
  dispatcher.close();
});

test('the dispatcher hearing its own line is not taken as the caller', async () => {
  const { live, dispatcher } = await open({ spokenNotice: false });
  const before = live.handed().length;
  const echo = normalizeSpoken(live.handed()[0]!).split(' ').slice(0, 6).join(' ');
  await callerSays(live, echo);
  assert.equal(live.handed().length, before, 'an echo does not answer the question');
  dispatcher.close();
});

test('a pause in the transcript is not the end of the turn while the caller is still speaking', async () => {
  const { live, dispatcher } = await open({ spokenNotice: false, callerGapMs: 40 });
  const before = live.handed().length;
  const loud = Buffer.alloc(960);
  for (let i = 0; i < loud.length; i += 2) loud.writeInt16LE(i % 4 ? 6000 : -6000, i);

  live.receive({ type: 'session.input_transcript.delta', delta: 'five five five' });
  for (let i = 0; i < 6; i++) {
    dispatcher.sendAudio(loud); // still talking: the transcriber is just behind
    await wait(20);
  }
  assert.equal(live.handed().length, before, 'no line while the caller is mid-answer');
  live.receive({ type: 'session.input_transcript.delta', delta: ' zero one zero zero' });
  await wait(120);
  assert.equal(live.handed().length, before + 1, 'one line once they are quiet');
  assert.match(dispatcher.result().transcript.at(-2)?.text ?? '', /five five five zero one zero zero/);
  dispatcher.close();
});

test('a line the voice never starts is handed over once more', async () => {
  const { live, events, dispatcher } = await open({ spokenNotice: false, resendAfterMs: 20 });
  const line = live.handed()[0]!;
  await wait(60);
  assert.deepEqual(live.handed(), [line, line]);
  assert.ok(events.some((e) => e.type === 'resent'));
  await wait(60);
  assert.equal(live.handed().length, 2, 'only once');
  dispatcher.close();
});

test('a speaking session that stays silent on a line is replaced, and the new one is handed the line', async () => {
  const sockets: FakeLive[] = [];
  const events: VoiceEvent[] = [];
  const dispatcher = new VoiceDispatcher({
    pack,
    apiKey: 'test-key',
    spokenNotice: false,
    openingDelayMs: 0,
    spokenGapMs: 5,
    resendAfterMs: 0,
    restartAfterMs: 30,
    onEvent: (e) => events.push(e),
    connect: () => {
      const s = new FakeLive();
      sockets.push(s);
      return s;
    },
  });
  const started = dispatcher.start();
  sockets[0]!.open();
  sockets[0]!.receive({ type: 'session.started' });
  await started;
  const line = sockets[0]!.handed()[0]!;
  await wait(80);
  assert.equal(sockets.length, 2, 'a second session was opened');
  assert.ok(events.some((e) => e.type === 'restarted'));
  sockets[1]!.open();
  assert.equal(sockets[1]!.sent[0]?.type, 'session.start');
  sockets[1]!.receive({ type: 'session.started' });
  await wait(10);
  assert.deepEqual(sockets[1]!.handed(), [line], 'the new session gets the line');
  // The old session is out of the call: what it says late is not taken as the dispatcher's voice.
  sockets[0]!.receive({ type: 'session.output_transcript.delta', delta: 'Something else entirely.' });
  sockets[1]!.receive({ type: 'session.output_audio.delta', delta: Buffer.alloc(960, 0x40).toString('base64') });
  sockets[1]!.receive({ type: 'session.output_transcript.delta', delta: line });
  await wait(80);
  const spoken = events.filter((e) => e.type === 'spoken');
  assert.equal(spoken.length, 1);
  assert.equal((spoken[0] as { exact: boolean }).exact, true);
  assert.equal(sockets.length, 2, 'a session that speaks is not replaced');
  assert.ok(!events.some((e) => e.type === 'closed' || e.type === 'error'), 'the call goes on');
  dispatcher.close();
});

test('a session that has begun speaking is not replaced', async () => {
  const { live, events, dispatcher } = await open({ spokenNotice: false, resendAfterMs: 0, restartAfterMs: 30 });
  live.receive({ type: 'session.output_audio.delta', delta: Buffer.alloc(960, 0x40).toString('base64') });
  await wait(80);
  assert.ok(!events.some((e) => e.type === 'restarted'));
  dispatcher.close();
});

test('caller audio is forwarded, and quiet is filled with silence', async () => {
  const { live, dispatcher } = await open({ spokenNotice: false });
  dispatcher.sendAudio(Buffer.alloc(960, 1));
  await wait(120);
  const audio = live.sent.filter((m) => m.type === 'session.input_audio.append').map((m) => Buffer.from(String(m.audio), 'base64'));
  assert.ok(audio.some((b) => b.length === 960 && b[0] === 1), 'the caller chunk went through');
  assert.ok(audio.some((b) => b.every((x) => x === 0)), 'silence was sent while the caller was quiet');
  dispatcher.close();
  assert.ok(live.sent.some((m) => m.type === 'session.close'));
});

test('a refused session rejects start() with the provider reason', async () => {
  const live = new FakeLive();
  const dispatcher = new VoiceDispatcher({ pack, apiKey: 'bad', connect: () => live });
  const started = dispatcher.start();
  live.open();
  live.receive({ type: 'error', error: { code: 'invalid_api_key', message: 'Incorrect API key' } });
  await assert.rejects(started, /invalid_api_key/);
});

test('with separate ears the speaking session never hears the caller', async () => {
  const sockets: FakeLive[] = [];
  const events: VoiceEvent[] = [];
  const dispatcher = new VoiceDispatcher({
    pack,
    apiKey: 'test-key',
    separateEars: true,
    spokenNotice: false,
    callerGapMs: 5,
    spokenGapMs: 5,
    openingDelayMs: 0,
    onEvent: (e) => events.push(e),
    connect: () => {
      const s = new FakeLive();
      sockets.push(s);
      return s;
    },
  });
  const started = dispatcher.start();
  assert.equal(sockets.length, 2, 'a speaking session and a listening one');
  const [mouth, ears] = sockets as [FakeLive, FakeLive];
  mouth.open();
  ears.open();
  mouth.receive({ type: 'session.started', session: { id: 'sess_mouth' } });
  ears.receive({ type: 'session.started', session: { id: 'sess_ears' } });
  await started;
  await wait(10);
  const handedBefore = mouth.handed().length;

  // The caller's audio goes to the ears only; the mouth gets nothing but silence.
  const voiced = Buffer.alloc(960);
  for (let i = 0; i < voiced.length; i += 2) voiced.writeInt16LE(i % 4 ? 9000 : -9000, i);
  dispatcher.sendAudio(voiced);
  const audioOf = (s: FakeLive) => s.sent.filter((m) => m.type === 'session.input_audio.append').map((m) => String(m.audio));
  assert.ok(audioOf(ears).includes(voiced.toString('base64')));
  assert.ok(!audioOf(mouth).includes(voiced.toString('base64')));
  assert.ok(audioOf(mouth).every((a) => Buffer.from(a, 'base64').every((b) => b === 0)));

  // A transcript on the speaking session is not the caller; one on the listening session is.
  mouth.receive({ type: 'session.input_transcript.delta', delta: '12 Pine Street' });
  await wait(30);
  assert.equal(mouth.handed().length, handedBefore);
  ears.receive({ type: 'session.input_transcript.delta', delta: '12 Pine Street' });
  await wait(700);
  assert.equal(mouth.handed().length, handedBefore + 1, 'the next pack line is handed to the speaking session');
  assert.equal(ears.handed().length, 0, 'the listening session is never handed a line');

  dispatcher.close();
  await wait(600);
  assert.ok(mouth.closed && ears.closed);
});

test('an address is found inside a long spoken answer with the number spelled out', () => {
  const extracting = loadPackFromFile(join(fileURLToPath(new URL('../packs', import.meta.url)), 'us-openises-emd', 'pack.json'));
  const s = new DispatchSession(extracting);
  s.start();
  s.answer(
    "This is an assistive call for Jordan Avery. I'm going to read you the address now: eighty-eight Larkspur Lane, Mill Valley, California nine four nine four one. Did you get the address",
  );
  assert.equal(s.result().values.location, 'eighty-eight Larkspur Lane');
  // Articles are number words in the lexicon too; they must not start an address.
  const t = new DispatchSession(extracting);
  t.start();
  t.answer('we are on a side street near the school');
  assert.equal(t.result().values.location, undefined);
});

test('a caller who starts over the dispatcher and breaks off is not taken at their first words', async () => {
  const { live, events, dispatcher } = await open({ spokenNotice: false, callerGapMs: 40 });
  const before = live.handed().length;
  // The dispatcher is still reading its question: 300 ms of audio (24 kHz 16-bit = 48 bytes/ms).
  const loud = Buffer.alloc(300 * 48);
  for (let i = 0; i < loud.length; i += 2) loud.writeInt16LE(i % 4 ? 6000 : -6000, i);
  live.receive({ type: 'session.output_audio.delta', delta: loud.toString('base64') });
  live.receive({ type: 'session.input_transcript.delta', delta: "This isn't" });
  await wait(150);
  assert.equal(live.handed().length, before, 'no next line while the dispatcher is still talking');
  live.receive({ type: 'session.input_transcript.delta', delta: ' — the address is 12 Oak Street.' });
  // The dispatcher's stream goes on as near-silence between lines: that is not talking.
  for (let i = 0; i < 20; i++) {
    live.receive({ type: 'session.output_audio.delta', delta: Buffer.alloc(20 * 48).toString('base64') });
    await wait(20);
  }
  const finals = events.filter((e) => e.type === 'transcript' && e.role === 'caller' && e.final);
  assert.equal(finals.length, 1);
  assert.match((finals[0] as { text: string }).text, /12 Oak Street/);
  assert.equal(live.handed().length, before + 1);
  dispatcher.close();
});

test('once the caller is quiet, the reply does not wait a whole gap again for the late transcript', async () => {
  const { live, dispatcher } = await open({ spokenNotice: false, callerGapMs: 300, transcriptSettleMs: 40 });
  const before = live.handed().length;
  const loud = Buffer.alloc(960);
  for (let i = 0; i < loud.length; i += 2) loud.writeInt16LE(i % 4 ? 6000 : -6000, i);
  dispatcher.sendAudio(loud); // they speak, then stop
  await wait(250);
  live.receive({ type: 'session.input_transcript.delta', delta: '12 Oak Street' }); // the transcript, late
  await wait(150); // 400 ms after the audio, 150 ms after the words: under gap + gap (600)
  const handed = live.handed().length;
  dispatcher.close();
  assert.equal(handed, before + 1);
});
