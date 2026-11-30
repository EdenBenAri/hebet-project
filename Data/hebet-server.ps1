# Local project server. Reads and writes hebet-data.txt beside this script.
# No internet. The folder may be a local disk or a network share.
$ErrorActionPreference = "Stop"

$root = $PSScriptRoot
if (-not $root) { $root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$root = [System.IO.Path]::GetFullPath($root)
$rootFull = $root.TrimEnd('\') + '\'
$dataFile = [System.IO.Path]::GetFullPath((Join-Path $root "hebet-data.txt"))
$utf8 = New-Object System.Text.UTF8Encoding $false

function ConvertTo-HebetRoot([string]$path) {
  if (-not $path) { return "" }
  return ([System.IO.Path]::GetFullPath($path).TrimEnd('\')).ToLowerInvariant()
}

function Get-InfoJson {
  $exists = Test-Path -LiteralPath $dataFile
  $obj = [ordered]@{
    name = "hebet"
    root = $root
    dataFile = $dataFile
    exists = [bool]$exists
    pid = $PID
  }
  return ($obj | ConvertTo-Json -Compress)
}

function Read-HttpText([string]$url) {
  $req = [System.Net.HttpWebRequest]::Create($url)
  $req.Method = "GET"
  $req.Timeout = 800
  $req.ReadWriteTimeout = 800
  $res = $req.GetResponse()
  try {
    $mark = $res.Headers["X-Hebet-Project"]
    $reader = New-Object System.IO.StreamReader($res.GetResponseStream(), $utf8)
    $text = $reader.ReadToEnd()
    $reader.Close()
    return @{ Mark = $mark; Text = $text; Status = [int]$res.StatusCode }
  } finally {
    $res.Close()
  }
}

function Get-ChromePath {
  $candidates = @(
    "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
    "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
    "$env:LocalAppData\Google\Chrome\Application\chrome.exe"
  )
  foreach ($path in $candidates) {
    if ($path -and (Test-Path -LiteralPath $path)) { return $path }
  }
  foreach ($key in @(
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe",
    "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe"
  )) {
    try {
      $found = (Get-ItemProperty -LiteralPath $key -ErrorAction Stop)."(default)"
      if ($found -and (Test-Path -LiteralPath $found)) { return [string]$found }
    } catch {}
  }
  return ""
}

function Open-Browser([string]$url) {
  # Always start on the systems home screen. It is named explicitly so it opens
  # even when an older server (that serves the app at the root) is still running.
  if ($url.EndsWith("/") -and (Test-Path -LiteralPath (Join-Path $root "portal.html") -PathType Leaf)) {
    $url = $url + "portal.html"
  }
  $chrome = Get-ChromePath
  if ($chrome) {
    Start-Process -FilePath $chrome -ArgumentList $url
    return
  }
  Start-Process $url
}

$wantedRoot = ConvertTo-HebetRoot $root
foreach ($candidate in @(18765, 18766, 18767)) {
  $base = "http://127.0.0.1:$candidate/"
  try {
    $info = Read-HttpText ($base + "api/info")
    if ($info.Mark -ne "1" -or -not $info.Text) { continue }
    $parsed = $info.Text | ConvertFrom-Json
    $other = ""
    if ($parsed.root) { $other = ConvertTo-HebetRoot ([string]$parsed.root) }
    if ($other -and $other -eq $wantedRoot) {
      Open-Browser $base
      exit 0
    }
  } catch {}
}

function Add-ShareTrust {
  if (-not $root.StartsWith("\\")) { return }
  $hostName = $root.Substring(2).Split('\')[0]
  if (-not $hostName) { return }
  $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap\Domains\$hostName"
  try {
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
    New-ItemProperty -Path $key -Name "*" -Value 1 -PropertyType DWord -Force | Out-Null
  } catch {}
}

Add-ShareTrust

$listener = $null
$prefix = ""
$port = 0
foreach ($candidate in @(18765, 18766, 18767)) {
  $tryPrefix = "http://127.0.0.1:$candidate/"
  $tryListener = New-Object System.Net.HttpListener
  $tryListener.Prefixes.Add($tryPrefix)
  try {
    $tryListener.Start()
    $listener = $tryListener
    $prefix = $tryPrefix
    $port = $candidate
    break
  } catch {
    try { $tryListener.Close() } catch {}
  }
}

if (-not $listener) {
  Write-Host "לא נמצאה כתובת מקומית פנויה לשמירת הקובץ."
  exit 1
}

try { $Host.UI.RawUI.WindowTitle = "מטריקס - שמירת הפרויקט" } catch {}
Write-Host "השמירה פועלת מקומית, בלי אינטרנט."
Write-Host "השאירו את החלון הזה פתוח כל זמן העבודה."
Write-Host "קובץ הנתונים:"
Write-Host $dataFile
if (Test-Path -LiteralPath $dataFile) { Write-Host "הקובץ נמצא." }
else { Write-Host "הקובץ עדיין לא קיים. הוא ייווצר בשמירה הראשונה, והקובץ הקיים לא יידרס." }
Write-Host $prefix
if ($env:HEBET_NO_BROWSER -ne "1") { Open-Browser $prefix }

# Only this server's own pages may read its replies. Other websites open in the
# same browser are not allowed to read the data (soldiers' details and the
# systems' data) or to save into it.
function Add-HebetHeaders([System.Net.HttpListenerResponse]$res) {
  $res.Headers["X-Hebet-Project"] = "1"
  $res.Headers["Access-Control-Allow-Origin"] = "http://127.0.0.1:$port"
  $res.Headers["Access-Control-Allow-Methods"] = "GET, PUT, POST, DELETE, OPTIONS"
  $res.Headers["Access-Control-Allow-Headers"] = "Content-Type, X-Hebet-Root, X-System-Name, X-System-Subtitle, X-File-Name, X-Admin-Token, X-Base-Revision, X-Matrix-Conflict"
  $res.Headers["Access-Control-Expose-Headers"] = "X-Hebet-Project"
  $res.Headers["Vary"] = "Origin"
  $res.Headers["Cache-Control"] = "no-store"
}

function Send-Bytes([System.Net.HttpListenerResponse]$res, [int]$status, [string]$type, [byte[]]$bytes) {
  Add-HebetHeaders $res
  $res.StatusCode = $status
  if ($type) { $res.ContentType = $type }
  if (-not $bytes) { $bytes = New-Object byte[] 0 }
  $res.ContentLength64 = $bytes.LongLength
  if ($bytes.LongLength -gt 0) { $res.OutputStream.Write($bytes, 0, $bytes.Length) }
  $res.OutputStream.Close()
}

function Send-Text([System.Net.HttpListenerResponse]$res, [int]$status, [string]$type, [string]$text) {
  Send-Bytes $res $status $type $utf8.GetBytes([string]$text)
}

function Get-ContentType([string]$path) {
  switch ([System.IO.Path]::GetExtension($path).ToLowerInvariant()) {
    ".html" { return "text/html; charset=utf-8" }
    ".txt" { return "text/plain; charset=utf-8" }
    ".json" { return "application/json; charset=utf-8" }
    ".png" { return "image/png" }
    ".gif" { return "image/gif" }
    ".jpg" { return "image/jpeg" }
    ".jpeg" { return "image/jpeg" }
    ".webp" { return "image/webp" }
    ".woff2" { return "font/woff2" }
    ".svg" { return "image/svg+xml" }
    ".ico" { return "image/x-icon" }
    ".css" { return "text/css; charset=utf-8" }
    ".htm" { return "text/html; charset=utf-8" }
    ".js" { return "text/javascript; charset=utf-8" }
    ".mjs" { return "text/javascript; charset=utf-8" }
    ".map" { return "application/json; charset=utf-8" }
    ".csv" { return "text/csv; charset=utf-8" }
    ".xml" { return "application/xml; charset=utf-8" }
    ".woff" { return "font/woff" }
    ".ttf" { return "font/ttf" }
    ".otf" { return "font/otf" }
    ".pdf" { return "application/pdf" }
    ".mp4" { return "video/mp4" }
    ".webm" { return "video/webm" }
    ".mp3" { return "audio/mpeg" }
    ".wasm" { return "application/wasm" }
    default { return "" }
  }
}

function Read-HebetData {
  if (-not (Test-Path -LiteralPath $dataFile)) { return '{"version":1,"fresh":true}' }
  for ($i = 0; $i -lt 8; $i++) {
    try {
      $text = [System.IO.File]::ReadAllText($dataFile, $utf8)
      if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
      if (-not $text.Trim()) { return '{"version":1,"fresh":true}' }
      return $text
    } catch {
      Start-Sleep -Milliseconds 80
    }
  }
  throw "read failed"
}

function Write-Log([string]$msg) {
  try {
    $line = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + " " + $msg + "`r`n"
    [System.IO.File]::AppendAllText((Join-Path $root "hebet-server.log"), $line, $utf8)
  } catch {}
}

function Test-HebetJson([string]$text) {
  $trim = $text.Trim()
  if ($trim.Length -lt 2 -or -not $trim.StartsWith("{") -or -not $trim.EndsWith("}")) { return $false }
  return ($trim.Contains('"soldiers"') -or $trim.Contains('"units"') -or $trim.Contains('"fresh"') -or $trim.Contains('"version"'))
}

$backupDir = Join-Path $root "backups"
$dailyDir = Join-Path $backupDir "daily"
$backupKeep = 60
$dailyKeep = 120
$script:lastBackup = [DateTime]::MinValue
$indexFile = Join-Path $root "index.html"
$script:indexStamp = [DateTime]::MinValue
$script:indexVersion = ""

function Get-DataVersion([string]$text) {
  $m = [regex]::Match($text, '"version"\s*:\s*(\d+)')
  if ($m.Success) { return [int]$m.Groups[1].Value }
  return 1
}

function Get-AppVersionOf([string]$text) {
  $m = [regex]::Match($text, '"appVersion"\s*:\s*"([^"]*)"')
  if ($m.Success) { return $m.Groups[1].Value }
  return ""
}

# Every soldier record carries a personalId key, so this counts soldiers cheaply.
function Get-SoldierCount([string]$text) {
  return ([regex]::Matches($text, '"personalId"\s*:')).Count
}

# APP_VERSION of the index.html that is installed on disk right now (cached by file time).
function Get-InstalledAppVersion {
  try {
    $stamp = (Get-Item -LiteralPath $indexFile).LastWriteTimeUtc
    if ($stamp -ne $script:indexStamp) {
      $html = [System.IO.File]::ReadAllText($indexFile, $utf8)
      $m = [regex]::Match($html, 'var APP_VERSION = "([^"]+)"')
      $script:indexVersion = ""
      if ($m.Success) { $script:indexVersion = $m.Groups[1].Value }
      $script:indexStamp = $stamp
    }
  } catch {}
  return $script:indexVersion
}

# Copies the current data file into backups\ before it is overwritten.
# Runs on the first save of every server session, then at most once an hour,
# and always (force) when soldiers are removed or the data version changes.
# One copy per day is also kept in backups\daily for $dailyKeep days.
function Backup-HebetData([string]$reason, [bool]$force) {
  if (-not (Test-Path -LiteralPath $dataFile)) { return }
  $now = Get-Date
  try {
    if (-not (Test-Path -LiteralPath $dailyDir)) { New-Item -ItemType Directory -Path $dailyDir -Force | Out-Null }
    $daily = Join-Path $dailyDir ("hebet-data-" + $now.ToString("yyyyMMdd") + ".txt")
    if (-not (Test-Path -LiteralPath $daily)) {
      [System.IO.File]::Copy($dataFile, $daily, $false)
      $oldDaily = Get-ChildItem -LiteralPath $dailyDir -Filter "hebet-data-*.txt" | Sort-Object Name -Descending | Select-Object -Skip $dailyKeep
      foreach ($f in $oldDaily) { try { Remove-Item -LiteralPath $f.FullName -Force } catch {} }
    }
  } catch {
    Write-Log ("daily backup failed: " + $_.Exception.Message)
  }
  if (-not $force -and ($now - $script:lastBackup).TotalMinutes -lt 60) { return }
  try {
    $name = "hebet-data-" + $now.ToString("yyyyMMdd-HHmmss-fff") + "-" + $reason + ".txt"
    [System.IO.File]::Copy($dataFile, (Join-Path $backupDir $name), $true)
    $script:lastBackup = $now
    $old = Get-ChildItem -LiteralPath $backupDir -Filter "hebet-data-*.txt" | Sort-Object LastWriteTime -Descending | Select-Object -Skip $backupKeep
    foreach ($f in $old) { try { Remove-Item -LiteralPath $f.FullName -Force } catch {} }
  } catch {
    Write-Log ("backup failed: " + $_.Exception.Message)
    # Soldiers being removed or a migration: do not overwrite without a backup.
    if ($force) { throw "backup failed" }
  }
}

function Write-HebetData([string]$text) {
  if (Test-Path -LiteralPath $dataFile) {
    try { (Get-Item -LiteralPath $dataFile -Force).IsReadOnly = $false } catch {}
  }
  $tmp = $dataFile + ".tmp"
  $bytes = $utf8.GetBytes($text)
  $out = [System.IO.File]::Open($tmp, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
  try {
    $out.Write($bytes, 0, $bytes.Length)
    $out.Flush()
  } finally {
    $out.Close()
  }
  $ok = $false
  $reason = "save failed"
  for ($i = 0; $i -lt 12; $i++) {
    try {
      [System.IO.File]::Copy($tmp, $dataFile, $true)
      $ok = $true
      break
    } catch {
      $reason = $_.Exception.Message
      Start-Sleep -Milliseconds 150
    }
  }
  try { [System.IO.File]::Delete($tmp) } catch {}
  if (-not $ok) { throw $reason }
}

function Read-RequestText([System.Net.HttpListenerRequest]$req) {
  $max = 80MB
  $len = $req.ContentLength64
  if ($len -gt $max) { throw "too large" }
  $ms = New-Object System.IO.MemoryStream
  $buf = New-Object byte[] 65536
  $total = 0
  while ($true) {
    $n = $req.InputStream.Read($buf, 0, $buf.Length)
    if ($n -le 0) { break }
    $total += $n
    if ($total -gt $max) { throw "too large" }
    $ms.Write($buf, 0, $n)
    if ($len -gt 0 -and $total -ge $len) { break }
  }
  # A request cut off on the way (the page was closed mid-save) is never used.
  if ($len -gt 0 -and $total -lt $len) { throw "incomplete" }
  return $utf8.GetString($ms.ToArray())
}

# ---- Systems added from the home screen -------------------------------------
# Each system lives in its own folder: systems\<id>\meta.json + systems\<id>\files\...
# One folder per system (no shared list file), so a version update only adds
# folders and never erases systems a client added on their own machine.
$systemsDir = Join-Path $root "systems"
$systemMax = 150MB

function Read-RequestBytes([System.Net.HttpListenerRequest]$req, [long]$max) {
  $len = $req.ContentLength64
  if ($len -gt $max) { throw "too large" }
  $ms = New-Object System.IO.MemoryStream
  $buf = New-Object byte[] 65536
  $total = 0L
  while ($true) {
    $n = $req.InputStream.Read($buf, 0, $buf.Length)
    if ($n -le 0) { break }
    $total += $n
    if ($total -gt $max) { throw "too large" }
    $ms.Write($buf, 0, $n)
    if ($len -gt 0 -and $total -ge $len) { break }
  }
  if ($len -gt 0 -and $total -lt $len) { throw "incomplete" }
  return ,$ms.ToArray()
}

# Changes to systems are accepted only from this server's own pages, never
# from another website open in the same browser.
function Test-OwnPage([System.Net.HttpListenerRequest]$req) {
  $site = $req.Headers["Sec-Fetch-Site"]
  if ($site -and $site -ne "same-origin") { return $false }
  $origin = $req.Headers["Origin"]
  if (-not $origin) { return $true }
  return ($origin -eq "http://127.0.0.1:$port" -or $origin -eq "http://localhost:$port")
}

function Get-HeaderText([System.Net.HttpListenerRequest]$req, [string]$name) {
  $raw = $req.Headers[$name]
  if (-not $raw) { return "" }
  try { return ([System.Uri]::UnescapeDataString($raw)).Trim() } catch { return "" }
}

function Test-SystemId([string]$id) { return ($id -match '^(sys-[a-z0-9-]{4,60}|builtin-[a-z0-9-]{2,30})$') }

function Get-SystemsJson {
  $items = @()
  if (Test-Path -LiteralPath $systemsDir) {
    foreach ($dir in (Get-ChildItem -LiteralPath $systemsDir -Directory | Sort-Object Name)) {
      $metaPath = Join-Path $dir.FullName "meta.json"
      if (-not (Test-Path -LiteralPath $metaPath)) { continue }
      try {
        $text = [System.IO.File]::ReadAllText($metaPath, $utf8)
        if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
        $null = $text | ConvertFrom-Json
        $items += $text.Trim()
      } catch {}
    }
  }
  return "[" + ($items -join ",") + "]"
}

function Save-SystemMeta([string]$dir, $meta) {
  $json = $meta | ConvertTo-Json -Compress
  [System.IO.File]::WriteAllText((Join-Path $dir "meta.json"), $json, $utf8)
}

# Extracts a ZIP into $target, refusing entries that would land outside it.
function Expand-SystemZip([byte[]]$bytes, [string]$target) {
  Add-Type -AssemblyName System.IO.Compression
  $targetFull = [System.IO.Path]::GetFullPath($target).TrimEnd('\') + '\'
  $ms = New-Object System.IO.MemoryStream(,$bytes)
  $zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Read)
  try {
    foreach ($entry in $zip.Entries) {
      $name = $entry.FullName.Replace('/', '\')
      if (-not $entry.Name) { continue }
      $dest = [System.IO.Path]::GetFullPath((Join-Path $target $name))
      if (-not $dest.StartsWith($targetFull, [System.StringComparison]::OrdinalIgnoreCase)) { throw "bad-zip" }
      $leaf = $entry.Name.ToLowerInvariant()
      if ($leaf -like "hebet-data*" -or $leaf -eq "thumbs.db" -or $leaf -eq "desktop.ini") { continue }
      $destDir = Split-Path -Parent $dest
      if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
      $in = $entry.Open()
      $out = [System.IO.File]::Open($dest, [System.IO.FileMode]::Create)
      try { $in.CopyTo($out) } finally { $out.Close(); $in.Close() }
    }
  } finally {
    $zip.Dispose()
    $ms.Dispose()
  }
}

# The shallowest index.html, or the only page at the shallowest level that has pages.
function Find-SystemEntry([string]$filesDir) {
  $base = [System.IO.Path]::GetFullPath($filesDir).TrimEnd('\') + '\'
  $pages = @(Get-ChildItem -LiteralPath $filesDir -Recurse -File | Where-Object { $_.Extension -match '^\.html?$' } | ForEach-Object {
    $rel = $_.FullName.Substring($base.Length)
    [pscustomobject]@{ Rel = $rel; Depth = ($rel.Split('\').Length); Name = $_.Name.ToLowerInvariant() }
  })
  if ($pages.Count -eq 0) { return "" }
  $index = @($pages | Where-Object { $_.Name -eq "index.html" -or $_.Name -eq "index.htm" } | Sort-Object Depth, Rel)
  if ($index.Count -gt 0) { return $index[0].Rel }
  $top = ($pages | Measure-Object -Property Depth -Minimum).Minimum
  $level = @($pages | Where-Object { $_.Depth -eq $top } | Sort-Object Rel)
  if ($level.Count -eq 1) { return $level[0].Rel }
  return ""
}

function Find-SystemIcon([string]$filesDir) {
  $base = [System.IO.Path]::GetFullPath($filesDir).TrimEnd('\') + '\'
  $found = @(Get-ChildItem -LiteralPath $filesDir -Recurse -File | Where-Object {
    $_.Name -match '^(icon|logo)\.(png|svg|jpe?g|webp|gif)$'
  } | Sort-Object { $_.FullName.Split('\').Length }, FullName)
  if ($found.Count -eq 0) { return "" }
  return $found[0].FullName.Substring($base.Length)
}

function Add-System([System.Net.HttpListenerRequest]$req) {
  $title = Get-HeaderText $req "X-System-Name"
  $subtitle = Get-HeaderText $req "X-System-Subtitle"
  $fileName = Get-HeaderText $req "X-File-Name"
  if (-not $title) { return @{ Status = 400; Text = "missing-name" } }
  if ($title.Length -gt 60) { $title = $title.Substring(0, 60) }
  if ($subtitle.Length -gt 90) { $subtitle = $subtitle.Substring(0, 90) }
  $ext = [System.IO.Path]::GetExtension($fileName).ToLowerInvariant()
  if ($ext -ne ".zip" -and $ext -ne ".html" -and $ext -ne ".htm") { return @{ Status = 400; Text = "bad-type" } }

  $bytes = Read-RequestBytes $req $systemMax
  if ($bytes.Length -eq 0) { return @{ Status = 400; Text = "empty-file" } }

  $id = "sys-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + "-" + ([guid]::NewGuid().ToString("n").Substring(0, 6))
  $dir = Join-Path $systemsDir $id
  $files = Join-Path $dir "files"
  New-Item -ItemType Directory -Path $files -Force | Out-Null
  try {
    if ($ext -eq ".zip") {
      try { Expand-SystemZip $bytes $files } catch { throw "bad-zip" }
    } else {
      [System.IO.File]::WriteAllBytes((Join-Path $files "index.html"), $bytes)
    }
    $entry = Find-SystemEntry $files
    if (-not $entry) { throw "no-entry" }
    $icon = Find-SystemIcon $files
    $meta = [ordered]@{
      id = $id
      title = $title
      subtitle = $subtitle
      entry = "files/" + $entry.Replace('\', '/')
      icon = $(if ($icon) { "files/" + $icon.Replace('\', '/') } else { "" })
      added = (Get-Date).ToString("s")
    }
    Save-SystemMeta $dir $meta
    # A new system starts with its own empty data in the folder, so nothing that
    # this browser kept for other pages is taken over by it.
    try { New-EmptySystemStore $id } catch { Write-Log ("system data not created: " + $id + " " + $_.Exception.Message) }
    Write-Log ("system added: " + $id + " " + $title)
    return @{ Status = 200; Text = ($meta | ConvertTo-Json -Compress) }
  } catch {
    $reason = [string]$_.Exception.Message
    try { Remove-Item -LiteralPath $dir -Recurse -Force } catch {}
    if ($reason -eq "bad-zip" -or $reason -eq "no-entry") { return @{ Status = 400; Text = $reason } }
    throw
  }
}

function Set-SystemIcon([System.Net.HttpListenerRequest]$req, [string]$id) {
  $dir = Join-Path $systemsDir $id
  $metaPath = Join-Path $dir "meta.json"
  if (-not (Test-Path -LiteralPath $metaPath)) { return @{ Status = 404; Text = "missing" } }
  $ext = [System.IO.Path]::GetExtension((Get-HeaderText $req "X-File-Name")).ToLowerInvariant()
  if ($ext -notin @(".png", ".svg", ".jpg", ".jpeg", ".webp", ".gif")) { return @{ Status = 400; Text = "bad-type" } }
  $bytes = Read-RequestBytes $req 5MB
  if ($bytes.Length -eq 0) { return @{ Status = 400; Text = "empty-file" } }
  Get-ChildItem -LiteralPath $dir -File -Filter "card-icon.*" | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }
  [System.IO.File]::WriteAllBytes((Join-Path $dir ("card-icon" + $ext)), $bytes)
  $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  $meta.icon = "card-icon" + $ext
  Save-SystemMeta $dir $meta
  return @{ Status = 200; Text = ($meta | ConvertTo-Json -Compress) }
}

# Edits a card: name, description and (for added systems) the system's files.
# Built-in systems (id "builtin-<name>") keep only the card's look here; the
# folder is created on the first edit, and removing it restores the defaults.
function Update-System([System.Net.HttpListenerRequest]$req, [string]$id) {
  $dir = Join-Path $systemsDir $id
  $metaPath = Join-Path $dir "meta.json"
  $isBuiltin = $id.StartsWith("builtin-")
  $title = Get-HeaderText $req "X-System-Name"
  $subtitle = Get-HeaderText $req "X-System-Subtitle"
  $fileName = Get-HeaderText $req "X-File-Name"
  if (-not $title) { return @{ Status = 400; Text = "missing-name" } }
  if ($title.Length -gt 60) { $title = $title.Substring(0, 60) }
  if ($subtitle.Length -gt 90) { $subtitle = $subtitle.Substring(0, 90) }

  if (Test-Path -LiteralPath $metaPath) {
    $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  } elseif ($isBuiltin) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $meta = [pscustomobject][ordered]@{ id = $id; builtin = $id.Substring(8); title = ""; subtitle = ""; icon = ""; added = (Get-Date).ToString("s") }
  } else {
    return @{ Status = 404; Text = "missing" }
  }

  if ($fileName -and -not $isBuiltin) {
    $ext = [System.IO.Path]::GetExtension($fileName).ToLowerInvariant()
    if ($ext -ne ".zip" -and $ext -ne ".html" -and $ext -ne ".htm") { return @{ Status = 400; Text = "bad-type" } }
    $bytes = Read-RequestBytes $req $systemMax
    if ($bytes.Length -eq 0) { return @{ Status = 400; Text = "empty-file" } }
    $files = Join-Path $dir "files"
    $fresh = Join-Path $dir "files-new"
    if (Test-Path -LiteralPath $fresh) { Remove-Item -LiteralPath $fresh -Recurse -Force }
    New-Item -ItemType Directory -Path $fresh -Force | Out-Null
    try {
      if ($ext -eq ".zip") {
        try { Expand-SystemZip $bytes $fresh } catch { throw "bad-zip" }
      } else {
        [System.IO.File]::WriteAllBytes((Join-Path $fresh "index.html"), $bytes)
      }
      $entry = Find-SystemEntry $fresh
      if (-not $entry) { throw "no-entry" }
    } catch {
      $reason = [string]$_.Exception.Message
      try { Remove-Item -LiteralPath $fresh -Recurse -Force } catch {}
      if ($reason -eq "bad-zip" -or $reason -eq "no-entry") { return @{ Status = 400; Text = $reason } }
      throw
    }
    # The previous version is kept in backups\replaced-systems.
    if (Test-Path -LiteralPath $files) {
      $bin = Join-Path $backupDir "replaced-systems"
      if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
      Move-Item -LiteralPath $files -Destination (Join-Path $bin ($id + "-" + (Get-Date).ToString("yyyyMMdd-HHmmss")))
    }
    Rename-Item -LiteralPath $fresh -NewName "files"
    $meta.entry = "files/" + $entry.Replace('\', '/')
    if (-not ([string]$meta.icon).StartsWith("card-icon")) {
      $icon = Find-SystemIcon $files
      $meta.icon = $(if ($icon) { "files/" + $icon.Replace('\', '/') } else { "" })
    }
    Write-Log ("system files replaced: " + $id)
  }

  $meta.title = $title
  $meta.subtitle = $subtitle
  Save-SystemMeta $dir $meta
  return @{ Status = 200; Text = ($meta | ConvertTo-Json -Compress) }
}

# Drops a picture chosen for the card; the card goes back to the system's own icon.
function Reset-SystemIcon([string]$id) {
  $dir = Join-Path $systemsDir $id
  $metaPath = Join-Path $dir "meta.json"
  if (-not (Test-Path -LiteralPath $metaPath)) { return @{ Status = 404; Text = "missing" } }
  Get-ChildItem -LiteralPath $dir -File -Filter "card-icon.*" | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }
  $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  $icon = ""
  $files = Join-Path $dir "files"
  if (Test-Path -LiteralPath $files) { $icon = Find-SystemIcon $files }
  $meta.icon = $(if ($icon) { "files/" + $icon.Replace('\', '/') } else { "" })
  Save-SystemMeta $dir $meta
  return @{ Status = 200; Text = ($meta | ConvertTo-Json -Compress) }
}

# Removal is a move into backups\removed-systems, so it can be undone by hand.
# The system's data (system-data\<id>) stays where it is: putting the folder back
# brings the system back with its data.
function Remove-System([string]$id) {
  $dir = Join-Path $systemsDir $id
  if (-not (Test-Path -LiteralPath (Join-Path $dir "meta.json"))) { return @{ Status = 404; Text = "missing" } }
  $bin = Join-Path $backupDir "removed-systems"
  if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
  Move-Item -LiteralPath $dir -Destination (Join-Path $bin ($id + "-" + (Get-Date).ToString("yyyyMMdd-HHmmss")))
  Write-Log ("system removed: " + $id)
  return @{ Status = 204; Text = "" }
}

# ---- Data of added systems ---------------------------------------------------
# Added systems are web pages, and most keep their data in the browser's
# localStorage, which belongs to one browser on one computer. Every page of an
# added system is sent with matrix-storage.js at its top: a stand-in for
# localStorage that saves through the API below into
#   system-data\<id>\hebet-data-storage.json
# so the data is in the project folder - shared by everyone who opens it, backed
# up, and kept by version updates.
# The file name starts with "hebet-data" on purpose: packing and updating
# already treat every such file as customer data that is never shipped or overwritten.
# The file starts with {"format":"matrix-storage","revision":N, - the server only
# reads that start and never has to parse the data itself.
$systemDataDir = Join-Path $root "system-data"
$storeName = "hebet-data-storage.json"
$storeMax = 60MB
$storeKeep = 60
$storeDailyKeep = 120
$storeHeader = '^\{"format":"matrix-storage","revision":(\d+),'
$script:storeLastBackup = @{}

function Test-AddedSystemId([string]$id) { return ($id -cmatch '^sys-[a-z0-9-]{4,60}$') }

function Get-StorePath([string]$id) { return (Join-Path (Join-Path $systemDataDir $id) $storeName) }

# The version before the last save, kept beside the file by every save.
function Get-StorePreviousPath([string]$id) { return (Join-Path (Join-Path $systemDataDir $id) "hebet-data-storage-previous.json") }

function Get-StoreBackupDir([string]$id) { return (Join-Path (Join-Path $backupDir "system-data") $id) }

function Test-StoreText([string]$text) {
  if (-not $text) { return $false }
  $t = $text.TrimEnd()
  return ([regex]::IsMatch($t, $storeHeader) -and $t.EndsWith("}"))
}

function Get-StoreRevisionOf([string]$text) {
  return [int64]([regex]::Match($text, $storeHeader).Groups[1].Value)
}

# Reads a file that another computer may be writing at this moment.
# Returns $null when the file does not exist.
function Read-SharedText([string]$path) {
  for ($i = 0; $i -lt 8; $i++) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
      $text = [System.IO.File]::ReadAllText($path, $utf8)
      if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
      return $text
    } catch [System.IO.FileNotFoundException] {
      return $null
    } catch {
      Start-Sleep -Milliseconds 80
    }
  }
  throw "read failed"
}

# Writes the whole file or nothing: the text goes to a temporary file first and
# then replaces the old file in one step. With $previous, the replaced version is
# kept under that name (a rename, no extra copying).
function Write-FileSafely([string]$path, [string]$text, [string]$previous = "") {
  $tmp = $path + ".tmp"
  $bytes = $utf8.GetBytes($text)
  $out = [System.IO.File]::Open($tmp, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
  try {
    $out.Write($bytes, 0, $bytes.Length)
    $out.Flush($true)
  } finally {
    $out.Close()
  }
  $reason = "save failed"
  try {
    for ($i = 0; $i -lt 12; $i++) {
      try {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
          try { (Get-Item -LiteralPath $path -Force).IsReadOnly = $false } catch {}
          try {
            # [NullString]::Value: a plain $null would reach .NET as "" (no backup file wanted).
            $keep = [NullString]::Value
            if ($previous) { $keep = $previous }
            [System.IO.File]::Replace($tmp, $path, $keep)
          } catch [System.PlatformNotSupportedException] {
            [System.IO.File]::Copy($tmp, $path, $true)
          } catch [System.IO.IOException] {
            # Some network drives do not support replacing a file: copy over it instead.
            [System.IO.File]::Copy($tmp, $path, $true)
          }
        } else {
          [System.IO.File]::Move($tmp, $path)
        }
        return
      } catch {
        $reason = $_.Exception.Message
        Start-Sleep -Milliseconds 150
      }
    }
    throw $reason
  } finally {
    try { if (Test-Path -LiteralPath $tmp) { [System.IO.File]::Delete($tmp) } } catch {}
  }
}

# Keeps the newest $keep files of a pattern in a folder.
function Limit-Files([string]$dir, [string]$filter, [int]$keep) {
  try {
    Get-ChildItem -LiteralPath $dir -Filter $filter -File | Sort-Object Name -Descending | Select-Object -Skip $keep | ForEach-Object {
      try { Remove-Item -LiteralPath $_.FullName -Force } catch {}
    }
  } catch {}
}

# Copies the current file into backups\system-data\<id> before it is replaced:
# on the first save of each server run, then at most once an hour, and always
# when the data shrinks a lot or a change clashed with someone else's.
# One copy per day is also kept in the "daily" folder.
function Backup-SystemStore([string]$id, [string]$path, [string]$reason) {
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
  $dir = Get-StoreBackupDir $id
  $now = Get-Date
  try {
    $daily = Join-Path $dir "daily"
    if (-not (Test-Path -LiteralPath $daily)) { New-Item -ItemType Directory -Path $daily -Force | Out-Null }
    $dayFile = Join-Path $daily ("storage-" + $now.ToString("yyyyMMdd") + ".json")
    if (-not (Test-Path -LiteralPath $dayFile)) {
      [System.IO.File]::Copy($path, $dayFile, $false)
      Limit-Files $daily "storage-*.json" $storeDailyKeep
    }
  } catch {
    Write-Log ("system data daily backup failed: " + $id + " " + $_.Exception.Message)
  }
  $last = [DateTime]::MinValue
  if ($script:storeLastBackup.ContainsKey($id)) { $last = $script:storeLastBackup[$id] }
  if (-not $reason -and ($now - $last).TotalMinutes -lt 60) { return }
  try {
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tag = $reason
    if (-not $tag) { $tag = "auto" }
    [System.IO.File]::Copy($path, (Join-Path $dir ("storage-" + $now.ToString("yyyyMMdd-HHmmss-fff") + "-" + $tag + ".json")), $true)
    $script:storeLastBackup[$id] = $now
    Limit-Files $dir "storage-*.json" $storeKeep
  } catch {
    Write-Log ("system data backup failed: " + $id + " " + $_.Exception.Message)
    # A big removal or a clash is never saved without a copy of what it replaces.
    if ($reason) { throw "backup failed" }
  }
}

# A damaged file (for example cut off by a power failure) is set aside and the
# newest good backup takes its place.
function Restore-SystemStore([string]$id, [string]$path) {
  $dir = Get-StoreBackupDir $id
  $candidates = @()
  $previous = Get-StorePreviousPath $id
  if (Test-Path -LiteralPath $previous -PathType Leaf) { $candidates += Get-Item -LiteralPath $previous }
  if (Test-Path -LiteralPath $dir) {
    $candidates += @(Get-ChildItem -LiteralPath $dir -Filter "storage-*.json" -File -Recurse | Sort-Object LastWriteTimeUtc -Descending)
  }
  if ($candidates.Count -eq 0) { return $null }
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  foreach ($file in $candidates) {
    try {
      $text = Read-SharedText $file.FullName
      if (-not (Test-StoreText $text)) { continue }
      $damaged = Join-Path $dir ("damaged-" + (Get-Date).ToString("yyyyMMdd-HHmmss-fff") + ".json")
      try { [System.IO.File]::Copy($path, $damaged, $true) } catch {}
      Write-FileSafely $path $text.Trim()
      Write-Log ("system data restored from backup: " + $id + " " + $file.Name)
      return @{ State = "ok"; Revision = (Get-StoreRevisionOf $text); Text = $text.Trim(); Recovered = $file.LastWriteTime.ToString("dd/MM/yyyy HH:mm") }
    } catch {
      continue
    }
  }
  return $null
}

# A system can come with data to start from: systems\<id>\initial-data.json, in
# the same format as the data file. It is used only while the system has no data
# of its own in this folder (the first time it is opened), so it ships with
# updates but never replaces anything a client saved.
function Start-FromInitialData([string]$id, [string]$path) {
  $seed = Join-Path (Join-Path $systemsDir $id) "initial-data.json"
  if (-not (Test-Path -LiteralPath $seed -PathType Leaf)) { return $null }
  try {
    $text = Read-SharedText $seed
    if (-not (Test-StoreText $text) -or $text.IndexOf("<") -ge 0) { Write-Log ("initial data not valid: " + $id); return $null }
    $text = [regex]::Replace($text.Trim(), $storeHeader, '{"format":"matrix-storage","revision":1,')
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (Test-Path -LiteralPath $path) { return $null }
    Write-FileSafely $path $text
    Write-Log ("system data started from initial data: " + $id)
    return @{ State = "ok"; Revision = 1; Text = $text }
  } catch {
    Write-Log ("initial data failed: " + $id + " " + $_.Exception.Message)
    return $null
  }
}

# The saved data of a system: State "ok" (Text, Revision), "missing" (never saved) or "error".
function Read-SystemStore([string]$id) {
  $path = Get-StorePath $id
  $text = $null
  try { $text = Read-SharedText $path } catch { return @{ State = "error"; Reason = "read"; Revision = -1; Text = "" } }
  if ($null -eq $text) {
    $seeded = Start-FromInitialData $id $path
    if ($seeded) { return $seeded }
    return @{ State = "missing"; Revision = 0; Text = "" }
  }
  if (Test-StoreText $text) { return @{ State = "ok"; Revision = (Get-StoreRevisionOf $text); Text = $text.Trim() } }
  $restored = $null
  try { $restored = Restore-SystemStore $id $path } catch {}
  if ($restored) { return $restored }
  Write-Log ("system data damaged and no good backup: " + $id)
  return @{ State = "error"; Reason = "corrupt"; Revision = -1; Text = "" }
}

# Only the start of the file is read, so checking for changes stays cheap.
function Get-SystemStoreRevision([string]$id) {
  $path = Get-StorePath $id
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @{ State = "missing"; Revision = 0 } }
  try {
    $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
      $buf = New-Object byte[] 160
      $n = $fs.Read($buf, 0, $buf.Length)
    } finally { $fs.Close() }
    $head = $utf8.GetString($buf, 0, $n).TrimStart([char]0xFEFF)
    $m = [regex]::Match($head, $storeHeader)
    if ($m.Success) { return @{ State = "ok"; Revision = [int64]$m.Groups[1].Value } }
  } catch {}
  $full = Read-SystemStore $id
  return @{ State = $full.State; Revision = $full.Revision }
}

function New-EmptySystemStore([string]$id) {
  $dir = Join-Path $systemDataDir $id
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $path = Join-Path $dir $storeName
  if (Test-Path -LiteralPath $path) { return }
  Write-FileSafely $path ('{"format":"matrix-storage","revision":0,"saved":"' + (Get-Date).ToString("s") + '","keys":{}}')
}

function Save-SystemStore([string]$id, [string]$text, [int64]$baseRevision, [bool]$clash) {
  $text = $text.Trim()
  if (-not (Test-StoreText $text) -or $text.IndexOf("<") -ge 0) { return @{ Status = 400; Text = '{"reason":"invalid"}' } }
  $current = Read-SystemStore $id
  if ($current.State -eq "error") { return @{ Status = 409; Text = '{"reason":"corrupt"}' } }
  if ($current.Revision -ne $baseRevision) {
    return @{ Status = 409; Text = ('{"reason":"stale","revision":' + $current.Revision + '}') }
  }
  $next = $current.Revision + 1
  $text = [regex]::Replace($text, $storeHeader, ('{"format":"matrix-storage","revision":' + $next + ','))
  $path = Get-StorePath $id
  $dir = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  if ($current.State -eq "ok") {
    $reason = ""
    if ($clash) { $reason = "clash" }
    elseif (($current.Text.Length - $text.Length) -gt 512 -and $text.Length -lt ($current.Text.Length * 0.8)) { $reason = "shrink" }
    Backup-SystemStore $id $path $reason
  }
  Write-FileSafely $path $text (Get-StorePreviousPath $id)
  return @{ Status = 200; Text = ('{"revision":' + $next + '}') }
}

# Changes a page could not save (for example both this page and someone else
# changed the same data). They are kept as a file and never applied by themselves.
function Save-SystemRescue([string]$id, [string]$text) {
  $text = $text.Trim()
  if (-not $text.StartsWith("{")) { return @{ Status = 400; Text = '{"reason":"invalid"}' } }
  $dir = Get-StoreBackupDir $id
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $name = "unsaved-" + (Get-Date).ToString("yyyyMMdd-HHmmss-fff") + ".json"
  Write-FileSafely (Join-Path $dir $name) $text
  Limit-Files $dir "unsaved-*.json" 60
  Write-Log ("system data change kept as backup (not applied): " + $id + " " + $name)
  return @{ Status = 200; Text = '{"ok":true}' }
}

function Invoke-StorageApi([System.Net.HttpListenerRequest]$req, [string]$id, [string]$rest) {
  if (-not (Test-AddedSystemId $id)) { return @{ Status = 404; Text = '{"reason":"missing"}' } }
  $method = $req.HttpMethod
  if ($rest -eq "" -and $method -eq "GET") {
    $store = Read-SystemStore $id
    if ($store.State -eq "ok") { return @{ Status = 200; Text = $store.Text } }
    if ($store.State -eq "missing") { return @{ Status = 404; Text = '{"reason":"no-data"}' } }
    return @{ Status = 500; Text = ('{"reason":"' + $store.Reason + '"}') }
  }
  if ($rest -eq "/revision" -and $method -eq "GET") {
    $info = Get-SystemStoreRevision $id
    return @{ Status = 200; Text = ('{"state":"' + $info.State + '","revision":' + $info.Revision + '}') }
  }
  # Saving is for this server's own pages only, never another website in the same browser.
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = '{"reason":"forbidden"}' } }
  if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $systemsDir $id) "meta.json"))) { return @{ Status = 404; Text = '{"reason":"missing"}' } }
  if ($rest -eq "" -and $method -eq "PUT") {
    $baseRevision = 0L
    if (-not [int64]::TryParse([string]$req.Headers["X-Base-Revision"], [ref]$baseRevision)) { return @{ Status = 400; Text = '{"reason":"no-revision"}' } }
    $bytes = Read-RequestBytes $req $storeMax
    return (Save-SystemStore $id ($utf8.GetString($bytes)) $baseRevision ($req.Headers["X-Matrix-Conflict"] -eq "1"))
  }
  if ($rest -eq "/rescue" -and $method -eq "POST") {
    $bytes = Read-RequestBytes $req $storeMax
    return (Save-SystemRescue $id ($utf8.GetString($bytes)))
  }
  return $null
}

# What a system page needs before its own scripts run: the saved data and the
# keys the system keeps per browser (<meta name="matrix-local-keys" content="a,b,c*">).
function Get-StorageBoot([string]$id, [string]$html) {
  $store = Read-SystemStore $id
  $local = @()
  $m = [regex]::Match($html, '<meta\s+name\s*=\s*["'']matrix-local-keys["'']\s+content\s*=\s*["'']([^"'']*)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if ($m.Success) { $local = @($m.Groups[1].Value.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
  $cfg = [ordered]@{ system = $id; state = $store.State; revision = $store.Revision; local = $local }
  if ($store.Reason) { $cfg.reason = $store.Reason }
  if ($store.Recovered) { $cfg.recovered = $store.Recovered }
  $json = ConvertTo-Json -InputObject $cfg -Compress
  $data = "null"
  if ($store.State -eq "ok") { $data = $store.Text }
  $json = $json.Substring(0, $json.Length - 1) + ',"store":' + $data + '}'
  # "<" never appears in JSON outside a string, and inside a string < means the same,
  # so nothing in the data can end the script element early.
  $json = $json.Replace("<", ("\" + "u003c"))
  return '<script>window.__MATRIX_STORAGE__=' + $json + ';</script><script src="/matrix-storage.js"></script>'
}

# Puts $snippet right after <head>, before any script of the page.
function Add-ToPageHead([string]$html, [string]$snippet) {
  $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
  foreach ($pattern in @('<head(\s[^>]*)?>', '<html(\s[^>]*)?>', '<!doctype[^>]*>')) {
    $m = [regex]::Match($html, $pattern, $opt)
    if ($m.Success) { return $html.Insert($m.Index + $m.Length, $snippet) }
  }
  return $snippet + $html
}

# ---- Admin mode for the home screen -------------------------------------------
# Viewing the home screen is open to everyone ("client"). Adding, editing and
# removing systems needs the admin password. Only a salted PBKDF2 hash is kept,
# in admin.json beside this script; it ships with updates, so the admin
# password set in the project works at every client.
$adminFile = Join-Path $root "admin.json"
$script:adminTokens = @{}
$adminHours = 8

function Get-AdminConfig {
  if (-not (Test-Path -LiteralPath $adminFile)) { return $null }
  try {
    $cfg = [System.IO.File]::ReadAllText($adminFile, $utf8) | ConvertFrom-Json
    if ($cfg.salt -and $cfg.hash -and $cfg.iterations) { return $cfg }
  } catch {}
  return $null
}

function Get-PasswordHash([string]$password, [byte[]]$salt, [int]$iterations) {
  $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($password, $salt, $iterations)
  try { return [Convert]::ToBase64String($kdf.GetBytes(32)) } finally { $kdf.Dispose() }
}

function Save-AdminPassword([string]$password) {
  $salt = New-Object byte[] 16
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  $rng.GetBytes($salt)
  $rng.Dispose()
  $iterations = 120000
  $cfg = [ordered]@{
    salt = [Convert]::ToBase64String($salt)
    iterations = $iterations
    hash = (Get-PasswordHash $password $salt $iterations)
    changed = (Get-Date).ToString("s")
  }
  [System.IO.File]::WriteAllText($adminFile, ($cfg | ConvertTo-Json -Compress), $utf8)
}

function Test-AdminPassword([string]$password) {
  $cfg = Get-AdminConfig
  if (-not $cfg -or -not $password) { return $false }
  $hash = Get-PasswordHash $password ([Convert]::FromBase64String($cfg.salt)) ([int]$cfg.iterations)
  return ($hash -eq $cfg.hash)
}

function New-AdminToken {
  $bytes = New-Object byte[] 24
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  $rng.GetBytes($bytes)
  $rng.Dispose()
  $token = ([BitConverter]::ToString($bytes)).Replace("-", "").ToLowerInvariant()
  $script:adminTokens[$token] = (Get-Date).AddHours($adminHours)
  return $token
}

function Test-AdminRequest([System.Net.HttpListenerRequest]$req) {
  $token = $req.Headers["X-Admin-Token"]
  if (-not $token -or -not $script:adminTokens.ContainsKey($token)) { return $false }
  if ($script:adminTokens[$token] -lt (Get-Date)) { $script:adminTokens.Remove($token); return $false }
  return $true
}

function Read-JsonBody([System.Net.HttpListenerRequest]$req) {
  try { return ((Read-RequestText $req) | ConvertFrom-Json) } catch { return $null }
}

function Get-JsonText($obj) { return ($obj | ConvertTo-Json -Compress) }

function Invoke-AdminApi([System.Net.HttpListenerRequest]$req, [string]$action) {
  $configured = [bool](Get-AdminConfig)
  if ($action -eq "status" -and $req.HttpMethod -eq "GET") {
    return @{ Status = 200; Text = (Get-JsonText ([ordered]@{ configured = $configured; admin = (Test-AdminRequest $req) })) }
  }
  if ($req.HttpMethod -ne "POST") { return $null }
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
  $body = Read-JsonBody $req
  switch ($action) {
    "setup" {
      # Only the very first password can be set without logging in.
      if ($configured) { return @{ Status = 409; Text = "already-set" } }
      $pw = [string]$body.password
      if ($pw.Length -lt 4) { return @{ Status = 400; Text = "short-password" } }
      Save-AdminPassword $pw
      Write-Log "admin password set"
      return @{ Status = 200; Text = (Get-JsonText @{ token = (New-AdminToken) }) }
    }
    "login" {
      if (-not $configured) { return @{ Status = 409; Text = "not-set" } }
      if (-not (Test-AdminPassword ([string]$body.password))) {
        Start-Sleep -Milliseconds 600
        Write-Log "admin login failed"
        return @{ Status = 401; Text = "wrong-password" }
      }
      return @{ Status = 200; Text = (Get-JsonText @{ token = (New-AdminToken) }) }
    }
    "logout" {
      $token = $req.Headers["X-Admin-Token"]
      if ($token) { $script:adminTokens.Remove($token) }
      return @{ Status = 204; Text = "" }
    }
    "password" {
      if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
      if (-not (Test-AdminPassword ([string]$body.current))) {
        Start-Sleep -Milliseconds 600
        return @{ Status = 401; Text = "wrong-password" }
      }
      $pw = [string]$body.password
      if ($pw.Length -lt 4) { return @{ Status = 400; Text = "short-password" } }
      Save-AdminPassword $pw
      # Every other open admin session has to log in again with the new password.
      $mine = $req.Headers["X-Admin-Token"]
      foreach ($t in @($script:adminTokens.Keys)) { if ($t -ne $mine) { $script:adminTokens.Remove($t) } }
      Write-Log "admin password changed"
      return @{ Status = 204; Text = "" }
    }
  }
  return $null
}

# ---- Home screen slider and flash messages ("מבזקון") -----------------------
# Data\hero\hero.json holds the slide order and the messages; the images sit
# beside it. Viewing is open to all; changes need admin mode.
$heroDir = Join-Path $root "hero"
$heroFile = Join-Path $heroDir "hero.json"

function Get-Hero {
  $hero = $null
  if (Test-Path -LiteralPath $heroFile) {
    try { $hero = [System.IO.File]::ReadAllText($heroFile, $utf8) | ConvertFrom-Json } catch {}
  }
  if (-not $hero) { $hero = [pscustomobject]@{ slides = @(); flash = @() } }
  if (-not ($hero.PSObject.Properties.Name -contains "slides")) { $hero | Add-Member -NotePropertyName slides -NotePropertyValue @() }
  if (-not ($hero.PSObject.Properties.Name -contains "flash")) { $hero | Add-Member -NotePropertyName flash -NotePropertyValue @() }
  $hero.slides = @($hero.slides | Where-Object { $_ -and $_.id -and $_.file })
  $hero.flash = @($hero.flash | Where-Object { $_ -and $_.text })
  return $hero
}

function Save-Hero($hero) {
  if (-not (Test-Path -LiteralPath $heroDir)) { New-Item -ItemType Directory -Path $heroDir -Force | Out-Null }
  $out = [ordered]@{ slides = @($hero.slides); flash = @($hero.flash) }
  [System.IO.File]::WriteAllText($heroFile, (ConvertTo-Json -InputObject $out -Depth 6 -Compress), $utf8)
}

function Get-HeroJson($hero) {
  return (ConvertTo-Json -InputObject ([ordered]@{ slides = @($hero.slides); flash = @($hero.flash) }) -Depth 6 -Compress)
}

function New-ShortId([string]$prefix) {
  return $prefix + (Get-Date).ToString("yyyyMMddHHmmss") + "-" + ([guid]::NewGuid().ToString("n").Substring(0, 6))
}

function Invoke-HeroApi([System.Net.HttpListenerRequest]$req, [string]$rest) {
  $method = $req.HttpMethod
  if ($rest -eq "" -and $method -eq "GET") { return @{ Status = 200; Text = (Get-HeroJson (Get-Hero)) } }
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
  if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
  $hero = Get-Hero

  if ($rest -eq "/slides" -and $method -eq "POST") {
    $ext = [System.IO.Path]::GetExtension((Get-HeaderText $req "X-File-Name")).ToLowerInvariant()
    if ($ext -notin @(".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg")) { return @{ Status = 400; Text = "bad-type" } }
    $bytes = Read-RequestBytes $req 20MB
    if ($bytes.Length -eq 0) { return @{ Status = 400; Text = "empty-file" } }
    if ($hero.slides.Count -ge 30) { return @{ Status = 400; Text = "too-many" } }
    if (-not (Test-Path -LiteralPath $heroDir)) { New-Item -ItemType Directory -Path $heroDir -Force | Out-Null }
    $id = New-ShortId "slide-"
    $file = $id + $ext
    [System.IO.File]::WriteAllBytes((Join-Path $heroDir $file), $bytes)
    $hero.slides = @($hero.slides) + @([pscustomobject][ordered]@{ id = $id; file = $file; added = (Get-Date).ToString("s") })
    Save-Hero $hero
    return @{ Status = 200; Text = (Get-HeroJson $hero) }
  }

  if ($rest -eq "/order" -and $method -eq "PUT") {
    $body = Read-JsonBody $req
    $wanted = @($body.ids | ForEach-Object { [string]$_ })
    $byId = @{}
    foreach ($s in $hero.slides) { $byId[[string]$s.id] = $s }
    $ordered = @()
    foreach ($sid in $wanted) { if ($byId.ContainsKey($sid)) { $ordered += $byId[$sid]; $byId.Remove($sid) } }
    foreach ($s in $hero.slides) { if ($byId.ContainsKey([string]$s.id)) { $ordered += $s } }
    $hero.slides = $ordered
    Save-Hero $hero
    return @{ Status = 200; Text = (Get-HeroJson $hero) }
  }

  $m = [regex]::Match($rest, '^/slides/(slide-[0-9]{14}-[a-f0-9]{6})$')
  if ($m.Success -and $method -eq "DELETE") {
    $sid = $m.Groups[1].Value
    $slide = @($hero.slides | Where-Object { $_.id -eq $sid })[0]
    if (-not $slide) { return @{ Status = 404; Text = "missing" } }
    # The image moves to backups\removed-hero, so it can be put back by hand.
    $src = Join-Path $heroDir ([System.IO.Path]::GetFileName([string]$slide.file))
    if (Test-Path -LiteralPath $src) {
      $bin = Join-Path $backupDir "removed-hero"
      if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
      Move-Item -LiteralPath $src -Destination (Join-Path $bin ([System.IO.Path]::GetFileName($src))) -Force
    }
    $hero.slides = @($hero.slides | Where-Object { $_.id -ne $sid })
    Save-Hero $hero
    return @{ Status = 200; Text = (Get-HeroJson $hero) }
  }

  if ($rest -eq "/flash" -and $method -eq "PUT") {
    $body = Read-JsonBody $req
    if (-not $body) { return @{ Status = 400; Text = "invalid" } }
    $items = @()
    foreach ($it in @($body.items | Select-Object -First 20)) {
      $text = ([string]$it.text).Trim()
      if (-not $text) { continue }
      if ($text.Length -gt 300) { $text = $text.Substring(0, 300) }
      $date = [string]$it.date
      $parsed = [DateTime]::MinValue
      if (-not [DateTime]::TryParse($date, [ref]$parsed)) { $date = (Get-Date).ToString("s") }
      $fid = [string]$it.id
      if ($fid -notmatch '^flash-[0-9]{14}-[a-f0-9]{6}$') { $fid = New-ShortId "flash-" }
      $items += [pscustomobject][ordered]@{ id = $fid; text = $text; date = $date }
    }
    $hero.flash = $items
    Save-Hero $hero
    return @{ Status = 200; Text = (Get-HeroJson $hero) }
  }
  return $null
}

# ---- Unit events calendar ("יומן אירועים") ------------------------------------
# Data\events\events.json holds every event. Viewing is open to all; changes
# need admin mode. Before each change the file is copied to backups\events.
$eventsDir = Join-Path $root "events"
$eventsFile = Join-Path $eventsDir "events.json"
$eventKinds = @("birthday", "meeting", "training", "ceremony", "holiday", "other")

function Get-EventList {
  if (-not (Test-Path -LiteralPath $eventsFile)) { return @() }
  try {
    $data = [System.IO.File]::ReadAllText($eventsFile, $utf8) | ConvertFrom-Json
    return @($data.events | Where-Object { $_ -and $_.id -and $_.date -and $_.title })
  } catch { return @() }
}

function Get-EventsJson($list) {
  # PowerShell turns an empty returned list into $null; drop it so the reply is [] and not [null].
  return (ConvertTo-Json -InputObject ([ordered]@{ events = @($list | Where-Object { $_ }) }) -Depth 5 -Compress)
}

function Save-EventList($list) {
  if (-not (Test-Path -LiteralPath $eventsDir)) { New-Item -ItemType Directory -Path $eventsDir -Force | Out-Null }
  if (Test-Path -LiteralPath $eventsFile) {
    try {
      $bin = Join-Path $backupDir "events"
      if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
      [System.IO.File]::Copy($eventsFile, (Join-Path $bin ("events-" + (Get-Date).ToString("yyyyMMdd-HHmmss-fff") + ".json")), $true)
      Get-ChildItem -LiteralPath $bin -Filter "events-*.json" | Sort-Object Name -Descending | Select-Object -Skip 60 | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }
    } catch { Write-Log ("events backup failed: " + $_.Exception.Message) }
  }
  [System.IO.File]::WriteAllText($eventsFile, (Get-EventsJson @($list | Where-Object { $_ })), $utf8)
}

function Limit-Text($value, [int]$max) {
  $text = ([string]$value).Trim()
  if ($text.Length -gt $max) { $text = $text.Substring(0, $max) }
  return $text
}

# Checks and cleans one event sent by the page. Returns $null when it is not valid.
function ConvertTo-CleanEvent($body, [string]$id, [string]$added) {
  if (-not $body) { return $null }
  $title = Limit-Text $body.title 80
  $date = [string]$body.date
  $time = [string]$body.time
  if (-not $title) { return $null }
  $parsed = [DateTime]::MinValue
  if ($date -notmatch '^\d{4}-\d{2}-\d{2}$' -or -not [DateTime]::TryParseExact($date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) { return $null }
  if ($time -and $time -notmatch '^([01]\d|2[0-3]):[0-5]\d$') { return $null }
  $kind = [string]$body.kind
  if ($eventKinds -notcontains $kind) { $kind = "other" }
  return [pscustomobject][ordered]@{
    id = $id
    title = $title
    date = $date
    time = $time
    place = (Limit-Text $body.place 80)
    note = (Limit-Text $body.note 300)
    kind = $kind
    yearly = [bool]$body.yearly
    added = $added
  }
}

function Invoke-EventsApi([System.Net.HttpListenerRequest]$req, [string]$rest) {
  $method = $req.HttpMethod
  if ($rest -eq "" -and $method -eq "GET") { return @{ Status = 200; Text = (Get-EventsJson (Get-EventList)) } }
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
  if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
  $list = @(Get-EventList)

  if ($rest -eq "" -and $method -eq "POST") {
    if ($list.Count -ge 3000) { return @{ Status = 400; Text = "too-many" } }
    $ev = ConvertTo-CleanEvent (Read-JsonBody $req) (New-ShortId "event-") ((Get-Date).ToString("s"))
    if (-not $ev) { return @{ Status = 400; Text = "invalid-event" } }
    $list = @($list) + @($ev)
    Save-EventList $list
    return @{ Status = 200; Text = (Get-EventsJson $list) }
  }

  $m = [regex]::Match($rest, '^/(event-[0-9]{14}-[a-f0-9]{6})$')
  if (-not $m.Success) { return $null }
  $eid = $m.Groups[1].Value
  $old = @($list | Where-Object { $_.id -eq $eid })[0]
  if (-not $old) { return @{ Status = 404; Text = "missing" } }

  if ($method -eq "PUT") {
    $ev = ConvertTo-CleanEvent (Read-JsonBody $req) $eid ([string]$old.added)
    if (-not $ev) { return @{ Status = 400; Text = "invalid-event" } }
    $list = @($list | ForEach-Object { if ($_.id -eq $eid) { $ev } else { $_ } })
    Save-EventList $list
    return @{ Status = 200; Text = (Get-EventsJson $list) }
  }
  if ($method -eq "DELETE") {
    $list = @($list | Where-Object { $_.id -ne $eid })
    Save-EventList $list
    Write-Log ("event removed: " + $eid + " " + $old.title)
    return @{ Status = 200; Text = (Get-EventsJson $list) }
  }
  return $null
}

# ---- Footer links: shortcuts to folders on this computer (or web pages) --------
# A browser page cannot open a local folder by itself, so the page asks this
# server, which opens it in Explorer. Only saved links can be opened (the page
# sends a link id, never a path), and only folders: a file path is refused so a
# link can never run a program.
$linksFile = Join-Path $root "footer-links.json"

function Get-LinkList {
  if (-not (Test-Path -LiteralPath $linksFile)) { return @() }
  try {
    $data = [System.IO.File]::ReadAllText($linksFile, $utf8) | ConvertFrom-Json
    return @($data.links | Where-Object { $_ -and $_.id -and $_.label -and $_.target })
  } catch { return @() }
}

function Get-LinksJson($list) {
  return (ConvertTo-Json -InputObject ([ordered]@{ links = @($list | Where-Object { $_ }) }) -Depth 4 -Compress)
}

function Test-LinkTarget([string]$target) {
  if ($target -match '^https?://[^\s]+$') { return $true }
  if ($target -match '^[A-Za-z]:\\' -or $target -match '^\\\\[^\\]+\\[^\\]+') {
    return ($target.IndexOfAny([System.IO.Path]::GetInvalidPathChars()) -lt 0)
  }
  return $false
}

# Windows only lets the program the user is working in bring a window to the
# front, and this server runs in the background. So after Explorer opens, the
# server finds that folder's window and brings it forward itself.
$script:focusTypeReady = $false
function Initialize-FocusType {
  if ($script:focusTypeReady) { return }
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HebetFocus {
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  public static bool Focus(IntPtr h) {
    if (h == IntPtr.Zero) return false;
    ShowWindow(h, IsIconic(h) ? 9 : 5); // SW_RESTORE : SW_SHOW
    if (GetForegroundWindow() == h) return true;
    uint me = GetCurrentThreadId();
    uint fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero);
    uint target = GetWindowThreadProcessId(h, IntPtr.Zero);
    bool a1 = fg != 0 && fg != me && AttachThreadInput(me, fg, true);
    bool a2 = target != 0 && target != me && AttachThreadInput(me, target, true);
    BringWindowToTop(h);
    SetForegroundWindow(h);
    if (a2) AttachThreadInput(me, target, false);
    if (a1) AttachThreadInput(me, fg, false);
    if (GetForegroundWindow() == h) return true;
    // Fallback: a synthetic key press counts as user input and lifts the lock.
    keybd_event(0x12, 0, 0, UIntPtr.Zero);
    keybd_event(0x12, 0, 2, UIntPtr.Zero);
    SetForegroundWindow(h);
    return GetForegroundWindow() == h;
  }
}
'@
  $script:focusTypeReady = $true
}

function Find-FolderWindow([string]$folder) {
  $want = $folder.TrimEnd('\').ToLowerInvariant()
  try {
    $shell = New-Object -ComObject Shell.Application
    foreach ($w in @($shell.Windows())) {
      try {
        $p = [string]$w.Document.Folder.Self.Path
        if ($p -and $p.TrimEnd('\').ToLowerInvariant() -eq $want) { return [IntPtr][int64]$w.HWND }
      } catch {}
    }
  } catch {}
  return [IntPtr]::Zero
}

function Open-FolderInFront([string]$target) {
  try { Initialize-FocusType } catch {}
  # Already open: just bring that window forward instead of opening another one.
  $h = Find-FolderWindow $target
  if ($h -ne [IntPtr]::Zero) {
    try { [void][HebetFocus]::Focus($h) } catch {}
    return
  }
  # No backslash right before the closing quote (it would escape the quote); a drive root goes unquoted.
  $arg = $target.TrimEnd('\')
  if ($arg -match '^[A-Za-z]:$') { $arg = $arg + '\' } else { $arg = '"' + $arg + '"' }
  Start-Process -FilePath (Join-Path $env:SystemRoot "explorer.exe") -ArgumentList $arg
  # Wait for the new window (up to ~4 s), then bring it forward.
  for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Milliseconds 100
    $h = Find-FolderWindow $target
    if ($h -ne [IntPtr]::Zero) {
      Start-Sleep -Milliseconds 150
      try { [void][HebetFocus]::Focus($h) } catch {}
      return
    }
  }
}

function Invoke-LinksApi([System.Net.HttpListenerRequest]$req, [string]$rest) {
  $method = $req.HttpMethod
  if ($rest -eq "" -and $method -eq "GET") { return @{ Status = 200; Text = (Get-LinksJson (Get-LinkList)) } }
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }

  # Opening a folder is for everyone who uses the home screen.
  $m = [regex]::Match($rest, '^/(link-[0-9]{14}-[a-f0-9]{6})/open$')
  if ($m.Success -and $method -eq "POST") {
    $link = @(Get-LinkList | Where-Object { $_.id -eq $m.Groups[1].Value })[0]
    if (-not $link) { return @{ Status = 404; Text = "missing" } }
    $target = [string]$link.target
    if ($target -match '^https?://') { return @{ Status = 400; Text = "is-web" } }
    if (-not (Test-Path -LiteralPath $target -PathType Container)) { return @{ Status = 404; Text = "folder-not-found" } }
    Open-FolderInFront $target
    return @{ Status = 200; Text = '{"ok":true}' }
  }

  if ($rest -eq "" -and $method -eq "PUT") {
    if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
    $body = Read-JsonBody $req
    if (-not $body) { return @{ Status = 400; Text = "invalid" } }
    $items = @()
    foreach ($it in @($body.items | Select-Object -First 30)) {
      $label = Limit-Text $it.label 40
      $target = ([string]$it.target).Trim().Trim('"')
      if (-not $label -and -not $target) { continue }
      if (-not $label) { return @{ Status = 400; Text = "missing-label" } }
      if ($target.Length -gt 400 -or -not (Test-LinkTarget $target)) { return @{ Status = 400; Text = "bad-target" } }
      $lid = [string]$it.id
      if ($lid -notmatch '^link-[0-9]{14}-[a-f0-9]{6}$') { $lid = New-ShortId "link-" }
      $items += [pscustomobject][ordered]@{ id = $lid; label = $label; target = $target }
    }
    [System.IO.File]::WriteAllText($linksFile, (Get-LinksJson $items), $utf8)
    return @{ Status = 200; Text = (Get-LinksJson $items) }
  }
  return $null
}

$stopRequested = $false
try {
  while ($listener.IsListening -and -not $stopRequested) {
    $ctx = $null
    try {
      $ctx = $listener.GetContext()
    } catch {
      if (-not $listener.IsListening) { break }
      Start-Sleep -Milliseconds 50
      continue
    }
    try {
      $req = $ctx.Request
      $res = $ctx.Response
      $path = [System.Uri]::UnescapeDataString($req.Url.AbsolutePath)

      if ($req.HttpMethod -eq "OPTIONS") {
        Send-Bytes $res 204 "" $null
        continue
      }

      if ($path -eq "/api/info" -and $req.HttpMethod -eq "GET") {
        Send-Text $res 200 "application/json; charset=utf-8" (Get-InfoJson)
        continue
      }

      # Used by the version update. Only the folder this server is saving for can stop it.
      if ($path -eq "/api/shutdown" -and $req.HttpMethod -eq "POST") {
        $claimedRoot = $req.Headers["X-Hebet-Root"]
        $claimed = ""
        if ($claimedRoot) {
          try { $claimed = ConvertTo-HebetRoot ([System.Uri]::UnescapeDataString($claimedRoot)) } catch {}
        }
        if ($claimed -ne $wantedRoot) {
          Send-Text $res 409 "text/plain; charset=utf-8" "wrong-project"
          continue
        }
        Send-Bytes $res 204 "" $null
        $stopRequested = $true
        continue
      }

      if ($path.StartsWith("/api/admin/")) {
        try {
          $result = Invoke-AdminApi $req $path.Substring(11)
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 204) { Send-Bytes $res 204 "" $null }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          Write-Log ("admin: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      if ($path -eq "/api/links" -or $path.StartsWith("/api/links/")) {
        try {
          $result = Invoke-LinksApi $req $path.Substring(10)
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          Write-Log ("links: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      if ($path -eq "/api/events" -or $path.StartsWith("/api/events/")) {
        try {
          $result = Invoke-EventsApi $req $path.Substring(11)
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          Write-Log ("events: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      if ($path -eq "/api/hero" -or $path.StartsWith("/api/hero/")) {
        try {
          $result = Invoke-HeroApi $req $path.Substring(9)
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          $reason = [string]$_.Exception.Message
          Write-Log ("hero: " + $reason)
          if ($reason -eq "too large") { try { Send-Text $res 413 "text/plain; charset=utf-8" "too-large" } catch {} }
          else { try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {} }
        }
        continue
      }

      # The data of an added system. Open to every user of the home screen (not only the admin).
      $storageMatch = [regex]::Match($path, '^/api/systems/([^/]+)/storage(/revision|/rescue)?$')
      if ($storageMatch.Success) {
        try {
          $result = Invoke-StorageApi $req $storageMatch.Groups[1].Value $storageMatch.Groups[2].Value
          if (-not $result) { Send-Text $res 404 "application/json; charset=utf-8" '{"reason":"missing"}' }
          else { Send-Text $res $result.Status "application/json; charset=utf-8" $result.Text }
        } catch {
          $reason = [string]$_.Exception.Message
          Write-Log ("system data: " + $reason)
          if ($reason -eq "too large") { try { Send-Text $res 413 "application/json; charset=utf-8" '{"reason":"too-large"}' } catch {} }
          else { try { Send-Text $res 500 "application/json; charset=utf-8" '{"reason":"failed"}' } catch {} }
        }
        continue
      }

      if ($path -eq "/api/systems" -or $path.StartsWith("/api/systems/")) {
        try {
          if ($path -eq "/api/systems" -and $req.HttpMethod -eq "GET") {
            Send-Text $res 200 "application/json; charset=utf-8" (Get-SystemsJson)
            continue
          }
          if (-not (Test-OwnPage $req)) {
            Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"
            continue
          }
          # Changes to the home screen are for the admin only.
          if (-not (Test-AdminRequest $req)) {
            Send-Text $res 401 "text/plain; charset=utf-8" "admin-required"
            continue
          }
          $result = $null
          if ($path -eq "/api/systems" -and $req.HttpMethod -eq "POST") {
            $result = Add-System $req
          } else {
            $m = [regex]::Match($path, '^/api/systems/([^/]+)(/icon)?$')
            if ($m.Success -and (Test-SystemId $m.Groups[1].Value)) {
              $sid = $m.Groups[1].Value
              if ($m.Groups[2].Success -and $req.HttpMethod -eq "PUT") { $result = Set-SystemIcon $req $sid }
              elseif ($m.Groups[2].Success -and $req.HttpMethod -eq "DELETE") { $result = Reset-SystemIcon $sid }
              elseif (-not $m.Groups[2].Success -and $req.HttpMethod -eq "PUT") { $result = Update-System $req $sid }
              elseif (-not $m.Groups[2].Success -and $req.HttpMethod -eq "DELETE") { $result = Remove-System $sid }
            }
          }
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing"; continue }
          if ($result.Status -eq 204) { Send-Bytes $res 204 "" $null }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          $reason = [string]$_.Exception.Message
          Write-Log ("systems: " + $reason)
          if ($reason -eq "too large") { try { Send-Text $res 413 "text/plain; charset=utf-8" "too-large" } catch {} }
          else { try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {} }
        }
        continue
      }

      if ($path -eq "/api/data" -and $req.HttpMethod -eq "GET") {
        Send-Text $res 200 "application/json; charset=utf-8" (Read-HebetData)
        continue
      }

      if ($path -eq "/api/data" -and $req.HttpMethod -eq "PUT") {
        try {
          $text = (Read-RequestText $req).Trim()
          if (-not (Test-HebetJson $text)) {
            Send-Text $res 400 "text/plain; charset=utf-8" "invalid"
            continue
          }
          # A page opened from another project folder (or left open from an earlier
          # run on the same port) must not write into this folder's data file.
          $claimedRoot = $req.Headers["X-Hebet-Root"]
          if ($claimedRoot) {
            $claimed = ""
            try { $claimed = ConvertTo-HebetRoot ([System.Uri]::UnescapeDataString($claimedRoot)) } catch {}
            if ($claimed -ne $wantedRoot) {
              Write-Log ("rejected save from another project folder: " + $claimed)
              Send-Text $res 409 "text/plain; charset=utf-8" "wrong-project"
              continue
            }
          }
          # A page left open from before an update must not save over data
          # handled by the newly installed version. It is told to reload.
          $installed = Get-InstalledAppVersion
          if ($installed -and (Get-AppVersionOf $text) -ne $installed) {
            Write-Log ("rejected save from outdated page " + (Get-AppVersionOf $text) + ", installed " + $installed)
            Send-Text $res 409 "text/plain; charset=utf-8" "outdated"
            continue
          }
          $currentRev = -1
          $baseRev = -1
          $currentVer = 0
          $currentCount = 0
          if (Test-Path -LiteralPath $dataFile) {
            $currentText = Read-HebetData
            $currentMatch = [regex]::Match($currentText, '"revision"\s*:\s*(\d+)')
            if ($currentMatch.Success) { $currentRev = [int]$currentMatch.Groups[1].Value }
            $currentVer = Get-DataVersion $currentText
            $currentCount = Get-SoldierCount $currentText
          }
          $newCount = Get-SoldierCount $text
          if ($currentCount -ge 3 -and $newCount -eq 0) {
            # Wiping a full file in one save is never a normal action - keep the file.
            Write-Log ("rejected save: would remove all " + $currentCount + " soldiers")
            Send-Text $res 409 "text/plain; charset=utf-8" "empty"
            continue
          }
          $baseMatch = [regex]::Match($text, '"baseRevision"\s*:\s*(\d+)')
          if ($baseMatch.Success) { $baseRev = [int]$baseMatch.Groups[1].Value }
          if ($currentRev -ge 0 -and $baseRev -lt $currentRev) {
            Send-Text $res 409 "text/plain; charset=utf-8" "stale"
            continue
          }
          $newVer = Get-DataVersion $text
          if ($currentVer -gt $newVer) {
            # An older app version must never overwrite data saved by a newer one.
            Write-Log ("rejected save: data version " + $currentVer + " > incoming " + $newVer)
            Send-Text $res 409 "text/plain; charset=utf-8" "stale"
            continue
          }
          if ($currentVer -gt 0 -and $newVer -ne $currentVer) { Backup-HebetData ("v" + $currentVer + "-to-v" + $newVer) $true }
          elseif ($newCount -lt $currentCount) { Backup-HebetData ("removed-" + ($currentCount - $newCount)) $true }
          else { Backup-HebetData "auto" $false }
          Write-HebetData $text
          Send-Bytes $res 204 "" $null
        } catch {
          Write-Log $_.Exception.Message
          try { Send-Text $res 500 "text/plain; charset=utf-8" "save failed" } catch {}
        }
        continue
      }

      if ($req.HttpMethod -ne "GET" -and $req.HttpMethod -ne "HEAD") {
        Send-Text $res 405 "text/plain; charset=utf-8" "method"
        continue
      }

      $rel = $path.TrimStart("/")
      # The root opens the systems home screen; each system has its own page.
      if (-not $rel) {
        $rel = "index.html"
        if (Test-Path -LiteralPath (Join-Path $root "portal.html") -PathType Leaf) { $rel = "portal.html" }
      }
      $rel = $rel.Replace("/", "\")
      if ($rel.Contains("..")) {
        Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"
        continue
      }
      # Data files are read only through the API, never as plain files.
      $relLower = $rel.ToLowerInvariant()
      $relLeaf = [System.IO.Path]::GetFileName($relLower)
      if ($relLower.StartsWith("backups\") -or $relLower.StartsWith("system-data\") -or $relLeaf -like "hebet-data*" -or $relLeaf -eq "hebet-server.log" -or $relLower -eq "admin.json") {
        Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"
        continue
      }
      $full = [System.IO.Path]::GetFullPath((Join-Path $root $rel))
      if (-not $full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"
        continue
      }
      $type = Get-ContentType $full
      if (-not $type -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
        Send-Text $res 404 "text/plain; charset=utf-8" "missing"
        continue
      }
      # Pages of an added system get their saved data and matrix-storage.js first.
      $systemPage = [regex]::Match($rel, '^systems\\(sys-[A-Za-z0-9-]{4,60})\\files\\.+\.html?$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
      if ($systemPage.Success -and $req.HttpMethod -eq "GET") {
        $html = [System.IO.File]::ReadAllText($full, $utf8)
        $html = Add-ToPageHead $html (Get-StorageBoot $systemPage.Groups[1].Value.ToLowerInvariant() $html)
        Send-Text $res 200 $type $html
        continue
      }
      $fileBytes = [System.IO.File]::ReadAllBytes($full)
      if ($req.HttpMethod -eq "HEAD") { $fileBytes = New-Object byte[] 0 }
      Send-Bytes $res 200 $type $fileBytes
    } catch {
      try { Write-Log $_.Exception.Message } catch {}
      try { if ($ctx) { $ctx.Response.Abort() } } catch {}
    }
  }
} finally {
  if ($listener -and $listener.IsListening) { $listener.Stop() }
  if ($listener) { $listener.Close() }
}
