# Voice

A dispatcher takes voice calls. This is the first version of the simulator doing that.

**Status: first version.** It holds a spoken call from start to dispatch. The known limits are listed at the end.

## How it works

A voice model is the dispatcher's ears and mouth. The engine is still its brain.

1. The voice model (OpenAI's Live API, `gpt-live-1.1` by default) listens to the caller and transcribes what it hears.
2. That text goes to the same `DispatchSession` every text test uses.
3. The session returns the next lines from the pack, and the voice model is handed those lines to say aloud, word for word.

The model never decides what is asked. Every question and instruction still comes from the loaded pack, so the rule in the README holds on a voice call too: the dispatcher cannot say anything the pack does not say.

A voice model can paraphrase, so the simulator does not assume it obeyed. Everything the model says is compared with the line it was given and reported as a `spoken` event:

- `exact: true` — the same words (case and punctuation ignored).
- `exact: false` — it changed the line, or (with `heard` empty) never said it.
- `unscripted: true` — it spoke when it had not been given a line.

In the first real test calls, every question and instruction from the pack was said word for word. The spoken simulation notice was not (see the limits below).

## Try it

You need an OpenAI API key with access to the Live model. Nothing else in this repo needs a key.

```bash
cp .env.example .env    # then put your key in .env — it is git-ignored
npm run voice
```

Open <http://127.0.0.1:4181>, pick a pack, press **Start call** and allow the microphone. Use headphones so the dispatcher does not hear its own voice.

Options: `npm run voice -- --pack us-nj-emd --port 4181 --no-notice`. `--no-notice` skips the spoken "this is a simulated dispatcher" line.

The dispatcher speaks in the `cedar` voice by default; set `ODS_VOICE` in `.env` to pick another (`ash`, `echo`, `ballad`, `verse` and `sage` were all accepted by `gpt-live-1.1`). The default is deliberately not `marin`, the voice accesSOS's Ava uses, so the two are easy to tell apart when they are on a call together.

**Cost.** Every minute of a call is paid usage on the key. Never commit a key: `.env` is git-ignored, and the repository rejects pushes that contain one.

## The record of each call

Each call is saved as a JSON file under `voice-calls/` (git-ignored):

- the transcript (the pack's lines and what the caller was heard to say),
- the engine's events (which protocol, which questions, the determinant),
- the result and the `scoreCall` score,
- `voiceFidelity`: how many lines were said word for word, and how many things were said without a line.

These files contain whatever was said into the microphone. Do not commit them, and do not say real personal details on a test call.

## Use it from code

```ts
import { VoiceDispatcher, loadPackFromFile } from 'open-dispatch-simulator';

const dispatcher = new VoiceDispatcher({
  pack: loadPackFromFile('packs/us-openises-emd/pack.json'),
  apiKey: process.env.OPENAI_API_KEY!,
  format: 'mulaw8k',            // phone audio; 'pcm24k' (default) for a browser
  spokenNotice: true,
  onAudio: (chunk) => line.write(chunk),   // the dispatcher's voice
  onEvent: (event) => record(event),       // transcript, spoken, engine, done, error
});
await dispatcher.start();
line.on('audio', (chunk) => dispatcher.sendAudio(chunk)); // the caller's voice
```

Audio in and out is raw: 24 kHz 16-bit mono PCM, or 8 kHz μ-law. The dispatcher's audio is a continuous stream, with near-silence between its lines.

### A talkative caller: `separateEars`

With one session, the model that reads the lines also hears the caller. With a caller who answers in a word or two that is fine. With a talkative one it starts answering them itself: on a live call with accesSOS's Ava (another voice model) it swapped pack questions for its own, announced "help is being dispatched" before the engine had decided anything, and said 2 of 11 lines word for word.

`separateEars: true` opens a second session that only listens. The speaking session then hears nothing but silence, so it has nothing to react to. It costs a second session for the length of the call, and the dispatcher can no longer notice being talked over.

The tests (`test/voice.test.ts`) replace the Live API with a fake socket, so `npm test` still needs no key.

## Known limits

- **The spoken simulation notice is unreliable.** The voice model tends to skip it or cut it to one word, and goes straight to the greeting. The call record shows it as a line that was not said. The page shows the notice on screen; do not rely on it being heard.
- **Turn-taking is a timer.** The caller's turn ends after 0.9 seconds of quiet (no speech in their audio and no new transcribed words). A caller who stops for longer mid-answer has the rest taken as the answer to the next question.
- **Slow to answer.** The dispatcher starts speaking two to three seconds after the caller stops.
- **A voice session can start silent.** Some sessions take their first line and never say it (about one start in eight in probes on 2026-12-04, more when several sessions start at once). If the voice has made no sound 2.5 seconds after being handed a line, it is replaced by a new session, which is handed the line again (`restartAfterMs`; the call record shows `restarted`). The greeting then comes about 4.5 seconds after it was first handed over.
- **Understanding is unchanged.** The engine still matches the caller's words by keyword, now on a transcript that can contain mis-hearings.
- **No typing behaviour.** The dispatcher does not yet ask a fast caller to slow down or repeat.
- **English only.**
- **Interruptions.** If the caller talks over the dispatcher, the voice model decides whether to stop. The engine does not know how much of a line was heard.
- **One provider.** Only OpenAI's Live API is wired up.
