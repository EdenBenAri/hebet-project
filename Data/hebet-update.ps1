# עדכון גרסה של המטריקס בלי לגעת בנתונים של הלקוח.
#
# אצל הלקוח (הסקריפט רץ מתוך חבילת העדכון):
#   עדכון את המערכת שלי.bat  →  מדביקים או בוחרים את התיקייה שבה המטריקס כבר מותקן.
#
# אצל מי שכבר מותקן (גרירה על Data\עדכון גרסה.bat):
#   powershell -File hebet-update.ps1 -Source <תיקייה או zip>
#
# מה מתעדכן: כל המטריקס - המסך הראשי, תקן מצבה זרועי, כל המערכות שנוספו
# (ניהול פרויקטים וכל מערכת שתתווסף בעתיד), התמונות, המבזקון, יומן האירועים והקישורים.
#
# מה לא נדרס לעולם:
#   hebet-data.txt          - הנתונים של תקן מצבה זרועי
#   system-data\            - הנתונים של כל המערכות שנוספו (למשל ניהול פרויקטים)
#   backups\                - כל הגיבויים
#   hebet-server.log
#   app-location.json       - תיקיית התוכנה שהמנהל הגדיר (מגיע בעדכון רק ללקוח שאין לו עדיין)
# אירועים, תמונות, הודעות מבזקון וקישורים שהלקוח הוסיף בעצמו נשארים, ומה שבא
# בעדכון מתווסף אליהם (מיזוג לפי מזהה). מערכת שהלקוח הסיר לא חוזרת בעדכון.
# לפני כל עדכון נשמר עותק מלא של תיקיית Data ב-backups\pre-update-<תאריך>.
# את המרת הנתונים למבנה חדש עושה המערכת עצמה בפתיחה הבאה.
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
# Home-screen content that is merged with what the client added, not replaced.
$contentFiles = @("events\events.json", "hero\hero.json", "footer-links.json")

$script:backup = ""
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

function Resolve-InstallData([string]$path) {
  $path = Normalize $path
  if (-not $path) { return "" }
  if ((Test-Path -LiteralPath (Join-Path $path "Data\index.html")) -and (Test-Path -LiteralPath (Join-Path $path "Data\hebet-server.ps1"))) {
    return (Normalize (Join-Path $path "Data"))
  }
  $leaf = Split-Path -Leaf $path
  if ($leaf -eq "Data" -and (Test-Path -LiteralPath (Join-Path $path "index.html")) -and (Test-Path -LiteralPath (Join-Path $path "hebet-server.ps1"))) {
    return $path
  }
  return ""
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

function Write-JsonFile([string]$path, $obj) {
  $dir = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $obj -Depth 8 -Compress), $utf8)
}

