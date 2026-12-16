#!/usr/bin/env bash
set -o pipefail
shopt -s nocasematch
export LC_ALL=C

if (( $# == 0 )); then
  # With rename detection off, Git reports each rename destination as an addition.
  list_paths=(git diff --cached --no-ext-diff --no-renames --name-only --diff-filter=AMT -z --)
  scan_message='Checking staged changes for audio files...'
  finding_label='Staged audio file found'
  blocked_message='Commit blocked. Unstage the listed files and try again.'
  clean_message='No audio files being added or modified.'
elif (( $# == 1 )) && [[ $1 == --tracked ]]; then
  list_paths=(git ls-files --cached -z --)
  scan_message='Checking tracked filenames for audio and video extensions...'
  finding_label='Tracked audio or video filename found'
  blocked_message='Tracked-file scan failed. Remove the listed files from Git and try again.'
  clean_message='No tracked audio or video filenames found.'
else
  printf 'Usage: bash .githooks/checks/audio-video-scan.sh [--tracked]\n' >&2
  exit 2
fi

repo_root=$(git rev-parse --show-toplevel) || exit 1
cd -- "$repo_root" || exit 1

printf '[Audio/video scan] %s\n' "$scan_message"
"${list_paths[@]}" |
  (
    blocked=0
    while IFS= read -r -d '' path; do
        filename=${path##*/}
        case "$filename." in
        *.3g2.*|*.3gp.*|*.aac.*|*.ac3.*|*.aif.*|*.aifc.*|*.aiff.*|*.alac.*|\
        *.amr.*|*.ape.*|*.asf.*|*.au.*|*.avi.*|*.awb.*|*.caf.*|*.dff.*|\
        *.dsf.*|*.eac3.*|*.f4a.*|*.f4b.*|*.f4v.*|*.flac.*|*.flv.*|*.gsm.*|\
        *.m2ts.*|*.m2v.*|*.m4a.*|*.m4b.*|*.m4v.*|*.mid.*|*.midi.*|*.mka.*|\
        *.mkv.*|*.mogg.*|*.mov.*|*.mp1.*|*.mp2.*|*.mp3.*|*.mp4.*|*.mpc.*|\
        *.mpe.*|*.mpeg.*|*.mpg.*|*.mpv.*|*.mxf.*|*.oga.*|*.ogg.*|*.ogv.*|\
        *.opus.*|*.qoa.*|*.qt.*|*.ra.*|*.rf64.*|*.rm.*|*.rmvb.*|*.swf.*|\
        *.tta.*|*.vob.*|*.voc.*|*.vox.*|*.wav.*|*.wave.*|*.weba.*|*.webm.*|\
        *.wma.*|*.wmv.*|*.wv.*)
          printf '[Audio/video scan] %s: %q\n' "$finding_label" "$path" >&2
          # The printf %q above requires Bash. Keep the Bash shebang and invocations.
          blocked=1
          ;;
      esac
    done

    if (( blocked )); then
      printf '[Audio/video scan] %s\n' "$blocked_message" >&2
    fi
    exit "$blocked"
    ) || exit 1

printf '[Audio/video scan] %s\n' "$clean_message"
