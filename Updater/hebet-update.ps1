# עדכון גרסה של המטריקס בלי לגעת בנתונים של הלקוח.
#
# אצל הלקוח (הסקריפט רץ מתוך חבילת העדכון):
#   עדכון את המערכת שלי.bat  →  מדביקים או בוחרים את התיקייה שבה המטריקס כבר מותקן.
#
# אצל מי שכבר מותקן:
#   powershell -File Updater\hebet-update.ps1 -Source <תיקייה או zip>
#
# מבנה הפרויקט (ראו README.md):
#   Matrix\server, web, config, content   קוד המטריקס                   - מתעדכן
#   Matrix\data                           מה שהלקוח יוצר                 - לא נוגעים בו לעולם
#   Side-Systems\Tekken\app, server, meta.json  תקן מצבה זרועי (הקוד)    - מתעדכן
#   Side-Systems\Tekken\data              נתוני התקן והגיבויים שלהם       - לא נוגעים בו לעולם
#   Side-Systems\ (שאר המערכות)           מערכות צד, כל אחת עם הנתונים שלה - לא נוגעים בהן לעולם
#   Updater\                              הסקריפט הזה                     - מתעדכן
#
# הפרדה זו מבנית: העדכון כותב רק לתיקיות הקוד שברשימה למטה, ולכן אי אפשר שידרוס נתונים.
# אירועים, תמונות, הודעות מבזקון וקישורים שהלקוח הוסיף בעצמו נשארים, ומה שבא
# בעדכון מתווסף אליהם (מיזוג לפי מזהה).
# לפני כל עדכון נשמר עותק מלא של הפרויקט ב-Matrix\data\backups\pre-update-<תאריך>.
# התקנה בתיקייה הישנה (Data אחת) מומרת קודם למבנה החדש (hebet-layout.ps1).
param(
  [string]$Source,
  [string]$Target,
  [string]$Version,
  [switch]$PickTarget,
  [switch]$Yes
)
$ErrorActionPreference = "Stop"

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$scriptDir = [System.IO.Path]::GetFullPath($scriptDir).TrimEnd('\')

$launcherName = "מטריקס.hta"
# Earlier names of the launcher. Shortcuts to them keep working after the update.
$legacyLaunchers = @("מערכות הבט.hta", "תקן מצבה זרועי.hta")

# Code folders: replaced as a whole by the update (what is not in the update goes away,
# after it was saved in the backup). Nothing else in the project is ever written.
$codeFolders = @("Matrix\server", "Matrix\web", "Matrix\config", "Side-Systems\Tekken\app", "Side-Systems\Tekken\server")
# Folder names that never travel in an update, wherever they are.
$neverCopyDirs = @(".git", "backups", "logins", "system-data", "manager-sides")
$neverCopyFiles = @("hebet-data*", "hebet-server.log", "*.tmp", "Thumbs.db", "desktop.ini", "permissions.json", "system-order.json", "app-location.json")

$script:backup = ""
$script:installRoot = ""
$script:work = ""
$script:changed = $false
$utf8 = New-Object System.Text.UTF8Encoding $false

function Fail([string]$msg) {
  Write-Host ""
  Write-Host "Update cancelled: $msg" -ForegroundColor Red
  if (-not $script:changed) {
    Write-Host "The system and your data were not changed."
  } elseif ($script:backup) {
    Write-Host "If the app looks incomplete, restore the previous version from: $($script:backup)"
  }
  exit 1
}

function Cancel([string]$msg) {
  Write-Host $msg
  exit 0
}

function Normalize([string]$path) {
  if (-not $path) { return "" }
  $path = $path.Trim().Trim('"').TrimEnd('\')
  if (-not $path) { return "" }
  return [System.IO.Path]::GetFullPath($path).TrimEnd('\')
}

function Same-Folder([string]$a, [string]$b) {
  if (-not $a -or -not $b) { return $false }
  return $a.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)
}

function Inside([string]$child, [string]$parent) {
  if (-not $child -or -not $parent) { return $false }
  $c = $child.TrimEnd('\') + '\'
  $p = $parent.TrimEnd('\') + '\'
  return $c.StartsWith($p, [System.StringComparison]::OrdinalIgnoreCase)
}

function Read-JsonFile([string]$path) {
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  try {
    $text = [System.IO.File]::ReadAllText($path, $utf8)
    if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    if (-not $text.Trim()) { return $null }
    return ($text | ConvertFrom-Json)
  } catch {
    return $null
  }
}

# A file that exists, has content, and still is not valid JSON: it is left exactly as it is.
function Test-JsonBroken([string]$path) {
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
  try { if ([System.IO.File]::ReadAllText($path).Trim().Length -eq 0) { return $false } } catch { return $true }
  return ($null -eq (Read-JsonFile $path))
}

function Write-JsonFile([string]$path, $obj) {
  $dir = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $obj -Depth 8 -Compress), $utf8)
}

function Test-VersionText([string]$text) {
  if (-not $text) { return $false }
  return [bool]($text -match '^[0-9A-Za-z][0-9A-Za-z.\-]{0,39}$')
}

# 1.1 becomes 1.2, 1.9 becomes 1.10. Used when the package did not already raise the number.
function Step-AppVersion([string]$version) {
  $version = $(if ($version) { $version.Trim() } else { "" })
  if ($version -match '^(.*?)(\d+)$') {
    return $Matches[1] + ([int64]$Matches[2] + 1)
  }
  if (-not $version) { return "1.1" }
  return ($version + ".1")
}

function Compare-VersionText([string]$a, [string]$b) {
  $pa = @($(if ($a) { $a } else { "0" }) -split '\.' | ForEach-Object { if ($_ -match '^\d+$') { [int64]$_ } else { [int64]0 } })
  $pb = @($(if ($b) { $b } else { "0" }) -split '\.' | ForEach-Object { if ($_ -match '^\d+$') { [int64]$_ } else { [int64]0 } })
  $n = [Math]::Max($pa.Count, $pb.Count)
  for ($i = 0; $i -lt $n; $i++) {
    $da = $(if ($i -lt $pa.Count) { $pa[$i] } else { [int64]0 })
    $db = $(if ($i -lt $pb.Count) { $pb[$i] } else { [int64]0 })
    if ($da -gt $db) { return 1 }
    if ($da -lt $db) { return -1 }
  }
  return 0
}

# The number offered in the CMD prompt. A newer number already in the package is kept.
# The same number as the one installed (the 1.1 that did not move) is offered as the next one.
function Get-SuggestedVersion([string]$installed, [string]$package) {
  if ($package -and ((-not $installed) -or (Compare-VersionText $package $installed) -gt 0)) { return $package }
  if ($installed -and $package -and (Compare-VersionText $package $installed) -lt 0) { return $installed }
  $base = $(if ($installed) { $installed } elseif ($package) { $package } else { "" })
  return (Step-AppVersion $base)
}

function Read-VersionChoice([string]$installed, [string]$package, [string]$suggested) {
  $shownInstalled = $(if ($installed) { $installed } else { "(none)" })
  $shownPackage = $(if ($package) { $package } else { "(none)" })
  Write-Host ""
  Write-Host "========================================" -ForegroundColor Cyan
  Write-Host " Version number" -ForegroundColor Cyan
  Write-Host " Installed now: $shownInstalled"
  Write-Host " Package file:  $shownPackage"
  Write-Host " Type the version to show after this update, for example 1.2"
  Write-Host " Press Enter alone to use $suggested"
  Write-Host "========================================" -ForegroundColor Cyan
  while ($true) {
    $typed = Read-Host "Version"
    if ($null -eq $typed) { $typed = "" }
    $typed = $typed.Trim()
    if (-not $typed) { $typed = $suggested }
    if (Test-VersionText $typed) { return $typed }
    Write-Host "Use a version such as 1.2" -ForegroundColor Yellow
  }
}

function Format-ChosenVersion([string]$version, [string]$built, [bool]$english) {
  $text = $(if ($english) { "Matrix $version" } else { "מטריקס $version" })
  if ($built) {
    try {
      $day = ([DateTime]::Parse($built)).ToString("dd/MM/yyyy")
      $text += $(if ($english) { " from $day" } else { " מ-$day" })
    } catch {}
  }
  return $text
}

# CMD cannot show Hebrew. Known titles become English; anything else stays only if it is plain ASCII.
function Console-Name([string]$title, [string]$id) {
  switch ($title) {
    "תקן מצבה זרועי" { return "Soldier roster" }
    "ניהול פרויקטים" { return "Project manager" }
  }
  if ($title -and $title -notmatch '[^\u0000-\u007F]') { return $title }
  if ($id) { return $id }
  return "System"
}

function Get-SoldierCount([string]$file) {
  if (-not (Test-Path -LiteralPath $file)) { return -1 }
  $text = [System.IO.File]::ReadAllText($file)
  return ([regex]::Matches($text, '"personalId"\s*:')).Count
}

# ---- Merging home-screen content -----------------------------------------------
# $baseline: ids that the previous update installed. An item that came in an
# earlier update and is gone at the client was removed there, so it does not come
# back; an item that came earlier and is no longer in the update was removed by
# the people who make the updates, so it is removed here too. Items the client
# added stay. The update's version of an item wins when both have it.
function Merge-ById($packageItems, $clientItems, $baseline) {
  $known = @{}
  foreach ($id in @($baseline)) { if ($id) { $known[[string]$id] = $true } }
  $clientIds = @{}
  foreach ($it in @($clientItems)) { if ($it -and $it.id) { $clientIds[[string]$it.id] = $true } }
  $packageIds = @{}
  $out = New-Object System.Collections.ArrayList
  foreach ($it in @($packageItems)) {
    if (-not $it -or -not $it.id) { continue }
    $id = [string]$it.id
    $packageIds[$id] = $true
    if ($known.ContainsKey($id) -and -not $clientIds.ContainsKey($id)) { continue }
    [void]$out.Add($it)
  }
  $dropped = New-Object System.Collections.ArrayList
  foreach ($it in @($clientItems)) {
    if (-not $it -or -not $it.id) { continue }
    $id = [string]$it.id
    if ($packageIds.ContainsKey($id)) { continue }
    if ($known.ContainsKey($id)) { [void]$dropped.Add($it); continue }
    [void]$out.Add($it)
  }
  return @{ Items = @($out); Dropped = @($dropped) }
}

function Get-Items($obj, [string]$name) {
  if (-not $obj) { return @() }
  if (-not ($obj.PSObject.Properties.Name -contains $name)) { return @() }
  return @($obj.$name | Where-Object { $_ })
}

function Get-Ids($items) { return @(@($items) | Where-Object { $_ -and $_.id } | ForEach-Object { [string]$_.id }) }

# ---- Windows dialogs ------------------------------------------------------------
function New-TopForm {
  Add-Type -AssemblyName System.Windows.Forms
  $form = New-Object System.Windows.Forms.Form
  $form.TopMost = $true
  $form.ShowInTaskbar = $false
  $form.StartPosition = "CenterScreen"
  $form.Size = New-Object System.Drawing.Size(1, 1)
  $form.Opacity = 0
  $form.Show()
  return $form
}

# ניקוי נתיב שהודבק: מרכאות, file:///, רווחים. קובץ (למשל קובץ הפתיחה) → התיקייה שלו.
function Clean-PastedPath([string]$text) {
  if (-not $text) { return "" }
  $p = $text.Trim().Trim('"').Trim("'").Trim()
  if ($p -match '^file:') {
    try { $p = ([System.Uri]$p).LocalPath } catch {}
  }
  $p = $p.TrimEnd('\')
  if (-not $p) { return "" }
  if ($p -match '^[A-Za-z]:$') { $p += '\' }
  if ((Test-Path -LiteralPath $p -PathType Leaf) -and ([System.IO.Path]::GetExtension($p).ToLowerInvariant() -ne ".zip")) {
    $p = Split-Path -Parent $p
  }
  return $p
}

# חלון שבו אפשר להדביק את כתובת התיקייה, או ללחוץ «עיון» ולבחור אותה.
# $check מקבל נתיב ומחזיר הודעת שגיאה, או מחרוזת ריקה אם הנתיב תקין.
function Ask-FolderPath([string]$title, [string]$description, [scriptblock]$check) {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  [System.Windows.Forms.Application]::EnableVisualStyles()

  $form = New-Object System.Windows.Forms.Form
  $form.Text = $title
  $form.RightToLeft = [System.Windows.Forms.RightToLeft]::Yes
  $form.RightToLeftLayout = $true
  $form.TopMost = $true
  $form.StartPosition = "CenterScreen"
  $form.FormBorderStyle = "FixedDialog"
  $form.MaximizeBox = $false
  $form.MinimizeBox = $false
  $form.ClientSize = New-Object System.Drawing.Size(560, 196)
  $form.Font = New-Object System.Drawing.Font("Segoe UI", 10)

  $label = New-Object System.Windows.Forms.Label
  $label.Text = $description
  $label.Location = New-Object System.Drawing.Point(16, 14)
  $label.Size = New-Object System.Drawing.Size(528, 44)
  $form.Controls.Add($label)

  $hint = New-Object System.Windows.Forms.Label
  $hint.Text = "טיפ: בסייר הקבצים לוחצים על שורת הכתובת של התיקייה, מעתיקים (Ctrl+C) ומדביקים כאן (Ctrl+V)."
  $hint.ForeColor = [System.Drawing.Color]::DimGray
  $hint.Font = New-Object System.Drawing.Font("Segoe UI", 9)
  $hint.Location = New-Object System.Drawing.Point(16, 60)
  $hint.Size = New-Object System.Drawing.Size(528, 20)
  $form.Controls.Add($hint)

  $box = New-Object System.Windows.Forms.TextBox
  $box.RightToLeft = [System.Windows.Forms.RightToLeft]::No
  $box.Location = New-Object System.Drawing.Point(110, 88)
  $box.Size = New-Object System.Drawing.Size(434, 26)
  $form.Controls.Add($box)

  $browse = New-Object System.Windows.Forms.Button
  $browse.Text = "עיון..."
  $browse.Location = New-Object System.Drawing.Point(16, 86)
  $browse.Size = New-Object System.Drawing.Size(86, 30)
  $form.Controls.Add($browse)

  $errLabel = New-Object System.Windows.Forms.Label
  $errLabel.ForeColor = [System.Drawing.Color]::Firebrick
  $errLabel.Location = New-Object System.Drawing.Point(16, 120)
  $errLabel.Size = New-Object System.Drawing.Size(528, 22)
  $form.Controls.Add($errLabel)

  $ok = New-Object System.Windows.Forms.Button
  $ok.Text = "המשך"
  $ok.Location = New-Object System.Drawing.Point(454, 150)
  $ok.Size = New-Object System.Drawing.Size(90, 32)
  $form.Controls.Add($ok)
  $form.AcceptButton = $ok

  $cancel = New-Object System.Windows.Forms.Button
  $cancel.Text = "ביטול"
  $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
  $cancel.Location = New-Object System.Drawing.Point(356, 150)
  $cancel.Size = New-Object System.Drawing.Size(90, 32)
  $form.Controls.Add($cancel)
  $form.CancelButton = $cancel

  $state = @{ Path = "" }

  $browse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $description
    $dlg.ShowNewFolderButton = $false
    $start = Clean-PastedPath $box.Text
    if ($start -and (Test-Path -LiteralPath $start -PathType Container)) { $dlg.SelectedPath = $start }
    else { try { $dlg.SelectedPath = [Environment]::GetFolderPath("Desktop") } catch {} }
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
      $box.Text = $dlg.SelectedPath
      $errLabel.Text = ""
    }
  })

  $box.Add_TextChanged({ $errLabel.Text = "" })

  $ok.Add_Click({
    $p = Clean-PastedPath $box.Text
    if (-not $p) { $errLabel.Text = "הדביקו כתובת של תיקייה, או לחצו «עיון»."; $box.Focus(); return }
    if (-not (Test-Path -LiteralPath $p)) { $errLabel.Text = "התיקייה לא נמצאה. בדקו שהכתובת הועתקה במלואה."; $box.Focus(); return }
    if ($check) {
      $msg = [string](& $check $p)
      if ($msg) { $errLabel.Text = $msg; $box.Focus(); return }
    }
    $state.Path = $p
    $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Close()
  })

  $form.Add_Shown({ $form.Activate(); $box.Focus() })

  try {
    if ($form.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $state.Path }
  } finally {
    $form.Dispose()
  }
  return ""
}

function Ask-Yes([string]$text) {
  $owner = New-TopForm
  try {
    $answer = [System.Windows.Forms.MessageBox]::Show(
      $owner,
      $text,
      "עדכון המטריקס",
      [System.Windows.Forms.MessageBoxButtons]::YesNo,
      [System.Windows.Forms.MessageBoxIcon]::Question,
      [System.Windows.Forms.MessageBoxDefaultButton]::Button1,
      ([System.Windows.Forms.MessageBoxOptions]::RightAlign -bor [System.Windows.Forms.MessageBoxOptions]::RtlReading)
    )
    return $answer -eq [System.Windows.Forms.DialogResult]::Yes
  } finally {
    $owner.Close()
    $owner.Dispose()
  }
}

function Show-Done([string]$text) {
  if ($Yes) { return }
  $owner = New-TopForm
  try {
    [System.Windows.Forms.MessageBox]::Show(
      $owner,
      $text,
      "עדכון המטריקס",
      [System.Windows.Forms.MessageBoxButtons]::OK,
      [System.Windows.Forms.MessageBoxIcon]::Information,
      [System.Windows.Forms.MessageBoxDefaultButton]::Button1,
      ([System.Windows.Forms.MessageBoxOptions]::RightAlign -bor [System.Windows.Forms.MessageBoxOptions]::RtlReading)
    ) | Out-Null
  } finally {
    $owner.Close()
    $owner.Dispose()
  }
}

# ---- Stopping the running server of this folder -----------------------------------
function Read-Info([int]$port) {
  $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$port/api/info")
  $req.Method = "GET"
  $req.Timeout = 800
  $req.ReadWriteTimeout = 800
  $res = $req.GetResponse()
  try {
    $mark = [string]$res.Headers["X-Hebet-Project"]
    $reader = New-Object System.IO.StreamReader($res.GetResponseStream(), $utf8)
    $text = $reader.ReadToEnd()
    $reader.Close()
    return @{ Mark = $mark; Text = $text }
  } finally {
    $res.Close()
  }
}

function Request-Shutdown([int]$port, [string]$dataRoot) {
  try {
    $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$port/api/shutdown")
    $req.Method = "POST"
    $req.Timeout = 2000
    $req.ReadWriteTimeout = 2000
    $req.ContentLength = 0
    $req.Headers.Add("X-Hebet-Root", [System.Uri]::EscapeDataString((Normalize $dataRoot)))
    $res = $req.GetResponse()
    $code = [int]$res.StatusCode
    $res.Close()
    return ($code -eq 204 -or $code -eq 200)
  } catch {
    return $false
  }
}

function Stop-HebetProcess([int]$procId) {
  if ($procId -le 4 -or $procId -eq $PID) { return $false }
  $proc = $null
  try { $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction Stop } catch { return $false }
  if (-not $proc) { return $false }
  $cmd = [string]$proc.CommandLine
  if (-not $cmd -or $cmd.ToLowerInvariant().IndexOf("hebet-server.ps1") -lt 0) { return $false }
  try { Stop-Process -Id $procId -Force -ErrorAction Stop } catch { return $false }
  return $true
}


# ---- Layout of a project folder ----------------------------------------------------
function Test-NewLayout([string]$dir) {
  if (-not $dir) { return $false }
  return ((Test-Path -LiteralPath (Join-Path $dir "Matrix\server\hebet-server.ps1") -PathType Leaf) -and
          (Test-Path -LiteralPath (Join-Path $dir "Matrix\web\portal.html") -PathType Leaf))
}

# The old layout: one Data folder with everything in it.
function Test-OldLayout([string]$dir) {
  if (-not $dir) { return $false }
  return ((Test-Path -LiteralPath (Join-Path $dir "Data\hebet-server.ps1") -PathType Leaf) -and
          (Test-Path -LiteralPath (Join-Path $dir "Data\index.html") -PathType Leaf))
}

# A pasted folder -> the project folder of an installation (or $null).
# The folder itself, or one of the folders inside it, are both accepted.
function Resolve-Install([string]$path) {
  $path = Normalize $path
  if (-not $path) { return $null }
  $candidates = @($path)
  $leaf = Split-Path -Leaf $path
  if (@("Matrix", "Data", "Tekken", "Updater", "Side-Systems", "server", "web") -contains $leaf) {
    $parent = Split-Path -Parent $path
    if ($parent) { $candidates += $parent }
    if (@("server", "web") -contains $leaf -and $parent) { $up = Split-Path -Parent $parent; if ($up) { $candidates += $up } }
  }
  foreach ($c in $candidates) {
    if (Test-NewLayout $c) { return [pscustomobject]@{ Root = (Normalize $c); Legacy = $false } }
    if (Test-OldLayout $c) { return [pscustomobject]@{ Root = (Normalize $c); Legacy = $true } }
  }
  return $null
}

# The folder of an update package: it has the Matrix folder in it.
function Resolve-PackageRoot([string]$path) {
  $path = Normalize $path
  if (-not $path) { return "" }
  if (Test-NewLayout $path) { return $path }
  $leaf = Split-Path -Leaf $path
  if (@("Matrix", "Updater", "Tekken") -contains $leaf) {
    $parent = Split-Path -Parent $path
    if ($parent -and (Test-NewLayout $parent)) { return (Normalize $parent) }
  }
  return ""
}

function Get-VersionFilePath($inst) {
  if ($inst.Legacy) { return (Join-Path $inst.Root "Data\version.json") }
  return (Join-Path $inst.Root "Matrix\config\version.json")
}

function Get-TekkenDataPath($inst) {
  if ($inst.Legacy) { return (Join-Path $inst.Root "Data\hebet-data.txt") }
  $new = Join-Path $inst.Root "Side-Systems\Tekken\data\hebet-data.txt"
  # Not yet moved into Side-Systems (an installation from before Tekken moved): read it where it still is.
  $old = Join-Path $inst.Root "Tekken\data\hebet-data.txt"
  if (-not (Test-Path -LiteralPath $new) -and (Test-Path -LiteralPath $old)) { return $old }
  return $new
}

function Get-AppVersion($inst) {
  try {
    $page = $(if ($inst.Legacy) { Join-Path $inst.Root "Data\index.html" } else { Join-Path $inst.Root "Side-Systems\Tekken\app\index.html" })
    if (-not $inst.Legacy -and -not (Test-Path -LiteralPath $page)) { $page = Join-Path $inst.Root "Tekken\app\index.html" }
    $html = [System.IO.File]::ReadAllText($page)
    $m = [regex]::Match($html, 'var APP_VERSION = "([^"]+)"')
    if ($m.Success) { return $m.Groups[1].Value }
  } catch {}
  return "?"
}

# "מטריקס 1.1" from version.json. The number written by this update replaces it.
function Get-MatrixVersionText($inst) {
  $info = Read-JsonFile (Get-VersionFilePath $inst)
  $ver = ""
  $built = ""
  if ($info) { $ver = [string]$info.version; $built = [string]$info.built }
  $text = "גרסה קודמת (" + (Get-AppVersion $inst) + ")"
  if ($ver) { $text = "מטריקס " + $ver }
  if ($built) {
    try { $text += " מ-" + ([DateTime]::Parse($built)).ToString("dd/MM/yyyy") } catch {}
  }
  return $text
}

# Same facts as Get-MatrixVersionText, in English, for the CMD window.
# Hebrew in cmd.exe is garbled; the dialog boxes stay in Hebrew.
function Get-VersionEnglish($inst) {
  $info = Read-JsonFile (Get-VersionFilePath $inst)
  $ver = ""
  $built = ""
  if ($info) { $ver = [string]$info.version; $built = [string]$info.built }
  $text = "previous version (" + (Get-AppVersion $inst) + ")"
  if ($ver) { $text = "Matrix " + $ver }
  if ($built) {
    try { $text += " from " + ([DateTime]::Parse($built)).ToString("dd/MM/yyyy") } catch {}
  }
  return $text
}

# The side systems of an installation: id, title and the size of the data they saved.
function Get-SideSystemList($inst) {
  $list = @()
  $dir = $(if ($inst.Legacy) { Join-Path $inst.Root "Data\systems" } else { Join-Path $inst.Root "Side-Systems" })
  if (-not (Test-Path -LiteralPath $dir)) { return $list }
  foreach ($folder in @(Get-ChildItem -LiteralPath $dir -Directory -Force | Where-Object { $_.Name -like "sys-*" } | Sort-Object Name)) {
    $meta = Read-JsonFile (Join-Path $folder.FullName "meta.json")
    if (-not $meta) { continue }
    $store = $(if ($inst.Legacy) { Join-Path $inst.Root ("Data\system-data\" + $folder.Name + "\hebet-data-storage.json") } else { Join-Path $folder.FullName "data\hebet-data-storage.json" })
    $kb = -1
    if (Test-Path -LiteralPath $store) { $kb = [Math]::Max(1, [Math]::Round((Get-Item -LiteralPath $store).Length / 1KB)) }
    $list += [pscustomobject]@{ Id = $folder.Name; Title = [string]$meta.title; DataKb = $kb }
  }
  return $list
}

# ---- Copying ---------------------------------------------------------------------------
# Robocopy keeps file dates and copes with Hebrew names and network shares.
# $mirror: the destination becomes exactly the source (stale files are removed).
function Copy-Folder([string]$from, [string]$to, [bool]$mirror) {
  if (-not (Test-Path -LiteralPath $from -PathType Container)) { return }
  if (-not (Test-Path -LiteralPath $to)) { New-Item -ItemType Directory -Path $to -Force | Out-Null }
  $rcArgs = @($from.TrimEnd('\'), $to.TrimEnd('\'), $(if ($mirror) { "/MIR" } else { "/E" }), "/R:3", "/W:1", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/XD") + $neverCopyDirs + @("/XF") + $neverCopyFiles
  & robocopy.exe @rcArgs | Out-Null
  if ($LASTEXITCODE -ge 8) { throw ("copy failed (" + $LASTEXITCODE + "): " + $from) }
}

# A full copy of the project folder (not its backups) before anything changes.
function Copy-ProjectBackup([string]$root, [string]$to) {
  if (-not (Test-Path -LiteralPath $to)) { New-Item -ItemType Directory -Path $to -Force | Out-Null }
  $rcArgs = @($root.TrimEnd('\'), $to.TrimEnd('\'), "/E", "/R:3", "/W:1", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/XD", ".git", "backups")
  & robocopy.exe @rcArgs | Out-Null
  if ($LASTEXITCODE -ge 8) { throw ("backup failed (" + $LASTEXITCODE + ")") }
}

# What is put back if the copy fails halfway: the code folders as they were.
function Restore-Code([string]$root) {
  if (-not $script:backup -or -not (Test-Path -LiteralPath $script:backup)) { return }
  foreach ($rel in ($codeFolders + @("Matrix\content", "Updater"))) {
    $from = Join-Path $script:backup $rel
    if (-not (Test-Path -LiteralPath $from -PathType Container)) { continue }
    try { Copy-Folder $from (Join-Path $root $rel) $true } catch {}
  }
}

# Proof that the update touched no data: every file of the data folders (and of the
# side systems) with its hash. The saved backups are only checked for being there.
function Get-ProtectedHashes([string]$root) {
  $map = @{}
  $base = (Normalize $root) + '\'
  foreach ($rel in @("Matrix\data", "Side-Systems")) {
    $dir = Join-Path $root $rel
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
      $r = $_.FullName.Substring($base.Length)
      $low = $r.ToLowerInvariant()
      # Written by running servers of other computers on a shared folder: not data to guard.
      if ($low.StartsWith("matrix\data\logins\") -or $_.Name -eq "hebet-server.log" -or $low.StartsWith("matrix\data\backups\pre-update-")) { return }
      # The code of the built-in Tekken sits inside Side-Systems and is replaced by updates; its data is not.
      if ($low.StartsWith("side-systems\tekken\app\") -or $low.StartsWith("side-systems\tekken\server\")) { return }
      if ($low -match '\\backups\\') { $map[$r] = "present"; return }
      try { $map[$r] = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash } catch { $map[$r] = "unreadable" }
    }
  }
  return $map
}



# עוצר רק את שרת השמירה של התיקייה הזו. לא נוגע בתיקייה אחרת ולא בתהליך המערכת.
# $roots: השורש שהשרת מדווח עליו (תיקיית הפרויקט; בהתקנה ישנה - תיקיית Data).
function Stop-ProjectServer([string[]]$roots, [string[]]$scripts) {
  $wanted = @($roots | ForEach-Object { (Normalize $_).ToLowerInvariant() })
  $scriptPaths = @($scripts | ForEach-Object { (Normalize $_).ToLowerInvariant() })
  $found = $false
  foreach ($port in @(18765, 18766, 18767)) {
    $info = $null
    try { $info = Read-Info $port } catch { continue }
    if ($info.Mark -ne "1" -or -not $info.Text) { continue }
    $parsed = $null
    $other = ""
    try {
      $parsed = $info.Text | ConvertFrom-Json
      if ($parsed.root) { $other = (Normalize ([string]$parsed.root)).ToLowerInvariant() }
    } catch { continue }
    if ($wanted -notcontains $other) { continue }
    $found = $true
    Request-Shutdown $port ([string]$parsed.root) | Out-Null
    $reported = 0
    try { $reported = [int]$parsed.pid } catch { $reported = 0 }
    if ($reported -gt 4) { Stop-HebetProcess $reported | Out-Null }
  }
  try {
    $procs = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
      $cmd = [string]$_.CommandLine
      $_.ProcessId -gt 4 -and $cmd -and (@($scriptPaths | Where-Object { $cmd.ToLowerInvariant().IndexOf($_) -ge 0 }).Count -gt 0)
    })
    if ($procs.Count -gt 0) { $found = $true }
    foreach ($proc in $procs) { Stop-HebetProcess ([int]$proc.ProcessId) | Out-Null }
  } catch {}
  if (-not $found) { return $true }
  Start-Sleep -Milliseconds 700
  foreach ($port in @(18765, 18766, 18767)) {
    try {
      $info = Read-Info $port
      if ($info.Mark -ne "1" -or -not $info.Text) { continue }
      $parsed = $info.Text | ConvertFrom-Json
      $other = ""
      if ($parsed.root) { $other = (Normalize ([string]$parsed.root)).ToLowerInvariant() }
      if ($wanted -contains $other) { return $false }
    } catch {}
  }
  Write-Host "The background server was stopped, so the new version loads the next time you open the app."
  return $true
}

# Shortcuts (desktop, Start menu) that open an old launcher of this folder now open the new one.
function Update-Shortcuts([string]$installRoot) {
  $newPath = Join-Path $installRoot $launcherName
  $oldPaths = @($legacyLaunchers | ForEach-Object { (Join-Path $installRoot $_).ToLowerInvariant() })
  $places = @()
  foreach ($kind in @("Desktop", "CommonDesktopDirectory", "StartMenu", "CommonStartMenu")) {
    try {
      $p = [Environment]::GetFolderPath($kind)
      if ($p -and (Test-Path -LiteralPath $p) -and $places -notcontains $p) { $places += $p }
    } catch {}
  }
  $fixed = 0
  $shell = $null
  try { $shell = New-Object -ComObject WScript.Shell } catch { return 0 }
  foreach ($place in $places) {
    $links = @(Get-ChildItem -LiteralPath $place -Filter *.lnk -File -Recurse -Depth 3 -Force -ErrorAction SilentlyContinue)
    foreach ($link in $links) {
      try {
        $sc = $shell.CreateShortcut($link.FullName)
        $target = [string]$sc.TargetPath
        if (-not $target -or $oldPaths -notcontains $target.ToLowerInvariant()) { continue }
        $sc.TargetPath = $newPath
        $sc.WorkingDirectory = $installRoot
        $sc.Save()
        $fixed++
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($link.Name)
        if ($legacyLaunchers -contains ($baseName + ".hta")) {
          $newLinkName = [System.IO.Path]::GetFileNameWithoutExtension($launcherName) + ".lnk"
          if (-not (Test-Path -LiteralPath (Join-Path $link.DirectoryName $newLinkName))) {
            Rename-Item -LiteralPath $link.FullName -NewName $newLinkName
          }
        }
      } catch {}
    }
  }
  return $fixed
}


# ==== Start ===========================================================================
if ($Source) { $Source = $Source.Trim().Trim('"') }
if ($Target) { $Target = $Target.Trim().Trim('"') }

if ($PickTarget -and -not $Source) {
  $Source = Split-Path -Parent $scriptDir
}
if (-not $Source -and -not $PickTarget) {
  $Source = Ask-FolderPath "עדכון המטריקס - הגרסה החדשה" "הדביקו את כתובת התיקייה של הגרסה החדשה (או של קובץ ה-ZIP), או לחצו «עיון» ובחרו אותה." {
    param($p)
    if ((Test-Path -LiteralPath $p -PathType Container) -and -not (Resolve-PackageRoot $p)) {
      # An extracted ZIP often has one folder inside it.
      $inner = @(Get-ChildItem -LiteralPath $p -Directory -Force)
      if (-not ($inner.Count -eq 1 -and (Resolve-PackageRoot $inner[0].FullName))) { return "בתיקייה הזו אין גרסה של המטריקס (חסרה התיקייה Matrix)." }
    }
    return ""
  }
}
if (-not $Source) { Cancel "No new version was selected. Nothing was changed." }

if ($PickTarget -and -not $Target) {
  $Target = Ask-FolderPath "עדכון המטריקס - איפה הוא מותקן" "הדביקו את כתובת התיקייה שבה המטריקס כבר מותקן אצלכם (זו שמכילה את «מטריקס» ואת התיקייה Matrix, או את Data בהתקנה ישנה), או לחצו «עיון» ובחרו אותה." {
    param($p)
    if (-not (Resolve-Install $p)) { return "בתיקייה הזו אין מטריקס מותקן. צריך את התיקייה שמכילה את Matrix." }
    return ""
  }
}
if (-not $Target) { $Target = Split-Path -Parent $scriptDir }
if (-not $Target) { Cancel "The existing folder was not selected. Nothing was changed." }

$inst = Resolve-Install $Target
if (-not $inst) { Fail "No Matrix installation was found in the selected folder. It must contain the Matrix folder." }
$installRoot = $inst.Root
$script:installRoot = $installRoot

if (-not (Test-Path -LiteralPath $Source)) { Fail "Not found: $Source" }

$stamp = (Get-Date).ToString("yyyyMMdd-HHmmss")
$src = Normalize $Source

try {
  if ((Get-Item -LiteralPath $src).PSIsContainer -eq $false) {
    if ([System.IO.Path]::GetExtension($src).ToLowerInvariant() -ne ".zip") { Fail "Choose a folder or a ZIP file." }
    $script:work = Join-Path $env:TEMP ("hebet-update-" + $stamp)
    New-Item -ItemType Directory -Path $script:work -Force | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($src, $script:work)
    $src = $script:work
  }

  $srcRoot = Resolve-PackageRoot $src
  if (-not $srcRoot) {
    # An extracted ZIP often has one folder inside it.
    $inner = @(Get-ChildItem -LiteralPath $src -Directory -Force)
    if ($inner.Count -eq 1) { $srcRoot = Resolve-PackageRoot $inner[0].FullName }
  }
  if (-not $srcRoot) {
    if (Test-OldLayout $src) { Fail "This package is in the old format (a Data folder). Ask for a new package, prepared with the current version of the update tool." }
    Fail "The selected folder has no Matrix folder (Matrix\server). This is not a Matrix version."
  }
  if ((Same-Folder $srcRoot $installRoot) -or (Inside $installRoot $srcRoot) -or (Inside $srcRoot $installRoot)) {
    Fail "The update folder and the Matrix folder are the same or inside each other. Extract the update to a separate place."
  }
  $packageHasTekken = (Test-Path -LiteralPath (Join-Path $srcRoot "Side-Systems\Tekken\app\index.html") -PathType Leaf)

  # ---- Version number (typed in this CMD window, then saved into version.json) ----
  $installedVer = ""
  $packageVer = ""
  $installedInfo = Read-JsonFile (Get-VersionFilePath $inst)
  $packageInfo = Read-JsonFile (Join-Path $srcRoot "Matrix\config\version.json")
  if ($installedInfo -and $installedInfo.version) { $installedVer = ([string]$installedInfo.version).Trim() }
  if ($packageInfo -and $packageInfo.version) { $packageVer = ([string]$packageInfo.version).Trim() }
  $suggestedVersion = Get-SuggestedVersion $installedVer $packageVer
  if ($Version) {
    $Version = $Version.Trim()
    if (-not (Test-VersionText $Version)) { Fail "Version number is not valid. Use a number such as 1.2." }
    $chosenVersion = $Version
    Write-Host ""
    Write-Host "Version number: $chosenVersion"
  } elseif ($Yes) {
    $chosenVersion = $(if ($packageVer) { $packageVer } elseif ($installedVer) { $installedVer } else { $suggestedVersion })
  } else {
    $chosenVersion = Read-VersionChoice $installedVer $packageVer $suggestedVersion
  }
  $chosenBuilt = (Get-Date).ToString("s")

  # ---- What is installed, what comes in the update, what is kept ---------------------
  $fromText = Get-MatrixVersionText $inst
  $toText = Format-ChosenVersion $chosenVersion $chosenBuilt $false
  $dataFile = Get-TekkenDataPath $inst
  $soldierCount = Get-SoldierCount $dataFile
  $sideSystems = @(Get-SideSystemList $inst)

  $names = New-Object System.Collections.ArrayList
  $namesEn = New-Object System.Collections.ArrayList
  [void]$names.Add("המטריקס")
  [void]$namesEn.Add("Matrix")
  if ($packageHasTekken) {
    [void]$names.Add("תקן מצבה זרועי")
    [void]$namesEn.Add("Soldier roster")
  }

  $keptLines = New-Object System.Collections.ArrayList
  $keptLinesEn = New-Object System.Collections.ArrayList
  if ($soldierCount -lt 0) {
    [void]$keptLines.Add("• תקן מצבה זרועי: אין עדיין נתונים בתיקייה הזו. אם יש לכם נתונים, זו לא התיקייה הנכונה.")
    [void]$keptLinesEn.Add("- Soldier roster: no data in this folder yet. If you already have data, this is the wrong folder.")
  } else {
    [void]$keptLines.Add("• תקן מצבה זרועי: $soldierCount חיילים")
    [void]$keptLinesEn.Add("- Soldier roster: $soldierCount soldiers")
  }
  foreach ($sys in $sideSystems) {
    $dataNote = ""
    $dataNoteEn = ""
    if ($sys.DataKb -ge 0) {
      $dataNote = ", נתונים שמורים (" + $sys.DataKb + " KB)"
      $dataNoteEn = ", saved data (" + $sys.DataKb + " KB)"
    }
    [void]$keptLines.Add("• " + $sys.Title + ": מערכת צד, לא נכללת בעדכון התוכנה (נשארת כמו שהיא" + $dataNote + ")")
    [void]$keptLinesEn.Add("- " + (Console-Name $sys.Title $sys.Id) + ": side system, not part of software updates (left as-is" + $dataNoteEn + ")")
  }
  [void]$keptLines.Add("• אירועים, תמונות, הודעות מבזקון וקישורים שהוספתם")
  [void]$keptLinesEn.Add("- Events, images, flash messages, and links you added")

  $fromEn = Get-VersionEnglish $inst
  $toEn = Format-ChosenVersion $chosenVersion $chosenBuilt $true
  $convertNote = ""
  if ($inst.Legacy) { $convertNote = "`r`n`r`nהתיקייה במבנה הישן (Data). היא תומר קודם למבנה החדש (Matrix, Side-Systems שכוללת את Tekken), בלי למחוק שום נתון." }
  $question = "לעדכן את המטריקס?`r`n`r`n$installRoot`r`nמ: $fromText`r`nל: $toText`r`n`r`n" +
    "מה מתעדכן: " + ($names -join ", ") + "`r`n`r`n" +
    "הנתונים שלכם נשארים כמו שהם ולא יידרסו:`r`n" + ($keptLines -join "`r`n") + $convertNote + "`r`n`r`n" +
    "לפני העדכון נשמר עותק מלא של התיקייה בגיבויים."
  Write-Host ""
  Write-Host "Update Matrix?"
  Write-Host ""
  Write-Host $installRoot
  Write-Host "From: $fromEn"
  Write-Host "To:   $toEn"
  Write-Host ""
  Write-Host ("What will be updated: " + ($namesEn -join ", "))
  Write-Host ""
  Write-Host "Your data stays as it is and will not be overwritten:"
  foreach ($line in $keptLinesEn) { Write-Host $line }
  if ($inst.Legacy) { Write-Host "This folder is in the old layout (one Data folder). It is converted first, without deleting any data." }
  Write-Host ""
  Write-Host "A full copy of the folder is saved to Matrix\data\backups before the update."
  if (-not $Yes) {
    if (-not (Ask-Yes $question)) { Cancel "Update cancelled. Nothing was changed." }
  }

  # ---- Stop this folder's server (the new and the old address of it) ---------------------
  $serverRoots = @($installRoot, (Join-Path $installRoot "Data"))
  $serverScripts = @((Join-Path $installRoot "Matrix\server\hebet-server.ps1"), (Join-Path $installRoot "Data\hebet-server.ps1"))
  if (-not (Stop-ProjectServer $serverRoots $serverScripts)) {
    # A server that cannot be stopped (another Windows user on this computer) may be writing data
    # right now. Nothing is moved while it runs: the folder is left exactly as it is.
    if ($inst.Legacy) { Fail "The Matrix server of this folder is still running and could not be stopped (maybe another Windows user on this computer is using it). Close it, or ask that user to close the Matrix, and run the update again." }
    Write-Host "The background server is still running. Data files are not touched by this update." -ForegroundColor Yellow
  }

  # ---- The old layout is converted first (it saves its own full copy and checks the data) ---
  if ($inst.Legacy) {
    $layoutScript = Join-Path $srcRoot "Updater\hebet-layout.ps1"
    if (-not (Test-Path -LiteralPath $layoutScript -PathType Leaf)) { $layoutScript = Join-Path $scriptDir "hebet-layout.ps1" }
    if (-not (Test-Path -LiteralPath $layoutScript -PathType Leaf)) { Fail "hebet-layout.ps1 was not found, so the old folder layout cannot be converted." }
    $script:changed = $true
    Write-Host "Converting the folder to the new layout..."
    & $layoutScript -Root $installRoot -LegacyShim
    if ($LASTEXITCODE -gt 0) { Fail "The conversion of the folder layout failed. Nothing was deleted: the old Data folder is saved under Matrix\data\backups." }
    $inst = Resolve-Install $installRoot
    if (-not $inst -or $inst.Legacy) { Fail "The folder is still in the old layout after the conversion." }
    $dataFile = Get-TekkenDataPath $inst
  }

  # ---- Tekken moved into Side-Systems: an installation from before that is moved over ------
  # A plain folder move on the same disk (same files, nothing copied or rewritten).
  $oldTekken = Join-Path $installRoot "Tekken"
  $newTekken = Join-Path $installRoot "Side-Systems\Tekken"
  if ((Test-Path -LiteralPath $oldTekken -PathType Container) -and -not (Test-Path -LiteralPath $newTekken)) {
    $script:changed = $true
    Write-Host "Moving Tekken into Side-Systems..."
    try {
      $sideParent = Join-Path $installRoot "Side-Systems"
      if (-not (Test-Path -LiteralPath $sideParent)) { New-Item -ItemType Directory -Path $sideParent -Force | Out-Null }
      Move-Item -LiteralPath $oldTekken -Destination $newTekken -ErrorAction Stop
    } catch {
      Fail ("Tekken could not be moved into Side-Systems (" + $_.Exception.Message + "). A file may be open in another program. Close the Matrix and run the update again. Nothing was deleted.")
    }
    $dataFile = Get-TekkenDataPath $inst
  }

  # ---- Backup of everything first ------------------------------------------------
  $protectedBefore = Get-ProtectedHashes $installRoot
  $hadData = Test-Path -LiteralPath $dataFile
  $dataHash = ""
  if ($hadData) { $dataHash = (Get-FileHash -LiteralPath $dataFile -Algorithm SHA256).Hash }

  $script:backup = Join-Path $installRoot ("Matrix\data\backups\pre-update-" + $stamp)
  Write-Progress -Id 1 -Activity "Matrix update" -Status "Step 1 of 2: saving a full backup" -PercentComplete 10
  try { Copy-ProjectBackup $installRoot $script:backup } catch {
    $why = $_.Exception.Message
    try { Remove-Item -LiteralPath $script:backup -Recurse -Force } catch {}
    Fail ("The backup could not be saved (" + $why + "). A file may be open in another program. Close the Matrix and any program that uses this folder, and run the update again. Nothing was changed.")
  }
  Write-Progress -Id 1 -Activity "Matrix update" -Status "Step 1 of 2: backup saved" -PercentComplete 100
  if ($hadData) {
    $copyHash = ""
    try { $copyHash = (Get-FileHash -LiteralPath (Join-Path $script:backup "Side-Systems\Tekken\data\hebet-data.txt") -Algorithm SHA256).Hash } catch {}
    if ($dataHash -ne $copyHash) { Fail "The backup of hebet-data.txt does not match the original." }
  }
  Write-Host "Backup saved to: $($script:backup)"

  # Home-screen content as the client has it now (before the update copies anything).
  $contentDir = Join-Path $installRoot "Matrix\content"
  $pkgContentDir = Join-Path $srcRoot "Matrix\content"
  $baselineFile = Join-Path $installRoot "Matrix\data\update-baseline.json"
  $baseline = Read-JsonFile $baselineFile
  $clientEvents = Read-JsonFile (Join-Path $contentDir "events\events.json")
  $clientHero = Read-JsonFile (Join-Path $contentDir "hero\hero.json")
  $clientLinks = Read-JsonFile (Join-Path $contentDir "footer-links.json")
  $pkgEventsObj = Read-JsonFile (Join-Path $pkgContentDir "events\events.json")
  $pkgHero = Read-JsonFile (Join-Path $pkgContentDir "hero\hero.json")
  $pkgLinksObj = Read-JsonFile (Join-Path $pkgContentDir "footer-links.json")

  # The admin password: the newer of the client's and the package's wins (a password the
  # client's admin changed is not taken back by an update).
  $adminPath = Join-Path $installRoot "Matrix\config\admin.json"
  $adminBytes = $null
  $adminClient = Read-JsonFile $adminPath
  if ($adminClient -and (Test-Path -LiteralPath $adminPath -PathType Leaf)) {
    $adminPkg = Read-JsonFile (Join-Path $srcRoot "Matrix\config\admin.json")
    $clientWhen = [string]$adminClient.changed
    $pkgWhen = $(if ($adminPkg) { [string]$adminPkg.changed } else { "" })
    if ((-not $adminPkg) -or ($clientWhen -and $clientWhen -gt $pkgWhen)) { $adminBytes = [System.IO.File]::ReadAllBytes($adminPath) }
  }

  # ---- Copying the new version ------------------------------------------------------
  $script:changed = $true
  $count = 0
  try {
    $step = 0
    $steps = $codeFolders.Count + 3
    # Code folders: exactly the files of the update; what is not in the update goes (it is in the backup).
    foreach ($rel in $codeFolders) {
      $step++
      Write-Progress -Id 1 -Activity "Matrix update" -Status ("Step 2 of 2: installing " + $rel) -PercentComplete ([int](100 * $step / $steps))
      $from = Join-Path $srcRoot $rel
      if (-not (Test-Path -LiteralPath $from -PathType Container)) { continue }
      Copy-Folder $from (Join-Path $installRoot $rel) $true
      $count += @(Get-ChildItem -LiteralPath $from -Recurse -File -Force).Count
    }
    # The update tool itself: files are added and replaced, nothing is removed.
    Copy-Folder (Join-Path $srcRoot "Updater") (Join-Path $installRoot "Updater") $false

    # Home-screen content: the images and the like are added, the lists are merged below.
    if (Test-Path -LiteralPath $pkgContentDir -PathType Container) {
      if (-not (Test-Path -LiteralPath $contentDir)) { New-Item -ItemType Directory -Path $contentDir -Force | Out-Null }
      $args2 = @($pkgContentDir.TrimEnd('\'), $contentDir.TrimEnd('\'), "/E", "/R:3", "/W:1", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/XF", "events.json", "hero.json", "footer-links.json", "/XD") + $neverCopyDirs
      & robocopy.exe @args2 | Out-Null
      if ($LASTEXITCODE -ge 8) { throw "copy failed: Matrix\content" }
    }

    if ($adminBytes) { [System.IO.File]::WriteAllBytes($adminPath, $adminBytes) }

    # The card of a built-in system belongs to the client once it exists (name, picture).
    $tekkenMeta = Join-Path $srcRoot "Side-Systems\Tekken\meta.json"
    $tekkenMetaDest = Join-Path $installRoot "Side-Systems\Tekken\meta.json"
    if ((Test-Path -LiteralPath $tekkenMeta -PathType Leaf) -and -not (Test-Path -LiteralPath $tekkenMetaDest)) {
      Copy-Item -LiteralPath $tekkenMeta -Destination $tekkenMetaDest -Force
      $count++
    }

    # Home-screen content: what came in the update together with what the client added.
    if ($pkgEventsObj -and -not (Test-JsonBroken (Join-Path $contentDir "events\events.json"))) {
      $events = Merge-ById (Get-Items $pkgEventsObj "events") (Get-Items $clientEvents "events") (Get-Items $baseline "events")
      Write-JsonFile (Join-Path $contentDir "events\events.json") ([ordered]@{ events = @($events.Items) })
    }
    if ($pkgHero -and -not (Test-JsonBroken (Join-Path $contentDir "hero\hero.json"))) {
      $slides = Merge-ById (Get-Items $pkgHero "slides") (Get-Items $clientHero "slides") (Get-Items $baseline "slides")
      $flash = Merge-ById (Get-Items $pkgHero "flash") (Get-Items $clientHero "flash") (Get-Items $baseline "flash")
      Write-JsonFile (Join-Path $contentDir "hero\hero.json") ([ordered]@{ slides = @($slides.Items); flash = @($flash.Items) })
      foreach ($slide in $slides.Dropped) {
        $img = Join-Path $contentDir ("hero\" + [System.IO.Path]::GetFileName([string]$slide.file))
        if (-not (Test-Path -LiteralPath $img -PathType Leaf)) { continue }
        $bin = Join-Path $installRoot "Matrix\data\backups\removed-hero"
        if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
        Move-Item -LiteralPath $img -Destination (Join-Path $bin ([System.IO.Path]::GetFileName($img))) -Force
      }
    }
    if ($pkgLinksObj -and -not (Test-JsonBroken (Join-Path $contentDir "footer-links.json"))) {
      $links = Merge-ById (Get-Items $pkgLinksObj "links") (Get-Items $clientLinks "links") (Get-Items $baseline "links")
      Write-JsonFile (Join-Path $contentDir "footer-links.json") ([ordered]@{ links = @($links.Items) })
    }

    # ---- The launcher beside the folders ------------------------------------------
    $pkgLauncher = Join-Path $srcRoot $launcherName
    if (Test-Path -LiteralPath $pkgLauncher -PathType Leaf) {
      $dest = Join-Path $installRoot $launcherName
      if (Test-Path -LiteralPath $dest) { try { (Get-Item -LiteralPath $dest -Force).Attributes = "Normal" } catch {} }
      Copy-Item -LiteralPath $pkgLauncher -Destination $dest -Force
      $count++
    }

    # The tool that prepares the one-time setup file for the computers (it needs its .bat beside the folders).
    $setupBatName = "הכנת קובץ התקנה ללקוחות.bat"
    $pkgSetupBat = Join-Path $srcRoot $setupBatName
    if (Test-Path -LiteralPath $pkgSetupBat -PathType Leaf) {
      Copy-Item -LiteralPath $pkgSetupBat -Destination (Join-Path $installRoot $setupBatName) -Force
      $count++
    }

    # The number typed in this window wins over the one that arrived inside the package.
    $appName = "מטריקס"
    if ($packageInfo -and $packageInfo.name) { $appName = [string]$packageInfo.name }
    elseif ($installedInfo -and $installedInfo.name) { $appName = [string]$installedInfo.name }
    Write-JsonFile (Join-Path $installRoot "Matrix\config\version.json") ([ordered]@{
      name = $appName
      version = $chosenVersion
      built = $chosenBuilt
    })
  } catch {
    $reason = $_.Exception.Message
    Restore-Code $installRoot
    Fail ("Copy failed: " + $reason + ". An attempt was made to put the previous version back; your data was not touched.")
  }

  # The launcher was renamed. A file with an old name stays (hidden) and opens the
  # new version, so every existing shortcut, here or on another computer, still works.
  $launcher = Join-Path $installRoot $launcherName
  if (Test-Path -LiteralPath $launcher -PathType Leaf) {
    foreach ($old in $legacyLaunchers) {
      $oldPath = Join-Path $installRoot $old
      if (-not (Test-Path -LiteralPath $oldPath -PathType Leaf)) { continue }
      try {
        (Get-Item -LiteralPath $oldPath -Force).Attributes = "Normal"
        Copy-Item -LiteralPath $launcher -Destination $oldPath -Force
        (Get-Item -LiteralPath $oldPath -Force).Attributes = "Hidden"
      } catch {
        Write-Host "Could not update an old launcher file. Open Matrix from the regular folder." -ForegroundColor Yellow
      }
    }
    $fixedLinks = Update-Shortcuts $installRoot
    if ($fixedLinks -gt 0) { Write-Host "Shortcuts updated to open Matrix: $fixedLinks" }
  }

  # ---- Proof that no data was touched ---------------------------------------------------
  $afterHash = ""
  if (Test-Path -LiteralPath $dataFile) { $afterHash = (Get-FileHash -LiteralPath $dataFile -Algorithm SHA256).Hash }
  if ($hadData -and -not $afterHash) {
    Copy-Item -LiteralPath (Join-Path $script:backup "Side-Systems\Tekken\data\hebet-data.txt") -Destination $dataFile -Force
    Fail "hebet-data.txt was missing after the update and has been restored from the backup."
  }
  if ($hadData -and $afterHash -ne $dataHash) {
    $soldierCount = Get-SoldierCount $dataFile
    Write-Host "The app saved data during the update. The newer save was kept."
  }
  foreach ($rel in @($protectedBefore.Keys)) {
    $path = Join-Path $installRoot $rel
    if (Test-Path -LiteralPath $path) { continue }
    $from = Join-Path $script:backup $rel
    if (Test-Path -LiteralPath $from) {
      $toDir = Split-Path -Parent $path
      if (-not (Test-Path -LiteralPath $toDir)) { New-Item -ItemType Directory -Path $toDir -Force | Out-Null }
      Copy-Item -LiteralPath $from -Destination $path -Force
      Fail "A data file was missing after the update and was restored from the backup: $rel"
    }
    Fail "A data or backup file was missing after the update: $rel"
  }

  try {
    Write-JsonFile $baselineFile ([ordered]@{
      updated = (Get-Date).ToString("s")
      version = $toText
      events = @(Get-Ids (Get-Items $pkgEventsObj "events"))
      slides = @(Get-Ids (Get-Items $pkgHero "slides"))
      flash = @(Get-Ids (Get-Items $pkgHero "flash"))
      links = @(Get-Ids (Get-Items $pkgLinksObj "links"))
    })
  } catch {
    Write-Host "Could not save the update record (update-baseline.json). The update itself finished." -ForegroundColor Yellow
  }

  # The server was stopped for the update. It is started again (hidden, no browser window), so a
  # browser bookmark works right away and the computer sets up its own start at logon.
  if ($env:HEBET_UPDATE_NO_START -ne "1") {
    try {
      $newServer = Join-Path $installRoot "Matrix\server\hebet-server.ps1"
      if (Test-Path -LiteralPath $newServer -PathType Leaf) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $newServer + '"'
        $psi.WorkingDirectory = Split-Path -Parent $newServer
        # Through the shell, so the server does not inherit this window's handles
        # (this window must be able to close). The environment variable is inherited.
        $psi.UseShellExecute = $true
        $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $env:HEBET_NO_BROWSER = "1"
        try { [void][System.Diagnostics.Process]::Start($psi) } finally { Remove-Item Env:HEBET_NO_BROWSER -ErrorAction SilentlyContinue }
        Write-Host "The Matrix server was started again in the background."
      }
    } catch {
      Write-Host "Could not start the Matrix server. Open Matrix from the regular folder." -ForegroundColor Yellow
    }
  }

  Write-Progress -Id 1 -Activity "Matrix update" -Completed
  $keptText = if ($soldierCount -lt 0) { "לא היה קובץ נתונים של תקן מצבה זרועי, ולא נוצר אחד במקומו." } else { "הנתונים נשארו כמו שהיו ($soldierCount חיילים בתקן מצבה זרועי, וכל הנתונים של מערכות הצד)." }
  $keptTextEn = if ($soldierCount -lt 0) { "There was no soldier-roster data file, and none was created." } else { "Your data was kept ($soldierCount soldiers in the soldier roster, and all data of the side systems)." }
  Write-Host ""
  Write-Host "Update complete. $count files updated." -ForegroundColor Green
  Write-Host "Matrix updated to: $toEn."
  Write-Host $keptTextEn
  Write-Host "Open Matrix from the regular folder, not from the update folder."
  Show-Done "העדכון הושלם.`r`nהמטריקס עודכן: $toText.`r`n$keptText`r`n`r`nפתחו את «מטריקס» מהתיקייה הרגילה, לא מתיקיית העדכון."
} finally {
  if ($script:work) {
    try { Remove-Item -LiteralPath $script:work -Recurse -Force } catch {}
  }
}
