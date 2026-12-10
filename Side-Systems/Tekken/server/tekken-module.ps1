# Tekken module - תקן מצבה זרועי.
#
# Loaded by Matrix\server\hebet-server.ps1 when this folder exists. Everything that
# is specific to the soldiers' roster lives here, so the Matrix itself knows nothing
# about soldiers: the data file (data\hebet-data.txt), its backups, the save rules
# and the /api/data endpoint. The Matrix gives this module its shared services:
# Send-Text, Send-Bytes, Write-Log, Read-RequestText, Test-SystemBlocked and the
# identity of the signed-in user.
#
#   Side-Systems\Tekken\app\       the page (index.html)            replaced by updates
#   Side-Systems\Tekken\server\    this module                      replaced by updates
#   Side-Systems\Tekken\meta.json  the card on the Matrix home screen
#   Side-Systems\Tekken\data\      hebet-data.txt and its backups   never touched by updates

$tekkenDataDir = Join-Path $tekkenDir "data"
$tekkenDataFile = [System.IO.Path]::GetFullPath((Join-Path $tekkenDataDir "hebet-data.txt"))
$tekkenBackupDir = Join-Path $tekkenDataDir "backups"
$tekkenDailyDir = Join-Path $tekkenBackupDir "daily"
$tekkenBackupKeep = 60
$tekkenDailyKeep = 120
$script:tekkenLastBackup = [DateTime]::MinValue
$tekkenIndexFile = Join-Path (Join-Path $tekkenDir "app") "index.html"
$script:tekkenIndexStamp = [DateTime]::MinValue
$script:tekkenIndexVersion = ""
if (-not (Test-Path -LiteralPath $tekkenDataDir)) { try { New-Item -ItemType Directory -Path $tekkenDataDir -Force | Out-Null } catch {} }

function Read-TekkenData {
  if (-not (Test-Path -LiteralPath $tekkenDataFile -PathType Leaf)) { return '{"version":1,"fresh":true}' }
  try { $text = [HebetFast]::ReadText($tekkenDataFile, $true) } catch { throw "read failed" }
  if (-not $text -or -not $text.Trim()) { return '{"version":1,"fresh":true}' }
  return $text
}
function Test-TekkenJson([string]$text) {
  $trim = $text.Trim()
  if ($trim.Length -lt 2 -or -not $trim.StartsWith("{") -or -not $trim.EndsWith("}")) { return $false }
  return ($trim.Contains('"soldiers"') -or $trim.Contains('"units"') -or $trim.Contains('"fresh"') -or $trim.Contains('"version"'))
}

function Get-TekkenDataVersion([string]$text) {
  $m = [regex]::Match($text, '"version"\s*:\s*(\d+)')
  if ($m.Success) { return [int]$m.Groups[1].Value }
  return 1
}

function Get-TekkenAppVersionOf([string]$text) {
  $m = [regex]::Match($text, '"appVersion"\s*:\s*"([^"]*)"')
  if ($m.Success) { return $m.Groups[1].Value }
  return ""
}

# Every soldier record carries a personalId key, so this counts soldiers cheaply.
function Get-TekkenSoldierCount([string]$text) {
  return ([regex]::Matches($text, '"personalId"\s*:')).Count
}

# APP_VERSION of the Tekken page (app\index.html) that is installed on disk right now (cached by file time).
function Get-TekkenInstalledAppVersion {
  try {
    $stamp = (Get-Item -LiteralPath $tekkenIndexFile).LastWriteTimeUtc
    if ($stamp -ne $script:tekkenIndexStamp) {
      $html = [System.IO.File]::ReadAllText($tekkenIndexFile, $utf8)
      $m = [regex]::Match($html, 'var APP_VERSION = "([^"]+)"')
      $script:tekkenIndexVersion = ""
      if ($m.Success) { $script:tekkenIndexVersion = $m.Groups[1].Value }
      $script:tekkenIndexStamp = $stamp
    }
  } catch {}
  return $script:tekkenIndexVersion
}

