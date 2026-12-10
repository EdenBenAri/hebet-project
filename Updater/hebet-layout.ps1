# המרה חד-פעמית של מבנה התיקיות הישן (תיקיית Data אחת שבה הכול מעורבב)
# למבנה הפרויקט החדש:
#
#   <פרויקט>\
#     מטריקס.hta, עדכון את המערכת שלי.bat      - הפעלה
#     Matrix\        server, web, config, content    - הקוד של המטריקס
#                    data                            - מה שהלקוח יוצר (כניסות, הרשאות, גיבויים)
#     Side-Systems\  sys-*\ (files, data, backups)   - מערכות צד: כל מערכת עם הנתונים שלה
#       Tekken\      app, server, meta.json          - תקן מצבה זרועי (הקוד)
#                    data                            - hebet-data.txt והגיבויים שלו
#     Updater\       עדכון גרסה ואריזה
#
# הסקריפט רק מעביר קבצים (Move) ולא מוחק שום נתון. לפני ההעברה נשמר עותק מלא
# של Data ב-Matrix\data\backups\pre-layout-<תאריך>. אפשר להריץ אותו שוב בבטחה:
# מה שכבר הועבר לא נוגע שוב, ומה שנשאר מועבר.
#
# הרצה ישירה:   powershell -File hebet-layout.ps1 -Root <תיקיית הפרויקט> [-LegacyShim]
# מתוך העדכון:  . hebet-layout.ps1   ואז   Convert-LegacyInstall -Root <תיקייה> -LegacyShim
param(
  [string]$Root,
  [switch]$LegacyShim,
  [switch]$NoBackup
)

$script:layoutUtf8 = New-Object System.Text.UTF8Encoding $false

function Test-LegacyInstall([string]$root) {
  if (-not $root) { return $false }
  $legacy = (Test-Path -LiteralPath (Join-Path $root "Data\hebet-server.ps1") -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $root "Data\index.html") -PathType Leaf)
  return ($legacy -and -not (Test-Path -LiteralPath (Join-Path $root "Matrix\server\hebet-server.ps1") -PathType Leaf))
}

function Test-NewInstall([string]$root) {
  if (-not $root) { return $false }
  return ((Test-Path -LiteralPath (Join-Path $root "Matrix\server\hebet-server.ps1") -PathType Leaf) -and
          (Test-Path -LiteralPath (Join-Path $root "Matrix\web\portal.html") -PathType Leaf))
}

function Get-FileHashSafe([string]$path) {
  try { return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } catch { return "" }
}

# Moves a file or a folder to $dest. A folder that already exists there is merged
# item by item. A file that already exists there is never overwritten: an identical
# one is dropped, a different one is kept beside it as "<name>.legacy-<stamp>".
function Move-Merge([string]$from, [string]$dest, [string]$stamp) {
  if (-not (Test-Path -LiteralPath $from)) { return }
  $isDir = (Get-Item -LiteralPath $from -Force).PSIsContainer
  $parent = Split-Path -Parent $dest
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  if (-not (Test-Path -LiteralPath $dest)) {
    Move-Item -LiteralPath $from -Destination $dest -Force
    return
  }
  if ($isDir) {
    foreach ($child in @(Get-ChildItem -LiteralPath $from -Force)) {
      Move-Merge $child.FullName (Join-Path $dest $child.Name) $stamp
    }
    try { Remove-Item -LiteralPath $from -Force -ErrorAction Stop } catch {}
    return
  }
  if ((Get-FileHashSafe $from) -eq (Get-FileHashSafe $dest)) {
    Remove-Item -LiteralPath $from -Force
    return
  }
  Move-Item -LiteralPath $from -Destination ($dest + ".legacy-" + $stamp) -Force
}

