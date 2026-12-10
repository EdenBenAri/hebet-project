# בונה ZIP לשליחה ללקוח: המטריקס ותקן מצבה זרועי (המסך הראשי, התמונות,
# המבזקון, יומן האירועים והקישורים), בלי מערכות צד (כמו ניהול פרויקטים),
# בלי שום נתונים של לקוח ובלי גיבויים.
# הלקוח מחלץ את הקובץ ומריץ «עדכון את המערכת שלי».
#
# האריזה עובדת לפי רשימה לבנה: רק התיקיות שכאן נכנסות לחבילה, ולכן
# Matrix\data, Side-Systems\Tekken\data ושאר מערכות הצד (Side-Systems) אף פעם לא יכולים להגיע ללקוח.
$ErrorActionPreference = "Stop"

# <project>\Updater\hebet-pack.ps1
$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$root = [System.IO.Path]::GetFullPath((Split-Path -Parent $scriptDir)).TrimEnd('\')
$launcherName = "מטריקס.hta"
$clientUpdateBat = "עדכון את המערכת שלי.bat"
$clientSetupBat = "הכנת קובץ התקנה ללקוחות.bat"

# What goes into a package (relative to the project folder).
$packFolders = @("Matrix\server", "Matrix\web", "Matrix\config", "Matrix\content", "Side-Systems\Tekken\app", "Side-Systems\Tekken\server")
$packFiles = @($launcherName, $clientUpdateBat, "Side-Systems\Tekken\meta.json",
               "Updater\hebet-update.ps1", "Updater\hebet-layout.ps1", "Updater\עדכון גרסה.bat",
               "Updater\hebet-client-setup.ps1", "Updater\client-setup.template.hta", $clientSetupBat)
# Never travels, wherever it is found.
$neverDirs = @(".git", "backups", "logins", "system-data", "manager-sides", "data")
$neverFiles = @("hebet-data*", "hebet-server.log", "*.tmp", "Thumbs.db", "desktop.ini", "permissions.json", "system-order.json", "app-location.json")

if (-not (Test-Path -LiteralPath (Join-Path $root "Side-Systems\Tekken\app\index.html"))) { throw "לא נמצא Side-Systems\Tekken\app\index.html" }
if (-not (Test-Path -LiteralPath (Join-Path $root "Matrix\server\hebet-server.ps1"))) { throw "לא נמצא Matrix\server\hebet-server.ps1" }

function Fail([string]$msg) {
  Write-Host $msg -ForegroundColor Red
  exit 1
}

# Enter בחלון הזה משתמש במספר הבא (1.1 הופך ל-1.2). אפשר גם להקליד מספר אחר.
# המספר נשמר ב-version.json ומוצג במסך הטעינה אחרי שהלקוח מעדכן.
function Step-AppVersion([string]$version) {
  $version = $(if ($version) { $version.Trim() } else { "" })
  if ($version -match '^(.*?)(\d+)$') {
    return $Matches[1] + ([int64]$Matches[2] + 1)
  }
  if (-not $version) { return "1.1" }
  return ($version + ".1")
}

$versionFile = Join-Path $root "Matrix\config\version.json"
$version = "1.1"
$appName = "מטריקס"
try {
  $info = [System.IO.File]::ReadAllText($versionFile) | ConvertFrom-Json
  if ($info.version) { $version = [string]$info.version }
  if ($info.name) { $appName = [string]$info.name }
} catch {}
$previousVersion = $version
$suggested = Step-AppVersion $version
Write-Host ""
Write-Host "Current version: $previousVersion"
Write-Host "Type the version number for this package, for example $suggested"
Write-Host "Press Enter alone to use $suggested"
while ($true) {
  $typed = Read-Host "Version"
  if ($null -eq $typed) { $typed = "" }
  $typed = $typed.Trim()
  if (-not $typed) { $typed = $suggested }
  if ($typed -match '^[0-9A-Za-z][0-9A-Za-z.\-]{0,39}$') { $version = $typed; break }
  Write-Host "Use a version such as 1.2" -ForegroundColor Yellow
}
$built = (Get-Date).ToString("s")
Write-Host "This package will be version $version"

$desktop = [Environment]::GetFolderPath("Desktop")
$zipName = "מטריקס - עדכון " + $version + " - " + (Get-Date).ToString("yyyy-MM-dd") + ".zip"
$zipPath = Join-Path $desktop $zipName
$stage = Join-Path $env:TEMP ("hebet-pack-" + [guid]::NewGuid().ToString("n"))
$bundle = Join-Path $stage "bundle"

New-Item -ItemType Directory -Path $bundle -Force | Out-Null
try {
  foreach ($rel in $packFolders) {
    $from = Join-Path $root $rel
    if (-not (Test-Path -LiteralPath $from -PathType Container)) { Fail "חסרה תיקייה: $rel" }
    $to = Join-Path $bundle $rel
    New-Item -ItemType Directory -Path $to -Force | Out-Null
    $rcArgs = @($from.TrimEnd('\'), $to.TrimEnd('\'), "/E", "/R:3", "/W:1", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/XD") + $neverDirs + @("/XF") + $neverFiles
    & robocopy.exe @rcArgs | Out-Null
    if ($LASTEXITCODE -ge 8) { Fail "ההעתקה נכשלה: $rel" }
  }
  foreach ($rel in $packFiles) {
    $from = Join-Path $root $rel
    if (-not (Test-Path -LiteralPath $from -PathType Leaf)) { Fail "חסר קובץ: $rel" }
    $to = Join-Path $bundle $rel
    $toDir = Split-Path -Parent $to
    if (-not (Test-Path -LiteralPath $toDir)) { New-Item -ItemType Directory -Path $toDir -Force | Out-Null }
    Copy-Item -LiteralPath $from -Destination $to -Force
  }

  # The package carries the raised version and the date it was built.
  $stamped = [ordered]@{ name = $appName; version = $version; built = $built }
  [System.IO.File]::WriteAllText((Join-Path $bundle "Matrix\config\version.json"), ($stamped | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false))

  $leaks = @(Get-ChildItem -LiteralPath $bundle -Recurse -Force | Where-Object {
    $_.Name -like "hebet-data*" -or $_.Name -eq "hebet-server.log" -or
    ($_.PSIsContainer -and (@("backups", "system-data", "logins", "data") -contains $_.Name.ToLowerInvariant()))
  })
  # Of Side-Systems only the built-in Tekken (code, no data) may be in a package.
  $sideInBundle = Join-Path $bundle "Side-Systems"
  if (Test-Path -LiteralPath $sideInBundle) {
    $leaks += @(Get-ChildItem -LiteralPath $sideInBundle -Force | Where-Object { $_.Name -ne "Tekken" })
  }
  if ($leaks.Count -gt 0) { Fail "החבילה כוללת קבצי נתונים ולא נבנתה." }

  if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [System.IO.Compression.ZipFile]::CreateFromDirectory($bundle, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)

  $opened = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
  try {
    $names = @($opened.Entries | ForEach-Object { $_.FullName.Replace("\", "/") })
  } finally {
    $opened.Dispose()
  }
  $bad = @($names | Where-Object { $_ -match '(^|/)hebet-data|(^|/)backups/|(^|/)system-data/|(^|/)logins/|(^|/)data/|^Side-Systems/(?!Tekken/)|hebet-server\.log' })
  if ($bad.Count -gt 0) {
    Remove-Item -LiteralPath $zipPath -Force
    Fail "ה-ZIP כולל נתונים של הלקוח ולכן נמחק."
  }
  foreach ($need in @("Matrix/web/portal.html", "Matrix/web/system.html", "Matrix/web/matrix-storage.js", "Matrix/web/matrix-identity.js", "Matrix/web/matrix-user.js",
                      "Matrix/config/version.json", "Matrix/server/hebet-server.ps1", "Side-Systems/Tekken/app/index.html", "Side-Systems/Tekken/server/tekken-module.ps1", "Side-Systems/Tekken/meta.json",
                      "Updater/hebet-update.ps1", "Updater/hebet-layout.ps1", "Updater/hebet-client-setup.ps1", "Updater/client-setup.template.hta",
                      $launcherName, $clientUpdateBat, $clientSetupBat)) {
    if ($names -notcontains $need) { Fail "חסר בחבילה: $need" }
  }
  $saved = [ordered]@{ name = $appName; version = $version; built = $built }
  [System.IO.File]::WriteAllText($versionFile, ($saved | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false))
} finally {
  try { Remove-Item -LiteralPath $stage -Recurse -Force } catch {}
}

Write-Host ""
Write-Host "החבילה מוכנה לשליחה:" -ForegroundColor Green
Write-Host $zipPath
Write-Host "מטריקס $version (הגרסה הקודמת: $previousVersion). כולל את תקן מצבה זרועי בלבד (בלי ניהול פרויקטים ומערכות צד). קובצי הנתונים והגיבויים לא נכללו."
Write-Host "הלקוח מחלץ את הקובץ, לוחץ «עדכון את המערכת שלי», ומדביק את כתובת התיקייה הקיימת."
