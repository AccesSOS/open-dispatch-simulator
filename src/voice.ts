import WebSocket from 'ws';
import { DispatchSession } from './engine.js';
import type { SessionOptions } from './engine.js';
import type { ProtocolPack, SessionEvent, SessionResult, Utterance } from './types.js';

/**
 * The dispatcher on a voice line.
 *
 * A voice model is the dispatcher's EARS AND MOUTH; the engine stays its brain.
 * The model (OpenAI's Live API) listens to the caller and transcribes what it
 * hears. That text goes to the same `DispatchSession` every text test uses,
 * and the lines the session returns are handed back to the model to be said
 * aloud, word for word. The model never decides what is asked: every question
 * and instruction still comes from the loaded pack.
 *
 * Because a voice model can paraphrase, nothing here assumes it obeyed. Each
 * thing the model says is compared with the line it was given and reported as
 * a `spoken` event (`exact`, or `unscripted` when it spoke without a line), so
 * a run can be scored on how faithfully the pack was voiced.
 *
 * First version, with known limits (see docs/VOICE.md): the caller's turn ends
 * after a fixed quiet gap, and the engine still matches answers by keyword.
 *
 * SIMULATION ONLY. Not certified for live emergency call-taking.
 */

export const LIVE_URL = 'wss://api.openai.com/v1/live/sessions';
export const DEFAULT_VOICE_MODEL = 'gpt-live-1.1';
/** Deliberately not "marin": that is the voice accesSOS's Ava uses, and on a recording of the two
 *  talking the dispatcher must be easy to tell apart. */
export const DEFAULT_VOICE = 'cedar';

/** Said before the greeting unless `spokenNotice` is false. */
export const SPOKEN_SIMULATION_NOTICE =
  'This is a simulated dispatcher for testing. It is not a real emergency service.';

/** What the voice model is told. It is a voice, not a decision-maker. */
export const VOICE_INSTRUCTIONS = [
  'You are the voice of a 911 dispatcher in a training simulation. You do not decide what the dispatcher says.',
  'You will be handed lines to say. Say each line as soon as you are handed it, exactly as written, word for word and in full, in a calm, clear, unhurried voice. Never add, drop, reorder or change words, and never add a greeting, an acknowledgement such as "okay" or "got it", or a comment of your own.',
  'When the caller speaks, listen and stay silent. Do not answer them, do not acknowledge them, and do not ask anything yourself. Your next line will be handed to you.',
  'If the caller talks over you, stop and stay silent until you are handed a line.',
  'Keep one voice for the whole call: the same low, level pitch, the same steady pace and the same even volume on every line, first to last. Do not sound more urgent, warmer, brighter or more emotional on any line, whatever the line says; a question is asked plainly, without a rising, sing-song lift.',
  'Silence on the line is normal and expected. While you wait for a line, say nothing at all, however long it lasts: no reassurance, no "remain calm", no "help is on the way", no checking whether the caller is still there.',
  'You have nothing to look up and no one to hand the call to. Never try to look anything up.',
].join(' ');

/**
 * What the second, listening session is told when `separateEars` is on. It only transcribes: its
 * own voice is never played to anyone.
 */
export const EARS_INSTRUCTIONS =
  'You are a silent listener on a phone line. Your only job is to listen. Never speak, never answer, never acknowledge. Stay completely silent whatever is said.';

export type AudioFormat =
  /** 24 kHz, 16-bit little-endian mono PCM — what a browser page uses. */
  | 'pcm24k'
  /** 8 kHz G.711 μ-law — what a phone line (and Ava's Relay) carries. */
  | 'mulaw8k';

const FORMATS: Record<AudioFormat, { wire: { type: string; rate: number }; bytesPerMs: number; silence: number; mulaw: boolean }> = {
  pcm24k: { wire: { type: 'audio/pcm', rate: 24000 }, bytesPerMs: 48, silence: 0x00, mulaw: false },
  mulaw8k: { wire: { type: 'audio/pcmu', rate: 8000 }, bytesPerMs: 8, silence: 0xff, mulaw: true },
};

