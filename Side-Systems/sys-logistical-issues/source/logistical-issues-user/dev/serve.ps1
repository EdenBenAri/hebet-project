# Development server for פניות לוגיסטיות - outside the Matrix.
# Serves this folder and answers /api/whoami the way the Matrix server does,
# so the greeting and "my requests" work the same as inside the Matrix.
#
#   powershell -ExecutionPolicy Bypass -File dev\serve.ps1                     (the signed-in Windows account)
#   powershell -ExecutionPolicy Bypass -File dev\serve.ps1 -MockName "עדן בן ארי - הבט/מנהל רשת"
param(
  [int]$Port = 18790,
  [string]$MockName = ""
)

$ErrorActionPreference = "Stop"
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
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
Write-Host "פניות לוגיסטיות (dev): http://127.0.0.1:$Port/"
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
        $rel = $path.TrimStart("/"); if (-not $rel) { $rel = "index.html" }
        $full = [System.IO.Path]::GetFullPath((Join-Path $root $rel))
        if (-not $full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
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
