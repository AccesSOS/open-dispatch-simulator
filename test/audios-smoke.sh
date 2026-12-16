#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

test_banner() {
  local border
  printf -v border '%54s' ''
  border=${border// /=}

  printf '\n%s\n' "$border"
  printf '= %21sTest %s/4%21s =\n' '' "$1" ''
  printf '= %-50s =\n' "$2"
  printf '%s\n' "$border"
}

expect_failure() {
  local expected=$1
  local output
  shift

  if output=$("$@" 2>&1); then
    printf 'FAIL. Expected the command to fail.\n' >&2
    exit 1
  fi

  printf '%s\n' "$output"
  if [[ "$output" != *"$expected"* ]]; then
    printf 'FAIL. Expected this message: %s\n' "$expected" >&2
    exit 1
  fi
}

source_repo=$(git rev-parse --show-toplevel)
checker="$source_repo/.githooks/checks/audio-video-scan.sh"

if [[ ! -f "$checker" ]]; then
  printf 'Cannot find the checker at %s\n' "$checker" >&2
  exit 1
fi

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

test_repo=$(mktemp -d /tmp/dispatch-audio-test.XXXXXX)
cd "$test_repo"
git init --quiet
git config --local user.name "Audio Hook Test"
git config --local user.email "audio-hook-test@localhost"
git config --local commit.gpgsign false
git config --local core.hooksPath .githooks
printf 'Test repo: %s\n' "$test_repo"

test_banner 1 'No audio hook, commit before.WAV'
printf 'baseline fixture\n' > before.WAV
git add -- before.WAV
git status --short -- before.WAV
git commit -qm "Commit before.WAV without audio hook"
printf 'Recorded in HEAD\n'
git show --format='%h %s' --name-status HEAD -- before.WAV
git cat-file -e HEAD:before.WAV
printf 'FAIL (expected). before.WAV was committed without the audio hook.\n'

test_banner 2 'Dispatcher enabled, checker missing'
mkdir -p .githooks/checks
cat > .githooks/pre-commit <<'HOOK'
#!/bin/sh
set -eu

bash .githooks/checks/audio-video-scan.sh
HOOK
chmod +x .githooks/pre-commit

printf 'audio fixture\n' > after.WAV
git add -- after.WAV
expect_failure 'audio-video-scan.sh: No such file or directory' \
  git hook run pre-commit
printf 'FAIL (expected). The dispatcher could not load the audio checker.\n'

test_banner 3 'Checker installed, try to commit after.WAV'
git status --short -- after.WAV
cp "$checker" .githooks/checks/audio-video-scan.sh
expect_failure '[Audio/video scan] Staged audio file found: after.WAV' \
  git commit -qm "Try to commit after.WAV"
printf 'PASS. The audio checker blocked the commit of after.WAV.\n'

test_banner 4 'Keep after.WAV on disk, unstage it'
printf '$ git restore --staged -- after.WAV\n'
git restore --staged -- after.WAV
git status --short -- after.WAV

git rm -- before.WAV
git add -- .githooks/pre-commit .githooks/checks/audio-video-scan.sh
git commit -qm "Allow untracked audio and tracked audio deletion"
printf 'Recorded in HEAD\n'
git show --format='%h %s' --name-status HEAD -- before.WAV

test -f after.WAV
printf 'PASS. Committed the deletion of before.WAV while after.WAV stayed on disk.\n'

printf '\nAll four scenarios behaved as expected. Inspect the test repo at %s\n' "$test_repo"
