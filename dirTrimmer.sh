#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <path/to/source-dir> [output-parent-dir]" >&2
  exit 1
fi

INPUT_DIR="$1"

if [ ! -d "$INPUT_DIR" ]; then
  echo "Error: Directory '$INPUT_DIR' not found." >&2
  exit 1
fi

for cmd in mktemp find rm cp du; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: Required command '$cmd' is not installed." >&2
    exit 1
  fi
done

ABS_DIR="$(cd "$INPUT_DIR" && pwd)"
DIR_NAME="$(basename "$ABS_DIR")"
OUT_PARENT="${2:-$(pwd)}"
mkdir -p "$OUT_PARENT"
ABS_OUT_PARENT="$(cd "$OUT_PARENT" && pwd)"

DEST_DIR="${ABS_OUT_PARENT}/${DIR_NAME}_trimmed"

# Guard against placing the output directory inside the source directory
case "$DEST_DIR/" in
  "$ABS_DIR/"*)
    echo "Error: Output directory '$DEST_DIR' cannot be inside source directory '$ABS_DIR'." >&2
    exit 1
    ;;
esac

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

STAGED_DIR="${TMP_DIR}/${DIR_NAME}_trimmed"
cp -a "$ABS_DIR" "$STAGED_DIR"

# 1. Remove high-bulk directories and caches directly from the staged copy
PRUNE_DIRS=(
  ".git"
  "bin"
  "obj"
  "node_modules"
  "dist"
  ".angular"
  ".vs"
  ".idea"
  "__pycache__"
  ".pytest_cache"
)

for dir_name in "${PRUNE_DIRS[@]}"; do
  find "$STAGED_DIR" -type d -name "$dir_name" -prune -exec rm -rf {} +
done

# Remove .aider* files/directories (e.g. .aider, .aider.tags.cache.v4, etc.)
find "$STAGED_DIR" -maxdepth 4 -name ".aider*" -prune -exec rm -rf {} +

# Remove common OS noise files
find "$STAGED_DIR" \( -name ".DS_Store" -o -name "Thumbs.db" \) -type f -delete

# 2. Remove simple non-negated patterns from any .gitignore files
while IFS= read -r -d '' gitignore_file; do
  base_dir="$(dirname "$gitignore_file")"
  while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    line="${raw_line%$'\r'}"
    # Skip empty lines, comments, negations, and complex globs
    [[ -z "$line" || "$line" == '#'* || "$line" == '!'* || "$line" == *'*'* || "$line" == *'?'* || "$line" == *'['* ]] && continue
    clean_pat="${line#./}"
    clean_pat="${clean_pat#/}"
    clean_pat="${clean_pat%/}"
    [ -z "$clean_pat" ] && continue

    target_path="${base_dir}/${clean_pat}"
    if [ -e "$target_path" ]; then
      rm -rf "$target_path"
    fi
  done < "$gitignore_file"
done < <(find "$STAGED_DIR" -name ".gitignore" -type f -print0)

rm -rf "$DEST_DIR"
mv "$STAGED_DIR" "$DEST_DIR"

RAW_BYTES=$(du -sb "$ABS_DIR" 2>/dev/null | cut -f1 || true)
TRIMMED_BYTES=$(du -sb "$DEST_DIR" 2>/dev/null | cut -f1 || true)

echo "Trimmed directory saved to: $DEST_DIR"
if [ -n "$RAW_BYTES" ]; then
  echo "Source size:  ${RAW_BYTES} bytes"
fi
if [ -n "$TRIMMED_BYTES" ]; then
  echo "Trimmed size: ${TRIMMED_BYTES} bytes"
fi