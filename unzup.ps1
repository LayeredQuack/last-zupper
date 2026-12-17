#requires -Version 5.1
<#
.SYNOPSIS
Validates and restores a ZUP text bundle into a new folder.
.EXAMPLE
.\unzup.ps1 .\bryers-legacy-tactics.zup.txt .\bryers-legacy-tactics-restored
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, Position = 0)][string]$InputFile,
  [Parameter(Mandatory, Position = 1)][string]$DestinationDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$MaxTree = 64MB
$MaxBundle = 96MB
$Utf8 = [Text.UTF8Encoding]::new($false, $true)

# ZUP v1 contains portable relative paths only. Reject device names and traversal.
function Assert-ZupPath([string]$Relative) {
  if ($Relative.Length -gt 1024 -or $Relative -cnotmatch '^[\x20-\x7E]+$') {
    throw "Unsupported path: $Relative"
  }
  foreach ($part in $Relative.Split('/')) {
    if ($part.Length -eq 0 -or $part.Length -gt 240 -or $part.StartsWith(' ') -or
        $part.EndsWith(' ') -or $part.EndsWith('.') -or $part -match '[<>:"\\|?*]') {
      throw "Unsupported path: $Relative"
    }
    $stem = ($part -split '\.', 2)[0].TrimEnd([char]' ').ToUpperInvariant()
    if ($stem -cmatch '^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9]|CONIN\$|CONOUT\$)$') {
      throw "Reserved Windows path: $Relative"
    }
  }
}

# Require parent-first entries and reject duplicate or case-conflicting names.
function Register-ZupPath([string]$Relative, [string]$Kind) {
  Assert-ZupPath $Relative
  if ($Names.ContainsKey($Relative)) { throw "Duplicate or case-conflicting path: $Relative" }
  $slash = $Relative.LastIndexOf('/')
  if ($slash -ge 0) {
    $parentKey = $Relative.Substring(0, $slash)
    if (-not $Names.ContainsKey($parentKey) -or $Names[$parentKey] -cne "D|$parentKey") {
      throw "Missing or mismatched directory: $Relative"
    }
  }
  $Names.Add($Relative, "$Kind|$Relative")
}

# Checksum the binary gzip payload, not its text wrapping.
function Get-ZupHash([string]$File) {
  return (Get-FileHash -Algorithm SHA256 -LiteralPath $File).Hash.ToLowerInvariant()
}

# Create a disposable staging folder next to the requested output.
function New-ZupWork([string]$Parent) {
  $folder = Join-Path $Parent ('.zup-' + [Guid]::NewGuid().ToString('N'))
  $null = [IO.Directory]::CreateDirectory($folder)
  return $folder
}