# Copies the current data file into Side-Systems\Tekken\data\backups before it is overwritten.
# Runs on the first save of every server session, then at most once an hour,
# and always (force) when soldiers are removed or the data version changes.
# One copy per day is also kept in backups\daily for $tekkenDailyKeep days.
function Backup-TekkenData([string]$reason, [bool]$force) {
  if (-not (Test-Path -LiteralPath $tekkenDataFile)) { return }
  $now = Get-Date
  try {
    if (-not (Test-Path -LiteralPath $tekkenDailyDir)) { New-Item -ItemType Directory -Path $tekkenDailyDir -Force | Out-Null }
    $daily = Join-Path $tekkenDailyDir ("hebet-data-" + $now.ToString("yyyyMMdd") + ".txt")
    if (-not (Test-Path -LiteralPath $daily)) {
      [System.IO.File]::Copy($tekkenDataFile, $daily, $false)
      $oldDaily = Get-ChildItem -LiteralPath $tekkenDailyDir -Filter "hebet-data-*.txt" | Sort-Object Name -Descending | Select-Object -Skip $tekkenDailyKeep
      foreach ($f in $oldDaily) { try { Remove-Item -LiteralPath $f.FullName -Force } catch {} }
    }
  } catch {
    Write-Log ("daily backup failed: " + $_.Exception.Message)
  }
  if (-not $force -and ($now - $script:tekkenLastBackup).TotalMinutes -lt 60) { return }
  try {
    $name = "hebet-data-" + $now.ToString("yyyyMMdd-HHmmss-fff") + "-" + $reason + ".txt"
    [System.IO.File]::Copy($tekkenDataFile, (Join-Path $tekkenBackupDir $name), $true)
    $script:tekkenLastBackup = $now
    $old = Get-ChildItem -LiteralPath $tekkenBackupDir -Filter "hebet-data-*.txt" | Sort-Object LastWriteTime -Descending | Select-Object -Skip $tekkenBackupKeep
    foreach ($f in $old) { try { Remove-Item -LiteralPath $f.FullName -Force } catch {} }
  } catch {
    Write-Log ("backup failed: " + $_.Exception.Message)
    # Soldiers being removed or a migration: do not overwrite without a backup.
    if ($force) { throw "backup failed" }
  }
}

function Write-TekkenData([string]$text) {
  if (Test-Path -LiteralPath $tekkenDataFile) {
    try { (Get-Item -LiteralPath $tekkenDataFile -Force).IsReadOnly = $false } catch {}
  }
  $tmp = $tekkenDataFile + ".tmp"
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
      [System.IO.File]::Copy($tmp, $tekkenDataFile, $true)
      $ok = $true
      break
    } catch {
      $reason = $_.Exception.Message
      Start-Sleep -Milliseconds 150
    }
  }
  try { [System.IO.File]::Delete($tmp) } catch {}
  if (-not $ok) { throw $reason }
  [HebetFast]::Drop($tekkenDataFile)
}

