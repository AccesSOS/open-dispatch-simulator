#!/usr/bin/env bash
set -o pipefail
shopt -s nocasematch
export LC_ALL=C

printf '[Audio] Checking staged changes for audio files...\n'

# With rename detection off, Git reports each rename destination as an addition.
git diff --cached --no-ext-diff --no-renames --name-only --diff-filter=AMT -z -- |
  (
    blocked=0
    while IFS= read -r -d '' path; do
      case "$path" in
        *.aac|*.ac3|*.aif|*.aifc|*.aiff|*.alac|*.amr|*.ape|*.au|*.caf|\
        *.dff|*.dsf|*.eac3|*.flac|*.m4a|*.m4b|*.mid|*.midi|*.mka|*.mp2|\
        *.mp3|*.mpc|*.oga|*.ogg|*.opus|*.wav|*.wave|*.weba|*.wma|*.wv)
          printf '[Audio] Staged audio file found: %q\n' "$path" >&2
          blocked=1
          ;;
      esac
    done

    if (( blocked )); then
      printf '[Audio] Commit blocked. Unstage the listed files and try again.\n' >&2
    fi
    exit "$blocked"
    ) || exit 1

printf '[Audio] No audio files being added or modified.\n'