function Remove-EmptyTree([string]$dir) {
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
  foreach ($child in @(Get-ChildItem -LiteralPath $dir -Directory -Force)) { Remove-EmptyTree $child.FullName }
  if (@(Get-ChildItem -LiteralPath $dir -Force).Count -eq 0) {
    try { Remove-Item -LiteralPath $dir -Force -ErrorAction Stop } catch {}
  }
}

function Write-LegacyShim([string]$dataDir) {
  if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
  $bom = New-Object System.Text.UTF8Encoding $true
  $server = @'
# Kept only so a server or a shortcut that still points at the old Data folder
# finds the new Matrix. The real files are in ..\Matrix\server.
$target = Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) "Matrix\server\hebet-server.ps1"
if (Test-Path -LiteralPath $target -PathType Leaf) { & $target }
'@
  [System.IO.File]::WriteAllText((Join-Path $dataDir "hebet-server.ps1"), $server, $bom)
  $bat = "@echo off`r`nwscript.exe //nologo `"%~dp0..\Matrix\server\hebet-launch.vbs`"`r`n"
  [System.IO.File]::WriteAllText((Join-Path $dataDir ("תקן מצבה זרועי.bat")), $bat, (New-Object System.Text.UTF8Encoding $false))
  # A stub page whose version never matches: a server of the old kind that is still running on
  # another computer refuses saves from pages it served ("outdated") instead of writing a
  # second copy of the data into this old folder, and the page is told to reload.
  $stub = "<!DOCTYPE html><html dir=`"rtl`" lang=`"he`"><head><meta charset=`"utf-8`"><title>מטריקס</title></head><body style=`"font-family:Segoe UI,Arial,sans-serif;text-align:center;padding:48px`"><h2>המטריקס עודכן</h2><p>סגרו את הדפדפן ופתחו שוב את «מטריקס».</p><script>var APP_VERSION = `"moved-to-matrix`";</script></body></html>"
  [System.IO.File]::WriteAllText((Join-Path $dataDir "index.html"), $stub, (New-Object System.Text.UTF8Encoding $false))
  $note = "The files of the Matrix moved to the Matrix and Side-Systems folders (Tekken is inside Side-Systems) next to this one.`r`nThis folder only forwards old shortcuts. It can be deleted when nothing points at it any more.`r`n"
  [System.IO.File]::WriteAllText((Join-Path $dataDir "README.txt"), $note, (New-Object System.Text.UTF8Encoding $false))
}