function Get-AppVersion([string]$dir) {
  try {
    $html = [System.IO.File]::ReadAllText((Join-Path $dir "index.html"))
    $m = [regex]::Match($html, 'var APP_VERSION = "([^"]+)"')
    if ($m.Success) { return $m.Groups[1].Value }
  } catch {}
  return "?"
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

# "מטריקס 1.1" from Data\version.json. The number written by this update replaces it.
function Get-MatrixVersionText([string]$dataDir) {
  $info = Read-JsonFile (Join-Path $dataDir "version.json")
  $ver = ""
  $built = ""
  if ($info) { $ver = [string]$info.version; $built = [string]$info.built }
  $text = "גרסה קודמת (" + (Get-AppVersion $dataDir) + ")"
  if ($ver) { $text = "מטריקס " + $ver }
  if ($built) {
    try { $text += " מ-" + ([DateTime]::Parse($built)).ToString("dd/MM/yyyy") } catch {}
  }
  return $text
}

# Same facts as Get-MatrixVersionText, in English, for the CMD window.
# Hebrew in cmd.exe is garbled; the dialog boxes stay in Hebrew.
function Get-VersionEnglish([string]$dataDir) {
  $info = Read-JsonFile (Join-Path $dataDir "version.json")
  $ver = ""
  $built = ""
  if ($info) { $ver = [string]$info.version; $built = [string]$info.built }
  $text = "previous version (" + (Get-AppVersion $dataDir) + ")"
  if ($ver) { $text = "Matrix " + $ver }
  if ($built) {
    try { $text += " from " + ([DateTime]::Parse($built)).ToString("dd/MM/yyyy") } catch {}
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

# The systems in a Data folder: id, title, and whether the folder is an added system.
function Get-SystemList([string]$dataDir) {
  $list = @()
  $dir = Join-Path $dataDir "systems"
  if (-not (Test-Path -LiteralPath $dir)) { return $list }
  foreach ($folder in @(Get-ChildItem -LiteralPath $dir -Directory -Force | Sort-Object Name)) {
    $meta = Read-JsonFile (Join-Path $folder.FullName "meta.json")
    if (-not $meta) { continue }
    $list += [pscustomobject]@{
      Id = $folder.Name
      Title = [string]$meta.title
      Added = ($folder.Name -like "sys-*")
    }
  }
  return $list
}

function Get-MetaText($meta, [string]$name) {
  if (-not $meta) { return "" }
  if (-not ($meta.PSObject.Properties.Name -contains $name)) { return "" }
  return ([string]$meta.$name).Trim()
}

# When a system was last changed in a Data folder: the date of its version update
# from the home screen, else the newest file of its pages.
function Get-SystemDate([string]$dataDir, [string]$id, $meta) {
  $text = Get-MetaText $meta "updated"
  if ($text) { try { return [DateTime]::Parse($text) } catch {} }
  $files = Join-Path (Join-Path (Join-Path $dataDir "systems") $id) "files"
  $newest = [DateTime]::MinValue
  if (Test-Path -LiteralPath $files) {
    Get-ChildItem -LiteralPath $files -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
      if ($_.LastWriteTime -gt $newest) { $newest = $_.LastWriteTime }
    }
  }
  return $newest
}

# True when the client updated this system from the home screen («עדכון גרסה») to
# something newer than what this package carries. Its pages then stay as they are:
# a Matrix update never takes a system back to an older version.
function Test-ClientSystemNewer([string]$clientData, [string]$packageData, [string]$id) {
  $clientMeta = Read-JsonFile (Join-Path (Join-Path (Join-Path $clientData "systems") $id) "meta.json")
  $packageMeta = Read-JsonFile (Join-Path (Join-Path (Join-Path $packageData "systems") $id) "meta.json")
  if (-not $clientMeta -or -not (Get-MetaText $clientMeta "updated")) { return $false }
  $clientVer = Get-MetaText $clientMeta "version"
  $packageVer = Get-MetaText $packageMeta "version"
  if ($clientVer -and $packageVer) { return ((Compare-VersionText $packageVer $clientVer) -lt 0) }
  return ((Get-SystemDate $clientData $id $clientMeta) -gt (Get-SystemDate $packageData $id $packageMeta))
}

function Test-SkippedRelative([string]$rel) {
  if (-not $rel) { return $true }
  $parts = $rel.ToLowerInvariant().Split('\')
  if ($parts[0] -eq "backups" -or $parts[0] -eq ".git" -or $parts[0] -eq "system-data" -or $parts[0] -eq "logins") { return $true }
  $name = $parts[$parts.Length - 1]
  if ($name -like "hebet-data*") { return $true }
  if ($name -eq "hebet-server.log") { return $true }
  # Who sees which system, and the order of the cards, belong to the client.
  if ($parts.Length -eq 1 -and ($name -eq "permissions.json" -or $name -eq "system-order.json")) { return $true }
  if ($name -like "*.tmp" -or $name -eq "thumbs.db" -or $name -eq "desktop.ini") { return $true }
  return $false
}

function Assert-SoftwareFile([string]$dest) {
  $name = [System.IO.Path]::GetFileName($dest).ToLowerInvariant()
  if ($name -like "hebet-data*" -or $name -eq "hebet-server.log") {
    throw "Refusing to overwrite $name"
  }
  $full = [System.IO.Path]::GetFullPath($dest).ToLowerInvariant()
  if ($full.Contains("\system-data\") -or $full.Contains("\backups\") -or $full.Contains("\data\logins\")) {
    throw "Refusing to write into a data folder: $dest"
  }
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

# עוצר רק את שרת השמירה של התיקייה הזו. לא נוגע בתיקייה אחרת ולא בתהליך המערכת.
function Stop-ProjectServer([string]$dataRoot) {
  $wanted = (Normalize $dataRoot).ToLowerInvariant()
  $scriptPath = (Normalize (Join-Path $dataRoot "hebet-server.ps1")).ToLowerInvariant()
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
    if ($other -ne $wanted) { continue }
    $found = $true
    Request-Shutdown $port $dataRoot | Out-Null
    $reported = 0
    try { $reported = [int]$parsed.pid } catch { $reported = 0 }
    if ($reported -gt 4) { Stop-HebetProcess $reported | Out-Null }
  }
  try {
    $procs = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
      $_.ProcessId -gt 4 -and $_.CommandLine -and $_.CommandLine.ToLowerInvariant().IndexOf($scriptPath) -ge 0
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
      if ($other -eq $wanted) { return $false }
    } catch {}
  }
  Write-Host "The background save was stopped, so the new version loads the next time you open the app."
  return $true
}

function Restore-ClientData([string]$dataFile, [bool]$hadData) {
  if ($hadData) {
    $bak = Join-Path $script:backup "hebet-data.txt"
    if ((Test-Path -LiteralPath $bak) -and $script:backup) {
      Copy-Item -LiteralPath $bak -Destination $dataFile -Force
    }
  } elseif (Test-Path -LiteralPath $dataFile) {
    Remove-Item -LiteralPath $dataFile -Force
  }
}

# Hashes of every file in a folder (relative path -> SHA256), to prove it was not touched.
function Get-FolderHashes([string]$dir) {
  $map = @{}
  if (-not (Test-Path -LiteralPath $dir)) { return $map }
  $base = (Normalize $dir) + '\'
  Get-ChildItem -LiteralPath $dir -Recurse -File -Force | ForEach-Object {
    $map[$_.FullName.Substring($base.Length)] = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
  }
  return $map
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
    $d = $p
    if ((Test-Path -LiteralPath $d -PathType Container) -and (Test-Path -LiteralPath (Join-Path $d "Data\index.html"))) { $d = Join-Path $d "Data" }
    if ((Test-Path -LiteralPath $d -PathType Container) -and -not (Test-Path -LiteralPath (Join-Path $d "index.html"))) { return "בתיקייה הזו אין גרסה של המטריקס." }
    return ""
  }
}
if (-not $Source) { Cancel "No new version was selected. Nothing was changed." }

if ($PickTarget -and -not $Target) {
  $Target = Ask-FolderPath "עדכון המטריקס - איפה הוא מותקן" "הדביקו את כתובת התיקייה שבה המטריקס כבר מותקן אצלכם (זו שמכילה את «מטריקס» או «מערכות הבט», ואת תיקיית Data), או לחצו «עיון» ובחרו אותה." {
    param($p)
    if (-not (Resolve-InstallData $p)) { return "בתיקייה הזו אין מטריקס מותקן. צריך את התיקייה שמכילה את Data." }
    return ""
  }
}
if (-not $Target) { $Target = $scriptDir }
if (-not $Target) { Cancel "The existing folder was not selected. Nothing was changed." }

$installData = Resolve-InstallData $Target
if (-not $installData) { Fail "No Matrix installation was found in the selected folder. It must contain Data\index.html." }
$installRoot = Split-Path -Parent $installData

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
    $inner = @(Get-ChildItem -LiteralPath $src -Force)
    if ($inner.Count -eq 1 -and $inner[0].PSIsContainer) { $src = $inner[0].FullName }
  }

  $srcOuter = ""
  $srcData = $src
  if (Test-Path -LiteralPath (Join-Path $src "Data\index.html")) {
    $srcOuter = $src
    $srcData = Join-Path $src "Data"
  }
  $srcData = Normalize $srcData
  if ($srcOuter) { $srcOuter = Normalize $srcOuter }

  if (-not (Test-Path -LiteralPath (Join-Path $srcData "index.html"))) {
    Fail "The selected folder has no index.html. This is not a Matrix version."
  }
  if ((Same-Folder $srcData $installData) -or ($srcOuter -and (Same-Folder $srcOuter $installRoot))) {
    Fail "The source folder is the Matrix folder itself. Choose the existing installation, not the update folder."
  }
  if ((Inside $installData $srcData) -or ($srcOuter -and (Inside $installData $srcOuter)) -or (Inside $srcData $installData)) {
    Fail "The update folder and the Matrix folder are inside each other. Extract the update to a separate place."
  }

  # ---- Version number (typed in this CMD window, then saved into version.json) ----
  $installedVer = ""
  $packageVer = ""
  $installedInfo = Read-JsonFile (Join-Path $installData "version.json")
  $packageInfo = Read-JsonFile (Join-Path $srcData "version.json")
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
  $fromText = Get-MatrixVersionText $installData
  $toText = Format-ChosenVersion $chosenVersion $chosenBuilt $false
  $dataFile = Join-Path $installData "hebet-data.txt"
  $soldierCount = Get-SoldierCount $dataFile
  $systemDataDir = Join-Path $installData "system-data"
  $baselineFile = Join-Path $systemDataDir "update-baseline.json"
  $baseline = Read-JsonFile $baselineFile
  $removedDir = Join-Path $installData "backups\removed-systems"

  $packageSystems = @(Get-SystemList $srcData)
  $clientSystems = @(Get-SystemList $installData)
  $clientIds = @($clientSystems | ForEach-Object { $_.Id })
  $baselineSystems = @(Get-Items $baseline "systems")
  # A system the client removed (it went to backups\removed-systems) does not come back.
  $skipSystems = @{}
  foreach ($sys in $packageSystems) {
    if ($clientIds -contains $sys.Id) { continue }
    $removedHere = (Test-Path -LiteralPath $removedDir) -and @(Get-ChildItem -LiteralPath $removedDir -Directory -Filter ($sys.Id + "-*") -ErrorAction SilentlyContinue).Count -gt 0
    if ($removedHere -or $baselineSystems -contains $sys.Id) { $skipSystems[$sys.Id] = $true }
  }
  # A system that an earlier update installed and that is no longer in the update was removed by its makers.
  $retireSystems = @($clientSystems | Where-Object { $baselineSystems -contains $_.Id -and -not (@($packageSystems | ForEach-Object { $_.Id }) -contains $_.Id) })

  # Systems the client already updated to a newer version keep their pages and card.
  $keepSystems = @{}
  # The card as the client has it, so a picture chosen for the card stays.
  $clientMetaBefore = @{}
  foreach ($sys in $packageSystems) {
    if (-not $sys.Added -or $skipSystems.ContainsKey($sys.Id) -or $clientIds -notcontains $sys.Id) { continue }
    $clientMetaBefore[$sys.Id] = Read-JsonFile (Join-Path (Join-Path (Join-Path $installData "systems") $sys.Id) "meta.json")
    if (Test-ClientSystemNewer $installData $srcData $sys.Id) {
      $keepSystems[$sys.Id] = Get-MetaText $clientMetaBefore[$sys.Id] "version"
    }
  }

  $names = New-Object System.Collections.ArrayList
  $namesEn = New-Object System.Collections.ArrayList
  [void]$names.Add("תקן מצבה זרועי")
  [void]$namesEn.Add("Soldier roster")
  foreach ($sys in $packageSystems) {
    if (-not $sys.Added -or $skipSystems.ContainsKey($sys.Id)) { continue }
    $label = $sys.Title
    $labelEn = Console-Name $sys.Title $sys.Id
    if ($clientIds -notcontains $sys.Id) { $label += " (חדשה)"; $labelEn += " (new)" }
    if ($keepSystems.ContainsKey($sys.Id)) {
      $kv = $keepSystems[$sys.Id]
      $label += $(if ($kv) { " (נשארת בגרסה $kv שכבר עודכנה אצלכם)" } else { " (נשארת בגרסה שכבר עודכנה אצלכם)" })
      $labelEn += $(if ($kv) { " (keeps your newer version $kv)" } else { " (keeps your newer version)" })
    }
    [void]$names.Add($label)
    [void]$namesEn.Add($labelEn)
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
  foreach ($sys in $clientSystems) {
    if (-not $sys.Added) { continue }
    $store = Join-Path (Join-Path $systemDataDir $sys.Id) "hebet-data-storage.json"
    if (Test-Path -LiteralPath $store) {
      $kb = [Math]::Max(1, [Math]::Round((Get-Item -LiteralPath $store).Length / 1KB))
      [void]$keptLines.Add("• " + $sys.Title + ": נתונים שמורים ($kb KB)")
      [void]$keptLinesEn.Add("- " + (Console-Name $sys.Title $sys.Id) + ": saved data ($kb KB)")
    }
  }
  [void]$keptLines.Add("• אירועים, תמונות, הודעות מבזקון וקישורים שהוספתם")
  [void]$keptLinesEn.Add("- Events, images, flash messages, and links you added")

  $fromEn = Get-VersionEnglish $installData
  $toEn = Format-ChosenVersion $chosenVersion $chosenBuilt $true
  $question = "לעדכן את המטריקס?`r`n`r`n$installRoot`r`nמ: $fromText`r`nל: $toText`r`n`r`n" +
    "מה מתעדכן: " + ($names -join ", ") + "`r`n`r`n" +
    "הנתונים שלכם נשארים כמו שהם ולא יידרסו:`r`n" + ($keptLines -join "`r`n") + "`r`n`r`n" +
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
  Write-Host ""
  Write-Host "A full copy of the folder is saved to backups before the update."
  if (-not $Yes) {
    if (-not (Ask-Yes $question)) { Cancel "Update cancelled. Nothing was changed." }
  }

  if (-not (Stop-ProjectServer $installData)) {
    Write-Host "The background save is still running. Data files will not be replaced." -ForegroundColor Yellow
  }

  # ---- Backup of everything first ------------------------------------------------
  $backupRoot = Join-Path $installData "backups"
  $kept = @{}
  if (Test-Path -LiteralPath $backupRoot) {
    Get-ChildItem -LiteralPath $backupRoot -Recurse -File -Force | ForEach-Object {
      $kept[$_.FullName] = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    }
  }
  $systemDataBefore = Get-FolderHashes $systemDataDir

  $script:backup = Join-Path $installData ("backups\pre-update-" + $stamp)
  New-Item -ItemType Directory -Path $script:backup -Force | Out-Null
  $toBackup = @(Get-ChildItem -LiteralPath $installData -Force | Where-Object { $_.Name -ne "backups" -and $_.Name -ne ".git" })
  $done = 0
  foreach ($item in $toBackup) {
    Write-Progress -Id 1 -Activity "Matrix update" -Status "Step 1 of 2: saving a full backup" -PercentComplete ([int](100 * $done / [Math]::Max(1, $toBackup.Count)))
    Copy-Item -LiteralPath $item.FullName -Destination $script:backup -Recurse -Force
    $done++
  }
  Write-Progress -Id 1 -Activity "Matrix update" -Status "Step 1 of 2: backup saved" -PercentComplete 100
  $outerBackup = Join-Path $script:backup "_outer"
  Get-ChildItem -LiteralPath $installRoot -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
    if (-not (Test-Path -LiteralPath $outerBackup)) { New-Item -ItemType Directory -Path $outerBackup -Force | Out-Null }
    Copy-Item -LiteralPath $_.FullName -Destination $outerBackup -Force
  }

  $hadData = Test-Path -LiteralPath $dataFile
  $dataHash = ""
  if ($hadData) {
    $dataHash = (Get-FileHash -LiteralPath $dataFile -Algorithm SHA256).Hash
    $copyHash = (Get-FileHash -LiteralPath (Join-Path $script:backup "hebet-data.txt") -Algorithm SHA256).Hash
    if ($dataHash -ne $copyHash) { Fail "The backup of hebet-data.txt does not match the original." }
  }
  $backupSystemData = Get-FolderHashes (Join-Path $script:backup "system-data")
  foreach ($rel in @($systemDataBefore.Keys)) {
    if ($backupSystemData[$rel] -ne $systemDataBefore[$rel]) { Fail "The backup of system data does not match the original ($rel)." }
  }
  Write-Host "Backup saved to: $($script:backup)"

  # Home-screen content as the client has it now (before the update copies anything).
  $clientContent = @{}
  foreach ($rel in $contentFiles) { $clientContent[$rel] = Read-JsonFile (Join-Path $installData $rel) }

  # ---- Copying the new version ------------------------------------------------------
  $script:changed = $true
  $count = 0
  try {
    # A system that comes in the update gets exactly the files of the update: its old
    # files go (they are in the backup above), so nothing stale stays behind.
    # Its data in system-data is not touched.
    foreach ($sys in $packageSystems) {
      if ($skipSystems.ContainsKey($sys.Id) -or $keepSystems.ContainsKey($sys.Id)) { continue }
      $oldFiles = Join-Path (Join-Path (Join-Path $installData "systems") $sys.Id) "files"
      $newFiles = Join-Path (Join-Path (Join-Path $srcData "systems") $sys.Id) "files"
      if ((Test-Path -LiteralPath $oldFiles) -and (Test-Path -LiteralPath $newFiles)) {
        Remove-Item -LiteralPath $oldFiles -Recurse -Force
      }
    }

    $contentLower = @($contentFiles | ForEach-Object { $_.ToLowerInvariant() })
    $srcFiles = @(Get-ChildItem -LiteralPath $srcData -Recurse -File -Force)
    $seen = 0
    $srcFiles | ForEach-Object {
      $seen++
      if ($seen % 5 -eq 1 -or $seen -eq $srcFiles.Count) {
        Write-Progress -Id 1 -Activity "Matrix update" -Status ("Step 2 of 2: installing the new version ($seen of " + $srcFiles.Count + " files)") -PercentComplete ([int](100 * $seen / [Math]::Max(1, $srcFiles.Count)))
      }
      $rel = $_.FullName.Substring($srcData.Length).TrimStart('\')
      if (Test-SkippedRelative $rel) { return }
      # The folder(s) the Matrix opens from (admin setting): the client's own once set.
      # The update brings the setting only to a client that has none yet.
      if ($rel -ieq "app-location.json" -and (Test-Path -LiteralPath (Join-Path $installData $rel))) { return }
      if ($contentLower -contains $rel.ToLowerInvariant()) { return }
      $parts = $rel.Split('\')
      if ($parts.Length -ge 2 -and $parts[0] -eq "systems" -and ($skipSystems.ContainsKey($parts[1]) -or $keepSystems.ContainsKey($parts[1]))) { return }
      $dest = Join-Path $installData $rel
      Assert-SoftwareFile $dest
      $destDir = Split-Path -Parent $dest
      if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
      Copy-Item -LiteralPath $_.FullName -Destination $dest -Force
      $count++
    }

    # A picture the client chose for a card (card-icon.*) stays on the card.
    foreach ($id in @($clientMetaBefore.Keys)) {
      if ($keepSystems.ContainsKey($id)) { continue }
      $icon = Get-MetaText $clientMetaBefore[$id] "icon"
      if (-not $icon.StartsWith("card-icon")) { continue }
      $sysDir = Join-Path (Join-Path $installData "systems") $id
      if (-not (Test-Path -LiteralPath (Join-Path $sysDir $icon) -PathType Leaf)) { continue }
      $metaPath = Join-Path $sysDir "meta.json"
      $newMeta = Read-JsonFile $metaPath
      if (-not $newMeta) { continue }
      if ($newMeta.PSObject.Properties.Name -contains "icon") { $newMeta.icon = $icon }
      else { $newMeta | Add-Member -NotePropertyName "icon" -NotePropertyValue $icon }
      Write-JsonFile $metaPath $newMeta
    }

    # Systems removed by the people who make the updates go to backups\removed-systems
    # (their data stays in system-data, so putting the folder back restores them).
    foreach ($sys in $retireSystems) {
      $dir = Join-Path (Join-Path $installData "systems") $sys.Id
      if (-not (Test-Path -LiteralPath $dir)) { continue }
      if (-not (Test-Path -LiteralPath $removedDir)) { New-Item -ItemType Directory -Path $removedDir -Force | Out-Null }
      Move-Item -LiteralPath $dir -Destination (Join-Path $removedDir ($sys.Id + "-" + $stamp))
      Write-Host ("System """ + (Console-Name $sys.Title $sys.Id) + """ was removed from the new version and moved to backups.")
    }

    # Home-screen content: what came in the update together with what the client added.
    $events = Merge-ById (Get-Items (Read-JsonFile (Join-Path $srcData "events\events.json")) "events") (Get-Items $clientContent["events\events.json"] "events") (Get-Items $baseline "events")
    Write-JsonFile (Join-Path $installData "events\events.json") ([ordered]@{ events = @($events.Items) })

    $pkgHero = Read-JsonFile (Join-Path $srcData "hero\hero.json")
    $slides = Merge-ById (Get-Items $pkgHero "slides") (Get-Items $clientContent["hero\hero.json"] "slides") (Get-Items $baseline "slides")
    $flash = Merge-ById (Get-Items $pkgHero "flash") (Get-Items $clientContent["hero\hero.json"] "flash") (Get-Items $baseline "flash")
    Write-JsonFile (Join-Path $installData "hero\hero.json") ([ordered]@{ slides = @($slides.Items); flash = @($flash.Items) })
    foreach ($slide in $slides.Dropped) {
      $img = Join-Path $installData ("hero\" + [System.IO.Path]::GetFileName([string]$slide.file))
      if (-not (Test-Path -LiteralPath $img -PathType Leaf)) { continue }
      $bin = Join-Path $installData "backups\removed-hero"
      if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
      Move-Item -LiteralPath $img -Destination (Join-Path $bin ([System.IO.Path]::GetFileName($img))) -Force
    }

    $links = Merge-ById (Get-Items (Read-JsonFile (Join-Path $srcData "footer-links.json")) "links") (Get-Items $clientContent["footer-links.json"] "links") (Get-Items $baseline "links")
    Write-JsonFile (Join-Path $installData "footer-links.json") ([ordered]@{ links = @($links.Items) })

    # ---- Files beside Data (the launcher) ------------------------------------------
    $skipOuter = @("עדכון את המערכת שלי.bat", "hebet-pack.ps1", "הכנת עדכון ללקוח.bat", ".gitignore", "איך מעדכנים.txt")
    if ($srcOuter) {
      Get-ChildItem -LiteralPath $srcOuter -File -Force | ForEach-Object {
        if ($_.Name.StartsWith(".")) { return }
        if ($skipOuter -contains $_.Name) { return }
        if (Test-SkippedRelative $_.Name) { return }
        $dest = Join-Path $installRoot $_.Name
        Assert-SoftwareFile $dest
        if (Test-Path -LiteralPath $dest) { try { (Get-Item -LiteralPath $dest -Force).Attributes = "Normal" } catch {} }
        Copy-Item -LiteralPath $_.FullName -Destination $dest -Force
        $count++
      }
    }
    $instructions = Join-Path $installRoot "איך מעדכנים.txt"
    if (Test-Path -LiteralPath $instructions) { Remove-Item -LiteralPath $instructions -Force }

    # The number typed in this window wins over the 1.1 that arrived inside the package.
    $appName = "מטריקס"
    if ($packageInfo -and $packageInfo.name) { $appName = [string]$packageInfo.name }
    elseif ($installedInfo -and $installedInfo.name) { $appName = [string]$installedInfo.name }
    Write-JsonFile (Join-Path $installData "version.json") ([ordered]@{
      name = $appName
      version = $chosenVersion
      built = $chosenBuilt
    })
  } catch {
    Restore-ClientData $dataFile $hadData
    Fail ("Copy failed: " + $_.Exception.Message)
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
  $packageData = Join-Path $srcData "hebet-data.txt"
  $packageHash = ""
  if (Test-Path -LiteralPath $packageData) {
    $packageHash = (Get-FileHash -LiteralPath $packageData -Algorithm SHA256).Hash
  }
  if ($hadData) {
    if (-not (Test-Path -LiteralPath $dataFile)) {
      Restore-ClientData $dataFile $true
      Fail "hebet-data.txt was deleted during the update and has been restored from the backup."
    }
    $afterHash = (Get-FileHash -LiteralPath $dataFile -Algorithm SHA256).Hash
    if ($packageHash -and $afterHash -eq $packageHash -and $afterHash -ne $dataHash) {
      Restore-ClientData $dataFile $true
      Fail "The package data file overwrote your data. The file was restored from the backup."
    }
    if ($afterHash -ne $dataHash) {
      $soldierCount = Get-SoldierCount $dataFile
      Write-Host "The app saved data during the update. The newer save was kept."
    }
  } elseif (Test-Path -LiteralPath $dataFile) {
    $afterHash = (Get-FileHash -LiteralPath $dataFile -Algorithm SHA256).Hash
    if (-not $packageHash -or $afterHash -eq $packageHash) {
      Restore-ClientData $dataFile $false
      Fail "A data file from the update package was created and has been removed."
    }
  }

  $systemDataAfter = Get-FolderHashes $systemDataDir
  foreach ($rel in @($systemDataBefore.Keys)) {
    if ($systemDataAfter[$rel] -ne $systemDataBefore[$rel]) {
      $from = Join-Path (Join-Path $script:backup "system-data") $rel
      $to = Join-Path $systemDataDir $rel
      $toDir = Split-Path -Parent $to
      if (-not (Test-Path -LiteralPath $toDir)) { New-Item -ItemType Directory -Path $toDir -Force | Out-Null }
      Copy-Item -LiteralPath $from -Destination $to -Force
      Fail "System data changed during the update and was restored from the backup: $rel"
    }
  }

  foreach ($path in @($kept.Keys)) {
    if (-not (Test-Path -LiteralPath $path)) {
      Fail "An existing backup was deleted during the update: $path"
    }
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    if ($hash -ne $kept[$path]) {
      Fail "An existing backup was changed during the update: $path"
    }
  }

  # What this update installed, so the next update knows what the client removed.
  $installedSystems = @($packageSystems | Where-Object { -not $skipSystems.ContainsKey($_.Id) } | ForEach-Object { $_.Id }) + @($baselineSystems | Where-Object { $skipSystems.ContainsKey([string]$_) })
  $pkgEvents = Get-Items (Read-JsonFile (Join-Path $srcData "events\events.json")) "events"
  $pkgLinks = Get-Items (Read-JsonFile (Join-Path $srcData "footer-links.json")) "links"
  try {
    Write-JsonFile $baselineFile ([ordered]@{
      updated = (Get-Date).ToString("s")
      version = $toText
      systems = @($installedSystems | Select-Object -Unique)
      events = @(Get-Ids $pkgEvents)
      slides = @(Get-Ids (Get-Items $pkgHero "slides"))
      flash = @(Get-Ids (Get-Items $pkgHero "flash"))
      links = @(Get-Ids $pkgLinks)
    })
  } catch {
    Write-Host "Could not save the update record (update-baseline.json). The update itself finished." -ForegroundColor Yellow
  }

  Write-Progress -Id 1 -Activity "Matrix update" -Completed
  $keptText = if ($soldierCount -lt 0) { "לא היה קובץ נתונים של תקן מצבה זרועי, ולא נוצר אחד במקומו." } else { "הנתונים נשארו כמו שהיו ($soldierCount חיילים בתקן מצבה זרועי, וכל הנתונים של המערכות האחרות)." }
  $keptTextEn = if ($soldierCount -lt 0) { "There was no soldier-roster data file, and none was created." } else { "Your data was kept ($soldierCount soldiers in the soldier roster, and all data in the other systems)." }
  Write-Host ""
  Write-Host "Update complete. $count files updated." -ForegroundColor Green
  Write-Host "Matrix updated to: $toEn."
  Write-Host $keptTextEn
  Write-Host "Open Matrix from the regular folder, not from the update folder."
  $keepNote = ""
  foreach ($sys in $packageSystems) {
    if (-not $keepSystems.ContainsKey($sys.Id)) { continue }
    $kv = $keepSystems[$sys.Id]
    $keepNote += "`r`n«" + $sys.Title + "» נשארה בגרסה " + $(if ($kv) { $kv + " " } else { "" }) + "שכבר עודכנה אצלכם (חדשה מזו שבחבילה)."
    Write-Host ("Kept your newer version of " + (Console-Name $sys.Title $sys.Id) + $(if ($kv) { " ($kv)" } else { "" }) + ".")
  }
  Show-Done "העדכון הושלם.`r`nהמטריקס עודכן: $toText.`r`n$keptText$keepNote`r`n`r`nפתחו את «מטריקס» מהתיקייה הרגילה, לא מתיקיית העדכון."
} finally {
  if ($script:work) {
    try { Remove-Item -LiteralPath $script:work -Recurse -Force } catch {}
  }
}