# GET/PUT /api/data - the soldiers' file. Returns "" when the request is not for
# this module, "done" when the reply was sent, "queued" when the file is being
# sent on another thread (the caller must then not touch the context any more).
function Invoke-TekkenRequest($ctx, [System.Net.HttpListenerRequest]$req, [System.Net.HttpListenerResponse]$res, [string]$path) {
  if ($path -ne "/api/data") { return "" }

  # The soldiers' data belongs to the "תקן מצבה זרועי" system: who may not open it may not read it.
  if (Test-SystemBlocked $req "builtin-tekken") {
    Send-Text $res 403 "text/plain; charset=utf-8" "no-access"
    return "done"
  }

  if ($req.HttpMethod -eq "GET") {
    if (-not (Test-Path -LiteralPath $tekkenDataFile -PathType Leaf)) {
      Send-Text $res 200 "application/json; charset=utf-8" '{"version":1,"fresh":true}'
      return "done"
    }
    [HebetFast]::QueueFile($ctx, $tekkenDataFile, "application/json; charset=utf-8", "no-cache", $req.HttpMethod, [string]$req.Headers["If-None-Match"], $true)
    return "queued"
  }

  if ($req.HttpMethod -eq "PUT") {
    try {
      $text = (Read-RequestText $req).Trim()
      if (-not (Test-TekkenJson $text)) {
        Send-Text $res 400 "text/plain; charset=utf-8" "invalid"
        return "done"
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
          return "done"
        }
      }
      # A page left open from before an update must not save over data
      # handled by the newly installed version. It is told to reload.
      $installed = Get-TekkenInstalledAppVersion
      if ($installed -and (Get-TekkenAppVersionOf $text) -ne $installed) {
        Write-Log ("rejected save from outdated page " + (Get-TekkenAppVersionOf $text) + ", installed " + $installed)
        Send-Text $res 409 "text/plain; charset=utf-8" "outdated"
        return "done"
      }
      $currentRev = -1
      $baseRev = -1
      $currentVer = 0
      $currentCount = 0
      if (Test-Path -LiteralPath $tekkenDataFile) {
        $currentText = Read-TekkenData
        $currentMatch = [regex]::Match($currentText, '"revision"\s*:\s*(\d+)')
        if ($currentMatch.Success) { $currentRev = [int]$currentMatch.Groups[1].Value }
        $currentVer = Get-TekkenDataVersion $currentText
        $currentCount = Get-TekkenSoldierCount $currentText
      }
      $newCount = Get-TekkenSoldierCount $text
      if ($currentCount -ge 3 -and $newCount -eq 0) {
        # Wiping a full file in one save is never a normal action - keep the file.
        Write-Log ("rejected save: would remove all " + $currentCount + " soldiers")
        Send-Text $res 409 "text/plain; charset=utf-8" "empty"
        return "done"
      }
      $baseMatch = [regex]::Match($text, '"baseRevision"\s*:\s*(\d+)')
      if ($baseMatch.Success) { $baseRev = [int]$baseMatch.Groups[1].Value }
      if ($currentRev -ge 0 -and $baseRev -lt $currentRev) {
        Send-Text $res 409 "text/plain; charset=utf-8" "stale"
        return "done"
      }
      $newVer = Get-TekkenDataVersion $text
      if ($currentVer -gt $newVer) {
        # An older app version must never overwrite data saved by a newer one.
        Write-Log ("rejected save: data version " + $currentVer + " > incoming " + $newVer)
        Send-Text $res 409 "text/plain; charset=utf-8" "stale"
        return "done"
      }
      if ($currentVer -gt 0 -and $newVer -ne $currentVer) { Backup-TekkenData ("v" + $currentVer + "-to-v" + $newVer) $true }
      elseif ($newCount -lt $currentCount) { Backup-TekkenData ("removed-" + ($currentCount - $newCount)) $true }
      else { Backup-TekkenData "auto" $false }
      Write-TekkenData $text
      Send-Bytes $res 204 "" $null
    } catch {
      Write-Log $_.Exception.Message
      try { Send-Text $res 500 "text/plain; charset=utf-8" "save failed" } catch {}
    }
    return "done"
  }
  return ""
}

Register-MatrixModule -Name "tekken" -SystemId "builtin-tekken" -SystemDir $tekkenDir `
  -Pages @{ "index.html" = $tekkenIndexFile } -Handler "Invoke-TekkenRequest"

Write-Host "תקן מצבה זרועי - קובץ הנתונים:"
Write-Host $tekkenDataFile
if (Test-Path -LiteralPath $tekkenDataFile) { Write-Host "הקובץ נמצא." }
else { Write-Host "הקובץ עדיין לא קיים. הוא ייווצר בשמירה הראשונה, והקובץ הקיים לא יידרס." }