$inputItem = Get-Item -Force -LiteralPath $InputFile
if ($inputItem -isnot [IO.FileInfo] -or ($inputItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
  throw 'Input must be a regular bundle file.'
}
if ($inputItem.Length -gt $MaxBundle) { throw 'Bundle exceeds the 96 MiB text limit.' }
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DestinationDirectory)
$destination = $destination.TrimEnd([char[]]@('/', '\'))
$parent = [IO.Path]::GetDirectoryName($destination)
if (-not $parent -or -not [IO.Directory]::Exists($parent)) { throw 'Destination parent must already exist.' }
if (Test-Path -LiteralPath $destination) { throw 'Destination already exists.' }
$Names = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
$work = New-ZupWork $parent
try {
  # Parse only the documented envelope; no commands are read from the bundle.
  $builder = [Text.StringBuilder]::new()
  $reader = [IO.StreamReader]::new($inputItem.FullName, $Utf8, $false)
  try {
    $header = $reader.ReadLine()
    if ($null -eq $header -or $header.TrimStart([char]0xFEFF) -cne 'ZUP PROJECT BUNDLE v1') {
      throw 'Unrecognized bundle header.'
    }
    $hashLine = $reader.ReadLine()
    if ($hashLine -cmatch '^SHA256 ([0-9a-f]{64})$') {
      $expected = $Matches[1]
    } else { throw 'Invalid SHA-256 header.' }
    $ended = $false
    while ($null -ne ($line = $reader.ReadLine())) {
      if ($line.Length -eq 0) { continue }
      if ($ended) { throw 'Unexpected text after the bundle.' }
      if ($line -ceq 'END ZUP') { $ended = $true; continue }
      if ($line -cnotmatch '^[A-Za-z0-9+/=]+$') { throw 'Invalid payload line.' }
      $null = $builder.Append($line)
    }
    if (-not $ended) { throw 'Missing bundle footer; the text may be truncated.' }
  } finally { $reader.Dispose() }
  $payload = Join-Path $work 'payload.gz'
  [IO.File]::WriteAllBytes($payload, [Convert]::FromBase64String($builder.ToString()))
  $null = $builder.Clear()
  if ((Get-ZupHash $payload) -cne $expected) { throw 'Checksum mismatch; obtain a fresh copy.' }

  # Bound expansion before allocating or restoring any file from the records.
  $records = Join-Path $work 'records'
  $source = [IO.File]::OpenRead($payload)
  try {
    $gzip = [IO.Compression.GZipStream]::new($source, [IO.Compression.CompressionMode]::Decompress, $true)
    try {
      $target = [IO.File]::Open($records, [IO.FileMode]::CreateNew)
      try {
        $buffer = [byte[]]::new(65536)
        while (($count = $gzip.Read($buffer, 0, $buffer.Length)) -gt 0) {
          if ($target.Length + $count -gt $MaxTree) { throw 'Project exceeds the 64 MiB record limit.' }
          $target.Write($buffer, 0, $count)
        }
      } finally { $target.Dispose() }
    } finally { $gzip.Dispose() }
  } finally { $source.Dispose() }

  $tree = Join-Path $work 'tree'
  $null = [IO.Directory]::CreateDirectory($tree)
  $reader = [IO.StreamReader]::new($records, $Utf8, $false)
  try {
    while ($null -ne ($line = $reader.ReadLine())) {
      if ($line -ceq 'E' -and $Names.Count -eq 0 -and $reader.EndOfStream) { break }
      if ($line.StartsWith('D|', [StringComparison]::Ordinal)) {
        $relative = $line.Substring(2)
        Register-ZupPath $relative 'D'
        $folder = Join-Path $tree $relative
        if (Test-Path -LiteralPath $folder) { throw "Directory already exists: $relative" }
        $null = [IO.Directory]::CreateDirectory($folder)
      } elseif ($line.StartsWith('F|', [StringComparison]::Ordinal)) {
        $parts = $line.Split([char[]]@('|'), 4)
        if ($parts.Count -ne 4 -or $parts[1] -cnotmatch '^[01]$' -or $parts[3] -cnotmatch '^[A-Za-z0-9+/]*={0,2}$') {
          throw 'Malformed file record.'
        }
        $relative = $parts[2]
        Register-ZupPath $relative 'F'
        $file = Join-Path $tree $relative
        $data = [Convert]::FromBase64String($parts[3])
        $stream = [IO.File]::Open($file, [IO.FileMode]::CreateNew)
        try { $stream.Write($data, 0, $data.Length) } finally { $stream.Dispose() }
        if ($parts[1] -eq '1' -and [Environment]::OSVersion.Platform -eq [PlatformID]::Unix) {
          & chmod u+x -- $file
          if ($LASTEXITCODE -ne 0) { throw "Could not restore executable flag: $relative" }
        }
      } else { throw 'Unknown or malformed tree record.' }
    }
  } finally { $reader.Dispose() }
  # Move the verified tree into place. Directory.Move will not merge or overwrite.
  [IO.Directory]::Move($tree, $destination)
  Write-Output "Restored $destination"
} finally {
  Remove-Item -LiteralPath $work -Recurse -Force
}
