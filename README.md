# Project Trimming & ZUP Bundling Tools

A small collection of Bash and PowerShell utility scripts for stripping build artifacts and caches out of projects, and packing/restoring project trees as portable, text-safe `ZUP v1` bundles.

## Scripts

| Script | Platform | Purpose |
| :--- | :--- | :--- |
| `dirTrimmer.sh` | Bash (Linux/macOS) | Copies a project directory and strips build/cache folders and `.gitignore` matches into `<source>_trimmed` |
| `zipTrimmer.sh` | Bash (Linux/macOS) | Unpacks a `.zip` archive, strips build/cache folders and `.gitignore` matches, and repacks it as `<name>-trimmed.zip` |
| `zup.sh` | Bash (Linux/macOS) | Packs a project directory into a labeled, gzip-compressed Base64 text bundle (`ZUP v1`)[cite: 4] |
| `unzup.sh` | Bash (Linux/macOS) | Verifies and restores a `ZUP v1` bundle into a new directory[cite: 6] |
| `zup.ps1` | PowerShell 5.1+ | Windows/cross-platform PowerShell equivalent of `zup.sh`[cite: 5] |
| `unzup.ps1` | PowerShell 5.1+ | Windows/cross-platform PowerShell equivalent of `unzup.sh`[cite: 7] |

---

## Trimming Scripts

Both `dirTrimmer.sh` and `zipTrimmer.sh` leave your original input untouched by working in a temporary directory (`mktemp -d`). They remove:

* **Common bulk directories:** `.git`, `bin`, `obj`, `node_modules`, `dist`, `.angular`, `.vs`, `.idea`, `__pycache__`, `.pytest_cache`[cite: 2, 3]
* **Aider caches:** `.aider*` files and directories (up to depth 4)[cite: 2, 3]
* **OS noise files:** `.DS_Store`, `Thumbs.db`[cite: 2, 3]
* **Simple `.gitignore` entries:** Literal, non-negated paths without wildcards (`*`, `?`, `[`) found in any `.gitignore` inside the project[cite: 2, 3]

### `dirTrimmer.sh`
```bash
chmod +x dirTrimmer.sh
./dirTrimmer.sh <path/to/source-dir> [output-parent-dir]