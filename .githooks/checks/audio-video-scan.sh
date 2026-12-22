#!/usr/bin/env bash
set -o pipefail
shopt -s nocasematch
export LC_ALL=C
# Best-effort detection of common media signatures in a bounded Git blob prefix.
# Hex strings represent two characters per byte, in on-disk byte order.
header_limit=16384

if (( $# == 0 )); then
  # With rename detection off, Git reports each rename destination as an addition.
  list_entries=(git diff --cached --raw --no-abbrev --no-ext-diff --no-renames --diff-filter=AMT -z --)
  scope='Staged'
  scan_message='Checking staged filenames and file signatures...'
  finding_label='Staged audio file found'
  blocked_message='Commit blocked. Unstage the listed files and try again.'
  clean_message='No audio or video files being added or modified.'
elif (( $# == 1 )) && [[ $1 == --tracked ]]; then
  list_entries=(git ls-files --stage -z --)
  scope='Tracked'
  scan_message='Checking tracked filenames and file signatures...'
  finding_label='Tracked audio or video filename found'
  blocked_message='Tracked-file scan failed. Remove the listed files from Git and try again.'
  clean_message='No tracked audio or video files found.'
else
  printf 'Usage: bash .githooks/checks/audio-video-scan.sh [--tracked]\n' >&2
  exit 2
fi

repo_root=$(git rev-parse --show-toplevel) || exit 1
cd -- "$repo_root" || exit 1

read_blob_header() {
  local result header git_status od_status tr_status
  local limit=$header_limit

  # Stream the hex conversion and whitespace removal, including on Bash 3.2.
  result=$(
    git --no-replace-objects cat-file blob "$1" 2>/dev/null |
      od -An -v -tx1 -N "$limit" |
      tr -d '[:space:]'
    printf '\n%s %s %s' "${PIPESTATUS[@]}"
  )
  read -r git_status od_status tr_status <<< "${result##*$'\n'}"
  header=${result%$'\n'*}

  # od can close the pipe as soon as it has the full prefix.
  (( od_status == 0 && tr_status == 0 &&
     (git_status == 0 || ${#header} == limit * 2) )) || return 1
  printf '%s' "$header"
}

# RIFF/WAVE and AVI store the form identifier after a 32-bit declared size.
# https://learn.microsoft.com/en-us/windows/win32/directshow/avi-riff-file-reference
has_riff_signature() {
  local header=$1 blob_size=$2 size

  case "${header:0:8}:${header:16:8}" in
    52494646:57415645|52494646:41564920|52494646:41564958) # RIFF/WAVE, AVI, AVIX
      size=$(( 16#${header:14:2}${header:12:2}${header:10:2}${header:8:2} )) ;;
    52494658:57415645) # RIFX/WAVE uses big-endian lengths.
      size=$(( 16#${header:8:8} )) ;;
    *) return 1 ;;
  esac

  # A streaming WAVE file may use an unknown size.
  if [[ ${header:16:8} == 57415645 ]] && (( size == 0xffffffff )); then
    size=$(( blob_size - 8 ))
  fi
  (( size >= 4 && size <= blob_size - 8 ))
}

# AIFF and AIFC use a FORM identifier followed by a child chunk.
# https://developer.apple.com/library/archive/documentation/mac/pdf/Sound/Sound_Manager.pdf#page=78
has_aiff_signature() {
  local header=$1

  case "${header:0:8}:${header:16:8}" in
    464f524d:41494646|464f524d:41494643) ;; # FORM/AIFF or FORM/AIFC
    *) return 1 ;;
  esac

  # COMM, FVER, SSND, NAME, AUTH, ANNO, (c), COMT, MARK, INST and APPL.
  case "${header:24:8}" in
    434f4d4d|46564552|53534e44|4e414d45|41555448|414e4e4f|\
    28632920|434f4d54|4d41524b|494e5354|4150504c) return 0 ;;
    *) return 1 ;;
  esac
}

# AMR and AMR-WB single-channel storage headers and first frame type.
# https://www.rfc-editor.org/rfc/rfc4867.html#section-5
has_amr_signature() {
  local header=$1 offset wideband=0 frame_header frame_type

  case "$header" in
    2321414d520a*) offset=6 ;; # #!AMR followed by a newline
    2321414d522d57420a*) offset=9; wideband=1 ;; # #!AMR-WB followed by a newline
    *) return 1 ;;
  esac

  (( ${#header} >= (offset + 1) * 2 )) || return 1
  frame_header=$(( 16#${header:offset*2:2} ))
  (( (frame_header & 0x83) == 0 )) || return 1
  frame_type=$(( (frame_header >> 3) & 15 ))

  if (( wideband )); then
    (( frame_type <= 9 || frame_type >= 14 ))
  else
    (( frame_type <= 8 || frame_type == 15 ))
  fi
}

# Sun/NeXT AU starts with six big-endian 32-bit header fields.
# https://docs.oracle.com/cd/E88353_01/html/E37852/au-5.html
has_au_signature() {
  local header=$1 blob_size=$2 offset size encoding rate channels

  (( ${#header} >= 48 )) || return 1
  offset=$(( 16#${header:8:8} ))
  size=$(( 16#${header:16:8} ))
  encoding=$(( 16#${header:24:8} ))
  rate=$(( 16#${header:32:8} ))
  channels=$(( 16#${header:40:8} ))

  (( offset >= 24 && offset <= blob_size &&
     (size == 0xffffffff || size <= blob_size - offset) &&
     encoding >= 1 && encoding <= 33 && rate > 0 && channels > 0 ))
}

# A leading ftyp box identifies common MP4, QuickTime, M4A and 3GPP files
# by their major brand. Image formats such as AVIF have their own brands.
# https://mp4ra.org/registered-types/brands
has_movie_signature() {
  local header=$1

  case "$header" in
    0000000877696465????????6d646174*|\
    ????????6d6f6f76????????6d766864*) return 0 ;; # Legacy QuickTime wide/mdat or moov/mvhd
  esac

  [[ ${header:8:8} == 66747970 ]] || return 1 # ftyp
  case "${header:16:8}" in
    # isom/iso2-iso9, mp41/mp42, avc1, dash, qt, M4A/B/P/V and 3GPP brands.
    69736f6d|69736f3[2-9]|6d70343[12]|61766331|64617368|71742020|\
    4d344120|4d344220|4d345020|4d345620|4d345648|4d345650|\
    6d346120|6d346220|6d347020|6d347620|\
    336732??|336765??|336766??|336767??|336768??|33676d??|336770??|336772??|336773??|336774??)
      return 0 ;;
    *) return 1 ;;
  esac
}

# MPEG transport streams have recurring 0x47 sync bytes. The packet sizes
# cover standard TS, the four-byte-prefixed M2TS/MTS and FEC variants.
has_transport_signature() {
  local header=$1 stride start packet offset

  for stride in 188 192 204; do
    start=$(( stride == 192 ? 4 : 0 ))
    for (( packet = 0; packet < 5; packet++ )); do
      offset=$(( (start + stride * packet) * 2 ))
      [[ ${header:offset:2} == 47 ]] || break
    done
    (( packet == 5 )) && return 0
  done
  return 1
}

has_media_signature() {
  local header=$1 blob_size=$2

  case "$header" in
    52494646*|52494658*)
      has_riff_signature "$header" "$blob_size"; return $? ;;
    464f524d*)
      has_aiff_signature "$header"; return $? ;;
    # FLAC: first metadata header is a 34-byte STREAMINFO block (last flag optional).
    # https://www.rfc-editor.org/rfc/rfc9639.html#section-8.1
    664c6143[08]0000022*) return 0 ;;
    # Ogg: OggS plus version byte 0.
    # https://www.rfc-editor.org/rfc/rfc3533.html#section-6
    4f67675300*) return 0 ;;
    2321414d52*)
      has_amr_signature "$header"; return $? ;;
    2e736e64*)
      has_au_signature "$header" "$blob_size"; return $? ;;
    # MP3: ID3v2 version marker or MPEG Layer III frame sync.
    4944330[234]*|fffa*|fffb*|fff2*|fff3*|ffe2*|ffe3*) return 0 ;;
    # ASF header GUID, FLV version 1 and MPEG program-stream pack start.
    3026b2758e66cf11a6d900aa0062ce6c*|464c5601*|000001ba*) return 0 ;;
    # EBML header plus the literal WebM or Matroska DocType element.
    1a45dfa3*)
      [[ ${header:0:256} =~ ^1a45dfa3([[:xdigit:]]{2})*(4282847765626d|4282886d6174726f736b61) ]]
      return $? ;;
  esac

  has_movie_signature "$header" || has_transport_signature "$header"
}

printf '[Audio/video scan] %s\n' "$scan_message"
"${list_entries[@]}" |
  (
    blocked=0
    while IFS= read -r -d '' entry; do
      if [[ $scope == Staged ]]; then
        # Raw diff metadata is followed by a separate NUL-terminated path.
        IFS=' ' read -r _ mode _ oid _ <<< "$entry"
        IFS= read -r -d '' path || exit 1
      else
        path=${entry#*$'\t'}
        IFS=' ' read -r mode oid stage <<< "${entry%%$'\t'*}"
        if [[ $stage != 0 ]]; then
          printf '[Audio/video scan] Resolve the unmerged path: %q\n' "$path" >&2
          exit 1
        fi
      fi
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
          continue
          ;;
      esac

      # Read regular Git blobs only. A symlink or gitlink has no media header here.
      if [[ $mode == 100644 || $mode == 100755 ]]; then
        if ! header=$(read_blob_header "$oid"); then
          printf '[Audio/video scan] Could not read the Git blob for: %q\n' "$path" >&2
          exit 1
        fi
        blob_size=$(( ${#header} / 2 ))
        if (( blob_size == header_limit )); then
          if ! blob_size=$(git --no-replace-objects cat-file -s "$oid") || [[ ! $blob_size =~ ^[0-9]+$ ]]; then
            printf '[Audio/video scan] Could not read the Git blob size for: %q\n' "$path" >&2
            exit 1
          fi
        fi
        if has_media_signature "$header" "$blob_size"; then
          printf '[Audio/video scan] %s media signature found: %q\n' "$scope" "$path" >&2
          blocked=1
        fi
      fi
    done

    if (( blocked )); then
      printf '[Audio/video scan] %s\n' "$blocked_message" >&2
    fi
    exit "$blocked"
    ) || exit 1

printf '[Audio/video scan] %s\n' "$clean_message"
