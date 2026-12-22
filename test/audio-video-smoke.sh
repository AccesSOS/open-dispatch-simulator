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

fail() {
  printf 'FAIL. %s\n' "$1" >&2
  exit 1
}

# Keep expect_failure's behavior and verify every expected file in a grouped scan.
expect_findings() {
  local label=$1 output fixture count
  local fixtures=()
  shift
  while [[ $1 != -- ]]; do
    fixtures+=("$1")
    shift
  done
  shift

  if ! output=$(expect_failure "[Audio/video scan] $label: ${fixtures[0]}" "$@"); then
    printf '%s\n' "$output"
    exit 1
  fi
  printf '%s\n' "$output"
  for fixture in "${fixtures[@]}"; do
    grep -Fxq "[Audio/video scan] $label: $fixture" <<< "$output" ||
      fail "Expected a finding for $fixture."
  done
  count=$(printf '%s\n' "$output" | grep -Fc "[Audio/video scan] $label:")
  (( count == ${#fixtures[@]} )) ||
    fail "Expected ${#fixtures[@]} findings, got $count."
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

test_banner 1 'Block staged audio and video filenames'
# Install a scanner-only hook in the disposable repository.
mkdir -p .githooks/checks
cp "$checker" .githooks/checks/audio-video-scan.sh
cat > .githooks/pre-commit <<'HOOK'
#!/bin/sh
set -eu

bash .githooks/checks/audio-video-scan.sh
HOOK
chmod +x .githooks/pre-commit
git add -- .githooks/pre-commit .githooks/checks/audio-video-scan.sh
git status --short -- .githooks/pre-commit .githooks/checks/audio-video-scan.sh
git commit -qm "Install the test hook"
printf 'PASS. The scanner hook was installed and allowed a clean commit.\n'

printf 'Synthetic audio filename fixture.\n' > testAudio3.mp3
git add -- testAudio3.mp3
git status --short -- testAudio3.mp3
expect_failure '[Audio/video scan] Staged audio file found: testAudio3.mp3' \
  git commit -qm "Try to commit testAudio3.mp3"
git restore --staged -- testAudio3.mp3
git status --short -- testAudio3.mp3
printf 'PASS. testAudio3.mp3 was blocked and unstaged.\n'

printf 'Synthetic video filename fixture.\n' > testVideo3.MP4
git add -- testVideo3.MP4
git status --short -- testVideo3.MP4
expect_failure '[Audio/video scan] Staged audio file found: testVideo3.MP4' \
  git commit -qm "Try to commit testVideo3.MP4"
git restore --staged -- testVideo3.MP4
git status --short -- testVideo3.MP4
printf 'PASS. testVideo3.MP4 was blocked and unstaged.\n'

test_banner 2 'Tracked scan blocks a committed Ogg filename'
printf 'Synthetic Ogg filename fixture.\n' > camera.ogg
git add -- camera.ogg
git status --short -- camera.ogg
printf 'Bypassing the hook in the disposable repository to test --tracked.\n'
git commit --no-verify -qm "Commit synthetic camera.ogg"
git diff --cached --quiet -- || fail 'The tracked scan requires a clean index.'
git show --format='%h %s' --name-status HEAD -- camera.ogg
git ls-files --stage -- camera.ogg
expect_failure '[Audio/video scan] Tracked audio or video filename found: camera.ogg' \
  bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. The tracked scan blocked the committed camera.ogg.\n'

test_banner 3 'Deletion and untracked media are allowed'
printf 'Removing camera.ogg from the index while keeping it on disk.\n'
git rm --cached -- camera.ogg
git status --short -- testAudio3.mp3 testVideo3.MP4 camera.ogg
git commit -qm "Remove camera.ogg from tracked files"
git show --format='%h %s' --name-status HEAD -- camera.ogg
git status --short -- testAudio3.mp3 testVideo3.MP4 camera.ogg
[[ -f testAudio3.mp3 && -f testVideo3.MP4 && -f camera.ogg ]] ||
  fail 'Expected all three fixtures to remain on disk.'
bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. The deletion was committed, all three files remain on disk and the tracked scan passed.\n'

test_banner 4 'Extensionless text passes, media is blocked'
printf 'This is plain text with no filename extension.\n' > extensionless-fixture-textFile
git add -- extensionless-fixture-textFile
git status --short -- extensionless-fixture-textFile
git commit -qm "Allow extensionless text"
bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. Extensionless text passed both scans.\n'

# Synthetic WAV and MP4 headers with no filename extensions.
printf 'RIFF\x24\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x40\x1f\x00\x00\x80\x3e\x00\x00\x02\x00\x10\x00data\x00\x00\x00\x00' > extensionless-fixture-audioFile
printf '\x00\x00\x00\x18ftypisom\x00\x00\x00\x00isommp42' > extensionless-fixture-videoFile
extensionless_media=(extensionless-fixture-audioFile extensionless-fixture-videoFile)
git add -- "${extensionless_media[@]}"
git status --short -- "${extensionless_media[@]}"
expect_findings 'Staged media signature found' "${extensionless_media[@]}" -- \
  git commit -qm "Try to commit extensionless media"
printf 'PASS. Extensionless audio and video were blocked by the hook.\n'

printf 'Bypassing the hook to test committed extensionless media.\n'
git commit --no-verify -qm "Commit synthetic extensionless media"
git diff --cached --quiet -- || fail 'The tracked scan requires a clean index.'
git show --format='%h %s' --name-status HEAD -- "${extensionless_media[@]}"
expect_findings 'Tracked media signature found' "${extensionless_media[@]}" -- \
  bash .githooks/checks/audio-video-scan.sh --tracked
# Capture cleanup output and display it only if cleanup fails.
if ! cleanup_output=$(git rm --cached -- "${extensionless_media[@]}" 2>&1 &&
  git commit -qm "Remove synthetic extensionless media from tracked files" 2>&1); then
  printf '%s\n' "$cleanup_output" >&2
  fail 'Could not remove synthetic extensionless media from the index.'
fi
printf 'PASS. The tracked scan blocked both committed extensionless media fixtures.\n'

test_banner 5 'Block chained audio and video extensions'
cp testAudio3.mp3 call.wav.txt
cp testVideo3.MP4 call.mp4.txt
chained_fixtures=(call.wav.txt call.mp4.txt)
git add -- "${chained_fixtures[@]}"
git status --short -- "${chained_fixtures[@]}"
expect_findings 'Staged audio file found' "${chained_fixtures[@]}" -- \
  git commit -qm "Try to commit chained media filenames"
printf 'PASS. Both chained extensions were blocked by the hook.\n'

printf 'Bypassing the hook to test committed chained filenames.\n'
git commit --no-verify -qm "Commit synthetic chained filenames"
git diff --cached --quiet -- || fail 'The tracked scan requires a clean index.'
git show --format='%h %s' --name-status HEAD -- "${chained_fixtures[@]}"
expect_findings 'Tracked audio or video filename found' "${chained_fixtures[@]}" -- \
  bash .githooks/checks/audio-video-scan.sh --tracked
if ! cleanup_output=$(git rm --cached -- "${chained_fixtures[@]}" 2>&1 &&
  git commit -qm "Remove synthetic chained filenames from tracked files" 2>&1); then
  printf '%s\n' "$cleanup_output" >&2
  fail 'Could not remove synthetic chained filenames from the index.'
fi
printf 'PASS. The tracked scan blocked both committed chained filenames.\n'

test_banner 6 'Block renamed media by common signatures'
# Ordinary TypeScript and one prose control per false-positive guard.
printf 'export const value = 42;\n' > source.ts
printf 'export const greeting = "hello";\n' > source.mts
printf 'Checking six false-positive guards: FLAC block, Ogg version, AIFF chunk, AMR frame, AU fields and RIFF size.\n'
# FLAC requires a 34-byte STREAMINFO block header; the next byte here is a space.
printf 'fLaC file format documentation. This is ordinary text.\n' > clean-flac.txt
# Ogg requires version byte 0x00 immediately after OggS; the prose has a space.
printf 'OggS page identifier notes. This is ordinary text.\n' > clean-ogg.txt
# AIFF requires a recognized child chunk ID after the form type; the prose has ' and'.
printf 'FORMxxxxAIFF and child chunks are documented here.\n' > aiff-notes.txt
# AMR requires a valid first frame type; the 'T' in this prose encodes a reserved type.
printf '#!AMR\nThis is an example header in documentation.\n' > amr-notes.txt
# AU requires plausible data offset, size, encoding, sample rate and channel fields.
printf '.snd is an extension used for audio. This is ordinary text.\n' > clean-au.txt
# RIFF's declared size must fit the blob; the ASCII bytes 'xxxx' declare an oversized length.
printf 'RIFFxxxxWAVE and child chunks are documented here.\n' > riff-notes.txt
clean_fixtures=(source.ts source.mts clean-flac.txt clean-ogg.txt aiff-notes.txt
  amr-notes.txt clean-au.txt riff-notes.txt)
git add -- "${clean_fixtures[@]}"
git status --short -- "${clean_fixtures[@]}"
git commit -qm "Allow TypeScript and header-like prose"
bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. Both scans allowed TypeScript and all six header-like prose controls.\n'

# One synthetic fixture per retained family, using ordinary non-media suffixes.
mkdir -p signatures
cp extensionless-fixture-audioFile signatures/wav-image.jpeg
printf 'FORM\x00\x00\x00\x30AIFFCOMM\x00\x00\x00\x12\x00\x01\x00\x00\x00\x01\x00\x10\x40\x0b\xfa\x00\x00\x00\x00\x00\x00\x00SSND\x00\x00\x00\x0a\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' > signatures/aiff-image.png
cp extensionless-fixture-videoFile signatures/mp4-slides.ppt
printf '\x1a\x45\xdf\xa3\x87\x42\x82\x84webm' > signatures/webm-table.xls
printf 'OggS\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x1c\x9f\xf5\xd9\x01\x13OpusHead\x01\x01\x38\x01\x80\xbb\x00\x00\x00\x00\x00' > signatures/ogg-document.docx
{
  printf 'fLaC\x80\x00\x00\x22\x10\x00\x10\x00'
  printf '\x00%.0s' {1..6}
  printf '\x0a\xc4\x40\xf0\x00\x00\x00\x00'
  printf '\x00%.0s' {1..16}
} > signatures/flac-report.pdf
printf 'ID3\x04\x00\x00\x00\x00\x00\x0cTIT2\x00\x00\x00\x02\x00\x00\x03A' > signatures/mp3-notes.txt
printf '\x30\x26\xb2\x75\x8e\x66\xcf\x11\xa6\xd9\x00\xaa\x00\x62\xce\x6c' > signatures/asf-data.csv
printf 'FLV\x01\x05\x00\x00\x00\x09\x00\x00\x00\x00' > signatures/flv-slides.pptx
printf '\x00\x00\x01\xba\x44\x00\x04\x00\x04\x01\x00\x04\x03\xf8\x00\x00\x01\xb9' > signatures/mpeg-ps-style.xsl
printf '.snd\x00\x00\x00\x1c\x00\x00\x00\x02\x00\x00\x00\x03\x00\x00\x1f\x40\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00' > signatures/au-config.json
{
  printf '#!AMR\n\x04'
  printf '\x00%.0s' {1..12}
} > signatures/amr-readme.md
# Transport-stream packets exercise the shared .ts suffix.
for (( packet = 0; packet < 5; packet++ )); do
  printf '\x47\x1f\xff\x10%0184d' 0
done > signatures/transport.ts

signature_fixtures=(
  signatures/wav-image.jpeg signatures/aiff-image.png signatures/mp4-slides.ppt
  signatures/webm-table.xls signatures/ogg-document.docx signatures/flac-report.pdf
  signatures/mp3-notes.txt signatures/asf-data.csv signatures/flv-slides.pptx
  signatures/mpeg-ps-style.xsl signatures/transport.ts signatures/au-config.json
  signatures/amr-readme.md
)
git add -- "${signature_fixtures[@]}"
git status --short -- "${signature_fixtures[@]}"
head_before=$(git rev-parse HEAD)
expect_findings 'Staged media signature found' "${signature_fixtures[@]}" -- \
  git commit -qm "Try to commit renamed media"
[[ $(git rev-parse HEAD) == "$head_before" ]] || fail 'The rejected commit changed HEAD.'
printf 'PASS. All %d common signatures were blocked despite the filenames.\n' "${#signature_fixtures[@]}"

test_banner 7 'Block committed media by common signatures'
printf 'Bypassing the hook to test the same synthetic media with --tracked.\n'
git commit --no-verify -qm "Commit synthetic renamed media"
git show --format='%h %s' --name-status HEAD -- "${signature_fixtures[@]}"

# Remove one working-tree copy to demonstrate that the tracked scan reads Git's blob.
printf 'Removing only the working-tree copy of the synthetic WAV fixture.\n'
rm -- signatures/wav-image.jpeg
git status --short -- signatures/wav-image.jpeg
git ls-files --stage -- signatures/wav-image.jpeg
git diff --cached --quiet -- || fail 'The tracked scan requires a clean index.'
expect_findings 'Tracked media signature found' "${signature_fixtures[@]}" -- \
  bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. The tracked scan blocked all %d indexed signatures, including the missing working-tree file.\n' \
  "${#signature_fixtures[@]}"

printf '\nAll seven scenarios behaved as expected.\n'
