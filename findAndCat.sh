#!/usr/bin/env bash
# Use `env` to locate `bash` in PATH portably across environments.
set -euo pipefail
# -e: exit immediately if a command fails; -u: error on unset variables; -o pipefail: fail if any command in a pipeline fails.

# Examples:
#   ./findAndCat.sh target_file.ext
#   ./findAndCat.sh '*.ext' -d /path/to/search/root
#   ./findAndCat.sh '*.ext' -D /path/to/search/root
#   ./findAndCat.sh '*.ext' --Directory /path/to/search/root

usage() {
  # Print usage instructions to standard error (>&2), not standard output.
  echo "Usage: $0 <name_or_pattern> [-d|-D|--Directory <root_dir>]" >&2
  # Exit with status 1 to signal invalid usage.
  exit 1
}

if [ "$#" -lt 1 ]; then
  # If fewer than 1 argument was passed to the script, show usage and exit.
  usage
fi

PATTERN=""
# Initialize PATTERN as an empty string to hold the file name or wildcard pattern.
ROOT_DIR="."
# Default search root directory to the current directory (".").
PATTERN_SET=0
# Flag (0 = unset, 1 = set) so an empty string pattern ("") is still recognized as provided.

while [ "$#" -gt 0 ]; do
  # Loop while at least one positional argument remains ($# is the current argument count).
  case "$1" in
    # Inspect the current first argument ($1).
    -d|-D|--Directory)
      # Match any of the three directory flags.
      if [ "$#" -lt 2 ]; then
        # Ensure there is a value after the flag ($2).
        echo "Error: Option '$1' requires a directory argument." >&2
        exit 1
      fi
      ROOT_DIR="$2"
      # Save the provided directory path into ROOT_DIR.
      shift 2
      # Consume both the flag ($1) and its value ($2) so the next argument becomes $1.
      ;;
    -h|--help)
      # Print help/usage and exit when -h or --help is passed.
      usage
      ;;
    -*)
      # Catch any other argument starting with '-' as an unknown option.
      echo "Error: Unknown option '$1'." >&2
      exit 1
      ;;
    *)
      # Handle non-flag positional arguments.
      if [ "$PATTERN_SET" -eq 0 ]; then
        # First positional argument becomes the search pattern.
        PATTERN="$1"
        PATTERN_SET=1
      else
        # A second positional argument is unexpected.
        echo "Error: Unexpected extra argument '$1'." >&2
        exit 1
      fi
      shift
      # Consume this argument ($1) and advance the remaining arguments.
      ;;
  esac
done

if [ "$PATTERN_SET" -eq 0 ] || [ -z "$PATTERN" ]; then
  # Fail if no pattern was supplied or if the supplied pattern is empty.
  usage
fi

if [ ! -d "$ROOT_DIR" ]; then
  # Verify ROOT_DIR exists and is a directory (-d).
  echo "Error: Directory '$ROOT_DIR' does not exist." >&2
  exit 1
fi

ABS_ROOT="$(cd -- "$ROOT_DIR" && pwd)"
# Resolve ROOT_DIR to its canonical/absolute path; `--` stops option parsing if ROOT_DIR starts with '-'.

# Quote the pattern in the caller's shell so globbing like *.ext is passed to find
find "$ABS_ROOT" -type f -name "$PATTERN" -print0 | while IFS= read -r -d '' match; do
  # Find regular files (-type f) matching PATTERN, NUL-delimited (-print0) for safe filenames; read until NUL (-d '').
  if [ -e "$match" ] && [ -f "$match" ]; then
    # Confirm the matched path exists (-e) and is a regular file (-f).
    abs_path="$(cd -- "$(dirname -- "$match")" && pwd)/$(basename -- "$match")"
    # Build the full path by resolving the parent directory and appending the base filename.
    printf "\n=== %s ===\n" "$abs_path"
    # Print a blank line and a header containing the resolved absolute path.
    cat -- "$match"
    # Output the file's contents; `--` ensures filenames starting with '-' are not treated as cat flags.
  fi
done
