# Builds the one file the Matrix takes as a system's manager side:
#   dist\logistical-issues-manager-<version>.html
#
# The Matrix keeps a manager side as a single HTML file (Data\manager-sides\<id>.html), so the
# stylesheet, the fonts and the scripts are folded into index.html here. Nothing is loaded from
# anywhere else when the page runs.
#
#   First time:  Matrix home screen (admin) -> the system's card -> permissions ->
#                local managers + manager side "file" -> choose this file.
#   Every update: the same place -> "replace file". The saved requests are not touched.
#
# The version number comes from version.json and is written into the matrix-version tag.
#
#   powershell -ExecutionPolicy Bypass -File tools\pack.ps1
#   powershell -ExecutionPolicy Bypass -File tools\pack.ps1 -Version 1.1     (also updates version.json)
param([string]$Version = "", [switch]$AllowCatalogMismatch)

$ErrorActionPreference = "Stop"
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Read-Text([string]$path) { return [System.IO.File]::ReadAllText($path, $utf8) }

# The domains, offices and topics must be the same on both sides, or a manager could be offered
# an office the sender never had (or the other way round). Both config.js files keep them between
# "catalog:begin" and "catalog:end"; this compares them (comments and spacing aside).
function Get-Catalog([string]$path) {
  $m = [regex]::Match((Read-Text $path), '(?s)//\s*catalog:begin(.*?)//\s*catalog:end')
  if (-not $m.Success) { throw ("no catalog block in " + $path) }
  $lines = $m.Groups[1].Value -split "`r?`n" | Where-Object { $_ -notmatch '^\s*//' }
  return (($lines -join "") -replace '\s+', '')
}
$userConfig = Join-Path $root "..\logistical-issues-user\assets\js\config.js"
if (Test-Path -LiteralPath $userConfig) {
  if ((Get-Catalog (Join-Path $root "assets\js\config.js")) -ne (Get-Catalog $userConfig)) {
    $msg = "The domains/offices/topics in this config.js differ from logistical-issues-user\assets\js\config.js. Make the two catalog blocks identical."
    if ($AllowCatalogMismatch) { Write-Warning $msg } else { throw $msg }
  }
} else {
  Write-Warning "logistical-issues-user was not found next to this folder; the catalog was not compared."
}

$versionPath = Join-Path $root "version.json"
$info = (Read-Text $versionPath) | ConvertFrom-Json
if ($Version) {
  $info.version = $Version
  [System.IO.File]::WriteAllText($versionPath, ($info | ConvertTo-Json -Compress) + "`n", $utf8)
}
$ver = [string]$info.version
if (-not $ver) { throw "version.json has no version" }

$html = Read-Text (Join-Path $root "index.html")

# The stylesheet, with its fonts as data addresses.
$cssPath = Join-Path $root "assets\css\app.css"
$css = Read-Text $cssPath
$css = [regex]::Replace($css, 'url\("\.\./fonts/([a-z0-9-]+\.woff2)"\)', {
  param($m)
  $font = Join-Path $root ("assets\fonts\" + $m.Groups[1].Value)
  'url("data:font/woff2;base64,' + [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($font)) + '")'
})
if ($css -match 'url\("\.\./') { throw "a font in app.css was not found" }
$linkPattern = '<link\s+rel="stylesheet"\s+href="assets/css/app\.css">'
if (-not [regex]::IsMatch($html, $linkPattern)) { throw "index.html does not link assets/css/app.css" }
$html = [regex]::Replace($html, $linkPattern, { param($m) "<style>`n" + $css.Trim() + "`n</style>" })

# The pictures (png) as data addresses.
$html = [regex]::Replace($html, 'src="(assets/img/[a-z0-9.-]+\.png)"', {
  param($m)
  $img = Join-Path $root $m.Groups[1].Value.Replace('/', '\')
  'src="data:image/png;base64,' + [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($img)) + '"'
})

# The scripts, in the order index.html lists them.
$scriptPattern = '<script src="(assets/js/[a-z0-9.-]+\.js)"></script>'
$count = 0
$html = [regex]::Replace($html, $scriptPattern, {
  param($m)
  $js = (Read-Text (Join-Path $root $m.Groups[1].Value.Replace('/', '\'))).Trim()
  if ($js -match '(?i)</script') { throw ($m.Groups[1].Value + " contains a closing script tag") }
  $script:count++
  "<script>`n" + $js + "`n</script>"
})
if ($count -eq 0) { throw "no scripts were found in index.html" }
if ($html -match 'src="assets/' -or $html -match 'href="assets/') { throw "index.html still points at a file in assets" }

$html = [regex]::Replace($html, '(<meta\s+name="matrix-version"\s+content=")[^"]*(")', ('${1}' + $ver + '${2}'))

$dist = Join-Path $root "dist"
if (-not (Test-Path -LiteralPath $dist)) { New-Item -ItemType Directory -Path $dist | Out-Null }
$out = Join-Path $dist ("logistical-issues-manager-" + $ver + ".html")
[System.IO.File]::WriteAllText($out, $html, $utf8)
Write-Host ("Manager side ready: " + $out + " (" + [Math]::Round((Get-Item -LiteralPath $out).Length / 1KB) + " KB)")
