#!/usr/bin/env bash
set -o pipefail
shopt -s nocasematch
export LC_ALL=C

printf '[Audio/video scan] Checking staged changes for audio files...\n'

# With rename detection off, Git reports each rename destination as an addition.
git diff --cached --no-ext-diff --no-renames --name-only --diff-filter=AMT -z -- |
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
          printf '[Audio/video scan] Staged audio file found: %q\n' "$path" >&2
          # The printf %q above requires Bash. Keep the Bash shebang and invocations.
          blocked=1
          ;;
      esac
    done

    if (( blocked )); then
      printf '[Audio/video scan] Commit blocked. Unstage the listed files and try again.\n' >&2
    fi
    exit "$blocked"
    ) || exit 1

printf '[Audio/video scan] No audio files being added or modified.\n'