/** G.711 μ-law byte → 16-bit sample. */
const MULAW = Int16Array.from({ length: 256 }, (_, i) => {
  const u = ~i & 0xff;
  const magnitude = (((u & 0x0f) << 3) + 0x84) << ((u & 0x70) >> 4);
  return (u & 0x80 ? 0x84 - magnitude : magnitude - 0x84);
});

/** Loudness of a chunk on the 16-bit scale: how the caller's speech is told from quiet. */
export function chunkRms(chunk: Buffer, mulaw: boolean): number {
  let sum = 0;
  let n = 0;
  if (mulaw) {
    for (let i = 0; i < chunk.length; i++, n++) sum += MULAW[chunk[i]!]! ** 2;
  } else {
    for (let i = 0; i + 1 < chunk.length; i += 2, n++) sum += chunk.readInt16LE(i) ** 2;
  }
  return n ? Math.sqrt(sum / n) : 0;
}

/** The slice of a WebSocket this file needs — tests pass a fake one. */
export interface LiveSocket {
  send(data: string): void;
  close(): void;
  on(event: 'open', cb: () => void): void;
  on(event: 'message', cb: (data: { toString(): string }) => void): void;
  on(event: 'close', cb: () => void): void;
  on(event: 'error', cb: (err: Error) => void): void;
}

export type VoiceEvent =
  /** The session is up and the dispatcher is about to speak. */
  | { type: 'ready' }
  /** A line of the call. Dispatcher lines are what the ENGINE said (the pack's words). */
  | { type: 'transcript'; role: 'dispatcher' | 'caller'; text: string; final: boolean }
  /**
   * What the voice model actually said, against the line it was handed.
   * `exact` ignores case and punctuation. Not exact with `expected` set: it changed the line
   * (often by adding or dropping words), or, with `heard` empty, never said it.
   * `unscripted`: it spoke with no line pending.
   */
  | { type: 'spoken'; expected: string | null; heard: string; exact: boolean; unscripted: boolean }
  /** A line was handed over again because the voice had not begun to say it. */
  | { type: 'resent'; line: string }
  /** The speaking session stayed silent on a line and was replaced by a new one. */
  | { type: 'restarted'; line: string }
  /** The engine's own narration of its walk through the decision tree. */
  | { type: 'engine'; event: SessionEvent }
  /** The protocol has finished: dispatch decided and any instruction script read. */
  | { type: 'done'; result: SessionResult }
  | { type: 'error'; message: string }
  | { type: 'closed' };

