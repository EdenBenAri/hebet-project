# Builds the package the Matrix takes: dist\logistical-issues-user-<version>.zip
#
#   First time:   Matrix home screen (admin) -> add system -> choose the zip.
#   Every update: the system's card -> version update -> choose the new zip.
#                 The Matrix replaces only the pages; the saved data stays.
#
# The version number comes from version.json; it is also written into the
# matrix-version tag of index.html inside the package, so the two always agree.
#
#   powershell -ExecutionPolicy Bypass -File tools\pack.ps1
#   powershell -ExecutionPolicy Bypass -File tools\pack.ps1 -Version 1.1   (also updates version.json)
param([string]$Version = "", [switch]$AllowCatalogMismatch)

$ErrorActionPreference = "Stop"
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$utf8 = New-Object System.Text.UTF8Encoding($false)

# The domains, offices and topics must be the same on both sides, or a manager could be offered
# an office the sender never had (or the other way round). Both config.js files keep them between
# "catalog:begin" and "catalog:end"; this compares them (comments and spacing aside).
# The manager side is optional here: without it next to this folder, nothing is compared.
function Get-Catalog([string]$path) {
  $m = [regex]::Match([System.IO.File]::ReadAllText($path, $utf8), '(?s)//\s*catalog:begin(.*?)//\s*catalog:end')
  if (-not $m.Success) { throw ("no catalog block in " + $path) }
  $lines = $m.Groups[1].Value -split "`r?`n" | Where-Object { $_ -notmatch '^\s*//' }
  return (($lines -join "") -replace '\s+', '')
}
$managerConfig = Join-Path $root "..\logistical-issues-manager\assets\js\config.js"
if (Test-Path -LiteralPath $managerConfig) {
  if ((Get-Catalog (Join-Path $root "assets\js\config.js")) -ne (Get-Catalog $managerConfig)) {
    $msg = "The domains/offices/topics in this config.js differ from logistical-issues-manager\assets\js\config.js. Make the two catalog blocks identical."
    if ($AllowCatalogMismatch) { Write-Warning $msg } else { throw $msg }
  }
}
$versionPath = Join-Path $root "version.json"
$info = [System.IO.File]::ReadAllText($versionPath, $utf8) | ConvertFrom-Json
if ($Version) {
  $info.version = $Version
  [System.IO.File]::WriteAllText($versionPath, ($info | ConvertTo-Json -Compress) + "`n", $utf8)
}
$ver = [string]$info.version
if (-not $ver) { throw "version.json has no version" }

# Only what the system needs at run time goes into the package.
$include = @("index.html", "icon.svg", "version.json", "assets")
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("li-pack-" + [guid]::NewGuid().ToString("n"))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
  foreach ($item in $include) { Copy-Item -LiteralPath (Join-Path $root $item) -Destination $stage -Recurse }
  $index = Join-Path $stage "index.html"
  $html = [System.IO.File]::ReadAllText($index, $utf8)
  $html = [regex]::Replace($html, '(<meta\s+name="matrix-version"\s+content=")[^"]*(")', ('${1}' + $ver + '${2}'))
  [System.IO.File]::WriteAllText($index, $html, $utf8)

  $dist = Join-Path $root "dist"
  if (-not (Test-Path -LiteralPath $dist)) { New-Item -ItemType Directory -Path $dist | Out-Null }
  $zip = Join-Path $dist ("logistical-issues-user-" + $ver + ".zip")
  if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
  # Entries are written one by one with "/" in their paths (the zip standard);
  # Windows PowerShell's CreateFromDirectory would write "\" instead.
  Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
  $archive = [System.IO.Compression.ZipFile]::Open($zip, [System.IO.Compression.ZipArchiveMode]::Create)
  try {
    $base = $stage.TrimEnd('\') + '\'
    foreach ($file in Get-ChildItem -LiteralPath $stage -Recurse -File) {
      $name = $file.FullName.Substring($base.Length).Replace('\', '/')
      [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $name, [System.IO.Compression.CompressionLevel]::Optimal)
    }
  } finally { $archive.Dispose() }
  Write-Host ("Package ready: " + $zip)
} finally {
  Remove-Item -LiteralPath $stage -Recurse -Force
}
