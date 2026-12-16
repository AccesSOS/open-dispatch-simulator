#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

test_banner() {
  local border
  printf -v border '%54s' ''
  border=${border// /=}

  printf '\n%s\n' "$border"
  printf '= %21sTest %s/7%21s =\n' '' "$1" ''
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

if ! grep -Fxq 'bash .githooks/checks/audio-video-scan.sh' "$source_repo/.githooks/pre-commit"; then
  printf 'FAIL. The shared pre-commit hook must invoke the audio/video scanner.\n' >&2
  exit 1
fi

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

test_repo=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-audio-test.XXXXXX")
trap 'rm -rf -- "$test_repo"' EXIT
cd "$test_repo"
git init --quiet --template=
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
git status --short -- after.WAV
expect_failure 'audio-video-scan.sh: No such file or directory' \
  git hook run pre-commit
printf 'FAIL (expected). The dispatcher could not load the audio checker.\n'

test_banner 3 'Checker installed, block staged WAV and MP4'
cp "$checker" .githooks/checks/audio-video-scan.sh
git status --short -- after.WAV
expect_failure '[Audio/video scan] Staged audio file found: after.WAV' \
  git commit -qm "Try to commit after.WAV"
printf 'PASS. The audio checker blocked the commit of after.WAV.\n'

printf 'video fixture\n' > camera.MP4
git add -- camera.MP4
git status --short -- after.WAV
git status --short -- camera.MP4
expect_failure '[Audio/video scan] Staged audio file found: camera.MP4' \
  git commit -qm "Try to commit camera.MP4"
printf 'PASS. The audio/video scanner blocked camera.MP4.\n'

test_banner 4 'Tracked scan blocks committed WAV with clean index'
git restore --staged -- after.WAV camera.MP4
git status --short -- after.WAV
git status --short -- camera.MP4
git diff --cached --quiet -- || {
  printf 'FAIL. The tracked scan test requires a clean index.\n' >&2
  exit 1
}
printf 'Recorded in HEAD\n'
git show --format='%h %s' --name-status HEAD -- before.WAV
git cat-file -e HEAD:before.WAV
bash .githooks/checks/audio-video-scan.sh
expect_failure '[Audio/video scan] Tracked audio or video filename found: before.WAV' \
  bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. The tracked scan rejected the already-committed before.WAV.\n'

test_banner 5 'Delete before.WAV, keep untracked media on disk'

git rm -- before.WAV
git status --short -- before.WAV
git status --short -- after.WAV
git status --short -- camera.MP4
git add -- .githooks/pre-commit .githooks/checks/audio-video-scan.sh
git commit -qm "Allow untracked audio and tracked audio deletion"
printf 'Recorded in HEAD\n'
git show --format='%h %s' --name-status HEAD -- before.WAV

test -f after.WAV
test -f camera.MP4
bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. Committed the deletion of before.WAV while untracked media stayed on disk.\n'

test_banner 6 'Extensionless fixture passes both scans'
cp after.WAV extensionless-fixture
git add -- extensionless-fixture
git status --short -- extensionless-fixture
git commit -qm "Allow an extensionless fixture"
printf 'Recorded in HEAD\n'
git show --format='%h %s' --name-status HEAD -- extensionless-fixture
git cat-file -e HEAD:extensionless-fixture
bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. The extensionless fixture passed both scans.\n'

test_banner 7 'Call .wav.txt extension is blocked'
cp after.WAV call.wav.txt
git add -- call.wav.txt
git status --short -- call.wav.txt
expect_failure '[Audio/video scan] Staged audio file found: call.wav.txt' \
  git commit -qm "Try to commit the chained-extension fixture"
printf 'PASS. The audio/video scanner blocked call.wav.txt.\n'

printf '\nAll seven scenarios behaved as expected.\n'
