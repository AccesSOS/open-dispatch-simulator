#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

test_banner() {
  local border
  printf -v border '%54s' ''
  border=${border// /=}

  printf '\n%s\n' "$border"
  printf '= %21sTest %s/9%21s =\n' '' "$1" ''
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

expect_signature_findings() {
  local scope=$1 output fixture filename_label signature_count filename_count
  shift
  if output=$("$@" 2>&1); then
    printf '%s\n' "$output"
    printf 'FAIL. %s scan allowed the extensionless audio file (recording) and other media.\n' "$scope" >&2
    exit 1
  fi
  printf '%s\n' "$output"
  if [[ $output != *"[Audio/video scan] $scope media signature found: recording"* ]]; then
    printf 'FAIL. %s scan missed extensionless audio (recording).\n' "$scope" >&2
    exit 1
  fi
  printf 'PASS. %s scan blocked extensionless audio (recording) by its WAV signature.\n' "$scope"
  if [[ $scope == Staged ]]; then
    filename_label='Staged audio file found'
  else
    filename_label='Tracked audio or video filename found'
  fi
  if [[ $output != *"[Audio/video scan] $filename_label: voice.vox"* ]]; then
    printf 'FAIL. Expected a filename finding for voice.vox.\n' >&2
    exit 1
  fi
  for fixture in "${signature_fixtures[@]}"; do
    if [[ $output != *"[Audio/video scan] $scope media signature found: $fixture"* ]]; then
      printf 'FAIL. Expected a signature finding for %s.\n' "$fixture" >&2
      exit 1
    fi
  done

  signature_count=$(printf '%s\n' "$output" | grep -Fc "[Audio/video scan] $scope media signature found:")
  filename_count=$(printf '%s\n' "$output" | grep -Fc "[Audio/video scan] $filename_label:")
  if (( signature_count != ${#signature_fixtures[@]} || filename_count != 1 )); then
    printf 'FAIL. Unexpected findings: %d signatures and %d filenames.\n' "$signature_count" "$filename_count" >&2
    exit 1
  fi
  printf 'PASS. %s scan found all %d media signatures and %d blocked filename (voice.vox).\n' \
    "$scope" "$signature_count" "$filename_count"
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

test_banner 6 'Extensionless non-audio passes both scans'
printf 'This is plain text with no filename extension.\n' > extensionless-fixture
git add -- extensionless-fixture
git status --short -- extensionless-fixture
printf 'Checking staged extensionless non-audio (extensionless-fixture).\n'
if ! git commit -qm "Allow an extensionless non-audio fixture"; then
  printf 'FAIL. Staged scan rejected extensionless non-audio (extensionless-fixture).\n' >&2
  exit 1
fi
printf 'PASS. Staged scan allowed extensionless non-audio (extensionless-fixture).\n'
printf 'Recorded in HEAD:\n'
git show --format='%h %s' --name-status HEAD -- extensionless-fixture
git cat-file -e HEAD:extensionless-fixture
if ! git diff --cached --quiet --; then
  printf 'FAIL. The tracked scan test requires a clean index.\n' >&2
  exit 1
fi
printf 'Checking committed extensionless non-audio with a clean index.\n'
if ! bash .githooks/checks/audio-video-scan.sh --tracked; then
  printf 'FAIL. Tracked scan rejected extensionless non-audio (extensionless-fixture).\n' >&2
  exit 1
fi
printf 'PASS. Tracked scan allowed committed extensionless non-audio (extensionless-fixture).\n'

test_banner 7 'Call .wav.txt extension is blocked'
cp after.WAV call.wav.txt
git add -- call.wav.txt
git status --short -- call.wav.txt
expect_failure '[Audio/video scan] Staged audio file found: call.wav.txt' \
  git commit -qm "Try to commit the chained-extension fixture"
printf 'PASS. The audio/video scanner blocked call.wav.txt.\n'

test_banner 8 'Block media by signature in staged blobs'
git restore --staged -- call.wav.txt

# Related signatures and shared extensions must leave clean files alone.
printf 'RIFF\x04\x00\x00\x00WEBP' > image.bin
printf '\x00\x00\x00\x14ftypavif\x00\x00\x00\x00isom' > photo.bin
printf '\x00\x00\x00\x08free\x00\x00\x00\x14ftypavif\x00\x00\x00\x00isom' > padded-photo.bin
printf 'export const value = 42;\n' > source.ts
printf 'export const greeting = "hello";\n' > source.mts
printf 'MAC address configuration reference.\n' > network.txt
printf 'FWS example, plain text.\n' > notes.txt
printf '%0100000d\n' 0 > large.txt
printf 'fLaC file format documentation. This is ordinary text.\n' > clean-flac.txt
printf 'OggS page identifier notes. This is ordinary text.\n' > clean-ogg.txt
printf 'OggS\x00truncated page identifier\n' > clean-ogg-marker.bin
printf '.snd is an extension used for audio. This is ordinary text.\n' > clean-au.txt
printf 'ADIF documentation for radio logs. This is ordinary text.\n' > clean-adif.txt
# Text and truncated containers that happen to share a media marker.
printf '#!AMR\nThis is an example header in documentation.\n' > amr-notes.txt
printf '#!AMR-WB\nThis is an example header in documentation.\n' > amr-wideband-notes.txt
printf 'RIFFxxxxWAVE and child chunks are documented here.\n' > riff-notes.txt
printf 'FORMxxxxAIFF and child chunks are documented here.\n' > aiff-notes.txt
printf 'MThd\x00\x00\x00\x06' > midi-header-only.bin
printf '\x30\x26\xb2\x75\x8e\x66\xcf\x11\xa6\xd9\x00\xaa\x00\x62\xce\x6c' > asf-header-only.bin
printf 'wvpk file format documentation\n' > text-wavpack.txt
printf 'MPCK Musepack identifier documentation\n' > text-musepack.txt
printf 'MP+version flags documentation and specifications\n' > text-musepack-version.txt
printf 'qoaf is the QOA format identifier\n' > text-qoa.txt
printf 'FLV\x01' > incomplete-flv.bin
printf 'caff\x00\x01' > incomplete-caf.bin
printf 'TTA1\x01\x00' > incomplete-tta.bin
printf 'Creative Voice File\x1a' > incomplete-voc.bin
printf 'ID3\x04\x00\x01\x00\x00\x00\x00' > malformed-id3.bin
printf '\x00\x00\x01\xba' > incomplete-pack.bin
printf '\x00\x00\x01\xb3' > incomplete-sequence.bin
printf 'FRM8\x00\x00\x00\x00\x00\x00\x00\x04DSD ' > incomplete-dsdiff.bin
printf 'DSD \x1c\x00\x00\x00\x00\x00\x00\x00%016d' 0 > incomplete-dsf.bin
printf '\x00\x00\x01\x00ftypisom\x00\x00\x00\x00' > incomplete-ftyp.bin
printf '\x1a\x45\xdf\xa3\x83\x42\x82\x84webm' > invalid-ebml.bin
printf 'MAC \x96\x0f' > incomplete-ape.bin
clean_fixtures=(
  image.bin photo.bin padded-photo.bin source.ts source.mts network.txt notes.txt large.txt
  clean-flac.txt clean-ogg.txt clean-ogg-marker.bin clean-au.txt
  clean-adif.txt amr-notes.txt amr-wideband-notes.txt riff-notes.txt
  aiff-notes.txt midi-header-only.bin asf-header-only.bin text-wavpack.txt
  text-musepack.txt text-musepack-version.txt text-qoa.txt incomplete-flv.bin
  incomplete-caf.bin incomplete-tta.bin incomplete-voc.bin malformed-id3.bin
  incomplete-pack.bin incomplete-sequence.bin incomplete-dsdiff.bin incomplete-dsf.bin
  incomplete-ftyp.bin invalid-ebml.bin incomplete-ape.bin
)
printf '\nChecking clean controls (images, TypeScript, text, and incomplete media headers)\n'
git add -- "${clean_fixtures[@]}"
git commit -qm "Allow images, TypeScript, text, and incomplete headers"
printf 'Recorded in HEAD (clean controls):\n'
git show --format='%h %s' --name-status HEAD -- "${clean_fixtures[@]}"
printf 'Checking the committed clean controls in --tracked mode\n'
bash .githooks/checks/audio-video-scan.sh --tracked
printf 'PASS. All %d clean controls passed both the pre-commit hook and the tracked scan.\n' \
  "${#clean_fixtures[@]}"

# Synthetic format headers and frame boundaries only.
mkdir -p signatures
printf 'RIFF\x24\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x40\x1f\x00\x00\x80\x3e\x00\x00\x02\x00\x10\x00data\x00\x00\x00\x00' > recording

# RIFF and IFF containers with consistent chunk lengths and synthetic data.
printf 'RIFX\x00\x00\x00\x26WAVEfmt \x00\x00\x00\x10\x00\x01\x00\x01\x00\x00\x1f\x40\x00\x00\x3e\x80\x00\x02\x00\x10data\x00\x00\x00\x02\x00\x00' > signatures/rifx.bin
{
  printf 'RF64\xff\xff\xff\xffWAVEds64\x1c\x00\x00\x00'
  printf '\x4a\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00'
  printf 'fmt \x10\x00\x00\x00\x01\x00\x01\x00\x40\x1f\x00\x00\x80\x3e\x00\x00\x02\x00\x10\x00data\xff\xff\xff\xff\x00\x00'
} > signatures/rf64.bin
{
  printf 'RIFF\xd8\x00\x00\x00AVI LIST\xc0\x00\x00\x00hdrlavih\x38\x00\x00\x00\x40\x9c\x00\x00'
  printf '\x00%.0s' {1..20}
  printf '\x01\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00'
  printf '\x00%.0s' {1..16}
  printf 'LIST\x74\x00\x00\x00strlstrh\x38\x00\x00\x00vidsDIB '
  printf '\x00%.0s' {1..12}
  printf '\x01\x00\x00\x00\x19\x00\x00\x00'
  printf '\x00%.0s' {1..12}
  printf '\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x01\x00'
  printf 'strf\x28\x00\x00\x00\x28\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x01\x00\x18\x00\x00\x00\x00\x00\x04\x00\x00\x00'
  printf '\x00%.0s' {1..16}
  printf 'LIST\x04\x00\x00\x00movi'
} > signatures/avi.bin
# An OpenDML continuation RIFF uses AVIX and a movi list.
printf 'RIFF\x10\x00\x00\x00AVIXLIST\x04\x00\x00\x00movi' > signatures/avix.bin
printf 'MThd\x00\x00\x00\x06\x00\x00\x00\x01\x00\x60MTrk\x00\x00\x00\x04\x00\xff\x2f\x00' > signatures/midi.bin
{
  printf 'RIFF\x26\x00\x00\x00RMIDdata\x1a\x00\x00\x00'
  cat signatures/midi.bin
} > signatures/riff-midi.bin
printf 'FORM\x00\x00\x00\x30AIFFCOMM\x00\x00\x00\x12\x00\x01\x00\x00\x00\x01\x00\x10\x40\x0b\xfa\x00\x00\x00\x00\x00\x00\x00SSND\x00\x00\x00\x0a\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' > signatures/aiff.bin
printf 'FORM\x00\x00\x00\x42AIFCFVER\x00\x00\x00\x04\xa2\x80\x51\x40COMM\x00\x00\x00\x18\x00\x01\x00\x00\x00\x01\x00\x10\x40\x0b\xfa\x00\x00\x00\x00\x00\x00\x00NONE\x00\x00SSND\x00\x00\x00\x0a\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' > signatures/aifc.bin

# One synthetic speech frame per channel, with the proper frame structure.
{
  printf '#!AMR\n\x04'
  printf '\x00%.0s' {1..12}
} > signatures/amr.bin
{
  printf '#!AMR-WB\n\x04'
  printf '\x00%.0s' {1..17}
} > signatures/amr-wideband.bin
{
  printf '#!AMR_MC1.0\n\x00\x00\x00\x02'
  for (( channel = 0; channel < 2; channel++ )); do
    printf '\x04'
    printf '\x00%.0s' {1..12}
  done
} > signatures/amr-multichannel.bin
{
  printf '#!AMR-WB_MC1.0\n\x00\x00\x00\x02'
  for (( channel = 0; channel < 2; channel++ )); do
    printf '\x04'
    printf '\x00%.0s' {1..17}
  done
} > signatures/wideband-multichannel.bin

# ASF Header Object with its required child object headers and a Data Object.
{
  printf '\x30\x26\xb2\x75\x8e\x66\xcf\x11\xa6\xd9\x00\xaa\x00\x62\xce\x6c'
  printf '\x14\x01\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x01\x02'
  printf '\xa1\xdc\xab\x8c\x47\xa9\xcf\x11\x8e\xe4\x00\xc0\x0c\x20\x53\x65\x68\x00\x00\x00\x00\x00\x00\x00\x01'
  printf '\x00%.0s' {1..15}
  printf '\x46\x01\x00\x00\x00\x00\x00\x00'
  printf '\x00%.0s' {1..40}
  printf '\x02\x00\x00\x00\xe8\x03\x00\x00\xe8\x03\x00\x00\x00\xf4\x01\x00'
  printf '\xb5\x03\xbf\x5f\x2e\xa9\xcf\x11\x8e\xe3\x00\xc0\x0c\x20\x53\x65\x2e\x00\x00\x00\x00\x00\x00\x00'
  printf '\x11\xd2\xd3\xab\xba\xa9\xcf\x11\x8e\xe6\x00\xc0\x0c\x20\x53\x65\x06\x00\x00\x00\x00\x00'
  printf '\x91\x07\xdc\xb7\xb7\xa9\xcf\x11\x8e\xe6\x00\xc0\x0c\x20\x53\x65\x60\x00\x00\x00\x00\x00\x00\x00'
  printf '\x40\x9e\x69\xf8\x4d\x5b\xcf\x11\xa8\xfd\x00\x80\x5f\x5c\x44\x2b\x00\x57\xfb\x20\x55\x5b\xcf\x11\xa8\xfd\x00\x80\x5f\x5c\x44\x2b'
  printf '\x00%.0s' {1..8}
  printf '\x12\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00'
  printf '\x01\x00\x01\x00\x40\x1f\x00\x00\x80\x3e\x00\x00\x02\x00\x10\x00\x00\x00'
  printf '\x36\x26\xb2\x75\x8e\x66\xcf\x11\xa6\xd9\x00\xaa\x00\x62\xce\x6c\x32\x00\x00\x00\x00\x00\x00\x00\x01'
  printf '\x00%.0s' {1..23}
  printf '\x01\x01'
} > signatures/asf.bin

{
  printf 'fLaC\x80\x00\x00\x22\x10\x00\x10\x00'
  printf '\x00%.0s' {1..6}
  printf '\x0a\xc4\x40\xf0\x00\x00\x00\x00'
  printf '\x00%.0s' {1..16}
} > signatures/flac.bin
printf 'OggS\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x1c\x9f\xf5\xd9\x01\x13OpusHead\x01\x01\x38\x01\x80\xbb\x00\x00\x00\x00\x00' > signatures/ogg.bin
printf '.snd\x00\x00\x00\x1c\x00\x00\x00\x02\x00\x00\x00\x03\x00\x00\x1f\x40\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00' > signatures/au.bin
# ADIF VBR (64000 b/s), one AAC-LC PCE at 44.1 kHz, one mono element,
# no mixdowns or comment, followed by a raw-data end marker.
printf 'ADIF\x10\x1f\x40\x00\x0a\x08\x00\x00\x00\x00\xe0' > signatures/adif.bin

printf 'FLV\x01\x05\x00\x00\x00\x09\x00\x00\x00\x00' > signatures/flv.bin
printf 'caff\x00\x01\x00\x00desc\x00\x00\x00\x00\x00\x00\x00\x20\x40\xbf\x40\x00\x00\x00\x00\x00lpcm\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x10data\x00\x00\x00\x00\x00\x00\x00\x06\x00\x00\x00\x00\x00\x00' > signatures/caf.bin
printf 'wvpk\x1a\x00\x00\x00\x10\x04\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x05\x18\x00\x00\x00\x00\x00\x00\x00\x00' > signatures/wavpack.bin
{ printf 'MP+\x07\x01\x00\x00\x00'; printf '\x00%.0s' {1..21}; } > signatures/musepack7.bin
printf 'MPCKSH\x0c\x83\xb4\xd5\x27\x08\x01\x00\x1f\x00' > signatures/musepack8.bin
{ printf 'qoaf\x00\x00\x00\x01\x01\x00\x1f\x40\x00\x01\x00\x20'; printf '\x00%.0s' {1..24}; } > signatures/qoa.bin
{ printf '.ra\xfd\x00\x03\x00\x12'; printf '\x00%.0s' {1..8}; printf '\xbb\x80\x00\x00\x00\x00\x00\x00\x00\x00'; } > signatures/realaudio.bin
printf '.RMF\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01DATA\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' > signatures/realmedia.bin
printf 'TTA1\x01\x00\x01\x00\x10\x00\x40\x1f\x00\x00\x01\x00\x00\x00\x79\x97\x7b\x15' > signatures/tta.bin
printf 'Creative Voice File\x1a\x1a\x00\x0a\x01\x29\x11\x00' > signatures/creative-voice.bin
printf 'ID3\x04\x00\x00\x00\x00\x00\x0cTIT2\x00\x00\x00\x02\x00\x00\x03A' > signatures/id3.bin

# MPEG-1/2 sequence and pack headers include the required marker bits.
printf '\x00\x00\x01\xb3\x2d\x01\xe0\x34\x09\xc4\x20\x00' > signatures/elementary-video.bin
printf '\x00\x00\x01\xba\x44\x00\x04\x00\x04\x01\x00\x04\x03\xf8\x00\x00\x01\xb9' > signatures/program-stream.bin
# DSDIFF with its mandatory format-version, properties and sound-data chunks.
{
  printf 'FRM8\x00\x00\x00\x00\x00\x00\x00\x74DSD '
  printf 'FVER\x00\x00\x00\x00\x00\x00\x00\x04\x01\x05\x00\x00'
  printf 'PROP\x00\x00\x00\x00\x00\x00\x00\x46SND '
  printf 'FS  \x00\x00\x00\x00\x00\x00\x00\x04\x00\x2b\x11\x00'
  printf 'CHNL\x00\x00\x00\x00\x00\x00\x00\x06\x00\x01C   '
  printf 'CMPR\x00\x00\x00\x00\x00\x00\x00\x13DSD \x0enot compressed\x00'
  printf 'DSD \x00\x00\x00\x00\x00\x00\x00\x01\x00\x00'
} > signatures/dsdiff.bin
{
  printf 'DSD \x1c\x00\x00\x00\x00\x00\x00\x00\x5c\x00\x00\x00\x00\x00\x00\x00'
  printf '\x00%.0s' {1..8}
  printf 'fmt \x34\x00\x00\x00\x00\x00\x00\x00'
  printf '\x01\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00'
  printf '\x00\x11\x2b\x00\x01\x00\x00\x00'
  printf '\x00%.0s' {1..8}
  printf '\x00\x10\x00\x00\x00\x00\x00\x00data\x0c\x00\x00\x00\x00\x00\x00\x00'
} > signatures/dsf.bin
printf '\x1a\x45\xdf\xa3\x87\x42\x82\x84webm' > signatures/webm.bin
printf '\x1a\x45\xdf\xa3\x8b\x42\x82\x88matroska' > signatures/matroska.bin
printf '\x00\x00\x00\x18ftypisom\x00\x00\x00\x00isommp42' > signatures/video.bin
brand_index=0
for brand in '3gp6' '3g2a' 'M4A ' 'M4B ' 'M4VH' 'F4A ' 'F4B ' 'F4V ' 'f4a ' 'f4b ' 'f4v '; do
  printf '\x00\x00\x00\x10ftyp%s\x00\x00\x00\x00' "$brand" > "signatures/brand-$brand_index.bin"
  brand_index=$(( brand_index + 1 ))
done
printf '\x00\x00\x00\x08wide\x00\x00\x00\x0cmdat\x00\x00\x00\x00' > signatures/quicktime.bin
printf '\x00\x00\x00\x01mdat\x00\x00\x00\x00\x00\x00\x00\x14\x00\x00\x00\x00' > signatures/quicktime-extended.bin
printf '\x00\x00\x00\x00mdat\x00\x00\x00\x00' > signatures/quicktime-to-eof.bin
printf '\x00\x00\x00\x08free\x00\x00\x00\x10ftypf4v \x00\x00\x00\x00' > signatures/padded-flash-video.bin
{
  printf 'MAC \x96\x0f\x00\x00\x34\x00\x00\x00\x18\x00\x00\x00'
  printf '\x04\x00\x00\x00\x00\x00\x00\x00\x04\x00\x00\x00'
  printf '\x00%.0s' {1..24}
  printf '\xd0\x07\x00\x00\x00\x20\x01\x00\x01\x00\x00\x00\x01\x00\x00\x00'
  printf '\x10\x00\x01\x00\x40\x1f\x00\x00\x50\x00\x00\x00\x00\x00\x00\x00'
} > signatures/ape.bin
printf '\x00\x00\x00\x00\x06\x0e\x2b\x34\x02\x05\x01\x01\x0d\x01\x02\x01\x01\x02\x04\x00' > signatures/mxf.bin
{
  printf '\x0a\x00\x00\x00\x08\x00\x00\x00'
  cat signatures/ogg.bin
} > signatures/mogg.bin
printf 'FWS\x07\x10\x00\x00\x00\x08\x00\x00\x18\x01\x00\x00\x00' > signatures/swf.bin
printf 'CWS\x06\x10\x00\x00\x00\x78\x9c' > signatures/compressed-swf.bin
printf 'ZWS\x0d\x10\x00\x00\x00\x06\x00\x00\x00\x5d\x00\x00\x80\x00' > signatures/lzma-swf.bin

# Two successive frames (three for AAC LOAS) establish raw audio signatures.
printf '\xff\xff\x10\x00%028d\xff\xff\x10\x00' 0 > signatures/mpeg1-audio.bin
printf '\xff\xfd\x10\x00%0100d\xff\xfd\x10\x00' 0 > signatures/mpeg2-audio.bin
printf '\xff\xfb\x90\x64%0413d\xff\xfb\x90\x64' 0 > signatures/mpeg3-audio.bin
printf '\xff\xf1\x50\x80\x04\x1f\xfc%025d\xff\xf1\x50\x80\x04\x1f\xfc' 0 > signatures/adts.bin
printf '\x56\xe0\x1d%029d\x56\xe0\x1d%029d\x56\xe0\x1d' 0 0 > signatures/loas.bin
printf '\x0b\x77\x00\x00\x00\x40\x40%0121d\x0b\x77\x00\x00\x00\x40\x40' 0 > signatures/ac3.bin
printf '\x0b\x77\x00\x3f\x30\x80\x40%0121d\x0b\x77\x00\x3f\x30\x80\x40' 0 > signatures/eac3.bin
for (( frame = 0; frame < 8; frame++ )); do
  printf '\xd0%04d\x80%06d\x80%06d\x80%06d\x80%06d' 0 0 0 0 0
done > signatures/gsm.bin

# MPEG-TS packet layouts include .ts (188) and .mts (192 with a four-byte prefix).
for (( packet = 0; packet < 5; packet++ )); do
  printf '\x47\x1f\xff\x10%0184d' 0
done > transport.ts
for (( packet = 0; packet < 5; packet++ )); do
  printf '\x00\x00\x00\x00\x47\x1f\xff\x10%0184d' 0
done > transport.mts
for (( packet = 0; packet < 5; packet++ )); do
  printf '\x47\x1f\xff\x10%0200d' 0
done > signatures/transport-fec.bin

# Raw VOX is headerless. Exercise the filename rule instead.
printf '\x11\x22\x33\x44' > voice.vox
signature_fixtures=(recording transport.ts transport.mts signatures/*.bin)
git add -- "${signature_fixtures[@]}" voice.vox
printf 'The working copy is now plain text.\n' > recording
head_before=$(git rev-parse HEAD)
printf '\nChecking %d staged media signatures, including extensionless AUDIO (recording), and voice.vox.\n' \
  "${#signature_fixtures[@]}"
expect_signature_findings Staged git commit -qm "Try to commit staged media signatures"
if [[ $(git rev-parse HEAD) != "$head_before" ]]; then
  printf 'FAIL. The rejected commit changed HEAD.\n' >&2
  exit 1
fi
printf 'PASS. The rejected commit left HEAD at %s.\n' "$head_before"

test_banner 9 'Tracked scan blocks the same committed signatures'
# Only synthetic test files are committed in this disposable repository.
printf 'Committing the synthetic media fixtures in the disposable repository for the CI test.\n'
git commit --no-verify -qm "Commit synthetic media to test the CI scan"
for fixture in "${signature_fixtures[@]}" voice.vox; do
  if ! git cat-file -e "HEAD:$fixture"; then
    printf 'FAIL. Expected fixture in HEAD: %s.\n' "$fixture" >&2
    exit 1
  fi
done
if ! git diff --cached --quiet --; then
  printf 'FAIL. The tracked scan test requires a clean index.\n' >&2
  exit 1
fi
printf "Recorded in HEAD: extensionless AUDIO file 'recording' (WAV).\n"
git show --format='%h %s' --name-status HEAD -- recording
printf 'PASS. All %d synthetic media fixtures are committed and the index is clean.\n' \
  "$(( ${#signature_fixtures[@]} + 1 ))"
printf 'Running the same --tracked scan used by CI.\n'
expect_signature_findings Tracked bash .githooks/checks/audio-video-scan.sh --tracked
printf "PASS. Previously committed extensionless AUDIO file 'recording' triggered the tracked scan.\n"
printf 'PASS. The tracked scan reported only the expected media fixtures.\n'

printf '\nAll nine scenarios behaved as expected.\n'
