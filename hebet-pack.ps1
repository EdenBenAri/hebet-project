# בונה ZIP לשליחה ללקוח: המטריקס ותקן מצבה זרועי (המסך הראשי, התמונות,
# המבזקון, יומן האירועים והקישורים), בלי מערכות שנוספו (כמו ניהול פרויקטים),
# בלי שום נתונים של לקוח ובלי גיבויים.
# הלקוח מחלץ את הקובץ ומריץ «עדכון את המערכת שלי».
$ErrorActionPreference = "Stop"

$root = $PSScriptRoot
if (-not $root) { $root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$root = [System.IO.Path]::GetFullPath($root).TrimEnd('\')
$data = Join-Path $root "Data"
$index = Join-Path $data "index.html"
$launcherName = "מטריקס.hta"
if (-not (Test-Path -LiteralPath $index)) { throw "לא נמצא Data\index.html" }

function Fail([string]$msg) {
  Write-Host $msg -ForegroundColor Red
  exit 1
}

function Test-SkippedName([string]$name) {
  $leaf = $name.ToLowerInvariant()
  if ($leaf -like "hebet-data*") { return $true }
  if ($leaf -eq "hebet-server.log") { return $true }
  if ($leaf -eq "permissions.json") { return $true }   # who sees which system: the client's own setting
  if ($leaf -eq "system-order.json") { return $true }  # card order: the client's own setting
  if ($leaf -like "*.tmp" -or $leaf -eq "thumbs.db" -or $leaf -eq "desktop.ini") { return $true }
  return $false
}

# Folders that hold customer data or local state and never go to a client.
$skipFolders = @("backups", ".git", "system-data", "logins", "manager-sides")

function Copy-TreeFiltered([string]$from, [string]$to) {
  if (-not (Test-Path -LiteralPath $to)) { New-Item -ItemType Directory -Path $to -Force | Out-Null }
  $parentLeaf = Split-Path -Leaf $from
  Get-ChildItem -LiteralPath $from -Force | ForEach-Object {
    if ($skipFolders -contains $_.Name.ToLowerInvariant()) { return }
    # Added systems (sys-*) are updated separately, not as part of Matrix software updates.
    if ($parentLeaf -eq "systems" -and $_.PSIsContainer -and $_.Name -like "sys-*") { return }
    if (-not $_.PSIsContainer) {
      if (Test-SkippedName $_.Name) { return }
      Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $to $_.Name) -Force
      return
    }
    Copy-TreeFiltered $_.FullName (Join-Path $to $_.Name)
  }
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

$versionFile = Join-Path $data "version.json"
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
  Copy-Item -LiteralPath (Join-Path $root $launcherName) -Destination $bundle -Force
  Copy-Item -LiteralPath (Join-Path $root "עדכון את המערכת שלי.bat") -Destination $bundle -Force
  Copy-TreeFiltered $data (Join-Path $bundle "Data")

  # The package carries the raised version and the date it was built.
  $stamped = [ordered]@{ name = $appName; version = $version; built = $built }
  [System.IO.File]::WriteAllText((Join-Path $bundle "Data\version.json"), ($stamped | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false))

  $leaks = @(Get-ChildItem -LiteralPath $bundle -Recurse -Force -File | Where-Object {
    $_.Name -like "hebet-data*" -or $_.Name -eq "hebet-server.log" -or $_.FullName -match '\\(backups|system-data|logins)\\'
  })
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
  $bad = @($names | Where-Object { $_ -match '(^|/)hebet-data|(^|/)backups/|(^|/)system-data/|(^|/)Data/logins/|hebet-server\.log' })
  if ($bad.Count -gt 0) {
    Remove-Item -LiteralPath $zipPath -Force
    Fail "ה-ZIP כולל נתונים של הלקוח ולכן נמחק."
  }
  foreach ($need in @("Data/index.html", "Data/portal.html", "Data/system.html", "Data/matrix-storage.js", "Data/matrix-user.js","Data/version.json", "Data/hebet-update.ps1", "Data/hebet-server.ps1", $launcherName, "עדכון את המערכת שלי.bat")) {
    if ($names -notcontains $need) { Fail "חסר בחבילה: $need" }
  }
  $leakedSystems = @($names | Where-Object { $_ -match '^Data/systems/sys-[^/]+/' })
  if ($leakedSystems.Count -gt 0) {
    Remove-Item -LiteralPath $zipPath -Force
    Fail "החבילה כוללת מערכות שנוספו (sys-*) ולכן נמחקה. עדכון התוכנה מיועד רק למטריקס ולתקן מצבה זרועי."
  }
  $saved = [ordered]@{ name = $appName; version = $version; built = $built }
  [System.IO.File]::WriteAllText($versionFile, ($saved | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false))
} finally {
  try { Remove-Item -LiteralPath $stage -Recurse -Force } catch {}
}

Write-Host ""
Write-Host "החבילה מוכנה לשליחה:" -ForegroundColor Green
Write-Host $zipPath
Write-Host "מטריקס $version (הגרסה הקודמת: $previousVersion). כולל את תקן מצבה זרועי בלבד (בלי ניהול פרויקטים ומערכות שנוספו). קובצי הנתונים והגיבויים לא נכללו."
Write-Host "הלקוח מחלץ את הקובץ, לוחץ «עדכון את המערכת שלי», ומדביק את כתובת התיקייה הקיימת."