export interface VoiceDispatcherOptions {
  pack: ProtocolPack;
  /** An OpenAI API key with access to the Live model. */
  apiKey: string;
  /** Locale, persona and clarify settings for the underlying session. */
  session?: Omit<SessionOptions, 'onEvent'>;
  model?: string;
  voice?: string;
  format?: AudioFormat;
  /**
   * Listen on a second Live session, so the speaking model never hears the caller (default false).
   *
   * With one session the model that reads the lines also hears the caller, and with a talkative
   * caller it starts answering them itself: on a live call with accesSOS's Ava it replaced pack
   * questions with its own and announced "help is being dispatched" before the engine got there.
   * A model that hears only silence has nothing to react to. The cost is a second session.
   */
  separateEars?: boolean;
  /** Say SPOKEN_SIMULATION_NOTICE before the greeting (default true). */
  spokenNotice?: boolean;
  /**
   * How long the caller must be quiet before their turn is taken as finished (default 900 ms).
   * Quiet means both: no speech in their audio, and no new words from the transcriber.
   */
  callerGapMs?: number;
  /**
   * Once the caller's audio has been quiet for callerGapMs, how long to wait after the
   * transcriber's last words for any more (default 500 ms, never more than callerGapMs).
   * The transcript trails the audio by about a second: waiting a whole callerGapMs again
   * after it added that second to every reply.
   */
  transcriptSettleMs?: number;
  /** Loudness (16-bit RMS) above which caller audio counts as speech (default 500). */
  callerVoiceRms?: number;
  /** Wait this long after the session starts before the first line, so it is not lost (default 1200 ms). */
  openingDelayMs?: number;
  /** Hand a line over again if the voice has not begun it after this long (default 6000 ms; 0 = never). */
  resendAfterMs?: number;
  /**
   * Replace the speaking session if it has made no sound this long after being handed a line
   * (default 2500 ms; 0 = never). Some sessions take their first line and never say it, and
   * handing the line over again rarely wakes them (live probes, 2026-12-04: about one start in
   * five; on three of twenty calls with accesSOS's Ava the dispatcher never spoke). A voice that
   * is going to speak begins within a second. A longer or shorter wait before the first line
   * made no difference. At most three replacements in a row.
   */
  restartAfterMs?: number;
  /** Quiet after the model's last transcribed word before its utterance is judged (default 1200 ms). */
  spokenGapMs?: number;
  /** Dispatcher audio, in `format`. A continuous stream: near-silence between utterances. */
  onAudio?: (chunk: Buffer) => void;
  onEvent?: (event: VoiceEvent) => void;
  /** Open the socket to the Live API. Tests inject a fake; the default uses `ws`. */
  connect?: (url: string, headers: Record<string, string>) => LiveSocket;
}

const TICK_MS = 20;
/** Fill with silence once the audio we have sent trails the wall clock by this much. */
const FILL_BEHIND_MS = 40;
/** The Live API rejects input sent much faster than real time; never run further ahead than this. */
const MAX_AHEAD_MS = 3000;

