#!/usr/bin/env bash
set -o pipefail
shopt -s nocasematch
export LC_ALL=C
# These format references describe byte markers, field sizes, and layouts.
# The 16 KiB prefix, required frame counts, and selected format/brand lists
# are local detection choices for a bounded media scan.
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

# ISO BMFF/QuickTime ftyp layout and registered four-character brands.
# https://developer.apple.com/documentation/quicktime-file-format/file_type_compatibility_atom
# https://mp4ra.org/registered-types/brands
# The selected media and image brand groups are detection policy.
has_media_brand() {
  local header=$1 size=$2 box_header=$3 limit byte brand
  local media=0

  (( size >= box_header + 8 && (size - box_header) % 4 == 0 &&
     ${#header} >= (box_header + 8) * 2 )) || return 1
  limit=$(( ${#header} / 2 < size ? ${#header} / 2 : size ))

  # The box contains a major brand, a minor version, and compatible brands.
  for (( byte = box_header; byte + 4 <= limit; byte += 4 )); do
    (( byte == box_header + 4 )) && continue
    brand=${header:byte*2:8}
    case "$brand" in
      # AVIF and HEIF can share compatible brands with video containers.
      61766966|61766973|68656963|68656978|68657663|68657678|6d696631|6d736631|\
      6a703220|6a707820|6a706d20|6a786c20)
        return 1 ;;
      # MPEG-4, QuickTime, M4A/B/P/V, Adobe F4A/B/P/V and registered 3GPP brands.
      69736f6d|69736f3[2-9]|6d70343[12]|61766331|64617368|71742020|\
      4d344120|4d344220|4d345020|4d345620|4d345648|4d345650|\
      6d346120|6d346220|6d347020|6d347620|\
      46344120|46344220|46345020|46345620|66346120|66346220|66347020|66347620|\
      336732??|336765??|336766??|336767??|336768??|33676d??|336770??|336772??|336773??|336774??)
        media=1 ;;
    esac
  done
  (( media ))
}

# Apple QuickTime File Format, Atom Structure (size, type, extended-size fields).
# https://developer.apple.com/standards/qtff-2001.pdf#page=19
# Top-level atom types and roles:
# https://developer.apple.com/documentation/quicktime-file-format/quicktime_movie_files
has_movie_signature() {
  local header=$1 blob_size=$2 offset=0 size type box_header content child_size
  # QuickTime and ISO BMFF boxes use lengths that include the box header.
  while (( offset + 8 <= ${#header} / 2 )); do
    size=$(( 16#${header:offset*2:8} ))
    type=${header:offset*2+8:8}
    box_header=8
    if (( size == 1 )); then # Extended 64-bit size.
      (( offset + 16 <= ${#header} / 2 )) || return 1
      [[ ${header:offset*2+16:1} != [89a-f] ]] || return 1
      size=$(( 16#${header:offset*2+16:16} ))
      box_header=16
    elif (( size == 0 )); then # Box extends through the end of the file.
      size=$(( blob_size - offset ))
    fi
    (( size >= box_header && size <= blob_size - offset )) || return 1
    content=$(( offset + box_header ))
    case "$type" in
      66747970) has_media_brand "${header:offset*2}" "$size" "$box_header"; return $? ;; # ftyp
      6d646174) (( size > box_header )); return $? ;; # mdat, contains media payload.
      6d6f6f76) # moov, followed by a recognized child atom.
        (( size >= box_header + 8 && content + 8 <= ${#header} / 2 )) || return 1
        child_size=$(( 16#${header:content*2:8} ))
        (( child_size >= 8 && child_size <= size - box_header )) || return 1
        case "${header:content*2+8:8}" in
          6d766864|636d6f76|7472616b|726d7261) return 0 ;;
          *) return 1 ;;
        esac ;;
      77696465|66726565|736b6970) offset=$(( offset + size )) ;; # wide/free/skip
      *) return 1 ;;
    esac
  done
  return 1
}

# Onyx MOGG reference implementation, oggToMogg and decryptMOGG.
# Its unencrypted header writes type 0x0a and the Ogg offset as LE words.
# https://github.com/mtolly/onyx/blob/master/haskell/packages/onyx-lib/src/Onyx/Harmonix/MOGG.hs
has_mogg_signature() {
  local header=$1 blob_size=$2 offset
  # Unencrypted Harmonix MOGG files store a little-endian offset to Ogg data.
  [[ ${header:0:8} == 0a000000 && ${#header} -ge 16 ]] || return 1
  offset=$(( 16#${header:14:2}${header:12:2}${header:10:2}${header:8:2} ))
  (( offset >= 8 && (offset + 27) * 2 <= ${#header} && offset < blob_size )) || return 1
  has_ogg_signature "${header:offset*2}" "$(( blob_size - offset ))"
}
# MPEG audio frame header bit layout, bitrate and sample-rate tables.
# https://samples.ffmpeg.org/A-codecs/sf/mpeg_header.html
# FFmpeg 8.0 reference header decoder (frame-length equations).
# https://ffmpeg.org/doxygen/8.0/mpegaudiodecheader_8c_source.html
mpeg_audio_frame_length() {
  local header=$1 offset=$2 flags fields version layer rate bitrate pad frame_length
  local rates=(44100 48000 32000 0)
  local mpeg1_l1=(
    0 32 64 96
    128 160 192 224
    256 288 320 352
    384 416 448 0
  )
  local mpeg1_l2=(
    0 32 48 56
    64 80 96 112
    128 160 192 224
    256 320 384 0
  )
  local mpeg1_l3=(
    0 32 40 48
    56 64 80 96
    112 128 160 192
    224 256 320 0
  )
  local mpeg2_l1=(
    0 32 48 56
    64 80 96 112
    128 144 160 176
    192 224 256 0
  )
  local mpeg2_l23=(
    0 8 16 24
    32 40 48 56
    64 80 96 112
    128 144 160 0
  )

  (( ${#header} >= offset * 2 + 8 )) || return 1
  [[ ${header:offset*2:2} == ff ]] || return 1
  flags=$(( 16#${header:offset*2+2:2} ))
  fields=$(( 16#${header:offset*2+4:2} ))
  version=$(( (flags >> 3) & 3 ))
  layer=$(( (flags >> 1) & 3 ))
  rate=${rates[(fields >> 2) & 3]}
  (( (flags & 0xe0) == 0xe0 && version != 1 && layer != 0 && rate != 0 )) || return 1
  (( (16#${header:offset*2+6:2} & 3) != 2 )) || return 1
  pad=$(( (fields >> 1) & 1 ))

  # MPEG version bits: 3 = MPEG-1, 2 = MPEG-2, 0 = MPEG-2.5.
  case "$version/$layer" in
    3/3) bitrate=${mpeg1_l1[fields >> 4]} ;;
    3/2) bitrate=${mpeg1_l2[fields >> 4]} ;;
    3/1) bitrate=${mpeg1_l3[fields >> 4]} ;;
    */3) bitrate=${mpeg2_l1[fields >> 4]} ;;
    *)   bitrate=${mpeg2_l23[fields >> 4]} ;;
  esac
  (( bitrate > 0 )) || return 1
  (( version == 2 )) && rate=$(( rate / 2 ))
  (( version == 0 )) && rate=$(( rate / 4 ))

  case "$layer" in
    3) frame_length=$(( (12000 * bitrate / rate + pad) * 4 )) ;;
    2) frame_length=$(( 144000 * bitrate / rate + pad )) ;;
    1)
      if (( version == 3 )); then
        frame_length=$(( 144000 * bitrate / rate + pad ))
      else
        frame_length=$(( 72000 * bitrate / rate + pad ))
      fi
      ;;
  esac
  printf '%d' "$frame_length"
}

# Require two compatible MPEG audio headers as a local confidence check.
has_mpeg_audio_signature() {
  local header=$1 second
  second=$(mpeg_audio_frame_length "$header" 0) || return 1
  mpeg_audio_frame_length "$header" "$second" > /dev/null || return 1

  # A second header must agree on version, layer, and sample rate.
  (( (16#${header:2:2} & 0x1e) == (16#${header:second*2+2:2} & 0x1e) &&
     (16#${header:4:2} & 0x0c) == (16#${header:second*2+4:2} & 0x0c) ))
}

# AAC ADTS fixed and variable header fields, including the syncword and frame length.
# FFmpeg 7.1 reference parser, ff_adts_header_parse.
# https://ffmpeg.org/doxygen/7.1/adts__header_8c_source.html
adts_frame_length() {
  local header=$1 offset=$2 flags sampling size
  (( ${#header} >= (offset + 7) * 2 )) || return 1
  [[ ${header:offset*2:2} == ff ]] || return 1
  flags=$(( 16#${header:offset*2+2:2} ))
  sampling=$(( (16#${header:offset*2+4:2} >> 2) & 15 ))
  (( (flags & 0xf6) == 0xf0 && sampling <= 12 )) || return 1
  size=$(( ((16#${header:offset*2+6:2} & 3) << 11) |
            (16#${header:offset*2+8:2} << 3) |
            (16#${header:offset*2+10:2} >> 5) ))
  (( size > (flags & 1 ? 7 : 9) )) || return 1
  printf '%d' "$size"
}

# AAC LOAS syncword and 13-bit mux length in the FFmpeg 7.1 LATM decoder.
# https://ffmpeg.org/doxygen/7.1/aacdec__latm_8h_source.html
loas_frame_length() {
  local header=$1 offset=$2 middle size
  (( ${#header} >= (offset + 3) * 2 )) || return 1
  [[ ${header:offset*2:2} == 56 ]] || return 1
  middle=$(( 16#${header:offset*2+2:2} ))
  (( (middle & 0xe0) == 0xe0 )) || return 1
  size=$(( ((middle & 31) << 8) + 16#${header:offset*2+4:2} + 3 ))
  (( size > 3 )) || return 1
  printf '%d' "$size"
}

# AC-3 and E-AC-3 syncword, bitstream ID, and frame-size fields.
# FFmpeg 8.0 reference parser and ATSC A/52 frame-size/bitrate tables.
# https://ffmpeg.org/doxygen/8.0/ac3__parser_8c_source.html
# https://ffmpeg.org/doxygen/8.0/ac3tab_8c_source.html
ac3_frame_length() {
  local header=$1 offset=$2 bsid fields sampling code rate size
  local bitrates=(32 40 48 56 64 80 96 112 128 160 192 224 256 320 384 448 512 576 640)
  (( ${#header} >= (offset + 7) * 2 )) || return 1
  [[ ${header:offset*2:4} == 0b77 ]] || return 1
  bsid=$(( 16#${header:offset*2+10:2} >> 3 ))
  fields=$(( 16#${header:offset*2+8:2} ))
  (( bsid <= 16 )) || return 1

  if (( bsid <= 10 )); then
    # AC-3 frame size depends on sample rate and bit rate.
    sampling=$(( fields >> 6 ))
    code=$(( fields & 63 ))
    (( sampling < 3 && code <= 37 )) || return 1
    rate=${bitrates[code >> 1]}
    case "$sampling" in
      0) size=$(( rate * 4 )) ;;
      1) size=$(( 2 * (rate * 320 / 147 + (code & 1)) )) ;;
      2) size=$(( rate * 6 )) ;;
    esac
  else
    # E-AC-3 stores the frame length in the header itself.
    (( (16#${header:offset*2+4:2} >> 6) != 3 && (fields & 0xf0) != 0xf0 )) || return 1
    size=$(( 2 * ((((16#${header:offset*2+4:2} & 7) << 8) |
                   16#${header:offset*2+6:2}) + 1) ))
  fi
  (( size >= 8 )) || return 1
  printf '%d' "$size"
}

# The requested frame count is a local confidence threshold.
has_repeated_frames() {
  local header=$1 read_frame=$2 count=$3 offset=0 frame size
  for (( frame = 0; frame < count; frame++ )); do
    size=$("$read_frame" "$header" "$offset") || return 1
    offset=$(( offset + size ))
  done
}

# RFC 3551, section 4.5.8.1 and Table 3 (33-byte packing and sync nibble).
# https://www.rfc-editor.org/rfc/rfc3551.html#section-4.5.8.1
# ETSI GSM 06.10, section 4.2.11 (LTP lag range).
# https://www.etsi.org/deliver/etsi_i_ets/300500_300599/30058002/01_60/ets_30058002e01p.pdf
# The eight-frame requirement reduces incidental matches.
has_gsm_signature() {
  local header=$1 frame relative lag
  # GSM 06.10 uses a four-bit marker and 33-byte frames without a file header.
  (( ${#header} >= 8 * 33 * 2 )) || return 1
  for (( frame = 0; frame < 8; frame++ )); do
    [[ ${header:frame*66:1} == d ]] || return 1
    for relative in 5 12 19 26; do
      lag=$(( 16#${header:frame*66+relative*2:2} >> 1 ))
      (( lag >= 40 && lag <= 120 )) || return 1
    done
  done
}

# SWF File Format Specification v19 (archived text), SWF File Structure.
# https://paperzz.com/doc/7855335/swf-file-format-specification-version-19
# Open Flash reference for the FWS/CWS/ZWS signatures and header layout.
# https://open-flash.github.io/documentation/swf/swf/
# RFC 1950, section 2.2 (zlib CMF and FLG fields).
# https://www.rfc-editor.org/rfc/rfc1950.html#section-2.2
# The upper version bound is a plausibility check.
has_swf_signature() {
  local header=$1 version size mode bits cmf flg compressed_size
  (( ${#header} >= 16 )) || return 1
  mode=${header:0:6}
  case "$mode" in
    465753|435753|5a5753) ;;
    *) return 1 ;;
  esac
  version=$(( 16#${header:6:2} ))
  size=$(( 16#${header:14:2}${header:12:2}${header:10:2}${header:8:2} ))
  (( version >= 1 && version <= 50 && size >= 9 )) || return 1
  case "$mode" in
    465753) # FWS: uncompressed size and the RECT header.
      (( ${#header} >= 18 )) || return 1
      if (( ${#header} < header_limit * 2 && size != ${#header} / 2 )); then
        return 1
      fi
      bits=$(( 16#${header:16:2} >> 3 ))
      (( bits >= 1 && size >= 8 + (5 + 4 * bits + 7) / 8 + 4 )) ;;
    435753) # CWS: zlib header.
      (( version >= 6 && ${#header} >= 20 )) || return 1
      cmf=$(( 16#${header:16:2} ))
      flg=$(( 16#${header:18:2} ))
      (( (cmf & 15) == 8 && (cmf >> 4) <= 7 && (cmf * 256 + flg) % 31 == 0 )) ;;
    5a5753) # ZWS: LZMA compressed length and properties.
      (( version >= 13 && ${#header} >= 34 )) || return 1
      compressed_size=$(( 16#${header:22:2}${header:20:2}${header:18:2}${header:16:2} ))
      (( compressed_size >= 5 && 16#${header:24:2} <= 224 &&
         16#${header:32:2}${header:30:2}${header:28:2}${header:26:2} > 0 )) ;;
  esac
}

# Monkey's Audio versions and old/new header layouts in FFmpeg 8.0 ape_read_header.
# https://ffmpeg.org/doxygen/8.0/ape_8c_source.html
# The file/libmagic audio rules also document the APE compression-level codes.
# https://github.com/file/file/blob/master/magic/Magdir/audio
has_ape_signature() {
  local header=$1 blob_size=$2 version descriptor_size format_size offset compression channels rate depth
  [[ ${header:0:8} == 4d414320 && ${#header} -ge 12 ]] || return 1
  version=$(( 16#${header:10:2}${header:8:2} ))
  (( version >= 3800 && version <= 3990 && ${#header} >= 64 )) || return 1

  if (( version >= 3980 )); then
    # Modern Monkey's Audio files store a descriptor before the stream header.
    descriptor_size=$(container_le32 "${header:16:8}")
    format_size=$(container_le32 "${header:24:8}")
    (( descriptor_size >= 52 && format_size >= 24 &&
       descriptor_size + format_size <= blob_size )) || return 1
    (( descriptor_size + 24 <= ${#header} / 2 )) || return 0
    offset=$(( descriptor_size * 2 ))
    compression=$(( 16#${header:offset+2:2}${header:offset:2} ))
    depth=$(( 16#${header:offset+34:2}${header:offset+32:2} ))
    channels=$(( 16#${header:offset+38:2}${header:offset+36:2} ))
    rate=$(container_le32 "${header:offset+40:8}")
    (( depth == 8 || depth == 16 || depth == 24 || depth == 32 )) || return 1
  else
    compression=$(( 16#${header:14:2}${header:12:2} ))
    channels=$(( 16#${header:22:2}${header:20:2} ))
    rate=$(container_le32 "${header:24:8}")
  fi
  (( compression >= 1000 && compression <= 5000 && compression % 1000 == 0 &&
     channels > 0 && rate > 0 ))
}

# SMPTE ST 377-1 header partition pack key and run-in detection, as used by
# the FFmpeg 8.0 mxf_probe implementation (mxf_header_partition_pack_key).
# https://ffmpeg.org/doxygen/8.0/mxfdec_8c_source.html
has_mxf_signature() {
  local header=$1
  # MXF permits a run-in before the SMPTE header partition key.
  [[ $header == *060e2b34020501010d0102010102* ]] || return 1
  [[ $header =~ ^([[:xdigit:]]{2})*060e2b34020501010d0102010102[[:xdigit:]]{4} ]]
}

# MPEG transport stream packet header and sync byte (ITU-T H.222.0, chapter 2).
# https://www.itu.int/rec/dologin_pub.asp?id=T-REC-H.222.0-202308-S%21%21PDF-E&lang=e&type=items
# FFmpeg 8.0 reference constants for standard, prefixed and FEC packet sizes.
# https://ffmpeg.org/doxygen/8.0/mpegts_8h_source.html
# Its read_packet function documents the 192-byte layout and four-byte prefix.
# https://ffmpeg.org/doxygen/8.0/mpegts_8c_source.html
# The five-packet requirement is a local confidence threshold.
has_transport_signature() {
  local header=$1 stride start packet offset flags
  for stride in 188 192 204; do
    start=$(( stride == 192 ? 4 : 0 ))
    for (( packet = 0; packet < 5; packet++ )); do
      offset=$(( (start + stride * packet) * 2 ))
      [[ ${header:offset:2} == 47 ]] || break
      flags=${header:offset+6:1}
      [[ $flags == [1235679abd-f] ]] || break
    done
    (( packet == 5 )) && return 0
  done
  return 1
}

container_le32() {
  local bytes=$1
  printf '%d' "$(( 16#${bytes:6:2}${bytes:4:2}${bytes:2:2}${bytes:0:2} ))"
}

container_le64() {
  local bytes=$1 low high
  low=$(container_le32 "${bytes:0:8}")
  high=$(container_le32 "${bytes:8:8}")
  # Reject sizes outside the shell's signed arithmetic range.
  (( high <= 0x7fffffff )) || return 1
  printf '%d' "$(( (high << 32) | low ))"
}

# IBM/Microsoft Multimedia Programming Interface and Data Specifications 1.0,
# chapters 2 and 3 (RIFF/RIFX framing, WAVE and RMID).
# https://www.mmsp.ece.mcgill.ca/Documents/AudioFormats/WAVE/Docs/riffmci.pdf
# Microsoft AVI RIFF documentation and OpenDML extensions (AVIX).
# https://learn.microsoft.com/en-us/windows/win32/directshow/avi-riff-file-reference
# https://www.loc.gov/preservation/digital/formats/fdd/fdd000442.shtml
# EBU Tech 3306, Annex A (RF64, ds64 and 64-bit size fields).
# https://tech.ebu.ch/files/live/sites/tech/files/shared/tech/tech3306v1_0.pdf
has_riff_signature() {
  local header=$1 blob_size=$2 magic form size chunk_size data_size table_count
  (( ${#header} >= 40 )) || return 1
  magic=${header:0:8}
  form=${header:16:8}
  case "$magic:$form" in
    52494646:57415645|52494646:41564920|52494646:41564958|52494646:524d4944)
      size=$(container_le32 "${header:8:8}")
      chunk_size=$(container_le32 "${header:32:8}") ;;
    52494658:57415645)
      size=$(( 16#${header:8:8} ))
      chunk_size=$(( 16#${header:32:8} )) ;;
    52463634:57415645)
      # RF64 starts with a ds64 chunk carrying 64-bit RIFF and data sizes.
      (( ${#header} >= 96 )) || return 1
      [[ ${header:24:8} == 64733634 ]] || return 1
      chunk_size=$(container_le32 "${header:32:8}")
      (( chunk_size >= 28 )) || return 1
      size=$(container_le64 "${header:40:16}") || return 1
      data_size=$(container_le64 "${header:56:16}") || return 1
      table_count=$(container_le32 "${header:88:8}")
      (( data_size <= size && table_count <= (chunk_size - 28) / 12 )) || return 1 ;;
    *) return 1 ;;
  esac

  # WAVE writers can use an unknown streaming size. The actual blob still
  # needs enough bytes for a complete first chunk header and its payload.
  if [[ $form == 57415645 && $magic != 52463634 ]] && (( size == 0xffffffff )); then
    size=$(( blob_size - 8 ))
  fi
  if [[ $form == 57415645 && ${header:24:8} == 64617461 ]] && (( chunk_size == 0xffffffff )); then
    chunk_size=$(( size - 12 ))
  fi
  (( size >= 12 && size <= blob_size - 8 && chunk_size >= 0 &&
     chunk_size + (chunk_size & 1) <= size - 12 ))
}

# Apple Inside Macintosh: Sound, Sound Storage Formats (AIFF and AIFF-C
# FORM identifiers, chunk ordering, big-endian lengths and padding).
# https://developer.apple.com/library/archive/documentation/mac/pdf/Sound/Sound_Manager.pdf#page=78
has_aiff_signature() {
  local header=$1 blob_size=$2 size chunk_size
  (( ${#header} >= 40 )) || return 1
  case "${header:0:8}:${header:16:8}" in
    464f524d:41494646|464f524d:41494643) ;;
    *) return 1 ;;
  esac

  # The FORM and first child lengths are big-endian. AIFF permits metadata
  # chunks before the Common chunk, so only the framing is required here.
  size=$(( 16#${header:8:8} ))
  chunk_size=$(( 16#${header:32:8} ))
  (( size >= 12 && size <= blob_size - 8 && chunk_size + (chunk_size & 1) <= size - 12 ))
}

# MIDI Manufacturers Association RP-001, Standard MIDI Files Specification.
# Header chunk, format, track-count and division fields.
# https://midi.org/standard-midi-files
# https://lzzet.com/api/static/pdf/StandardMIDIFiles.pdf#page=6
has_midi_signature() {
  local header=$1 blob_size=$2 size format tracks division fps chunk_offset chunk_size
  [[ ${header:0:8} == 4d546864 ]] && (( ${#header} >= 28 )) || return 1
  size=$(( 16#${header:8:8} ))
  format=$(( 16#${header:16:4} ))
  tracks=$(( 16#${header:20:4} ))
  division=$(( 16#${header:24:4} ))
  # A header contains three 16-bit fields. Readers must allow future
  # header extensions and unknown chunks.
  (( size >= 6 && size + 16 <= blob_size && format <= 2 && tracks > 0 &&
     (format != 0 || tracks == 1) && division != 0 )) || return 1
  if (( division & 0x8000 )); then
    fps=$(( 256 - (division >> 8) ))
    (( (fps == 24 || fps == 25 || fps == 29 || fps == 30) && (division & 0xff) != 0 )) || return 1
  fi
  chunk_offset=$(( size + 8 ))
  if (( chunk_offset + 8 <= ${#header} / 2 )); then
    chunk_size=$(( 16#${header:chunk_offset*2+8:8} ))
    (( chunk_size <= blob_size - chunk_offset - 8 )) || return 1
  fi
  return 0
}

# RFC 4867, sections 3 and 5 (AMR/AMR-WB storage headers, multichannel
# descriptor, frame type, frame size and padding).
# https://www.rfc-editor.org/rfc/rfc4867.html#section-5
# The complete-frame checks are a local confidence threshold.
has_amr_signature() {
  local header=$1 blob_size=$2 offset multichannel=0 channels=1 block channel frame_type frame_header bits size pad last
  local frame_bits
  # The frame sizes are the speech bits from RFC 4867 and its 3GPP references.
  case "$header" in
    2321414d520a*) offset=6 ;;
    2321414d525f4d43312e300a*) offset=12; multichannel=1 ;;
    2321414d522d57420a*) offset=9 ;;
    2321414d522d57425f4d43312e300a*) offset=15; multichannel=1 ;;
    *) return 1 ;;
  esac
  if [[ ${header:0:16} == 2321414d522d5742 ]]; then
    frame_bits=(132 177 253 285 317 365 397 461 477 40 -1 -1 -1 -1 0 0)
  else
    frame_bits=(95 103 118 134 148 159 204 244 39 43 38 37 -1 -1 -1 0)
  fi
  if (( multichannel )); then
    (( ${#header} >= (offset + 4) * 2 )) || return 1
    channels=$(( 16#${header:offset*2:8} ))
    (( channels >= 1 && channels <= 15 )) || return 1
    offset=$(( offset + 4 ))
  fi

  # A magic line alone could be plain text. Validate the first two complete
  # frame blocks (or one if it reaches the end of the blob).
  for (( block = 0; block < 2; block++ )); do
    for (( channel = 0; channel < channels; channel++ )); do
      (( offset < ${#header} / 2 )) || return 1
      frame_header=$(( 16#${header:offset*2:2} ))
      (( (frame_header & 0x83) == 0 )) || return 1
      frame_type=$(( (frame_header >> 3) & 15 ))
      bits=${frame_bits[frame_type]}
      (( bits >= 0 )) || return 1
      size=$(( (bits + 7) / 8 ))
      offset=$(( offset + 1 + size ))
      (( offset <= ${#header} / 2 )) || return 1
      pad=$(( size * 8 - bits ))
      if (( pad )); then
        last=$(( 16#${header:(offset-1)*2:2} ))
        (( (last & ((1 << pad) - 1)) == 0 )) || return 1
      fi
    done
    (( offset == blob_size )) && return 0
  done
  return 0
}

# Microsoft Advanced Systems Format Specification, sections 3.1 and 10.3
# (header GUID, object lengths, object count and reserved bytes).
# https://exse.eyewated.com/fls/54b3ed95bbfb1a92.pdf#page=13
# https://learn.microsoft.com/en-us/windows/win32/medfound/asf-file-structure
has_asf_signature() {
  local header=$1 blob_size=$2 size objects first_size
  [[ ${header:0:32} == 3026b2758e66cf11a6d900aa0062ce6c ]] || return 1
  (( ${#header} >= 108 )) || return 1
  size=$(container_le64 "${header:32:16}") || return 1
  objects=$(container_le32 "${header:48:8}")
  [[ ${header:56:4} == 0102 ]] || return 1
  # A header has at least one child object. Each child has a GUID and size.
  (( size >= 54 && size <= blob_size && objects > 0 && objects <= (size - 30) / 24 )) || return 1
  first_size=$(container_le64 "${header:92:16}") || return 1
  (( first_size >= 24 && first_size <= size - 30 ))
}

# RFC 9639, sections 8.1-8.2 (fLaC marker and STREAMINFO fields).
# https://www.rfc-editor.org/rfc/rfc9639.html#section-8.2
has_flac_signature() {
  local header=$1 blob_size=$2 min_block max_block min_frame max_frame sample_rate bit_depth
  # RFC 9639: the first metadata block is always a 34-byte STREAMINFO.
  (( ${#header} >= 84 && blob_size >= 42 )) || return 1
  [[ ${header:0:8} == 664c6143 && ${header:10:6} == 000022 ]] || return 1
  (( (16#${header:8:2} & 127) == 0 )) || return 1

  min_block=$(( 16#${header:16:4} ))
  max_block=$(( 16#${header:20:4} ))
  min_frame=$(( 16#${header:24:6} ))
  max_frame=$(( 16#${header:30:6} ))
  sample_rate=$(( 16#${header:36:5} ))
  bit_depth=$(( ((16#${header:40:4} >> 4) & 31) + 1 ))
  (( min_block >= 16 && max_block >= min_block &&
     (min_frame == 0 || max_frame == 0 || max_frame >= min_frame) &&
     sample_rate > 0 && bit_depth >= 4 ))
}

# RFC 3533, section 6 (OggS marker, page flags, version and lacing table).
# https://www.rfc-editor.org/rfc/rfc3533.html#section-6
has_ogg_signature() {
  local header=$1 blob_size=$2 flags segments page_size i
  # RFC 3533: a version-zero page has a 27-byte header and a lacing table.
  (( ${#header} >= 54 )) || return 1
  [[ ${header:0:10} == 4f67675300 ]] || return 1
  flags=$(( 16#${header:10:2} ))
  (( flags <= 7 && (flags & 3) != 3 )) || return 1

  segments=$(( 16#${header:52:2} ))
  page_size=$(( 27 + segments ))
  (( ${#header} >= page_size * 2 )) || return 1
  for (( i = 0; i < segments; i++ )); do
    page_size=$(( page_size + 16#${header:54+i*2:2} ))
  done
  # Ogg pages can exceed the sampled prefix. Compare their declared size to
  # the entire Git blob rather than requiring the encoded packet bytes here.
  (( page_size <= blob_size ))
}

# Oracle Solaris AU file format, au(5) (magic and six header fields).
# https://docs.oracle.com/cd/E88353_01/html/E37852/au-5.html
# The accepted encoding-number range is a plausibility check.
has_au_signature() {
  local header=$1 blob_size=$2 offset size encoding rate channels
  # The Sun/NeXT AU header contains six big-endian 32-bit words.
  (( ${#header} >= 48 )) || return 1
  [[ ${header:0:8} == 2e736e64 ]] || return 1
  offset=$(( 16#${header:8:8} ))
  size=$(( 16#${header:16:8} ))
  encoding=$(( 16#${header:24:8} ))
  rate=$(( 16#${header:32:8} ))
  channels=$(( 16#${header:40:8} ))
  (( offset >= 24 && offset <= blob_size &&
     (size == 0xffffffff || size <= blob_size - offset) &&
     encoding >= 1 && encoding <= 33 && rate > 0 && channels > 0 ))
}

# The ADIF helpers share a bit cursor with has_adif_signature. Only these
# bounded reads use the trusted hex conversion, never the file's raw text.
# AAC ADIF header and program configuration bit layouts (ISO/IEC 13818-7).
# See the FAAD2 reference decoder, adif_header and program_config_element.
# https://sources.debian.org/src/audacious-plugins/1.2.5-1/src/aac/libfaad2/syntax.c
adif_read_bits() {
  local count=$1 nibble
  (( adif_pos + count <= ${#header} * 4 )) || return 1
  adif_value=0
  while (( count > 0 )); do
    nibble=$(( 16#${header:adif_pos/4:1} ))
    adif_value=$(( (adif_value << 1) | ((nibble >> (3 - adif_pos % 4)) & 1) ))
    adif_pos=$(( adif_pos + 1 ))
    count=$(( count - 1 ))
  done
}

adif_skip_bits() {
  local count=$1
  (( adif_pos + count <= ${#header} * 4 )) || return 1
  adif_pos=$(( adif_pos + count ))
}

has_adif_program_config() {
  local front side back lfe associated coupling field i tag
  local seen_single=0 seen_pair=0 seen_lfe=0
  adif_skip_bits 6 || return 1 # Element instance tag and profile.
  adif_read_bits 4 || return 1 # Sampling-frequency index.
  (( adif_value <= 12 )) || return 1
  adif_read_bits 4 || return 1
  front=$adif_value
  adif_read_bits 4 || return 1
  side=$adif_value
  adif_read_bits 4 || return 1
  back=$adif_value
  adif_read_bits 2 || return 1
  lfe=$adif_value
  adif_read_bits 3 || return 1
  associated=$adif_value
  adif_read_bits 4 || return 1
  coupling=$adif_value
  (( front + side + back + lfe > 0 )) || return 1

  # Mono/stereo mixdowns have a four-bit element tag; matrix mixdown uses
  # three bits. The fields are present only when their flag is set.
  for field in 4 4 3; do
    adif_read_bits 1 || return 1
    if (( adif_value )); then
      adif_skip_bits "$field" || return 1
    fi
  done

  # Channel elements have an SCE/CPE flag and a tag within that element type.
  for (( i = 0; i < front + side + back; i++ )); do
    adif_read_bits 5 || return 1
    tag=$(( 1 << (adif_value & 15) ))
    if (( adif_value & 16 )); then
      (( (seen_pair & tag) == 0 )) || return 1
      seen_pair=$(( seen_pair | tag ))
    else
      (( (seen_single & tag) == 0 )) || return 1
      seen_single=$(( seen_single | tag ))
    fi
  done
  for (( i = 0; i < lfe; i++ )); do
    adif_read_bits 4 || return 1
    tag=$(( 1 << adif_value ))
    (( (seen_lfe & tag) == 0 )) || return 1
    seen_lfe=$(( seen_lfe | tag ))
  done
  adif_skip_bits "$(( associated * 4 + coupling * 5 ))" || return 1

  # Byte alignment and the counted comment field terminate each PCE.
  adif_skip_bits "$(( (8 - adif_pos % 8) % 8 ))" || return 1
  adif_read_bits 8 || return 1
  adif_skip_bits "$(( adif_value * 8 ))"
}

has_adif_signature() {
  local header=$1 blob_size=$2 adif_pos=32 adif_value=0 bitstream_type programs program
  [[ ${header:0:8} == 41444946 ]] || return 1
  adif_read_bits 1 || return 1 # Optional 72-bit copyright ID.
  if (( adif_value )); then
    adif_skip_bits 72 || return 1
  fi
  adif_skip_bits 2 || return 1 # Original and home flags.
  adif_read_bits 1 || return 1
  bitstream_type=$adif_value
  adif_skip_bits 23 || return 1 # Bitrate; zero is permitted.
  adif_read_bits 4 || return 1
  programs=$(( adif_value + 1 ))
  for (( program = 0; program < programs; program++ )); do
    if (( bitstream_type == 0 )); then
      adif_skip_bits 20 || return 1 # Constant-bitrate buffer fullness.
    fi
    has_adif_program_config || return 1
  done
  # An ADIF header is followed by the AAC raw data stream.
  (( adif_pos / 8 < blob_size ))
}

# Adobe Video File Format Specification v10, The FLV Header and File Body
# (signature, flags, DataOffset and PreviousTagSize0).
# https://rtmp.veriskope.com/pdf/video_file_format_spec_v10.pdf#page=8
has_flv_signature() {
  local header=$1 blob_size=$2 flags offset
  [[ ${header:0:8} == 464c5601 && ${#header} -ge 18 ]] || return 1
  flags=$(( 16#${header:8:2} ))
  offset=$(( 16#${header:10:8} ))
  # Reserved flag bits are zero, and the first PreviousTagSize is zero.
  (( (flags & 0xfa) == 0 && offset >= 9 && offset + 4 <= blob_size )) || return 1
  (( (offset + 4) * 2 > ${#header} )) || [[ ${header:offset*2:8} == 00000000 ]]
}

# Apple Core Audio Format Specification 1.0, CAF File Header and
# Audio Description Chunk (caff, desc, sample rate and channel count).
# https://developer.apple.com/library/archive/documentation/MusicAudio/Reference/CAFSpec/CAF_spec/CAF_spec.html
has_caf_signature() {
  local header=$1 rate_high
  # CAF v1 requires a 32-byte Audio Description chunk immediately after the file header.
  [[ ${header:0:12} == 636166660001 && ${#header} -ge 104 &&
     ${header:16:24} == 646573630000000000000020 ]] || return 1
  rate_high=$(( 16#${header:40:4} ))
  (( (rate_high & 0x8000) == 0 && (rate_high & 0x7ff0) != 0x7ff0 &&
     16#${header:40:16} != 0 )) &&
    [[ ${header:56:8} != 00000000 && ${header:88:8} != 00000000 ]]
}

# WavPack 4 & 5 Binary File/Block Format, section 2 (32-byte block header,
# block size and supported version values).
# https://www.wavpack.com/WavPack5FileFormat.pdf#page=2
has_wavpack_signature() {
  local header=$1 blob_size=$2 size version
  [[ ${header:0:8} == 7776706b && ${#header} -ge 64 ]] || return 1
  size=$(( 16#${header:14:2}${header:12:2}${header:10:2}${header:8:2} ))
  version=$(( 16#${header:18:2}${header:16:2} ))
  (( size >= 24 && size % 2 == 0 && size + 8 <= blob_size &&
     version >= 0x402 && version <= 0x410 ))
}

# Legacy MP+ signature/version variants in the file/libmagic audio rules.
# https://github.com/file/file/blob/master/magic/Magdir/audio
# SV7 header length and LE frame count (parser reference).
# https://docs.rs/revelo-parsers-audio/latest/revelo_parsers_audio/mpc/index.html
# SV8 specification (MPCK, packet lengths, stream header and version).
# https://mutagen-specs.readthedocs.io/en/latest/mpc/sv8.html
has_musepack_signature() {
  local header=$1 blob_size=$2 frames offset=4 cursor size byte key
  case "$header" in
    4d502b?6*|4d502b07*|4d502b17*|4d502bff*)
      # Legacy SV6/SV7/pre-SV8 MP+ streams include a frame count and header fields.
      (( ${#header} >= 50 )) || return 1
      frames=$(( 16#${header:14:2}${header:12:2}${header:10:2}${header:8:2} ))
      (( frames > 0 && frames <= blob_size - 24 )); return $? ;;
    4d50434b*) ;;
    *) return 1 ;;
  esac

  # SV8 packets use a two-byte key and a variable-width packet size including both fields.
  while (( (offset + 3) * 2 <= ${#header} )); do
    key=${header:offset*2:4}
    [[ $key =~ ^(4[1-9a-f]|5[0-9a])(4[1-9a-f]|5[0-9a])$ ]] || return 1
    cursor=$(( offset + 2 ))
    size=0
    while :; do
      (( (cursor + 1) * 2 <= ${#header} && cursor < offset + 11 )) || return 1
      byte=$(( 16#${header:cursor*2:2} ))
      (( size <= (blob_size - offset) / 128 )) || return 1
      size=$(( size * 128 + (byte & 127) ))
      cursor=$(( cursor + 1 ))
      (( byte & 128 )) || break
    done
    (( size >= cursor - offset && size <= blob_size - offset )) || return 1
    if [[ $key == 5348 ]]; then # SH, mandatory stream header.
      (( size >= cursor - offset + 9 && (cursor + 9) * 2 <= ${#header} )) || return 1
      [[ ${header:cursor*2:8} != 00000000 && ${header:cursor*2+8:2} == 08 ]]
      return $?
    fi
    offset=$(( offset + size ))
  done
  return 1
}

# Quite OK Audio Format specification v1.1 (file/frame header, channels,
# frame size, state and compressed sample slices).
# https://qoaformat.org/qoa-specification.pdf
has_qoa_signature() {
  local header=$1 blob_size=$2 samples channels rate frame_samples frame_size
  [[ ${header:0:8} == 716f6166 && ${#header} -ge 32 ]] || return 1
  samples=$(( 16#${header:8:8} ))
  channels=$(( 16#${header:16:2} ))
  rate=$(( 16#${header:18:6} ))
  frame_samples=$(( 16#${header:24:4} ))
  frame_size=$(( 16#${header:28:4} ))
  # QOA computes its frame length from the channel count and 20-sample slices.
  (( channels >= 1 && channels <= 31 && rate > 0 && frame_samples >= 1 && frame_samples <= 5120 &&
     (samples == 0 || samples >= frame_samples) &&
     frame_size == 8 + channels * (16 + 8 * ((frame_samples + 19) / 20)) &&
     8 + frame_size <= blob_size ))
}

# RealAudio v3/v4 and RealMedia header layouts (reverse-engineered notes),
# including the older RMF header variant.
# https://wiki.multimedia.cx/index.php/RealMedia
# FFmpeg 8.0 RealMedia demuxer for RealAudio header variants.
# https://ffmpeg.org/doxygen/8.0/rmdec_8c_source.html
has_realaudio_signature() {
  local header=$1 blob_size=$2 size offset
  [[ ${header:0:8} == 2e7261fd && ${#header} -ge 16 ]] || return 1
  case "${header:8:4}" in
    0003)
      size=$(( 16#${header:12:4} ))
      (( size >= 18 && 8 + size <= blob_size )); return $? ;;
    0004) offset=48 ;;
    0005) offset=54 ;;
    *) return 1 ;;
  esac
  # Version 4/5 has an additional .ra4/.ra5 identifier and audio stream fields.
  [[ ${header:16:8} == 2e72613[45] && ${#header} -ge $(( (offset + 8) * 2 )) ]] &&
    (( 16#${header:offset*2:4} > 0 && 16#${header:offset*2+12:4} > 0 ))
}

# RealMedia .RMF header layout and legacy length variant (see RA/RM sources above).
has_realmedia_signature() {
  local header=$1 blob_size=$2 size count_offset
  [[ ${header:0:8} == 2e524d46 && ${#header} -ge 32 && ${header:16:4} == 0000 ]] || return 1
  size=$(( 16#${header:8:8} ))
  # Older .RMF headers use a 16-bit rather than a 32-bit file version.
  if (( size == 16 )); then
    count_offset=12
  else
    (( size >= 18 && ${#header} >= 36 )) || return 1
    count_offset=14
  fi
  (( size + 10 <= blob_size && 16#${header:count_offset*2:8} > 0 ))
}

# True Audio TTA1 format description, header fields and CRC32.
# https://tta.sourceforge.net/en/tta-format-description/
has_tta_signature() {
  local header=$1 channels depth rate crc=0xffffffff expected offset bit
  [[ ${header:0:12} == 545441310[12]00 && ${#header} -ge 44 ]] || return 1
  channels=$(( 16#${header:14:2}${header:12:2} ))
  depth=$(( 16#${header:18:2}${header:16:2} ))
  rate=$(( 16#${header:26:2}${header:24:2}${header:22:2}${header:20:2} ))
  (( channels > 0 && depth > 0 && depth <= 32 && rate > 0 )) || return 1
  # TTA1 protects the 18-byte stream header with IEEE CRC-32.
  for (( offset = 0; offset < 36; offset += 2 )); do
    crc=$(( crc ^ 16#${header:offset:2} ))
    for (( bit = 0; bit < 8; bit++ )); do
      crc=$(( (crc >> 1) ^ ((crc & 1) ? 0xedb88320 : 0) ))
    done
  done
  expected=$(( 16#${header:42:2}${header:40:2}${header:38:2}${header:36:2} ))
  (( (crc ^ 0xffffffff) == expected ))
}

# Creative Sound Blaster Series hardware/developer documentation,
# Creative Voice File format (identifier, data offset, version and checksum).
# https://pdos.csail.mit.edu/6.1810/2017/readings/hardware/SoundBlaster.pdf#page=126
has_voc_signature() {
  local header=$1 blob_size=$2 offset version check
  [[ ${header:0:40} == 437265617469766520566f6963652046696c651a && ${#header} -ge 52 ]] || return 1
  offset=$(( 16#${header:42:2}${header:40:2} ))
  version=$(( 16#${header:46:2}${header:44:2} ))
  check=$(( 16#${header:50:2}${header:48:2} ))
  (( offset >= 26 && offset < blob_size && check == ((~version + 0x1234) & 0xffff) ))
}

# ID3v2.2, 2.3 and 2.4 specifications (identifier, version, flags, tag size).
# https://id3.org/Developer%20Information
# https://id3.org/id3v2.4.0-structure#ID3v2_header
has_id3_signature() {
  local header=$1 blob_size=$2 major flags reserved length=0 byte offset footer=0
  [[ ${header:0:6} == 494433 && ${#header} -ge 20 && ${header:8:2} != ff ]] || return 1
  major=${header:6:2}
  flags=$(( 16#${header:10:2} ))
  case "$major" in
    02) reserved=0x3f ;;
    03) reserved=0x1f ;;
    04) reserved=0x0f; (( flags & 0x10 )) && footer=10 ;;
    *) return 1 ;;
  esac
  (( (flags & reserved) == 0 )) || return 1
  # ID3v2 encodes tag sizes as four 7-bit integers, excluding header and footer.
  for (( offset = 12; offset < 20; offset += 2 )); do
    byte=$(( 16#${header:offset:2} ))
    (( byte < 128 )) || return 1
    length=$(( length * 128 + byte ))
  done
  (( 10 + footer + length <= blob_size ))
}

# ITU-T H.262, sections 6.2.2.1 and 6.3.3 (sequence header field layout).
# https://www.itu.int/rec/dologin_pub.asp?id=T-REC-H.262-200002-S%21%21PDF-E&lang=e&type=items
# ITU-T H.222.0, section 2.5.3.4 and Table 2-39 (MPEG-2 pack header).
# https://www.itu.int/rec/dologin_pub.asp?id=T-REC-H.222.0-202308-S%21%21PDF-E&lang=e&type=items
# FFmpeg 7.1 put_pack_header demonstrates the MPEG-1 and MPEG-2 bit layouts.
# https://ffmpeg.org/doxygen/7.1/mpegenc_8c_source.html
has_mpeg_video_signature() {
  local header=$1 marker width height aspect frame_rate flags stuffing_length

  case ${header:0:8} in
    000001b3) # MPEG-1/2 video sequence header.
      (( ${#header} >= 24 )) || return 1
      width=$(( 16#${header:8:3} ))
      height=$(( 16#${header:11:3} ))
      aspect=$(( 16#${header:14:1} ))
      frame_rate=$(( 16#${header:15:1} ))
      (( width > 0 && height > 0 && aspect >= 1 && aspect <= 14 &&
         frame_rate >= 1 && frame_rate <= 8 &&
         (16#${header:20:2} & 0x20) != 0 )) ;;
    000001ba) # MPEG-1/2 program stream pack header and marker bits.
      (( ${#header} >= 24 )) || return 1
      marker=$(( 16#${header:8:2} ))
      if (( (marker & 0xf0) == 0x20 )); then
        (( (marker & 1) && (16#${header:12:2} & 1) &&
           (16#${header:16:2} & 1) && (16#${header:18:2} & 0x80) &&
           (16#${header:22:2} & 1) ))
      else
        (( ${#header} >= 28 && (marker & 0xc4) == 0x44 &&
           (16#${header:12:2} & 4) && (16#${header:16:2} & 4) &&
           (16#${header:18:2} & 1) && (16#${header:24:2} & 3) == 3 )) || return 1
        flags=$(( 16#${header:26:2} ))
        stuffing_length=$(( flags & 7 ))
        (( (flags & 0xf8) == 0xf8 && ${#header} >= (14 + stuffing_length) * 2 )) || return 1
        [[ ${header:28:stuffing_length*2} != *[!f]* ]]
      fi ;;
    *) return 1 ;;
  esac
}

# Philips DSDIFF Specification v1.5, sections 2.3, 3 and 3.1 (FRM8,
# DSD form, chunk size and mandatory first FVER chunk).
# https://sonicstudio.com/pdf/dsd/DSDIFF_1.5_Spec.pdf
has_dsdiff_signature() {
  local header=$1 blob_size=$2 size
  [[ ${header:0:8} == 46524d38 && ${header:24:8} == 44534420 ]] || return 1
  (( ${#header} >= 64 )) || return 1
  # The first local chunk must be FVER, with a four-byte format version.
  [[ ${header:8:1} != [89a-f] ]] || return 1
  size=$(( 16#${header:8:16} ))
  (( size == blob_size - 12 && size >= 20 && size % 2 == 0 )) || return 1
  [[ ${header:32:32} == 46564552000000000000000401?????? ]]
}

read_dsf_u64() {
  local header=$1 offset=$2 byte value=''
  (( offset + 16 <= ${#header} )) || return 1
  for (( byte = offset + 14; byte >= offset; byte -= 2 )); do
    value+=${header:byte:2}
  done
  [[ ${value:0:1} != [89a-f] ]] || return 1
  printf '%d' "$(( 16#$value ))"
}

# Sony DSF File Format Specification, section II (DSD, fmt and data
# chunk layouts, channel type, sample format and block size).
# https://dsd-guide.com/sites/default/files/white-papers/DSFFileFormatSpec_E.pdf
has_dsf_signature() {
  local header=$1 blob_size=$2 header_size file_size metadata_offset format_size channel_type channels sample_rate bits block_size
  [[ ${header:0:8} == 44534420 && ${header:56:8} == 666d7420 ]] || return 1
  (( ${#header} >= 160 )) || return 1
  header_size=$(read_dsf_u64 "$header" 8) || return 1
  (( header_size == 28 )) || return 1
  file_size=$(read_dsf_u64 "$header" 24) || return 1
  metadata_offset=$(read_dsf_u64 "$header" 40) || return 1
  format_size=$(read_dsf_u64 "$header" 64) || return 1
  (( file_size == blob_size && format_size >= 52 && format_size <= blob_size - 28 - 12 )) || return 1
  (( metadata_offset == 0 || (metadata_offset >= 28 + format_size + 12 && metadata_offset < blob_size) )) || return 1
  [[ ${header:80:16} == 0100000000000000 ]] || return 1 # Version 1, raw DSD.
  channel_type=$(( 16#${header:102:2}${header:100:2}${header:98:2}${header:96:2} ))
  channels=$(( 16#${header:110:2}${header:108:2}${header:106:2}${header:104:2} ))
  sample_rate=$(( 16#${header:118:2}${header:116:2}${header:114:2}${header:112:2} ))
  bits=$(( 16#${header:126:2}${header:124:2}${header:122:2}${header:120:2} ))
  block_size=$(( 16#${header:150:2}${header:148:2}${header:146:2}${header:144:2} ))
  (( channel_type >= 1 && channel_type <= 7 && channels >= 1 && channels <= 6 &&
     sample_rate > 0 && (bits == 1 || bits == 8) && block_size == 4096 )) || return 1
  [[ ${header:152:8} == 00000000 ]] || return 1
  # The data chunk follows fmt; an extended fmt can lie beyond the scan prefix.
  if (( 28 + format_size + 4 <= ${#header} / 2 )); then
    [[ ${header:(28+format_size)*2:8} == 64617461 ]] || return 1
  fi
  return 0
}

# Read the byte width and value of a finite EBML data-size VINT.
# RFC 8794, sections 4-6 (EBML variable-size integers and element sizes).
# https://www.rfc-editor.org/rfc/rfc8794.html#section-4
read_ebml_size() {
  local header=$1 offset=$2 first width=1 marker=128 value index
  (( offset < ${#header} / 2 )) || return 1
  first=$(( 16#${header:offset*2:2} ))
  (( first != 0 )) || return 1
  while (( (first & marker) == 0 )); do
    marker=$(( marker >> 1 ))
    width=$(( width + 1 ))
  done
  (( offset + width <= ${#header} / 2 )) || return 1
  value=$(( first & (marker - 1) ))
  for (( index = 1; index < width; index++ )); do
    value=$(( (value << 8) | 16#${header:(offset+index)*2:2} ))
  done
  (( value != (1 << (7 * width)) - 1 )) || return 1
  printf '%d %d' "$value" "$width"
}

# RFC 8794, sections 8.1 and 11.2 (EBML header and DocType element IDs).
# https://www.rfc-editor.org/rfc/rfc8794.html#section-11.2
# RFC 9559, section 4.3 (Matroska DocType and EBML constraints).
# https://www.rfc-editor.org/rfc/rfc9559.html#section-4.3
has_ebml_signature() {
  local header=$1 blob_size=$2 size_info size width end offset first marker id_width element_id
  [[ ${header:0:8} == 1a45dfa3 ]] || return 1
  size_info=$(read_ebml_size "$header" 4) || return 1
  read -r size width <<< "$size_info"
  offset=$(( 4 + width ))
  (( size <= blob_size - offset )) || return 1
  end=$(( offset + size ))

  while (( offset < end && offset < ${#header} / 2 )); do
    first=$(( 16#${header:offset*2:2} ))
    (( first != 0 )) || return 1
    id_width=1
    marker=128
    while (( (first & marker) == 0 )); do
      id_width=$(( id_width + 1 ))
      marker=$(( marker >> 1 ))
    done
    (( id_width <= 4 && offset + id_width <= end && offset + id_width <= ${#header} / 2 )) || return 1
    element_id=${header:offset*2:id_width*2}
    offset=$(( offset + id_width ))
    size_info=$(read_ebml_size "$header" "$offset") || return 1
    read -r size width <<< "$size_info"
    offset=$(( offset + width ))
    (( size <= end - offset )) || return 1
    if [[ $element_id == 4282 ]]; then # DocType must occupy a complete EBML element.
      (( offset + size <= ${#header} / 2 )) || return 1
      case ${header:offset*2:size*2} in
        7765626d|6d6174726f736b61) return 0 ;;
        *) return 1 ;;
      esac
    fi
    offset=$(( offset + size ))
  done
  return 1
}

has_media_signature() {
  local header=$1 blob_size=$2

  case "${header:0:8}:${header:16:8}" in
    52494646:57415645|52494658:57415645|52463634:57415645|\
    52494646:41564920|52494646:41564958|52494646:524d4944)
      has_riff_signature "$header" "$blob_size" && return 0 ;;
    464f524d:41494646|464f524d:41494643)
      has_aiff_signature "$header" "$blob_size" && return 0 ;;
  esac

  # A short magic prefix selects a validator. Header fields and lengths must
  # also fit the corresponding format before the scanner reports a finding.
  case "$header" in
    664c6143*) has_flac_signature "$header" "$blob_size" && return 0 ;;
    4f67675300*) has_ogg_signature "$header" "$blob_size" && return 0 ;;
    4d546864*) has_midi_signature "$header" "$blob_size" && return 0 ;;
    2321414d52*) has_amr_signature "$header" "$blob_size" && return 0 ;;
    3026b2758e66cf11a6d900aa0062ce6c*) has_asf_signature "$header" "$blob_size" && return 0 ;;
    464c5601*) has_flv_signature "$header" "$blob_size" && return 0 ;;
    636166660001*) has_caf_signature "$header" "$blob_size" && return 0 ;;
    2e736e64*) has_au_signature "$header" "$blob_size" && return 0 ;;
    000001ba*|000001b3*) has_mpeg_video_signature "$header" && return 0 ;;
    7776706b*) has_wavpack_signature "$header" "$blob_size" && return 0 ;;
    494433*) has_id3_signature "$header" "$blob_size" && return 0 ;;
    41444946*) has_adif_signature "$header" "$blob_size" && return 0 ;;
    46524d38*) has_dsdiff_signature "$header" "$blob_size" && return 0 ;;
    44534420*) has_dsf_signature "$header" "$blob_size" && return 0 ;;
    4d502b*|4d50434b*) has_musepack_signature "$header" "$blob_size" && return 0 ;;
    716f6166*) has_qoa_signature "$header" "$blob_size" && return 0 ;;
    2e7261fd*) has_realaudio_signature "$header" "$blob_size" && return 0 ;;
    2e524d46*) has_realmedia_signature "$header" "$blob_size" && return 0 ;;
    54544131*) has_tta_signature "$header" "$blob_size" && return 0 ;;
    437265617469766520566f6963652046696c651a*) has_voc_signature "$header" "$blob_size" && return 0 ;;
    1a45dfa3*) has_ebml_signature "$header" "$blob_size" && return 0 ;;
    ff*) if has_mpeg_audio_signature "$header" || has_repeated_frames "$header" adts_frame_length 2; then
           return 0
         fi ;;
    56*) has_repeated_frames "$header" loas_frame_length 3 && return 0 ;;
    0b77*) has_repeated_frames "$header" ac3_frame_length 2 && return 0 ;;
    d*) has_gsm_signature "$header" && return 0 ;;
    4d414320*) has_ape_signature "$header" "$blob_size" && return 0 ;;
    465753*|435753*|5a5753*) has_swf_signature "$header" && return 0 ;;
    0a000000*) has_mogg_signature "$header" "$blob_size" && return 0 ;;
  esac

  has_movie_signature "$header" "$blob_size" ||
    has_mxf_signature "$header" ||
    has_transport_signature "$header"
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