# Converts <Root>\Data into the project layout. Returns a short report object.
function Convert-LegacyInstall([string]$Root, [switch]$LegacyShim, [switch]$NoBackup, [scriptblock]$Log) {
  function Say([string]$text) { if ($Log) { & $Log $text } else { Write-Host $text } }

  $Root = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
  $data = Join-Path $Root "Data"
  if (-not (Test-Path -LiteralPath $data -PathType Container)) { throw "No Data folder in $Root" }

  $matrix = Join-Path $Root "Matrix"
  $side = Join-Path $Root "Side-Systems"
  $tekken = Join-Path $side "Tekken"
  $updater = Join-Path $Root "Updater"
  $mState = Join-Path $matrix "data"
  $tData = Join-Path $tekken "data"
  $stamp = (Get-Date).ToString("yyyyMMdd-HHmmss")

  foreach ($d in @($matrix, (Join-Path $matrix "server"), (Join-Path $matrix "web"), (Join-Path $matrix "config"), (Join-Path $matrix "content"), $mState,
                   $tekken, (Join-Path $tekken "app"), (Join-Path $tekken "server"), $tData, $side, $updater)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  }

  # ---- 1. A full copy first (everything except the backups, which are only moved) ----
  $preHash = Get-FileHashSafe (Join-Path $data "hebet-data.txt")
  if (-not $NoBackup) {
    $copy = Join-Path $mState ("backups\pre-layout-" + $stamp + "\Data")
    New-Item -ItemType Directory -Path $copy -Force | Out-Null
    foreach ($item in @(Get-ChildItem -LiteralPath $data -Force | Where-Object { $_.Name -ne "backups" -and $_.Name -ne ".git" })) {
      Copy-Item -LiteralPath $item.FullName -Destination $copy -Recurse -Force
    }
    Say ("Copy of the old Data folder saved to: " + (Split-Path -Parent $copy))
  }

  # ---- 2. Code ----
  $codeMap = @(
    @("hebet-server.ps1", (Join-Path $matrix "server")),
    @("hebet-launch.vbs", (Join-Path $matrix "server")),
    @("תקן מצבה זרועי.bat", (Join-Path $matrix "server")),
    @("תקן מצבה זרועי.lnk", (Join-Path $matrix "server")),
    @("hebet-update.ps1", $updater),
    @("עדכון גרסה.bat", $updater),
    @("portal.html", (Join-Path $matrix "web")),
    @("system.html", (Join-Path $matrix "web")),
    @("matrix-boot.js", (Join-Path $matrix "web")),
    @("matrix-locate.js", (Join-Path $matrix "web")),
    @("matrix-storage.js", (Join-Path $matrix "web")),
    @("matrix-user.js", (Join-Path $matrix "web")),
    @("fonts", (Join-Path $matrix "web")),
    @("Heber_Loader.gif", (Join-Path $matrix "web")),
    @("hebet-icon.png", (Join-Path $matrix "web")),
    @("hebet-icon-32.png", (Join-Path $matrix "web")),
    @("hebet-icon-180.png", (Join-Path $matrix "web")),
    @("hebet-logo-full.png", (Join-Path $matrix "web")),
    @("idf-goc.svg", (Join-Path $matrix "web")),
    @("version.json", (Join-Path $matrix "config")),
    @("admin.json", (Join-Path $matrix "config")),
    @("index.html", (Join-Path $tekken "app")),
    @("events", (Join-Path $matrix "content")),
    @("hero", (Join-Path $matrix "content")),
    @("footer-links.json", (Join-Path $matrix "content"))
  )
  foreach ($pair in $codeMap) {
    Move-Merge (Join-Path $data $pair[0]) (Join-Path $pair[1] $pair[0]) $stamp
  }

  # ---- 3. תקן מצבה זרועי: הנתונים והגיבויים שלו ----
  Move-Merge (Join-Path $data "hebet-data.txt") (Join-Path $tData "hebet-data.txt") $stamp
  Move-Merge (Join-Path $data "hebet-data.txt.tmp") (Join-Path $tData "hebet-data.txt.tmp") $stamp
  $oldBackups = Join-Path $data "backups"
  if (Test-Path -LiteralPath $oldBackups) {
    foreach ($f in @(Get-ChildItem -LiteralPath $oldBackups -File -Force | Where-Object { $_.Name -like "hebet-data-*" })) {
      Move-Merge $f.FullName (Join-Path (Join-Path $tData "backups") $f.Name) $stamp
    }
    Move-Merge (Join-Path $oldBackups "daily") (Join-Path (Join-Path $tData "backups") "daily") $stamp
  }

  # ---- 4. Systems: the card of the built-in system, and the added ones with their data ----
  $oldSystems = Join-Path $data "systems"
  if (Test-Path -LiteralPath $oldSystems) {
    foreach ($dir in @(Get-ChildItem -LiteralPath $oldSystems -Directory -Force)) {
      if ($dir.Name -eq "builtin-tekken") {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir.FullName -File -Force)) {
          Move-Merge $f.FullName (Join-Path $tekken $f.Name) $stamp
        }
        continue
      }
      if ($dir.Name -like "sys-*") {
        Move-Merge $dir.FullName (Join-Path $side $dir.Name) $stamp
        continue
      }
      Move-Merge $dir.FullName (Join-Path $mState ("legacy\systems\" + $dir.Name)) $stamp
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $oldSystems -File -Force)) {
      Move-Merge $f.FullName (Join-Path $mState ("legacy\systems\" + $f.Name)) $stamp
    }
  }
  $oldStore = Join-Path $data "system-data"
  if (Test-Path -LiteralPath $oldStore) {
    foreach ($dir in @(Get-ChildItem -LiteralPath $oldStore -Directory -Force)) {
      $target = Join-Path $side $dir.Name
      if ($dir.Name -like "sys-*" -and (Test-Path -LiteralPath $target)) {
        Move-Merge $dir.FullName (Join-Path $target "data") $stamp
      } else {
        Move-Merge $dir.FullName (Join-Path $mState ("legacy\system-data\" + $dir.Name)) $stamp
      }
    }
    Move-Merge (Join-Path $oldStore "update-baseline.json") (Join-Path $mState "update-baseline.json") $stamp
    foreach ($f in @(Get-ChildItem -LiteralPath $oldStore -File -Force)) {
      Move-Merge $f.FullName (Join-Path $mState ("legacy\system-data\" + $f.Name)) $stamp
    }
  }
  $oldStoreBackups = Join-Path $oldBackups "system-data"
  if (Test-Path -LiteralPath $oldStoreBackups) {
    foreach ($dir in @(Get-ChildItem -LiteralPath $oldStoreBackups -Directory -Force)) {
      $target = Join-Path $side $dir.Name
      if ($dir.Name -like "sys-*" -and (Test-Path -LiteralPath $target)) {
        Move-Merge $dir.FullName (Join-Path $target "backups") $stamp
      } else {
        Move-Merge $dir.FullName (Join-Path $mState ("backups\system-data\" + $dir.Name)) $stamp
      }
    }
  }

  # ---- 5. The Matrix's own state ----
  foreach ($name in @("logins", "manager-sides", "permissions.json", "system-order.json", "app-location.json", "hebet-server.log")) {
    Move-Merge (Join-Path $data $name) (Join-Path $mState $name) $stamp
  }
  if (Test-Path -LiteralPath $oldBackups) {
    foreach ($item in @(Get-ChildItem -LiteralPath $oldBackups -Force)) {
      Move-Merge $item.FullName (Join-Path (Join-Path $mState "backups") $item.Name) $stamp
    }
  }

  # ---- 6. Anything unknown is kept, never deleted ----
  foreach ($item in @(Get-ChildItem -LiteralPath $data -Force | Where-Object { $_.Name -ne ".git" })) {
    if ($LegacyShim -and ($item.Name -in @("hebet-server.ps1", "README.txt", "תקן מצבה זרועי.bat"))) { continue }
    Move-Merge $item.FullName (Join-Path $mState ("legacy\data\" + $item.Name)) $stamp
  }

  # ---- 7. The proof: the soldiers' file is the very same file ----
  $postHash = Get-FileHashSafe (Join-Path $tData "hebet-data.txt")
  if ($preHash -and $postHash -ne $preHash) {
    throw "hebet-data.txt changed during the move. Restore it from: $mState\backups\pre-layout-$stamp"
  }

  foreach ($old in @("systems", "system-data", "backups")) { Remove-EmptyTree (Join-Path $data $old) }
  if ($LegacyShim) {
    Write-LegacyShim $data
  } else {
    Remove-EmptyTree $data
  }
  Say "Layout converted: Matrix, Side-Systems (with Tekken), Updater."
  return [pscustomobject]@{ Root = $Root; Stamp = $stamp; DataHash = $postHash }
}

if ($Root) {
  $ErrorActionPreference = "Stop"
  if (-not (Test-LegacyInstall $Root)) {
    if (Test-NewInstall $Root) { Write-Host "Already in the new layout: $Root"; exit 0 }
    Write-Host "No Matrix installation (old or new layout) in: $Root"
    exit 1
  }
  Convert-LegacyInstall -Root $Root -LegacyShim:$LegacyShim -NoBackup:$NoBackup | Out-Null
}
