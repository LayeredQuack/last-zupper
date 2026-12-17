#requires -Version 5.1
<#
.SYNOPSIS
Packs a project folder into a labeled ZUP text bundle.
.EXAMPLE
.\zup.ps1 .\bryers-legacy-tactics .\bryers-legacy-tactics.zup.txt
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, Position = 0)][string]$SourceDirectory,
  [Parameter(Mandatory, Position = 1)][string]$OutputFile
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

# Enumerate parent directories first, including hidden files, without following links.
function Get-ZupEntries([string]$Folder, [string]$Prefix) {
  foreach ($item in Get-ChildItem -Force -LiteralPath $Folder) {
    $relative = if ($Prefix) { "$Prefix/$($item.Name)" } else { $item.Name }
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Links are not stored: $relative" }
    Assert-ZupPath $relative
    [pscustomobject]@{ Item = $item; Relative = $relative }
    if ($item.PSIsContainer) { Get-ZupEntries $item.FullName $relative }
  }
}

$source = Get-Item -Force -LiteralPath $SourceDirectory
if ($source -isnot [IO.DirectoryInfo] -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
  throw 'Source must be a directory, not a link.'
}
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)
$parent = [IO.Path]::GetDirectoryName($output)
if (-not [IO.Directory]::Exists($parent)) { throw 'Output parent must already exist.' }
$sourceRoot = $source.FullName.TrimEnd([char[]]@('/', '\')) + [IO.Path]::DirectorySeparatorChar
if ($output.StartsWith($sourceRoot, [StringComparison]::OrdinalIgnoreCase)) {
  throw 'Place the bundle outside the source folder.'
}
if (Test-Path -LiteralPath $output) { throw 'Output already exists.' }
$entries = @(Get-ZupEntries $source.FullName '')
$Names = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
$work = New-ZupWork $parent
try {
  $payload = Join-Path $work 'payload.gz'
  $file = [IO.File]::Open($payload, [IO.FileMode]::CreateNew)
  try {
    $gzip = [IO.Compression.GZipStream]::new($file, [IO.Compression.CompressionLevel]::Optimal, $true)
    try {
      $writer = [IO.StreamWriter]::new($gzip, $Utf8, 8192, $true)
      $writer.NewLine = "`n"
      try {
        $recordBytes = 0L
        foreach ($entry in $entries) {
          $relative = $entry.Relative
          $item = $entry.Item
          if ($item.PSIsContainer) {
            Register-ZupPath $relative 'D'
            $recordBytes += $relative.Length + 3
            if ($recordBytes -gt $MaxTree) { throw 'Project exceeds the 64 MiB record limit.' }
            $writer.WriteLine("D|$relative")
            continue
          }
          if ($item -isnot [IO.FileInfo]) { throw "Special files are not stored: $relative" }
          Register-ZupPath $relative 'F'
          $length = $item.Length
          if ($length -gt $MaxTree) { throw "File too large: $relative" }
          if ($recordBytes + $relative.Length + 6 + 4 * [Math]::Ceiling($length / 3.0) -gt $MaxTree) {
            throw 'Project exceeds the 64 MiB record limit.'
          }
          $data = [Convert]::ToBase64String([IO.File]::ReadAllBytes($item.FullName))
          $recordBytes += $relative.Length + 6 + $data.Length
          if ($recordBytes -gt $MaxTree) { throw 'Project grew beyond the limit during packing.' }
          $mode = 0
          if ($item.PSObject.Properties['UnixMode'] -and $item.UnixMode -cmatch '[xst]') { $mode = 1 }
          $writer.WriteLine("F|$mode|$relative|$data")
        }
        # Some Framework versions emit no gzip member for an unwritten stream.
        # The E record lets an empty source directory round-trip on those versions.
        if ($entries.Count -eq 0) { $writer.WriteLine('E') }
      } finally { $writer.Dispose() }
    } finally { $gzip.Dispose() }
  } finally { $file.Dispose() }

  $text = Join-Path $work 'bundle.txt'
  $base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($payload), [Base64FormattingOptions]::InsertLineBreaks)
  $base64 = $base64.Replace("`r`n", "`n")
  [IO.File]::WriteAllText($text, "ZUP PROJECT BUNDLE v1`nSHA256 $(Get-ZupHash $payload)`n$base64`nEND ZUP`n", $Utf8)
  if ((Get-Item -LiteralPath $text).Length -gt $MaxBundle) { throw 'Bundle exceeds the text limit.' }
  [IO.File]::Move($text, $output)
  Write-Output "Wrote $output"
} finally {
  Remove-Item -LiteralPath $work -Recurse -Force
}
