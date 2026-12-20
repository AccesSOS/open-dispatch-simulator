# Security Policy

## Reporting

Report vulnerabilities or privacy incidents privately to **hello@accessos.io** (subject:
`[open-dispatch-simulator] security`). Please do not include personal information, real call data,
recordings, or transcripts in a public issue or in the initial report; describe the problem with
synthetic examples and arrange any necessary sensitive follow-up privately. We aim to acknowledge
within 5 business days.

## If a secret is committed

1. **Revoke or rotate the credential immediately.** Use the issuing service and verify the old
  credential is invalid. If you lack access, contact the credential owner immediately. Store any
  replacement in a secret manager and update the services that use it.
2. **Report it privately.** Use the email address and subject under [Reporting](#reporting).
  Include the credential type and provider, the file path and commit SHA or PR link, whether and
  when it was pushed or shared, and the revocation status. Keep the credential value out of the
  report and any issues, PRs, or chat messages.
3. **Remove the secret from the code.** If the commit is still local, remove the secret from every
  affected commit before pushing. If the commit was shared, let maintainers coordinate any needed
  history cleanup. A follow-up deletion leaves the secret in the earlier commit.
4. **Check for misuse.** If the commit was pushed or shared, the credential owner should review the
  provider's audit or usage logs from the earliest known exposure and report suspicious activity
  privately.

See [GitHub's guide to remediating a leaked secret](https://docs.github.com/en/code-security/tutorials/remediate-leaked-secrets/remediating-a-leaked-secret).

## If audio or video is staged or committed

1. **Contain it.** If a recording is only staged, unstage it. Keep real recordings in the
  private storage locations described in [CONTRIBUTING.md](CONTRIBUTING.md#audio-scanning).
  If media has been committed, pause pushes, review, and sharing of the affected history.
2. **Report it privately.** Follow [Reporting](#reporting) for a real or potentially sensitive
  recording. Include the affected commits, branch or PR, a redacted file path if needed, and
  whether and when the commits were pushed or shared. Use metadata and synthetic examples only.
3. **Remove it from affected history.** For unpublished commits, remove the recording from every
  affected commit before pushing. A later deletion leaves the recording in earlier commits.
  For shared history, maintainers coordinate cleanup of affected branches, tags, PR references,
  known clones, and forks. Maintainers can request GitHub Support assistance for retained
  sensitive content where eligible.
4. **Verify and follow up.** Check the cleaned history and rerun the media scan. Maintainers
  should coordinate cleanup of known remaining copies, assess the exposure, and review how
  the recording entered the repository. Resume sharing after maintainers confirm remediation.
  The `--tracked` scan checks the current Git index. Earlier commits require separate review.

See [GitHub's guide to removing sensitive data from a repository](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository).

## Scope notes

- This repository is a **simulator**. It contains no live emergency infrastructure, no telephony
  credentials, and no connection to accesSOS production systems. Issues affecting the accesSOS
  app or services should also go to hello@accessos.io.
- Reports we especially care about: anything that could let a deployment be mistaken for a real
  emergency service, prompt/content injection paths through protocol packs, and supply-chain
  issues in dependencies.
- **Never include real emergency-call data in a report.** Reproduce with synthetic data only.
