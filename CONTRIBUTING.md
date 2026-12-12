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

### Pre-commit checks

The shared hook runs two checks before each commit.

- **Personal data check.** Scans staged text for common personal-data patterns.
- **Betterleaks** scans staged changes for secrets and blocks the commit if it finds one.


## Practical bits

- Run `bash test/betterleaks-smoke.sh` from the repository root. In a disposable clone, it verifies that the hook accepts clean changes and rejects a commit containing a staged synthetic secret.
- `npm test` runs the suite; `npm run typecheck` must pass. Both run keyless.
- Install the staged-file privacy check once per clone with `npm run hooks:install`. It checks
  staged text before each commit. CI also scans all tracked text files with `npm run
  check:sensitive-data`. The scanner checks email addresses, formatted phone numbers, US SSNs,
  and likely payment-card numbers. It exempts the published project mailbox and fictional NANP
  `555-01xx` numbers. Findings show the file and line but do not print the value.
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
