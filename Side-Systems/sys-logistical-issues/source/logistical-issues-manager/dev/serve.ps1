# Development server for the manager side - outside the Matrix.
#
# Serves this folder at /, the user side (..\logistical-issues-user) at /user/, and answers
# /api/whoami the way the Matrix server does. Both pages come from the same address, so they
# share the browser's localStorage: a request sent from /user/ shows up here, and a status
# changed here shows up in "הפניות שלי" there - the same exchange the Matrix does in production.
#
#   powershell -ExecutionPolicy Bypass -File dev\serve.ps1
#   powershell -ExecutionPolicy Bypass -File dev\serve.ps1 -MockName "עדן בן ארי - הבט/מנהל רשת"
#
# Then open http://127.0.0.1:18795/ (manager) and http://127.0.0.1:18795/user/ (user).
param(
  [int]$Port = 18795,
  [string]$MockName = "",
  [string]$UserRoot = ""
)

$ErrorActionPreference = "Stop"
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
if (-not $UserRoot) { $UserRoot = Join-Path $root "..\logistical-issues-user" }
$userRoot = [System.IO.Path]::GetFullPath($UserRoot)
$utf8 = New-Object System.Text.UTF8Encoding($false)
$types = @{
  ".html" = "text/html; charset=utf-8"; ".css" = "text/css; charset=utf-8"; ".js" = "application/javascript; charset=utf-8"
  ".json" = "application/json; charset=utf-8"; ".svg" = "image/svg+xml"; ".png" = "image/png"; ".woff2" = "font/woff2"
  ".webp" = "image/webp"; ".jpg" = "image/jpeg"; ".gif" = "image/gif"
}

function Get-Me {
  $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
  $user = $account.Split('\')[-1]
  $full = $user
  if ($MockName) { $full = $MockName }
  else {
    try {
      $disp = [string](Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI" -ErrorAction Stop).LastLoggedOnDisplayName
      if ($disp.Trim()) { $full = $disp.Trim() }
    } catch {}
  }
  $name = $full; $unit = ""
  $m = [regex]::Match($full, '^(.+?)\s+[-–—]\s+(.+)$')
  if ($m.Success) { $name = $m.Groups[1].Value.Trim(); $unit = $m.Groups[2].Value.Trim() }
  return [ordered]@{ account = $account; user = $user; domain = $env:USERDOMAIN; computer = $env:COMPUTERNAME; name = $name; full = $full; unit = $unit; title = ""; department = ""; source = "dev" }
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()
Write-Host "פניות לוגיסטיות - צד מנהל (dev): http://127.0.0.1:$Port/    צד משתמש: http://127.0.0.1:$Port/user/"
try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $res = $ctx.Response
    try {
      $path = [System.Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath)
      if ($path -eq "/api/whoami") {
        $bytes = $utf8.GetBytes((ConvertTo-Json -InputObject (Get-Me) -Compress))
        $res.ContentType = "application/json; charset=utf-8"
      } else {
        $base = $root
        if ($path -eq "/user") { $res.Redirect("/user/"); continue }
        if ($path.StartsWith("/user/")) { $base = $userRoot; $path = $path.Substring(5) }
        $rel = $path.TrimStart("/"); if (-not $rel) { $rel = "index.html" }
        $full = [System.IO.Path]::GetFullPath((Join-Path $base $rel))
        if (-not $full.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
          $res.StatusCode = 404; $bytes = $utf8.GetBytes("missing")
        } else {
          $bytes = [System.IO.File]::ReadAllBytes($full)
          $t = $types[[System.IO.Path]::GetExtension($full).ToLowerInvariant()]
          if ($t) { $res.ContentType = $t }
          $res.Headers["Cache-Control"] = "no-cache"
        }
      }
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
    } catch { $res.StatusCode = 500 } finally { $res.Close() }
  }
} finally { $listener.Stop() }
