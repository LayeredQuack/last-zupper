#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <path/to/archive.zip> [output.zip]" >&2
  exit 1
fi

INPUT_ZIP="$1"
if [ ! -f "$INPUT_ZIP" ]; then
  echo "Error: File '$INPUT_ZIP' not found." >&2
  exit 1
fi

for cmd in unzip zip mktemp find rm; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: Required command '$cmd' is not installed." >&2
    exit 1
  fi
done

ABS_INPUT="$(cd "$(dirname "$INPUT_ZIP")" && pwd)/$(basename "$INPUT_ZIP")"
BASE_NAME="$(basename "$ABS_INPUT" .zip)"
OUTPUT_ZIP="${2:-$(pwd)/${BASE_NAME}-trimmed.zip}"

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

unzip -q "$ABS_INPUT" -d "$TMP_DIR"

# 1. Remove high-bulk directories and caches directly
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
  find "$TMP_DIR" -type d -name "$dir_name" -prune -exec rm -rf {} +
done

# Remove .aider* files/directories (e.g. .aider, .aider.tags.cache.v4, etc.)
find "$TMP_DIR" -maxdepth 4 -name ".aider*" -prune -exec rm -rf {} +

# Remove common OS & build noise files
find "$TMP_DIR" \( -name ".DS_Store" -o -name "Thumbs.db" \) -type f -delete

# 2. Also remove simple non-negated patterns from any .gitignore files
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
done < <(find "$TMP_DIR" -name ".gitignore" -type f -print0)

rm -f "$OUTPUT_ZIP"

(
  cd "$TMP_DIR"
  zip -rq -9 "$OUTPUT_ZIP" .
)

ORIG_SIZE=$(stat -c%s "$ABS_INPUT" 2>/dev/null || stat -f%z "$ABS_INPUT")
NEW_SIZE=$(stat -c%s "$OUTPUT_ZIP" 2>/dev/null || stat -f%z "$OUTPUT_ZIP")

echo "Trimmed archive saved to: $OUTPUT_ZIP"
echo "Original size: ${ORIG_SIZE} bytes"
echo "Trimmed size:  ${NEW_SIZE} bytes"