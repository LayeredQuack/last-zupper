#requires -Version 5.1
<#
.SYNOPSIS
Copies a project directory and trims build/cache folders, Aider files, OS noise, and simple .gitignore entries into <SourceDirName>_trimmed.
.EXAMPLE
.\dirTrimmer.ps1 .\beyblade-tournament-manager
.\dirTrimmer.ps1 .\beyblade-tournament-manager .\out
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, Position = 0)]
  [string]$SourceDirectory,

  [Parameter(Position = 1)]
  [string]$OutputParentDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $SourceDirectory -PathType Container)) {
  throw "Directory '$SourceDirectory' not found."
}

$sourceItem = Get-Item -LiteralPath $SourceDirectory
$absSource = $sourceItem.FullName.TrimEnd('\', '/')
$dirName = Split-Path -Path $absSource -Leaf
if ([string]::IsNullOrEmpty($dirName)) {
  throw "Invalid source directory '$SourceDirectory'."
}

$outParentRaw = if ($PSBoundParameters.ContainsKey('OutputParentDirectory') -and -not [string]::IsNullOrWhiteSpace($OutputParentDirectory)) {
  $OutputParentDirectory
} else {
  (Get-Location).Path
}

$null = [IO.Directory]::CreateDirectory($outParentRaw)
$absOutParent = (Get-Item -LiteralPath $outParentRaw).FullName.TrimEnd('\', '/')
$destDir = Join-Path -Path $absOutParent -ChildPath "${dirName}_trimmed"

# Guard against placing the output directory inside the source directory
$sep = [IO.Path]::DirectorySeparatorChar
$altSep = [IO.Path]::AltDirectorySeparatorChar
$sourcePrefix = $absSource + $sep
$altSourcePrefix = $absSource + $altSep
if ($destDir.StartsWith($sourcePrefix, [StringComparison]::OrdinalIgnoreCase) -or
    $destDir.StartsWith($altSourcePrefix, [StringComparison]::OrdinalIgnoreCase)) {
  throw "Output directory '$destDir' cannot be inside source directory '$absSource'."
}

$tempRoot = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ('dirtrimmer-' + [Guid]::NewGuid().ToString('N'))
$stagedDir = Join-Path -Path $tempRoot -ChildPath "${dirName}_trimmed"

function Get-DirectoryBytes([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  $sum = 0L
  foreach ($file in Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue) {
    $sum += [long]$file.Length
  }
  return $sum
}

try {
  $null = [IO.Directory]::CreateDirectory($tempRoot)

  # Copy directory tree preserving hidden items without following reparse points
  function Copy-TreeWithoutReparse([string]$Src, [string]$Dst) {
    $null = [IO.Directory]::CreateDirectory($Dst)
    foreach ($entry in Get-ChildItem -LiteralPath $Src -Force) {
      if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        continue
      }
      $target = Join-Path -Path $Dst -ChildPath $entry.Name
      if ($entry.PSIsContainer) {
        Copy-TreeWithoutReparse -Src $entry.FullName -Dst $target
      } else {
        Copy-Item -LiteralPath $entry.FullName -Destination $target -Force
      }
    }
  }

  Copy-TreeWithoutReparse -Src $absSource -Dst $stagedDir

  # 1. Remove high-bulk directories directly
  $pruneDirs = @(
    '.git',
    'bin',
    'obj',
    'node_modules',
    'dist',
    '.angular',
    '.vs',
    '.idea',
    '__pycache__',
    '.pytest_cache'
  )

  foreach ($targetDirName in $pruneDirs) {
    Get-ChildItem -LiteralPath $stagedDir -Recurse -Force -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -eq $targetDirName } |
      Sort-Object { $_.FullName.Length } -Descending |
      ForEach-Object {
        if (Test-Path -LiteralPath $_.FullName) {
          Remove-Item -LiteralPath $_.FullName -Recurse -Force
        }
      }
  }

  # Remove .aider* files/directories (up to depth 4 relative to staged root)
  Get-ChildItem -LiteralPath $stagedDir -Recurse -Force -Depth 4 -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like '.aider*' } |
    Sort-Object { $_.FullName.Length } -Descending |
    ForEach-Object {
      if (Test-Path -LiteralPath $_.FullName) {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force
      }
    }

  # Remove common OS noise files
  Get-ChildItem -LiteralPath $stagedDir -Recurse -Force -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -eq '.DS_Store' -or $_.Name -eq 'Thumbs.db' } |
    ForEach-Object {
      Remove-Item -LiteralPath $_.FullName -Force
    }

  # 2. Remove simple non-negated patterns from any .gitignore files
  Get-ChildItem -LiteralPath $stagedDir -Recurse -Force -File -Filter '.gitignore' -ErrorAction SilentlyContinue |
    ForEach-Object {
      $gitignorePath = $_.FullName
      $baseDir = Split-Path -Path $gitignorePath -Parent
      foreach ($rawLine in [IO.File]::ReadAllLines($gitignorePath)) {
        $line = $rawLine.TrimEnd("`r")
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line.StartsWith('#') -or $line.StartsWith('!')) { continue }
        if ($line.Contains('*') -or $line.Contains('?') -or $line.Contains('[')) { continue }

        $cleanPat = $line
        if ($cleanPat.StartsWith('./')) { $cleanPat = $cleanPat.Substring(2) }
        $cleanPat = $cleanPat.TrimStart('/', '\').TrimEnd('/', '\')
        if ([string]::IsNullOrEmpty($cleanPat)) { continue }

        $relParts = $cleanPat.Split([char[]]@('/', '\'), [StringSplitOptions]::RemoveEmptyEntries)
        $targetPath = $baseDir
        foreach ($part in $relParts) {
          $targetPath = Join-Path -Path $targetPath -ChildPath $part
        }

        if (Test-Path -LiteralPath $targetPath) {
          Remove-Item -LiteralPath $targetPath -Recurse -Force
        }
      }
    }

  if (Test-Path -LiteralPath $destDir) {
    Remove-Item -LiteralPath $destDir -Recurse -Force
  }

  Move-Item -LiteralPath $stagedDir -Destination $destDir

  $rawBytes = Get-DirectoryBytes -Path $absSource
  $trimmedBytes = Get-DirectoryBytes -Path $destDir

  Write-Output "Trimmed directory saved to: $destDir"
  if ($null -ne $rawBytes) {
    Write-Output "Source size:  ${rawBytes} bytes"
  }
  if ($null -ne $trimmedBytes) {
    Write-Output "Trimmed size: ${trimmedBytes} bytes"
  }
} finally {
  if (Test-Path -LiteralPath $tempRoot) {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
