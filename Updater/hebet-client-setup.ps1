# מכין את קובץ ההתקנה החד-פעמי ללקוחות: «מטריקס - התקנה במחשב.hta».
# הנתיב של תיקיית המטריקס ברשת נכתב בתוך הקובץ, ולכן הלקוח לא צריך לדעת איפה התיקייה:
# הוא לוחץ על הקובץ פעם אחת, והמטריקס עולה, מוגדר לעלות לבד בכל הפעלה של המחשב,
# ונוסף קיצור בשולחן העבודה. מאותו רגע הסימנייה בדפדפן עובדת תמיד.
#
# הרצה:   הכנת קובץ התקנה ללקוחות.bat   (מתוך תיקיית הפרויקט שנמצאת ברשת)
# אפשר גם:  powershell -File hebet-client-setup.ps1 [-NetworkPath \\server\share\...] [-OutDir <תיקייה>]
param(
  [string]$NetworkPath,
  [string]$OutDir,
  [switch]$NoDesktop
)
$ErrorActionPreference = "Stop"

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$root = [System.IO.Path]::GetFullPath((Split-Path -Parent $scriptDir)).TrimEnd('\')
$templatePath = Join-Path $scriptDir "client-setup.template.hta"
$fileName = "מטריקס - התקנה במחשב.hta"

function Fail([string]$msg) {
  Write-Host $msg -ForegroundColor Red
  exit 1
}

# A drive letter is different on every computer; the file must carry the network path (\\server\share\...).
function Get-NetworkPath([string]$path) {
  $full = [System.IO.Path]::GetFullPath($path).TrimEnd('\')
  if ($full.StartsWith("\\")) { return $full }
  $drive = $full.Substring(0, 2)
  try {
    $disk = Get-CimInstance Win32_LogicalDisk -Filter ("DeviceID='" + $drive + "'") -ErrorAction Stop
    if ($disk -and $disk.ProviderName) { return ([string]$disk.ProviderName).TrimEnd('\') + $full.Substring(2) }
  } catch {}
  return ""
}

if (-not (Test-Path -LiteralPath $templatePath -PathType Leaf)) { Fail "לא נמצאה התבנית: $templatePath" }
if (-not (Test-Path -LiteralPath (Join-Path $root "Matrix\server\hebet-server.ps1") -PathType Leaf)) { Fail "לא נמצא Matrix\server\hebet-server.ps1 בתיקייה: $root" }

$unc = $(if ($NetworkPath) { $NetworkPath.Trim().Trim('"').TrimEnd('\') } else { Get-NetworkPath $root })
if (-not $unc) {
  Fail ("התיקייה הזו נמצאת בדיסק מקומי ולא ברשת:`r`n" + $root + "`r`n" +
    "קובץ התקנה צריך את הנתיב ברשת (\\שרת\שיתוף\...) כדי שיעבוד אצל הלקוחות. הריצו את הכלי מהתיקייה המשותפת ברשת,`r`n" +
    "או ציינו את הנתיב: hebet-client-setup.ps1 -NetworkPath \\server\share\folder")
}
if (-not $unc.StartsWith("\\")) { Fail "הנתיב חייב להיות נתיב רשת שמתחיל ב-\\ : $unc" }
if (-not (Test-Path -LiteralPath (Join-Path $unc "Matrix\server\hebet-server.ps1") -PathType Leaf)) {
  Fail "הנתיב ברשת לא מגיע לתיקיית המטריקס (לא נמצא Matrix\server\hebet-server.ps1): $unc"
}

# A JavaScript string: backslashes and quotes escaped, every non-ASCII letter as \uXXXX (safe in any encoding).
function ConvertTo-JsString([string]$text) {
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $text.ToCharArray()) {
    $code = [int]$ch
    if ($ch -eq '\') { [void]$sb.Append('\\') }
    elseif ($ch -eq '"') { [void]$sb.Append('\"') }
    elseif ($code -lt 32 -or $code -gt 126) { [void]$sb.Append('\u' + $code.ToString("x4")) }
    else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}

$template = [System.IO.File]::ReadAllText($templatePath, [System.Text.Encoding]::UTF8)
if (-not $template.Contains("@@FIXED_ROOT@@")) { Fail "בתבנית חסר הסימון @@FIXED_ROOT@@" }
$html = $template.Replace("@@FIXED_ROOT@@", (ConvertTo-JsString $unc))
$utf8Bom = New-Object System.Text.UTF8Encoding $true

$targets = @()
if (-not $NoDesktop) { $targets += [Environment]::GetFolderPath("Desktop") }
if ($OutDir) { $targets += $OutDir }
else { $targets += $root }
$written = @()
foreach ($dir in ($targets | Select-Object -Unique)) {
  if (-not $dir) { continue }
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $out = Join-Path $dir $fileName
  [System.IO.File]::WriteAllText($out, $html, $utf8Bom)
  $written += $out
}

Write-Host ""
Write-Host "קובץ ההתקנה מוכן:" -ForegroundColor Green
foreach ($w in $written) { Write-Host ("  " + $w) }
Write-Host ""
Write-Host "הנתיב שנכתב בתוכו: $unc"
Write-Host "שולחים את הקובץ ללקוחות (בצ'אט, בקובץ ZIP או כקישור אליו מהתיקייה המשותפת; דוא""ל ארגוני חוסם לרוב קובצי hta)."
Write-Host "כל לקוח לוחץ עליו פעם אחת. אחרי זה הסימנייה עובדת גם אחרי הפעלה מחדש."
