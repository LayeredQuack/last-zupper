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

[[ $# == 2 ]] || fail 'Usage: bash zup.sh SOURCE_DIRECTORY OUTPUT.txt'
[[ -d $1 && ! -L ${1%/} ]] || fail 'Source must be a directory, not a symbolic link.'
source_dir=$(cd -P -- "$1" && pwd)
[[ $source_dir != / && -n ${2##*/} ]] || fail 'Choose a project folder and an output filename.'
parent=$(cd -P -- "$(dirname -- "$2")" && pwd) || fail 'Output parent must already exist.'
output=$parent/${2##*/}
case "$output" in "$source_dir"|"$source_dir"/*) fail 'Place the bundle outside the source folder.' ;; esac
[[ ! -e $output && ! -L $output ]] || fail 'Output already exists.'
work=$(mktemp -d "$parent/.zup.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -- "$work/names"

# Record directories before their contents, without following symbolic links.
(cd -- "$source_dir" && find . -mindepth 1 -print0) > "$work/list"
record_bytes=0
while IFS= read -r -d '' found; do
  rel=${found#./}
  full=$source_dir/$rel
  check_path "$rel"
  [[ ! -L $full ]] || fail "Symbolic links are not stored: $rel"
  if [[ -d $full ]]; then
    reserve_path D "$rel"
    ((record_bytes += ${#rel} + 3))
    ((record_bytes <= max_tree)) || fail 'Project exceeds the 64 MiB record limit.'
    printf 'D|%s\n' "$rel"
  elif [[ -f $full ]]; then
    reserve_path F "$rel"
    count=$(bytes "$full")
    ((count <= max_tree)) || fail "File too large: $rel"
    ((record_bytes += ${#rel} + 6 + 4 * ((count + 2) / 3)))
    ((record_bytes <= max_tree)) || fail 'Project exceeds the 64 MiB record limit.'
    mode=0; [[ ! -x $full ]] || mode=1
    printf 'F|%s|%s|' "$mode" "$rel"
    base64 < "$full" | tr -d '\r\n'
    printf '\n'
  else
    fail "Special files are not stored: $rel"
  fi
done < "$work/list" > "$work/tree"
(( $(bytes "$work/tree") <= max_tree )) || fail 'Project grew beyond the limit during packing.'
gzip -n -c < "$work/tree" > "$work/payload.gz"
{
  printf 'ZUP PROJECT BUNDLE v1\nSHA256 %s\n' "$(sha256 "$work/payload.gz")"
  base64 < "$work/payload.gz" | tr -d '\r\n' | fold -w 76
  printf '\nEND ZUP\n'
} > "$work/bundle.txt"
(( $(bytes "$work/bundle.txt") <= max_bundle )) || fail 'Bundle exceeds the text limit.'
# Noclobber prevents replacing a file that appeared during packing.
(set -o noclobber; cat -- "$work/bundle.txt" > "$output") || fail 'Could not create bundle.'
printf 'Wrote %s\n' "$output"
