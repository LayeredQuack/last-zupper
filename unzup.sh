#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
unset CDPATH
umask 077

# ZUP v1: a labeled Base64 envelope containing one gzip-compressed project tree.
# Gzip expands to LF-terminated D|path and F|executable|path|base64 records.
max_tree=67108864   # 64 MiB of uncompressed records
max_bundle=100663296  # 96 MiB of text

fail() { printf '%s: %s\n' "${0##*/}" "$*" >&2; exit 1; }

# Reject absolute paths, traversal and names that cannot round-trip on Windows.
check_path() {
  local rel=$1 part upper
  [[ ${#rel} -le 1024 && $rel =~ ^[[:print:]]+$ ]] || fail "Unsupported path: $rel"
  while :; do
    part=${rel%%/*}
    [[ -n $part && ${#part} -le 240 && $part != *'.' && $part != ' '* && $part != *' ' ]] || fail "Unsupported path: $1"
    case "$part" in
      *'<'*|*'>'*|*':'*|*'"'*|*\\*|*'|'*|*'?'*|*'*'*) fail "Unsupported path: $1" ;;
    esac
    upper=$(printf '%s' "${part%%.*}" | tr '[:lower:]' '[:upper:]')
    if [[ $upper =~ ^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9]|CONIN\$|CONOUT\$)\ *$ ]]; then
      fail "Reserved Windows path: $1"
    fi
    [[ $rel == */* ]] || break
    rel=${rel#*/}
  done
}

# Count bytes and hash from stdin so filenames are not interpreted by the tools.
bytes() { wc -c < "$1"; }
sha256() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then
    sum=$(sha256sum < "$1")
  elif command -v shasum >/dev/null 2>&1; then
    sum=$(shasum -a 256 < "$1")
  else
    fail 'Install sha256sum or shasum.'
  fi
  printf '%s\n' "${sum%% *}"
}

# Reserve a case-folded copy of each path so case-only name collisions fail.
reserve_path() {
  local kind=$1 lower
  lower=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  [[ ! -e $work/names/$lower ]] || fail "Duplicate or case-conflicting path: $2"
  if [[ $kind == D ]]; then
    mkdir -- "$work/names/$lower" || fail "Missing parent directory: $2"
  else
    : > "$work/names/$lower" || fail "Missing parent directory: $2"
  fi
}

if printf 'eA==' | base64 -d >/dev/null 2>&1; then
  decode_flag=-d
elif printf 'eA==' | base64 -D >/dev/null 2>&1; then
  decode_flag=-D
else
  fail 'No compatible Base64 decoder found.'
fi

[[ $# == 2 ]] || fail 'Usage: bash unzup.sh INPUT.txt NEW_DIRECTORY'
[[ -f $1 && ! -L $1 ]] || fail 'Input must be a regular bundle file.'
(( $(bytes "$1") <= max_bundle )) || fail 'Bundle exceeds the 96 MiB text limit.'
name=${2%/}; leaf=${name##*/}
[[ -n $leaf && $leaf != . && $leaf != .. ]] || fail 'Choose a new destination folder.'
parent=$(cd -P -- "$(dirname -- "$name")" && pwd) || fail 'Destination parent must already exist.'
destination=$parent/$leaf
[[ ! -e $destination && ! -L $destination ]] || fail 'Destination already exists.'
work=$(mktemp -d "$parent/.unzup.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -- "$work/tree" "$work/names"

# Accept ordinary LF/CRLF transfer and a UTF-8 BOM, but no surrounding prose.
{
  IFS= read -r first || fail 'Missing bundle header.'
  first=${first%$'\r'}; first=${first#$'\xef\xbb\xbf'}
  [[ $first == 'ZUP PROJECT BUNDLE v1' ]] || fail 'Unrecognized bundle header.'
  IFS= read -r header || fail 'Missing SHA-256 header.'
  header=${header%$'\r'}
  [[ $header =~ ^SHA256\ ([0-9a-f]{64})$ ]] || fail 'Invalid SHA-256 header.'
  expected=${BASH_REMATCH[1]}
  ended=0
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    [[ -n $line ]] || continue
    ((ended == 0)) || fail 'Unexpected text after the bundle.'
    if [[ $line == 'END ZUP' ]]; then
      ended=1
    elif [[ $line =~ ^[A-Za-z0-9+/=]+$ ]]; then
      printf '%s' "$line"
    else
      fail 'Invalid payload line.'
    fi
  done > "$work/payload.b64"
  ((ended == 1)) || fail 'Missing bundle footer; the text may be truncated.'
} < "$1"
base64 "$decode_flag" < "$work/payload.b64" > "$work/payload.gz" || fail 'Invalid Base64 payload.'
[[ $(sha256 "$work/payload.gz") == "$expected" ]] || fail 'Checksum mismatch; obtain a fresh copy.'
if ! gzip -dc < "$work/payload.gz" | head -c "$((max_tree + 1))" > "$work/records"; then
  fail 'Damaged compressed data or project exceeds the expansion limit.'
fi
(( $(bytes "$work/records") <= max_tree )) || fail 'Project exceeds the 64 MiB record limit.'

# Restore only ordinary files and directories, inside a fresh staging tree.
record_count=0
while IFS= read -r line || [[ -n $line ]]; do
  ((record_count += 1))
  case "$line" in
    E)
      ((record_count == 1)) || fail 'Unexpected empty-tree marker.'
      if IFS= read -r line || [[ -n $line ]]; then fail 'Unexpected record after empty-tree marker.'; fi
      break
      ;;
    D\|*)
      rel=${line#D|}
      check_path "$rel"
      reserve_path D "$rel"
      mkdir -- "$work/tree/$rel" || fail "Missing or mismatched directory: $rel"
      ;;
    F\|[01]\|*\|*)
      rest=${line#F|}; mode=${rest%%|*}; rest=${rest#*|}
      rel=${rest%%|*}; data=${rest#*|}
      check_path "$rel"
      [[ $data =~ ^[A-Za-z0-9+/]*={0,2}$ ]] || fail "Invalid file data: $rel"
      reserve_path F "$rel"
      (set -o noclobber; printf '%s' "$data" | base64 "$decode_flag" > "$work/tree/$rel") || fail "Could not restore file: $rel"
      [[ $mode != 1 ]] || chmod u+x -- "$work/tree/$rel"
      ;;
    *) fail 'Unknown or malformed tree record.' ;;
  esac
done < "$work/records"

# Publish only after all records and the checksum have been verified.
mkdir -- "$destination" || fail 'Could not create a new destination folder.'
shopt -s nullglob dotglob
items=("$work/tree/"*)
if ((${#items[@]})); then
  mv -n -- "${items[@]}" "$destination/"
  remaining=("$work/tree/"*)
  ((${#remaining[@]} == 0)) || fail 'A destination entry appeared during restore; no files were overwritten.'
fi
printf 'Restored %s\n' "$destination"