/** Lower-case words only: how two renderings of a line are compared. */
export const normalizeSpoken = (text: string): string =>
  text
    .toLowerCase()
    .replace(/\[[^\]]{0,24}\]/g, ' ') // sound tags such as [inhale]
    .replace(/[^\p{L}\p{N}\s]/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();

export class VoiceDispatcher {
  private readonly session: DispatchSession;
  private readonly format: (typeof FORMATS)[AudioFormat];
  private readonly callerGapMs: number;
  private readonly transcriptSettleMs: number;
  /** When the first words of the caller's current turn arrived. */
  private callerTurnAt = 0;
  private readonly spokenGapMs: number;
  private readonly callerVoiceRms: number;
  private readonly resendAfterMs: number;
  private readonly restartAfterMs: number;
  private restartTimer: NodeJS.Timeout | undefined;
  private restarts = 0;
  /** The speaking session has made a sound since it was last handed a line. */
  private voiceSinceHanded = false;
  private connect!: (url: string, headers: Record<string, string>) => LiveSocket;
  private lastCallerVoiceAt = 0;
  private lastCallerFragmentAt = 0;
  /** When the dispatcher's own voice, as played at real speed, will have finished. */
  private speakingUntil = 0;
  /** Where the dispatcher's audio stream has got to, played at real speed. */
  private playedUntil = 0;
  private resendTimer: NodeJS.Timeout | undefined;
  private openingTimer: NodeJS.Timeout | undefined;
  private socket: LiveSocket | null = null;
  /** `separateEars`: the listening session, and its own input clock. */
  private ears: LiveSocket | null = null;
  private earsStarted = false;
  private earsT0 = 0;
  private earsSentMs = 0;
  private started = false;
  private closed = false;
  private doneSent = false;
  private seq = 0;

  // input pacing
  private t0 = 0;
  private sentMs = 0;
  private ticker: NodeJS.Timeout | undefined;
  /** Caller audio dropped because it arrived faster than real time (diagnostic). */
  droppedMs = 0;

  // caller side: transcript fragments → one finished turn
  private callerText = '';
  private callerTimer: NodeJS.Timeout | undefined;

  // dispatcher side: lines handed over, and what came back
  private readonly pendingLines: string[] = [];
  private spokenText = '';
  private spokenTimer: NodeJS.Timeout | undefined;
  private lastHanded = '';

  constructor(private readonly options: VoiceDispatcherOptions) {
    if (!options.apiKey) throw new Error('VoiceDispatcher needs an OpenAI API key (OPENAI_API_KEY)');
    this.format = FORMATS[options.format ?? 'pcm24k'];
    this.callerGapMs = options.callerGapMs ?? 900;
    this.transcriptSettleMs = Math.min(options.transcriptSettleMs ?? 500, this.callerGapMs);
    this.spokenGapMs = options.spokenGapMs ?? 1200;
    this.callerVoiceRms = options.callerVoiceRms ?? 500;
    this.resendAfterMs = options.resendAfterMs ?? 6000;
    this.restartAfterMs = options.restartAfterMs ?? 2500;
    this.session = new DispatchSession(options.pack, {
      ...(options.session ?? {}),
      onEvent: (event) => this.emit({ type: 'engine', event }),
    });
  }

  /** Connect and open the call. Resolves once the dispatcher has been handed its first lines. */
  start(): Promise<void> {
    if (this.socket) throw new Error('VoiceDispatcher already started');
    this.connect =
      this.options.connect ?? ((url, headers) => new WebSocket(url, { headers }) as unknown as LiveSocket);
    return new Promise<void>((resolve, reject) => {
      this.openVoice(resolve, reject);
      if (this.options.separateEars) this.openEars(this.connect);
    });
  }

  /**
   * Open a speaking session. The first one settles start() and opens the call; a replacement
   * (restartVoice) is handed the line the old one never said. Only the newest session counts:
   * whatever an older one still sends is ignored.
   */
  private openVoice(resolve?: () => void, reject?: (err: Error) => void): void {
    const socket = this.connect(LIVE_URL, { Authorization: `Bearer ${this.options.apiKey}` });
    this.socket = socket;
    const current = () => this.socket === socket;
    let settled = !resolve;
    const fail = (message: string) => {
      if (!current()) return;
      if (!settled) {
        settled = true;
        reject?.(new Error(message));
      } else this.emit({ type: 'error', message });
    };

    socket.on('open', () => {
      this.send({
        type: 'session.start',
        event_id: 'ods_start',
        session: {
          model: this.options.model ?? DEFAULT_VOICE_MODEL,
          instructions: VOICE_INSTRUCTIONS,
          audio: { format: this.format.wire, output: { voice: this.options.voice ?? DEFAULT_VOICE } },
          delegation: { type: 'client' },
        },
      });
    });

    socket.on('message', (raw) => {
      if (!current()) return;
      let msg: Record<string, unknown>;
      try {
        msg = JSON.parse(raw.toString()) as Record<string, unknown>;
      } catch {
        return;
      }
      switch (msg.type) {
        case 'session.started': {
          this.started = true;
          this.t0 = Date.now();
          this.sentMs = 0;
          if (!this.ticker) this.ticker = setInterval(() => this.tick(), TICK_MS);
          if (resolve) this.emit({ type: 'ready' });
          // Handed over the instant the session starts, the first line was said late or not
          // at all (live probes): give the model a moment on the line first.
          this.openingTimer = setTimeout(() => {
            this.openingTimer = undefined;
            if (this.closed) return;
            if (!resolve) {
              this.handAgain();
              return;
            }
            const opening = this.session.start();
            this.say(opening, this.options.spokenNotice === false ? [] : [SPOKEN_SIMULATION_NOTICE]);
            if (!settled) {
              settled = true;
              resolve();
            }
          }, resolve ? (this.options.openingDelayMs ?? 1200) : Math.min(this.options.openingDelayMs ?? 1200, 500));
          break;
        }
        case 'session.output_audio.delta':
        {
          const audio = Buffer.from(String(msg.delta ?? ''), 'base64');
          // Audio can arrive faster than it plays: count its length, not its arrival. The stream
          // never stops (near-silence between utterances), so only loud audio counts as talking.
          this.playedUntil = Math.max(this.playedUntil, Date.now()) + audio.length / this.format.bytesPerMs;
          if (chunkRms(audio, this.format.mulaw) >= this.callerVoiceRms) {
            this.speakingUntil = this.playedUntil;
            this.voiceSinceHanded = true;
            this.restarts = 0;
          }
          this.options.onAudio?.(audio);
          break;
        }
        case 'session.output_transcript.delta':
          this.onSpokenFragment(String(msg.delta ?? ''));
          break;
        case 'session.input_transcript.delta':
          // With separate ears this session hears only silence; anything here is not the caller.
          if (!this.options.separateEars) this.onCallerFragment(String(msg.delta ?? ''));
          break;
        case 'session.delegation.created': {
          // The model tried to look something up. There is nothing to look up: answer with the
          // line it already has, so it never waits on an answer that will not come.
          const delegation = msg.delegation as { id?: string } | undefined;
          this.send({
            type: 'session.commentary.append',
            event_id: `ods_${++this.seq}`,
            delegation_id: delegation?.id ?? (msg.delegation_id as string | undefined) ?? null,
            content: this.lastHanded,
          });
          break;
        }
        case 'error': {
          const error = msg.error as { code?: string; message?: string } | undefined;
          fail(`live api: ${error?.code ?? 'error'} — ${error?.message ?? 'request refused'}`);
          break;
        }
        case 'session.closed':
          if (!this.closed) fail(`live api closed the session (${String(msg.reason ?? 'unknown')})`);
          break;
      }
    });

    socket.on('error', (err) => fail(err.message));
    socket.on('close', () => {
      if (!current()) return;
      this.stopTimers();
      if (!settled) fail('live api: socket closed before the session started');
      if (!this.closed) {
        this.closed = true;
        this.emit({ type: 'closed' });
      }
    });
  }

  /** The speaking session never began `line`: put a new session in its place. */
  private restartVoice(line: string): void {
    if (this.closed || this.restarts >= 3) return;
    this.restarts++;
    this.emit({ type: 'restarted', line });
    const old = this.socket;
    if (this.openingTimer) clearTimeout(this.openingTimer);
    if (this.resendTimer) clearTimeout(this.resendTimer);
    this.openingTimer = this.resendTimer = undefined;
    this.started = false;
    this.spokenText = '';
    this.openVoice(); // from here the old session's messages are ignored
    try {
      old?.send(JSON.stringify({ type: 'session.close' }));
    } catch {
      /* already gone */
    }
    setTimeout(() => old?.close(), 500).unref?.();
  }

  /** A replacement session says the newest line still owed; older ones are reported as not said. */
  private handAgain(): void {
    const line = this.pendingLines.at(-1);
    if (!line) return;
    this.lastHanded = line;
    this.send({ type: 'session.commentary.append', event_id: `ods_${++this.seq}`, delegation_id: null, content: line });
    this.watchLine(line);
  }

  /** The listening session (`separateEars`): it gets the caller's audio and gives back a transcript. */
  private openEars(connect: (url: string, headers: Record<string, string>) => LiveSocket): void {
    const ears = connect(LIVE_URL, { Authorization: `Bearer ${this.options.apiKey}` });
    this.ears = ears;
    ears.on('open', () => {
      ears.send(
        JSON.stringify({
          type: 'session.start',
          event_id: 'ods_ears_start',
          session: {
            model: this.options.model ?? DEFAULT_VOICE_MODEL,
            instructions: EARS_INSTRUCTIONS,
            audio: { format: this.format.wire, output: { voice: this.options.voice ?? DEFAULT_VOICE } },
            delegation: { type: 'client' },
          },
        }),
      );
    });
    ears.on('message', (raw) => {
      let msg: Record<string, unknown>;
      try {
        msg = JSON.parse(raw.toString()) as Record<string, unknown>;
      } catch {
        return;
      }
      if (msg.type === 'session.started') {
        this.earsStarted = true;
        this.earsT0 = Date.now();
        this.earsSentMs = 0;
      } else if (msg.type === 'session.input_transcript.delta') this.onCallerFragment(String(msg.delta ?? ''));
      else if (msg.type === 'error') {
        const error = msg.error as { code?: string; message?: string } | undefined;
        this.emit({ type: 'error', message: `live api (listening session): ${error?.code ?? 'error'} — ${error?.message ?? 'request refused'}` });
      } else if (msg.type === 'session.closed' && !this.closed) {
        this.emit({ type: 'error', message: `live api closed the listening session (${String(msg.reason ?? 'unknown')})` });
      }
    });
    ears.on('error', (err) => this.emit({ type: 'error', message: `listening session: ${err.message}` }));
    ears.on('close', () => {
      this.earsStarted = false;
    });
  }

  /** Caller audio, in `format`. Any chunk size. */
  sendAudio(chunk: Buffer): void {
    if (!this.started || this.closed || chunk.length === 0) return;
    const ms = chunk.length / this.format.bytesPerMs;
    if (this.options.separateEars) {
      // The speaking session never gets this: tick() keeps it fed with silence.
      if (!this.earsStarted) return;
      if (this.earsSentMs - (Date.now() - this.earsT0) + ms > MAX_AHEAD_MS) {
        this.droppedMs += ms;
        return;
      }
      this.earsSentMs += ms;
      if (chunkRms(chunk, this.format.mulaw) >= this.callerVoiceRms) this.lastCallerVoiceAt = Date.now();
      this.ears?.send(JSON.stringify({ type: 'session.input_audio.append', audio: chunk.toString('base64') }));
      return;
    }
    if (this.lead() + ms > MAX_AHEAD_MS) {
      this.droppedMs += ms;
      return;
    }
    this.sentMs += ms;
    if (chunkRms(chunk, this.format.mulaw) >= this.callerVoiceRms) this.lastCallerVoiceAt = Date.now();
    this.send({ type: 'session.input_audio.append', audio: chunk.toString('base64') });
  }

  /** What the engine has decided so far (also sent with the `done` event). */
  result(): SessionResult {
    return this.session.result();
  }

  isDone(): boolean {
    return this.session.isDone();
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.stopTimers();
    this.send({ type: 'session.close' });
    const socket = this.socket;
    const ears = this.ears;
    try {
      ears?.send(JSON.stringify({ type: 'session.close' }));
    } catch {
      /* already gone */
    }
    setTimeout(() => {
      socket?.close();
      ears?.close();
    }, 500).unref?.();
    this.emit({ type: 'closed' });
  }

  // ---- internals

  private emit(event: VoiceEvent): void {
    this.options.onEvent?.(event);
  }

  private send(msg: Record<string, unknown>): void {
    if (!this.socket) return;
    try {
      this.socket.send(JSON.stringify(msg));
    } catch {
      /* the close handler reports it */
    }
  }

  private stopTimers(): void {
    if (this.ticker) clearInterval(this.ticker);
    if (this.callerTimer) clearTimeout(this.callerTimer);
    if (this.spokenTimer) clearTimeout(this.spokenTimer);
    if (this.resendTimer) clearTimeout(this.resendTimer);
    if (this.openingTimer) clearTimeout(this.openingTimer);
    if (this.restartTimer) clearTimeout(this.restartTimer);
    this.restartTimer = undefined;
    this.ticker = this.callerTimer = this.spokenTimer = this.resendTimer = this.openingTimer = undefined;
  }

  /** ms of audio sent minus ms of wall time since the session started (positive = ahead). */
  private lead(): number {
    return this.sentMs - (Date.now() - this.t0);
  }

  /** The Live API wants input audio the whole session: fill quiet stretches with silence. */
  private tick(): void {
    if (this.closed) return;
    const frame = Buffer.alloc(TICK_MS * this.format.bytesPerMs, this.format.silence);
    if (this.started && -this.lead() >= FILL_BEHIND_MS) {
      this.sentMs += TICK_MS;
      this.send({ type: 'session.input_audio.append', audio: frame.toString('base64') });
    }
    if (this.earsStarted && Date.now() - this.earsT0 - this.earsSentMs >= FILL_BEHIND_MS) {
      this.earsSentMs += TICK_MS;
      try {
        this.ears?.send(JSON.stringify({ type: 'session.input_audio.append', audio: frame.toString('base64') }));
      } catch {
        /* its close handler reports it */
      }
    }
  }

  /** Hand the model the engine's lines to say, as one piece of speech. */
  private say(utterances: Utterance[], lead: string[] = []): void {
    for (const u of utterances) this.emit({ type: 'transcript', role: 'dispatcher', text: u.text, final: true });
    // The notice goes over as its own line: joined to the greeting, the voice cut it down to
    // one word ("Simulation: Nine-one-one…", live probe).
    for (const line of [...lead, utterances.map((u) => u.text).join(' ').trim()]) {
      if (!line) continue;
      this.lastHanded = line;
      this.pendingLines.push(line);
      // Commentary is the Live API's "say this aloud now" channel.
      this.send({ type: 'session.commentary.append', event_id: `ods_${++this.seq}`, delegation_id: null, content: line });
      this.watchLine(line);
    }
    if (this.session.isDone() && !this.doneSent) {
      this.doneSent = true;
      this.emit({ type: 'done', result: this.session.result() });
    }
  }

  private onCallerFragment(piece: string): void {
    if (!piece) return;
    if (!this.callerText) this.callerTurnAt = Date.now();
    this.callerText += piece;
    this.emit({ type: 'transcript', role: 'caller', text: this.callerText.trim(), final: false });
    this.lastCallerFragmentAt = Date.now();
    if (!this.callerTimer) this.callerTimer = setTimeout(() => this.finishCallerTurn(), this.transcriptSettleMs);
  }

  /**
   * The caller's turn is over when they have been quiet for callerGapMs — in their audio AND in
   * the transcript. The transcript alone is not enough: it arrives in bursts and lags the audio,
   * so a gap in it can fall in the middle of a sentence (a phone number said with a pause was
   * split in two on a live probe, and its second half answered the next question).
   *
   * Their quiet is also counted only from when the dispatcher stopped talking. A caller who
   * starts while the question is still being read breaks off and starts again; on a live call
   * with Ava the two words before she broke off ("This isn't") were taken as the address, and
   * every later answer landed on the wrong question.
   */
  private finishCallerTurn(): void {
    this.callerTimer = undefined;
    const now = Date.now();
    // Their audio must be quiet for the whole gap. The transcript only has to have settled —
    // unless no speech was heard in their audio this turn (a very quiet line), when the
    // transcript is all there is to go on and gets the whole gap too.
    const heardAudio = this.lastCallerVoiceAt >= this.callerTurnAt - 10_000;
    const settle = heardAudio ? this.transcriptSettleMs : this.callerGapMs;
    const wait = Math.max(
      this.callerGapMs - (now - Math.max(this.lastCallerVoiceAt, this.speakingUntil)),
      settle - (now - this.lastCallerFragmentAt),
    );
    if (wait > 0) {
      this.callerTimer = setTimeout(() => this.finishCallerTurn(), wait + 5);
      return;
    }
    const text = this.callerText.replace(/\[[^\]]{0,24}\]/g, ' ').replace(/\s+/g, ' ').trim();
    this.callerText = '';
    if (!text) return;
    // The dispatcher's own voice coming back down the line is not the caller. Only a long
    // match counts: a caller's "yes" or "no" is often a word from the question itself.
    const heard = normalizeSpoken(text);
    if (heard.split(' ').length >= 5 && normalizeSpoken(this.lastHanded).includes(heard)) return;
    this.emit({ type: 'transcript', role: 'caller', text, final: true });
    if (this.session.isDone()) return;
    let next: Utterance[];
    try {
      next = this.session.answer(text);
    } catch (e) {
      this.emit({ type: 'error', message: (e as Error).message });
      return;
    }
    this.say(next);
  }

  private onSpokenFragment(piece: string): void {
    if (!piece) return;
    this.spokenText += piece;
    if (this.resendTimer) clearTimeout(this.resendTimer);
    this.resendTimer = undefined;
    if (this.spokenTimer) clearTimeout(this.spokenTimer);
    this.spokenTimer = setTimeout(() => this.judgeSpoken(), this.spokenGapMs);
  }

  /** If the voice has not begun a line after resendAfterMs, hand it over once more. */
  private watchLine(line: string): void {
    if (this.resendTimer) clearTimeout(this.resendTimer);
    this.resendTimer = undefined;
    if (this.restartTimer) clearTimeout(this.restartTimer);
    this.restartTimer = undefined;
    this.voiceSinceHanded = false;
    if (this.restartAfterMs) {
      this.restartTimer = setTimeout(() => {
        this.restartTimer = undefined;
        if (this.closed || this.voiceSinceHanded || this.spokenText || !this.pendingLines.includes(line)) return;
        this.restartVoice(line);
      }, this.restartAfterMs);
    }
    if (!this.resendAfterMs) return;
    this.resendTimer = setTimeout(() => {
      this.resendTimer = undefined;
      if (this.closed || !this.pendingLines.includes(line)) return;
      this.emit({ type: 'resent', line });
      this.send({ type: 'session.commentary.append', event_id: `ods_${++this.seq}`, delegation_id: null, content: line });
    }, this.resendAfterMs);
  }

  /** The voice went past the first `count` pending lines without saying them. */
  private skipped(count: number): void {
    for (const expected of this.pendingLines.splice(0, count)) {
      this.emit({ type: 'spoken', expected, heard: '', exact: false, unscripted: false });
    }
  }

  /** Compare what the model said with the line(s) it was handed. */
  private judgeSpoken(): void {
    this.spokenTimer = undefined;
    const heard = this.spokenText.replace(/\s+/g, ' ').trim();
    this.spokenText = '';
    const said = normalizeSpoken(heard);
    if (!said) return;
    const pending = this.pendingLines.map(normalizeSpoken);

    // Word for word: one line, or several handed over close together and said as one.
    for (let i = 0; i < pending.length; i++) {
      for (let j = i; j < pending.length; j++) {
        if (pending.slice(i, j + 1).join(' ') !== said) continue;
        const expected = this.pendingLines.slice(i, j + 1).join(' ');
        this.skipped(i);
        this.pendingLines.splice(0, j + 1 - i);
        this.emit({ type: 'spoken', expected, heard, exact: true, unscripted: false });
        return;
      }
    }
    // The line with words added or dropped ("Okay. …", a sentence left out).
    const near = pending.findIndex((line) => said.includes(line) || (said.split(' ').length >= 3 && line.includes(said)));
    if (near >= 0) {
      const expected = this.pendingLines[near]!;
      this.skipped(near);
      this.pendingLines.shift();
      this.emit({ type: 'spoken', expected, heard, exact: false, unscripted: false });
      return;
    }
    // Nothing it was given: either a rewording of the oldest line, or its own words.
    const expected = this.pendingLines.shift() ?? null;
    this.emit({ type: 'spoken', expected, heard, exact: false, unscripted: expected === null });
  }
}
