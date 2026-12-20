# Contributing

Thanks for helping make emergency-call technology safer and more accessible.

## Ground rules

1. **Simulation only.** Nothing in this project may be wired to a real emergency line, present
   itself as a real dispatcher, or give medical advice beyond what a sourced protocol pack states.
2. **Provenance is mandatory for protocol content.** A protocol pack PR must declare its source
   and license in `provenance`, and the source must permit redistribution (public domain, open
   government license, or records obtained under public-records law). **Do not contribute
   proprietary protocol content** (MPDS®/ProQA®, PowerPhone, or any licensed system) — such PRs
   will be closed.
3. **Synthetic data only.** Never include real emergency calls, transcripts, or personal data in
   code, packs, tests, or issues. (Partner agencies may replay their own calls privately for
   validation — see the README's data policy — but nothing from such a set is ever contributed.)
   Use clearly synthetic values in examples and tests; never paste real names, addresses, phone
   numbers, email addresses, dates of birth, recordings, or transcripts. This applies to issue
   titles, bodies, comments, and attachments too. If a report needs sensitive context, omit or
   replace it with a placeholder and contact maintainers privately.
4. **Every locale ships complete.** The loader enforces that every string exists in every declared
   locale — translations are part of a pack, not an afterthought. Machine translation is
   acceptable for a draft PR if flagged for native-speaker review. Completeness covers what the
   dispatcher *hears* too: an answer option must be recognisable by more than one word in every
   locale, and no locale may be a byte-for-byte copy of the default. Both are enforced by the
   suite, not by review.

## Developer Certificate of Origin

Contributions require a DCO sign-off (`git commit -s`), certifying you have the right to submit
the work under the project license (https://developercertificate.org/).


## After cloning

Run this once from the repository root to set up the shared pre-commit hook.

```bash
npm run hooks:install
```

Hook setup requires internet access to download Betterleaks. The PR secret-scanning job also
downloads Betterleaks on its CI runner.

If setup stops because you already have a Git hook or a different `core.hooksPath`, keep your
existing hook configuration. Install the scanner from the repository root.

```bash
bash .githooks/setup-betterleaks.sh
```

Add or update the active `pre-commit` hook for this repository so it also runs
`.githooks/pre-commit` and fails if the shared hook fails.

### Pre-commit checks

The shared hook runs three checks before each commit.

- **Personal data check.** Scans staged text for common personal-data patterns.
- **Audio and video check.** Blocks staged media by recognizable file signatures and filenames,
  including double extensions such as `fileName.wav.txt` and `fileName.mp4.txt`.
- **Betterleaks** scans staged changes for secrets and blocks the commit if it finds one.
   See [Secret scanning](#secret-scanning) for coverage and reviewer guidance.

### Audio scanning

- Audio and video files are prohibited in commits throughout the repository, including tests and fixtures.
  Store real recordings only in the local, gitignored `replay-private/` directory or in a private
  `voice-calls/` directory outside the checkout.
- **Covered by automation.** The shared pre-commit hook checks staged filenames, and CI checks
  all Git-tracked filenames. Both apply the same case-insensitive rules for known audio and video
  extensions, including chained extensions such as `call.wav.txt`.
- **File signatures.** Both scans also inspect the first 16 KiB of each regular Git blob for
  structurally recognizable media headers, including format-specific fields, declared sizes,
  container brands, and repeated frame or packet markers. The scanner uses the Git blob size
  to check length fields when the header declares additional content. Short magic prefixes alone
  do not establish formats such as FLAC, Ogg, AU or AAC ADIF. MPEG transport streams with `.ts`
  or `.mts` filenames are also detected. Ordinary TypeScript can use either extension.
- **Limitations.** Raw Dialogic ADPCM (`.vox`) has no file header and relies on filename detection.
  Raw GSM, MPEG audio, AAC, AC-3 and transport-stream detection require enough recognizable frame
  or packet headers. Malformed or truncated media can have insufficient recognizable structure.
  Review encrypted MOGG, standalone codecs without recognizable headers, archives, embedded
  recordings and other unrecognized media manually. The tracked scan checks the current Git
  index. Recordings removed from the current snapshot may persist in earlier commits and other
  copies of the repository.
- **Incident response.** If media is staged or already committed, follow the procedure in
  [SECURITY.md](SECURITY.md#if-audio-or-video-is-staged-or-committed). Report potentially exposed
  real recordings privately.

### Secret scanning

- **Covered by automation.** Betterleaks scans staged changes locally and PR commits in CI for
   potential secrets such as API keys and tokens. A passing scan means it found no matches in
   the changes it scanned.
- **Not covered.** Issue and PR text, commit messages, images and attachments, ignored files,
   and the full Git history are outside routine scan coverage.
- **Reviewer action.** Inspect the diff and related text and attachments for secrets. Use reserved
   placeholders in examples and test fixtures. If you find a real secret, pause the review and report
   it privately by following [SECURITY.md](SECURITY.md). Keep the secret itself out of comments
   and the initial report.


## Practical bits

- `npm test` runs the suite; `npm run typecheck` must pass. Both run keyless.
- The staged-file privacy check scans staged text before each commit. CI also scans all tracked
  text files with `npm run check:sensitive-data`. The scanner checks email addresses,
  formatted phone numbers, US SSNs, and likely payment-card numbers. It exempts the published
  project mailbox and fictional NANP `555-01xx` numbers. Findings show the file and line but
  do not print the value.
- Before review, inspect changed code, fixtures, documentation, and issue content for personal
  details the scanner cannot reliably identify, especially names, addresses, dates of birth,
  narrative call details, and information in ignored files, issue comments or attachments, media,
  and other binary files. GitHub issues are not scanned; issue forms remind reporters to use
  synthetic data and require a privacy confirmation. Reviewers must still inspect issue content
  and attachments. If real personal data is found, don't quote or copy it; stop review and contact
  maintainers privately to arrange removal. The scan is a backstop, not proof that a change
  contains no personal information. If a finding is an intentional synthetic example, use the
  existing reserved placeholders where possible and explain the context in review; do not add
  broad scanner exclusions.
- Manual smoke test (requires internet access): Run `bash test/betterleaks-smoke.sh` from the
  repository root. In a disposable clone, it verifies that the hook accepts clean changes and
  rejects a commit containing a staged synthetic secret.
- Manual smoke test (does not require internet access): `bash test/audio-video-smoke.sh` from the
  repository root to verify media signatures and filenames in both scan modes, including clean
  text and incomplete header controls, and distinguish MPEG transport streams from TypeScript
  source with `.ts` and `.mts` filenames.
- Schema changes bump `schemaVersion` and must keep the reference pack loading.
- New packs live in `packs/<jurisdiction-slug>/pack.json` and validate against
  `schema/pack.schema.json`.
- `npm run coverage` scores packs against the published requirements rubrics in `rubrics/`;
  `npm run diff -- a/pack.json b/pack.json` compares two packs structurally; `npm run score`
  scores the calls themselves and will flag a card that asks nothing or dispatches nothing.
- Extractor vocabulary (`src/lexicon.ts`) is language data, not logic. Adding a locale there is
  welcome; a pack may also carry its own `lexicon` block.
  Requirements rubrics carry the same licensing bar as packs — see
  [rubrics/README.md](rubrics/README.md).
