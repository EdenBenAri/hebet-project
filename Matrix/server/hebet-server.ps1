# The Matrix server: one small local server for the whole project folder.
# It serves the Matrix pages, the systems (Tekken and Side-Systems), the shared
# API (identity, permissions, storage) and loads one module per built-in system.
# No internet. The folder may be a local disk or a network share.
#
# Project layout (this file is <project>\Matrix\server\hebet-server.ps1):
#   Matrix\server    this server
#   Matrix\web       the Matrix pages and the files every system shares
#   Matrix\config    version.json, admin.json
#   Matrix\content   home screen content (events, hero, footer links)
#   Matrix\data      what this installation creates (logins, permissions, backups)
#   Side-Systems\    one folder per side system: files, data, backups
#   Side-Systems\Tekken\   תקן מצבה זרועי (built-in): app, server (module), data
# Web addresses stay as they always were (/portal.html, /index.html, /systems/<id>/...);
# Resolve-StaticPath below maps them onto these folders.
$ErrorActionPreference = "Stop"

$serverDir = $PSScriptRoot
if (-not $serverDir) { $serverDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$serverDir = [System.IO.Path]::GetFullPath($serverDir).TrimEnd('\')
$matrixDir = Split-Path -Parent $serverDir
$root = [System.IO.Path]::GetFullPath((Split-Path -Parent $matrixDir)).TrimEnd('\')
$rootFull = $root + '\'
$webDir = Join-Path $matrixDir "web"
$configDir = Join-Path $matrixDir "config"
$contentDir = Join-Path $matrixDir "content"
$stateDir = Join-Path $matrixDir "data"
$sideDir = Join-Path $root "Side-Systems"
$tekkenDir = Join-Path $sideDir "Tekken"
$utf8 = New-Object System.Text.UTF8Encoding $false
foreach ($d in @($stateDir, $sideDir)) {
  if (-not (Test-Path -LiteralPath $d)) { try { New-Item -ItemType Directory -Path $d -Force | Out-Null } catch {} }
}

function ConvertTo-HebetRoot([string]$path) {
  if (-not $path) { return "" }
  return ([System.IO.Path]::GetFullPath($path).TrimEnd('\')).ToLowerInvariant()
}

# The Windows account this server runs under, and the version of this script it
# was started from. Both go into /api/info, so a launch can tell whether the
# server already running here belongs to the same person and is up to date.
$scriptPath = $PSCommandPath
if (-not $scriptPath) { $scriptPath = $MyInvocation.MyCommand.Path }
function Get-ScriptStamp {
  try { return [string](Get-Item -LiteralPath $scriptPath).LastWriteTimeUtc.Ticks } catch { return "" }
}
$myStamp = Get-ScriptStamp
$myAccount = ""
try { $myAccount = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name } catch {}
if (-not $myAccount) { $myAccount = $env:USERDOMAIN + "\" + $env:USERNAME }
$startedAt = (Get-Date).ToString("s")

function Get-InfoJson {
  $obj = [ordered]@{
    name = "hebet"
    root = $root
    layout = 2
    modules = @($script:modules | ForEach-Object { [string]$_.Name })
    pid = $PID
    account = $myAccount
    stamp = $myStamp
    started = $startedAt
  }
  return ($obj | ConvertTo-Json -Compress)
}

# The account that owns a process on this computer ("" when it cannot be read,
# for example a process of another user).
function Get-ProcessAccount([int]$processId) {
  try {
    $p = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $processId) -ErrorAction Stop
    if (-not $p) { return "" }
    $o = Invoke-CimMethod -InputObject $p -MethodName GetOwner -ErrorAction Stop
    if ($o.ReturnValue -eq 0 -and $o.User) { return ([string]$o.Domain + "\" + [string]$o.User) }
  } catch {}
  return ""
}

function Request-OldServerStop([int]$candidatePort) {
  try {
    $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$candidatePort/api/shutdown")
    $req.Method = "POST"
    $req.Timeout = 2000
    $req.ReadWriteTimeout = 2000
    $req.ContentLength = 0
    $req.Headers.Add("X-Hebet-Root", [System.Uri]::EscapeDataString($root))
    $res = $req.GetResponse()
    $res.Close()
  } catch {}
  # Wait until it has really let go of the port.
  for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Milliseconds 150
    try { $null = Read-HttpText ("http://127.0.0.1:$candidatePort/api/info") } catch { return }
  }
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
  # Started by another server that handed its address over: the page is already open.
  if ($env:HEBET_NO_BROWSER -eq "1") { return }
  # Always start on the systems home screen. It is named explicitly so it opens
  # even when an older server (that serves the app at the root) is still running.
  if ($url.EndsWith("/") -and (Test-Path -LiteralPath (Join-Path $webDir "portal.html") -PathType Leaf)) {
    $url = $url + "portal.html"
  }
  $chrome = Get-ChromePath
  if ($chrome) {
    Start-Process -FilePath $chrome -ArgumentList $url
    return
  }
  Start-Process $url
}

# A server for this folder may already be running on this computer. It is used
# only when it runs for the same Windows account (on a shared computer another
# person's server would identify them instead) and from this same version of the
# script (a server left running from before an update does not know the newer
# features). An outdated server of the same account is stopped and replaced.
$wantedRoot = ConvertTo-HebetRoot $root

# When another server hands its address over (see Start-HandOff), this server
# takes that same port, so the bookmark the people use keeps working.
$preferPort = 0
try { $preferPort = [int]$env:HEBET_PREFER_PORT } catch { $preferPort = 0 }
$portList = @(18765, 18766, 18767)
if ($portList -contains $preferPort) { $portList = @($preferPort) + @($portList | Where-Object { $_ -ne $preferPort }) }
else { $preferPort = 0 }

# Two starts at the same moment (the logon autostart and a person opening the launcher)
# must not both take the port: the second waits here until the first one is serving,
# and then finds it running.
$startMutex = $null
try {
  $startMutex = New-Object System.Threading.Mutex($false, "Local\HebetMatrixServerStart")
  try { [void]$startMutex.WaitOne(30000) } catch [System.Threading.AbandonedMutexException] {}
} catch {}

foreach ($candidate in $portList) {
  $base = "http://127.0.0.1:$candidate/"
  try {
    $info = Read-HttpText ($base + "api/info")
    if ($info.Mark -ne "1" -or -not $info.Text) { continue }
    $parsed = $info.Text | ConvertFrom-Json
    $other = ""
    if ($parsed.root) { $other = ConvertTo-HebetRoot ([string]$parsed.root) }
    if (-not $other -or $other -ne $wantedRoot) { continue }
    $owner = [string]$parsed.account
    if (-not $owner -and $parsed.pid) { $owner = Get-ProcessAccount ([int]$parsed.pid) }
    # Another person's server: leave it alone. (The user name part is compared, so
    # two spellings of the same domain never look like two people.)
    if (-not $owner -or $owner.Split('\')[-1] -ine $myAccount.Split('\')[-1]) { continue }
    if ([string]$parsed.stamp -and [string]$parsed.stamp -eq $myStamp -and (-not $preferPort -or $candidate -eq $preferPort)) {
      Open-Browser $base
      exit 0
    }
    Request-OldServerStop $candidate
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
foreach ($candidate in $portList) {
  # The server that handed this port over may need a moment to let go of it.
  $attempts = 1
  if ($preferPort -and $candidate -eq $preferPort) { $attempts = 25 }
  for ($a = 0; $a -lt $attempts -and -not $listener; $a++) {
    if ($a -gt 0) { Start-Sleep -Milliseconds 200 }
    $tryPrefix = "http://127.0.0.1:$candidate/"
    $tryListener = New-Object System.Net.HttpListener
    $tryListener.Prefixes.Add($tryPrefix)
    try {
      $tryListener.Start()
      $listener = $tryListener
      $prefix = $tryPrefix
      $port = $candidate
    } catch {
      try { $tryListener.Close() } catch {}
    }
  }
  if ($listener) { break }
}

if (-not $listener) {
  Write-Host "לא נמצאה כתובת מקומית פנויה לשמירת הקובץ."
  exit 1
}

try { $listener.IgnoreWriteExceptions = $true } catch {}
# This server is serving: a start that waited for it can go on.
try { if ($startMutex) { $startMutex.ReleaseMutex() } } catch {}

# Files are served off the request thread. One open page asks for the document,
# the fonts and the pictures together; when many people enter at once those
# reads used to queue behind each other, and behind a save, on the only thread.
# The cache keeps the last good bytes, so a file another computer is saving
# does not make everyone wait and retry.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Net;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

public static class HebetFast {
  // Looks for a Matrix installation at path without letting an unreachable
  // network share hold the server: gives up after ms. Both layouts are known:
  // the project folder (Matrix\server\hebet-server.ps1) and, from before the
  // Matrix, Tekken and Side-Systems were split, the single Data folder.
  // Returns "" (not found), "?timeout", or "<root>\n<server script>\n<version.json text>".
  public static string ProbeData(string path, int ms) {
    try {
      Task<string> t = Task.Factory.StartNew<string>(delegate { return ProbeNow(path); });
      if (!t.Wait(ms)) return "?timeout";
      return t.Result ?? "";
    } catch { return ""; }
  }

  static string ProbeNow(string p) {
    foreach (string dir in new string[] { p, Path.Combine(p, "Data") }) {
      try {
        string script = Path.Combine(dir, Path.Combine("Matrix", Path.Combine("server", "hebet-server.ps1")));
        if (File.Exists(script) && File.Exists(Path.Combine(dir, Path.Combine("Matrix", Path.Combine("web", "portal.html"))))) {
          string ver = "";
          string vf = Path.Combine(dir, Path.Combine("Matrix", Path.Combine("config", "version.json")));
          if (File.Exists(vf)) ver = File.ReadAllText(vf, Encoding.UTF8);
          return Path.GetFullPath(dir) + "\n" + Path.GetFullPath(script) + "\n" + ver;
        }
        string old = Path.Combine(dir, "hebet-server.ps1");
        if (File.Exists(old) &&
            (File.Exists(Path.Combine(dir, "portal.html")) || File.Exists(Path.Combine(dir, "index.html")))) {
          string ver = "";
          string vf = Path.Combine(dir, "version.json");
          if (File.Exists(vf)) ver = File.ReadAllText(vf, Encoding.UTF8);
          return Path.GetFullPath(dir) + "\n" + Path.GetFullPath(old) + "\n" + ver;
        }
      } catch { }
    }
    return "";
  }

  static int Port;
  static readonly ConcurrentDictionary<string, Entry> Cache = new ConcurrentDictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
  static readonly ConcurrentDictionary<string, object> Gates = new ConcurrentDictionary<string, object>(StringComparer.OrdinalIgnoreCase);
  const long RecheckTicks = 20000000L; // 2 seconds

  class Entry {
    public long Stamp;
    public byte[] Bytes;
    public string Etag;
    public long CheckedUtc;
  }

  public static void Init(int port) { Port = port; }

  public static void Drop(string path) {
    Entry ignored;
    Cache.TryRemove(path, out ignored);
  }

  static object GateFor(string path) {
    return Gates.GetOrAdd(path, new object());
  }

  static bool IsText(string path) {
    switch (Path.GetExtension(path).ToLowerInvariant()) {
      case ".html": case ".htm": case ".js": case ".mjs": case ".css":
      case ".json": case ".svg": case ".txt": case ".csv": case ".xml":
        return true;
      default:
        return false;
    }
  }

  static Entry Load(string path, bool always) {
    lock (GateFor(path)) {
      Entry cur;
      Cache.TryGetValue(path, out cur);
      long now = DateTime.UtcNow.Ticks;
      if (!always && cur != null && (now - cur.CheckedUtc) < RecheckTicks) return cur;

      FileInfo info = new FileInfo(path);
      if (!info.Exists) {
        if (cur != null) Cache.TryRemove(path, out cur);
        return null;
      }
      long stamp = 0;
      try { stamp = info.LastWriteTimeUtc.Ticks; } catch { stamp = 0; }
      if (cur != null && stamp != 0 && cur.Stamp == stamp) {
        cur.CheckedUtc = now;
        return cur;
      }

      byte[] bytes = null;
      for (int i = 0; i < 3 && bytes == null; i++) {
        try {
          using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
            int len = (int)Math.Min(fs.Length, int.MaxValue);
            var buf = new byte[len];
            int off = 0;
            while (off < len) {
              int n = fs.Read(buf, off, len - off);
              if (n <= 0) break;
              off += n;
            }
            if (off == len) bytes = buf;
          }
        } catch (IOException) {
          Thread.Sleep(20);
        } catch (UnauthorizedAccessException) {
          Thread.Sleep(20);
        }
      }
      if (bytes == null) {
        if (cur != null) return cur;
        throw new IOException("read failed");
      }
      if (IsText(path) && bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        var stripped = new byte[bytes.Length - 3];
        Buffer.BlockCopy(bytes, 3, stripped, 0, stripped.Length);
        bytes = stripped;
      }
      var entry = new Entry();
      entry.Stamp = stamp;
      entry.Bytes = bytes;
      entry.Etag = "\"" + stamp.ToString("x") + "-" + bytes.Length.ToString("x") + "\"";
      entry.CheckedUtc = now;
      Cache[path] = entry;
      return entry;
    }
  }

  public static string ReadText(string path, bool always) {
    Entry entry = Load(path, always);
    if (entry == null) return null;
    return Encoding.UTF8.GetString(entry.Bytes);
  }

  static void Headers(HttpListenerResponse res, string cacheControl) {
    res.Headers["X-Hebet-Project"] = "1";
    res.Headers["Access-Control-Allow-Origin"] = "http://127.0.0.1:" + Port;
    res.Headers["Access-Control-Allow-Methods"] = "GET, PUT, POST, DELETE, OPTIONS";
    res.Headers["Access-Control-Allow-Headers"] = "Content-Type, X-Hebet-Root, X-System-Name, X-System-Subtitle, X-System-Version, X-System-Url, X-File-Name, X-Admin-Token, X-Base-Revision, X-Matrix-Conflict";
    res.Headers["Access-Control-Expose-Headers"] = "X-Hebet-Project";
    res.Headers["Vary"] = "Origin";
    if (!string.IsNullOrEmpty(cacheControl)) res.Headers["Cache-Control"] = cacheControl;
  }

  static void Send(HttpListenerContext ctx, Entry entry, string type, string cacheControl, string method, string ifNoneMatch) {
    HttpListenerResponse res = ctx.Response;
    try {
      Headers(res, cacheControl);
      if (entry == null) {
        byte[] msg = Encoding.UTF8.GetBytes("missing");
        res.StatusCode = 404;
        res.ContentType = "text/plain; charset=utf-8";
        res.ContentLength64 = msg.Length;
        res.OutputStream.Write(msg, 0, msg.Length);
        res.OutputStream.Close();
        return;
      }
      if (!string.IsNullOrEmpty(entry.Etag)) res.Headers["ETag"] = entry.Etag;
      string match = ifNoneMatch == null ? "" : ifNoneMatch.Trim();
      if (match.Length > 0 && string.Equals(match, entry.Etag, StringComparison.Ordinal)) {
        res.StatusCode = 304;
        res.ContentLength64 = 0;
        res.OutputStream.Close();
        return;
      }
      res.StatusCode = 200;
      if (!string.IsNullOrEmpty(type)) res.ContentType = type;
      bool head = string.Equals(method, "HEAD", StringComparison.OrdinalIgnoreCase);
      res.ContentLength64 = entry.Bytes.Length;
      if (!head && entry.Bytes.Length > 0) res.OutputStream.Write(entry.Bytes, 0, entry.Bytes.Length);
      res.OutputStream.Close();
    } catch {
      try { res.Abort(); } catch { }
    }
  }

  public static void QueueFile(HttpListenerContext ctx, string path, string type, string cacheControl, string method, string ifNoneMatch, bool always) {
    ThreadPool.QueueUserWorkItem(delegate {
      try { Send(ctx, Load(path, always), type, cacheControl, method, ifNoneMatch); }
      catch { try { ctx.Response.Abort(); } catch { } }
    });
  }

  public static void QueueBytes(HttpListenerContext ctx, byte[] body, string type, string etag, string cacheControl, string method, string ifNoneMatch) {
    Entry entry = new Entry();
    entry.Bytes = body == null ? new byte[0] : body;
    entry.Etag = etag == null ? "" : etag;
    ThreadPool.QueueUserWorkItem(delegate {
      try { Send(ctx, entry, type, cacheControl, method, ifNoneMatch); }
      catch { try { ctx.Response.Abort(); } catch { } }
    });
  }
}
'@
[HebetFast]::Init($port)

try { $Host.UI.RawUI.WindowTitle = "מטריקס - שמירת הפרויקט" } catch {}
Write-Host "השמירה פועלת מקומית, בלי אינטרנט."
Write-Host "השאירו את החלון הזה פתוח כל זמן העבודה."
Write-Host "תיקיית הפרויקט:"
Write-Host $root
Write-Host $prefix
if ($env:HEBET_NO_BROWSER -ne "1") { Open-Browser $prefix }

# Only this server's own pages may read its replies. Other websites open in the
# same browser are not allowed to read the data (soldiers' details and the
# systems' data) or to save into it.
function Add-HebetHeaders([System.Net.HttpListenerResponse]$res) {
  $res.Headers["X-Hebet-Project"] = "1"
  $res.Headers["Access-Control-Allow-Origin"] = "http://127.0.0.1:$port"
  $res.Headers["Access-Control-Allow-Methods"] = "GET, PUT, POST, DELETE, OPTIONS"
  $res.Headers["Access-Control-Allow-Headers"] = "Content-Type, X-Hebet-Root, X-System-Name, X-System-Subtitle, X-System-Version, X-System-Url, X-File-Name, X-Admin-Token, X-Base-Revision, X-Matrix-Conflict"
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

# Pictures and fonts change only when the Matrix itself is updated, so a browser
# may keep them. Pages and scripts are rechecked (ETag) so an update is seen
# without sending the whole file again when it did not change.
function Get-StaticCacheControl([string]$path) {
  switch ([System.IO.Path]::GetExtension($path).ToLowerInvariant()) {
    { $_ -in ".woff2", ".woff", ".ttf", ".otf" } { return "public, max-age=604800" }
    { $_ -in ".png", ".gif", ".jpg", ".jpeg", ".webp", ".svg", ".ico" } { return "public, max-age=86400" }
    default { return "no-cache" }
  }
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

function Write-Log([string]$msg) {
  try {
    $line = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + " " + $msg + "`r`n"
    [System.IO.File]::AppendAllText((Join-Path $stateDir "hebet-server.log"), $line, $utf8)
  } catch {}
}

$backupDir = Join-Path $stateDir "backups"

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

# ---- Modules: one per built-in system ----------------------------------------
# A module is a script in the system's own folder (Side-Systems\Tekken\server\tekken-module.ps1)
# that the Matrix loads when it exists. It registers the system's folder, its
# pages and a handler for the API addresses it owns. Without the folder the
# Matrix simply runs without that system.
$script:modules = @()
function Register-MatrixModule([string]$Name, [string]$SystemId, [string]$SystemDir, [hashtable]$Pages, [string]$Handler) {
  $script:modules = @($script:modules) + @([pscustomobject]@{ Name = $Name; SystemId = $SystemId; SystemDir = $SystemDir; Pages = $Pages; Handler = $Handler })
}

# ---- Systems of the Matrix ----------------------------------------------------
# Built-in systems (builtin-<name>) live in the folder of their module (Side-Systems\Tekken\).
# Added systems (sys-<name>) each live in their own folder under Side-Systems\:
#   Side-Systems\<id>\meta.json      the card: name, description, opening page, picture
#   Side-Systems\<id>\files\         the pages of the system (replaced by a version update)
#   Side-Systems\<id>\data\          what the system saved (never replaced)
#   Side-Systems\<id>\backups\       backups of that data
# A link system stores only the address in meta.json (url) and has no pages here.
# One folder per system (no shared list file), so a Matrix update never touches
# Side-Systems and never erases the systems a client added.
$systemMax = 150MB

# The folder of a system, or $null for a built-in system that is not installed.
function Get-SystemDir([string]$id) {
  if ($id.StartsWith("builtin-")) {
    foreach ($m in @($script:modules)) { if ($m.SystemId -eq $id) { return [string]$m.SystemDir } }
    return $null
  }
  return (Join-Path $sideDir $id)
}

# Id and folder of every system: the built-in ones first, then Side-Systems\*.
function Get-SystemFolders {
  $list = @()
  foreach ($m in @($script:modules)) {
    if ($m.SystemId -and (Test-Path -LiteralPath $m.SystemDir -PathType Container)) {
      $list += [pscustomobject]@{ Id = [string]$m.SystemId; Dir = [string]$m.SystemDir }
    }
  }
  if (Test-Path -LiteralPath $sideDir -PathType Container) {
    $moduleDirs = @($script:modules | ForEach-Object { ConvertTo-HebetRoot ([string]$_.SystemDir) })
    foreach ($dir in (Get-ChildItem -LiteralPath $sideDir -Directory | Sort-Object Name)) {
      # A built-in system (Tekken) sits in Side-Systems too; it is already listed above.
      if ($moduleDirs -contains (ConvertTo-HebetRoot $dir.FullName)) { continue }
      $list += [pscustomobject]@{ Id = $dir.Name; Dir = $dir.FullName }
    }
  }
  return $list
}

# Maps an address of the Matrix onto the project folders. $rel has no leading
# slash and uses backslashes. Returns Status 200 with Full (the file) and SystemId
# (the system the file belongs to, "" for the Matrix itself), or 403 / 404.
function Resolve-StaticPath([string]$rel) {
  $lower = $rel.ToLowerInvariant()
  $leaf = [System.IO.Path]::GetFileName($lower)
  # Data is read only through the API, never as plain files.
  if ($lower.StartsWith("backups\") -or $lower.StartsWith("system-data\") -or $lower.StartsWith("logins\") -or $lower.StartsWith("manager-sides\") -or
      $lower -eq "permissions.json" -or $lower -eq "system-order.json" -or $lower -eq "app-location.json" -or $lower -eq "admin.json" -or
      $leaf -like "hebet-data*" -or $leaf -eq "hebet-server.log") {
    return @{ Status = 403; Full = ""; SystemId = "" }
  }
  foreach ($m in @($script:modules)) {
    if ($m.Pages -and $m.Pages.ContainsKey($lower)) { return @{ Status = 200; Full = [string]$m.Pages[$lower]; SystemId = [string]$m.SystemId } }
  }
  $parts = $rel.Split('\')
  $first = $lower.Split('\')[0]
  if ($lower -eq "version.json") { return @{ Status = 200; Full = (Join-Path $configDir "version.json"); SystemId = "" } }
  if ($lower -eq "footer-links.json") { return @{ Status = 200; Full = (Join-Path $contentDir "footer-links.json"); SystemId = "" } }
  if ($first -eq "hero" -or $first -eq "events") { return @{ Status = 200; Full = (Join-Path $contentDir $rel); SystemId = "" } }
  if ($first -eq "systems") {
    $m = [regex]::Match($lower, '^systems\\((?:sys-[a-z0-9-]{4,60})|(?:builtin-[a-z0-9-]{2,30}))\\(.+)$')
    if (-not $m.Success) { return @{ Status = 404; Full = ""; SystemId = "" } }
    $id = $m.Groups[1].Value
    $sub = $m.Groups[2].Value
    $subOriginal = ($parts[2..($parts.Length - 1)]) -join '\'
    $isCard = ($sub -match '^card-icon\.[a-z0-9]+$' -or $sub -eq "meta.json")
    $isFile = ($sub.StartsWith("files\") -and $id.StartsWith("sys-"))
    # The data and backups of a system are never plain files.
    if (-not ($isCard -or $isFile)) { return @{ Status = 403; Full = ""; SystemId = "" } }
    $dir = Get-SystemDir $id
    if (-not $dir) { return @{ Status = 404; Full = ""; SystemId = "" } }
    return @{ Status = 200; Full = (Join-Path $dir $subOriginal); SystemId = $id }
  }
  return @{ Status = 200; Full = (Join-Path $webDir $rel); SystemId = "" }
}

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

# Home-screen row: "systems" (מערכות) or "handbook" (שימושון). Anything else → systems.
function Normalize-SystemZone([string]$zone) {
  $z = ([string]$zone).Trim().ToLowerInvariant()
  if ($z -eq "handbook") { return "handbook" }
  return "systems"
}

# $blocked: ids of systems this user may not open; they are left out of the list.
$script:systemsListCache = $null
$script:systemsListKey = ""
$script:systemsListAt = [DateTime]::MinValue

function Clear-SystemsListCache { $script:systemsListCache = $null }

function Get-SystemsJson($blocked = @()) {
  $key = ((@($blocked) | ForEach-Object { [string]$_ }) | Sort-Object) -join "|"
  if ($script:systemsListCache -and $script:systemsListKey -eq $key -and ((Get-Date) - $script:systemsListAt).TotalSeconds -lt 3) {
    return $script:systemsListCache
  }
  $items = @()
  try { Import-DroppedSystems } catch { Write-Log ("side-systems: " + $_.Exception.Message) }
  foreach ($sys in @(Get-SystemFolders)) {
    if (@($blocked) -contains $sys.Id.ToLowerInvariant()) { continue }
    $metaPath = Join-Path $sys.Dir "meta.json"
    if (-not (Test-Path -LiteralPath $metaPath)) { continue }
    try {
      $text = [System.IO.File]::ReadAllText($metaPath, $utf8)
      if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
      $null = $text | ConvertFrom-Json
      $items += $text.Trim()
    } catch {}
  }
  $json = "[" + ($items -join ",") + "]"
  $script:systemsListCache = $json
  $script:systemsListKey = $key
  $script:systemsListAt = Get-Date
  return $json
}

# The order of the cards on the home screen. It belongs to this installation:
# an update does not replace Matrix\data\system-order.json, and a package does not ship it.
$systemOrderFile = Join-Path $stateDir "system-order.json"

function Get-SystemOrderIds {
  $clean = @()
  if (-not (Test-Path -LiteralPath $systemOrderFile)) { return ,$clean }
  try {
    $text = [System.IO.File]::ReadAllText($systemOrderFile, $utf8)
    if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    $obj = $text | ConvertFrom-Json
    $raw = @()
    if ($obj -and ($obj.PSObject.Properties.Name -contains "ids") -and $null -ne $obj.ids) { $raw = @($obj.ids) }
    foreach ($id in $raw) {
      $id = ([string]$id).Trim()
      if ((Test-SystemId $id) -and ($clean -notcontains $id)) { $clean += $id }
      if ($clean.Count -ge 200) { break }
    }
  } catch {}
  return ,$clean
}

function ConvertTo-SystemOrderJson($ids) {
  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($id in @($ids)) {
    if ($id) { $parts.Add('"' + [string]$id + '"') }
  }
  return '{"ids":[' + ($parts -join ",") + ']}'
}

function Get-SystemOrderJson { return (ConvertTo-SystemOrderJson (Get-SystemOrderIds)) }

function Save-SystemOrder($ids) {
  $clean = @()
  foreach ($id in @($ids)) {
    if ($null -eq $id) { continue }
    $id = ([string]$id).Trim()
    if ((Test-SystemId $id) -and ($clean -notcontains $id)) { $clean += $id }
    if ($clean.Count -ge 200) { break }
  }
  $json = ConvertTo-SystemOrderJson $clean
  [System.IO.File]::WriteAllText($systemOrderFile, $json, $utf8)
  return $json
}

function Set-SystemOrder([System.Net.HttpListenerRequest]$req) {
  $body = Read-JsonBody $req
  if (-not $body -or -not ($body.PSObject.Properties.Name -contains "ids")) {
    return @{ Status = 400; Text = "bad-order" }
  }
  $json = Save-SystemOrder $body.ids
  Write-Log "system order saved"
  return @{ Status = 200; Text = $json }
}

function Save-SystemMeta([string]$dir, $meta) {
  $json = $meta | ConvertTo-Json -Compress
  [System.IO.File]::WriteAllText((Join-Path $dir "meta.json"), $json, $utf8)
  Clear-SystemsListCache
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
      # A package must not plant a second copy of customer data inside the pages.
      $lower = $name.ToLowerInvariant()
      if ($lower -eq "system-data" -or $lower.StartsWith("system-data\") -or $lower.StartsWith("backups\")) { continue }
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

# The opening page of a system: a page with the same name as the current one
# ($prefer, on a version update), else the shallowest index.html, else the only
# page at the shallowest level that has pages.
function Find-SystemEntry([string]$filesDir, [string]$prefer = "") {
  $base = [System.IO.Path]::GetFullPath($filesDir).TrimEnd('\') + '\'
  $pages = @(Get-ChildItem -LiteralPath $filesDir -Recurse -File | Where-Object { $_.Extension -match '^\.html?$' } | ForEach-Object {
    $rel = $_.FullName.Substring($base.Length)
    [pscustomobject]@{ Rel = $rel; Depth = ($rel.Split('\').Length); Name = $_.Name.ToLowerInvariant() }
  })
  if ($pages.Count -eq 0) { return "" }
  $preferName = ""
  if ($prefer) { $preferName = [System.IO.Path]::GetFileName($prefer.Replace('/', '\')).ToLowerInvariant() }
  if ($preferName -and $preferName -ne "index.html" -and $preferName -ne "index.htm") {
    $same = @($pages | Where-Object { $_.Name -eq $preferName } | Sort-Object Depth, Rel)
    if ($same.Count -gt 0) { return $same[0].Rel }
  }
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

# ---- Drop-in systems -----------------------------------------------------------
# A folder copied into Side-Systems\ by hand (in Explorer, no upload) becomes a
# system by itself the next time the home screen asks for the list:
#   Side-Systems\<anything>\index.html (+ other pages)       a page system
#   Side-Systems\<anything>\files\...                          the same, already in place
#   Side-Systems\<anything>\system.json                        optional card details:
#       { "title": "...", "subtitle": "...", "version": "1.0", "icon": "logo.png",
#         "entry": "app.html", "url": "https://..." }          (url = a link system)
# The folder gets a proper id (sys-...), a card (meta.json) and its own empty data.
# Folders that start with "_" or "." are ignored, so a half-copied or private
# folder can sit there. A failed attempt is not repeated until the folder changes.
$script:droppedSkip = @{}
function Read-SystemJsonFile([string]$dir) {
  $p = Join-Path $dir "system.json"
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
  try {
    $text = [System.IO.File]::ReadAllText($p, $utf8)
    if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    return ($text | ConvertFrom-Json)
  } catch { Write-Log ("side-systems: system.json unreadable in " + $dir); return $null }
}
function Get-DeclaredText($obj, [string]$name, [int]$max) {
  if ($obj -and ($obj.PSObject.Properties.Name -contains $name) -and $null -ne $obj.$name) {
    $v = ([string]$obj.$name).Trim()
    if ($v.Length -gt $max) { $v = $v.Substring(0, $max) }
    return $v
  }
  return ""
}
function Import-DroppedSystems {
  if (-not (Test-Path -LiteralPath $sideDir -PathType Container)) { return }
  foreach ($dir in @(Get-ChildItem -LiteralPath $sideDir -Directory)) {
    $name = $dir.Name
    if ($name.StartsWith("_") -or $name.StartsWith(".")) { continue }
    if (Test-Path -LiteralPath (Join-Path $dir.FullName "meta.json")) { continue }
    # Only the pages count; data and backups of an earlier system are left alone.
    $content = @(Get-ChildItem -LiteralPath $dir.FullName -Force | Where-Object { $_.Name -ne "data" -and $_.Name -ne "backups" -and $_.Name -ne "initial-data.json" })
    if ($content.Count -eq 0) { continue }
    $newest = [DateTime]::MinValue
    foreach ($it in @(Get-ChildItem -LiteralPath $dir.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)) {
      if ($it.LastWriteTimeUtc -gt $newest) { $newest = $it.LastWriteTimeUtc }
    }
    # Still being copied in: wait until nothing has changed for a few seconds.
    if (((Get-Date).ToUniversalTime() - $newest).TotalSeconds -lt 4) { continue }
    $skipKey = $name + "|" + $newest.Ticks
    if ($script:droppedSkip.ContainsKey($skipKey)) { continue }
    $script:droppedSkip[$skipKey] = $true

    $declared = Read-SystemJsonFile $dir.FullName
    $url = Get-DeclaredText $declared "url" 2000
    $title = Get-DeclaredText $declared "title" 60
    if (-not $title) { $title = $name -replace '^sys-', '' -replace '[-_]+', ' ' }
    if (-not $title) { $title = $name }
    $subtitle = Get-DeclaredText $declared "subtitle" 90
    $zone = Normalize-SystemZone (Get-DeclaredText $declared "zone" 20)

    # A proper id: keep the folder name when it already is one.
    $id = $name
    if (-not (Test-AddedSystemId $id)) {
      $slug = ($name.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
      if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).Trim('-') }
      if ($slug.Length -lt 4) { $slug = (Get-Date).ToString("yyyyMMdd-HHmmss") + "-" + ([guid]::NewGuid().ToString("n").Substring(0, 6)) }
      $id = "sys-" + $slug
      $n = 2
      while (Test-Path -LiteralPath (Join-Path $sideDir $id)) { $id = "sys-" + $slug + "-" + $n; $n++ }
    }

    try {
      if ($url) {
        if (-not (Test-WebUrl $url)) { throw "bad url in system.json" }
        $target = $dir.FullName
        if ($id -ne $name) { Rename-Item -LiteralPath $dir.FullName -NewName $id; $target = Join-Path $sideDir $id }
        $meta = [ordered]@{ id = $id; title = $title; subtitle = $subtitle; entry = ""; url = $url; icon = ""; zone = $zone; added = (Get-Date).ToString("s") }
        Save-SystemMeta $target $meta
        Write-Log ("side-system adopted (link): " + $id + " " + $title)
        continue
      }
      $filesDir = Join-Path $dir.FullName "files"
      if (-not (Test-Path -LiteralPath $filesDir -PathType Container)) {
        # Pages sit loose in the folder: they go under files\, as in every other system.
        New-Item -ItemType Directory -Path $filesDir -Force | Out-Null
        foreach ($it in $content) {
          if ($it.Name -eq "files" -or $it.Name -eq "system.json") { continue }
          Move-Item -LiteralPath $it.FullName -Destination $filesDir
        }
      }
      $prefer = Get-DeclaredText $declared "entry" 260
      $entry = ""
      if ($prefer -and (Test-Path -LiteralPath (Join-Path $filesDir $prefer.Replace('/', '\')) -PathType Leaf)) { $entry = $prefer.Replace('/', '\') }
      if (-not $entry) { $entry = Find-SystemEntry $filesDir }
      if (-not $entry) { throw "no opening page (index.html) found" }
      $iconRel = ""
      $declaredIcon = Get-DeclaredText $declared "icon" 260
      if ($declaredIcon -and (Test-Path -LiteralPath (Join-Path $filesDir $declaredIcon.Replace('/', '\')) -PathType Leaf)) { $iconRel = $declaredIcon.Replace('\', '/') }
      else { $found = Find-SystemIcon $filesDir; if ($found) { $iconRel = $found.Replace('\', '/') } }
      $version = Get-DeclaredText $declared "version" 30
      if (-not $version) { try { $version = [string](Find-PackageVersion $filesDir $entry) } catch { $version = "" } }
      $target = $dir.FullName
      if ($id -ne $name) { Rename-Item -LiteralPath $dir.FullName -NewName $id; $target = Join-Path $sideDir $id }
      $meta = [ordered]@{
        id = $id
        title = $title
        subtitle = $subtitle
        entry = "files/" + $entry.Replace('\', '/')
        icon = $(if ($iconRel) { "files/" + $iconRel } else { "" })
        zone = $zone
        added = (Get-Date).ToString("s")
      }
      if ($version) { $meta["version"] = $version }
      Save-SystemMeta $target $meta
      try { New-EmptySystemStore $id } catch { Write-Log ("side-system data not created: " + $id + " " + $_.Exception.Message) }
      try { Import-InitialDataSeed $id (Join-Path $target "files") } catch {}
      try { Import-DroppedManagerSide $id $target } catch { Write-Log ("side-system manager side not attached: " + $id + " " + $_.Exception.Message) }
      Write-Log ("side-system adopted: " + $id + " " + $title)
    } catch {
      Write-Log ("side-system not adopted (" + $name + "): " + $_.Exception.Message)
    }
  }
}
# A dropped-in system may bring its manager side: manager-side.html (and optionally
# manager-side-icon.<png|jpg|jpeg|gif|webp|svg>) next to files\. It is attached once,
# when the system is adopted, and only where nothing is set yet: an existing rule or
# an existing manager-side file of that id is never replaced. No local managers are
# added (the admin does that); the admin can open the manager side right away.
function Import-DroppedManagerSide([string]$id, [string]$systemDir) {
  $src = Join-Path $systemDir "manager-side.html"
  if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { return }
  $rules = Get-Permissions
  if ($script:permUnreadable) { return }
  $old = $rules[$id]
  if ($old -and $old.sideKind) { return }
  $dest = Get-ManagerSideFile $id
  if (Test-Path -LiteralPath $dest) { return }
  if (-not (Test-Path -LiteralPath $managerSidesDir)) { New-Item -ItemType Directory -Path $managerSidesDir -Force | Out-Null }
  $bytes = [System.IO.File]::ReadAllBytes($src)
  if ($bytes.Length -eq 0 -or $bytes.Length -gt $managerSideMax) { return }
  [System.IO.File]::WriteAllBytes($dest + ".tmp", $bytes)
  Move-Item -LiteralPath ($dest + ".tmp") -Destination $dest -Force
  foreach ($ext in $managerIconTypes) {
    $icon = Join-Path $systemDir ("manager-side-icon" + $ext)
    if (Test-Path -LiteralPath $icon -PathType Leaf) {
      if (-not (Get-ManagerSideIcon $id)) { Copy-Item -LiteralPath $icon -Destination (Join-Path $managerSidesDir ($id + "-icon" + $ext)) }
      break
    }
  }
  if ($old) { $old.sideKind = "file"; $old.sideUrl = "" }
  else { $rules[$id] = @{ mode = "all"; users = @(); managers = @(); sideKind = "file"; sideUrl = ""; changed = (Get-Date).ToString("s"); by = "matrix" } }
  Save-Permissions $rules
  Write-Log ("side-system manager side attached: " + $id)
}

function Test-WebUrl([string]$url) {
  if (-not $url -or $url.Length -gt 2000) { return $false }
  if ($url -match '\s') { return $false }
  try { $u = New-Object System.Uri $url } catch { return $false }
  if (-not $u.IsAbsoluteUri) { return $false }
  if ($u.Scheme -ne "http" -and $u.Scheme -ne "https") { return $false }
  if (-not $u.Host) { return $false }
  return $true
}

function Test-LinkMeta($meta) {
  if (-not $meta) { return $false }
  if ($meta.PSObject.Properties.Name -notcontains "url") { return $false }
  return -not [string]::IsNullOrWhiteSpace([string]$meta.url)
}

function Add-LinkSystem([string]$title, [string]$subtitle, [string]$url, [string]$zone = "systems") {
  if (-not (Test-WebUrl $url)) { return @{ Status = 400; Text = "bad-url" } }
  $zone = Normalize-SystemZone $zone
  $id = "sys-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + "-" + ([guid]::NewGuid().ToString("n").Substring(0, 6))
  $dir = Join-Path $sideDir $id
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  try {
    $meta = [ordered]@{
      id = $id
      title = $title
      subtitle = $subtitle
      entry = ""
      url = $url
      icon = ""
      zone = $zone
      added = (Get-Date).ToString("s")
    }
    Save-SystemMeta $dir $meta
    Write-Log ("system link added: " + $id + " " + $title)
    return @{ Status = 200; Text = ($meta | ConvertTo-Json -Compress) }
  } catch {
    try { Remove-Item -LiteralPath $dir -Recurse -Force } catch {}
    throw
  }
}

function Add-System([System.Net.HttpListenerRequest]$req) {
  $title = Get-HeaderText $req "X-System-Name"
  $subtitle = Get-HeaderText $req "X-System-Subtitle"
  $fileName = Get-HeaderText $req "X-File-Name"
  $url = Get-HeaderText $req "X-System-Url"
  $zone = Normalize-SystemZone (Get-HeaderText $req "X-System-Zone")
  if (-not $title) { return @{ Status = 400; Text = "missing-name" } }
  if ($title.Length -gt 60) { $title = $title.Substring(0, 60) }
  if ($subtitle.Length -gt 90) { $subtitle = $subtitle.Substring(0, 90) }
  if ($url) {
    if ($req.ContentLength64 -gt 0) {
      try { $null = Read-RequestBytes $req $systemMax } catch {}
    }
    return (Add-LinkSystem $title $subtitle $url $zone)
  }
  $ext = [System.IO.Path]::GetExtension($fileName).ToLowerInvariant()
  if ($ext -ne ".zip" -and $ext -ne ".html" -and $ext -ne ".htm") { return @{ Status = 400; Text = "bad-type" } }

  $bytes = Read-RequestBytes $req $systemMax
  if ($bytes.Length -eq 0) { return @{ Status = 400; Text = "empty-file" } }

  $id = "sys-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + "-" + ([guid]::NewGuid().ToString("n").Substring(0, 6))
  $dir = Join-Path $sideDir $id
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
      zone = $zone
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
  $dir = Get-SystemDir $id
  if (-not $dir) { return @{ Status = 404; Text = "missing" } }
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

# Edits a card: name, description and picture. The system's pages are replaced
# only by a version update (Update-SystemVersion), which leaves the saved data.
# Built-in systems (id "builtin-<name>") keep only the card's look here (meta.json and
# card-icon.* in the system's own folder); removing them restores the defaults.
function Update-System([System.Net.HttpListenerRequest]$req, [string]$id) {
  $dir = Get-SystemDir $id
  if (-not $dir) { return @{ Status = 404; Text = "missing" } }
  $metaPath = Join-Path $dir "meta.json"
  $isBuiltin = $id.StartsWith("builtin-")
  $title = Get-HeaderText $req "X-System-Name"
  $subtitle = Get-HeaderText $req "X-System-Subtitle"
  if (-not $title) { return @{ Status = 400; Text = "missing-name" } }
  if ($title.Length -gt 60) { $title = $title.Substring(0, 60) }
  if ($subtitle.Length -gt 90) { $subtitle = $subtitle.Substring(0, 90) }

  if (Test-Path -LiteralPath $metaPath) {
    $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  } elseif ($isBuiltin -and (Test-Path -LiteralPath $dir -PathType Container)) {
    $meta = [pscustomobject][ordered]@{ id = $id; builtin = $id.Substring(8); title = ""; subtitle = ""; icon = ""; added = (Get-Date).ToString("s") }
  } else {
    return @{ Status = 404; Text = "missing" }
  }

  $url = Get-HeaderText $req "X-System-Url"
  $zoneHeader = $req.Headers["X-System-Zone"]
  $isLink = Test-LinkMeta $meta
  if ($url) {
    if (-not $isLink -or -not (Test-WebUrl $url)) { return @{ Status = 400; Text = "bad-url" } }
  }

  $meta.title = $title
  $meta.subtitle = $subtitle
  if ($url -and $isLink) { Set-MetaField $meta "url" $url }
  if ($null -ne $zoneHeader) { Set-MetaField $meta "zone" (Normalize-SystemZone (Get-HeaderText $req "X-System-Zone")) }
  Save-SystemMeta $dir $meta
  return @{ Status = 200; Text = ($meta | ConvertTo-Json -Compress) }
}

function Set-MetaField($meta, [string]$name, $value) {
  if ($meta.PSObject.Properties.Name -contains $name) { $meta.$name = $value }
  else { $meta | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}

# A whole Matrix package (the Matrix, Tekken and Updater folders) is not one system. Opening it
# as a system would show another page under this card, so it is refused.
function Test-MatrixPackage([string]$dir) {
  $marks = @(Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -ieq "hebet-server.ps1" -or $_.Name -ieq "hebet-update.ps1" -or $_.Name -ieq "hebet-layout.ps1" -or $_.Name -ieq "tekken-module.ps1" -or $_.Name -ieq "matrix-storage.js" -or $_.Name -ieq "matrix-boot.js" -or
    ($_.Name -ieq "meta.json" -and $_.FullName -match '\\systems\\(sys|builtin)-[^\\]+\\meta\.json$')
  })
  return ($marks.Count -gt 0)
}

# 1.1 becomes 1.2, 2.0 becomes 2.1. Used when a version update names no number,
# so the card never shows the same number before and after an update.
function Step-SystemVersion([string]$version) {
  $version = $(if ($version) { $version.Trim() } else { "" })
  if (-not $version) { return "1.0" }
  if ($version -match '^(.*?)(\d+)$') { return $Matches[1] + ([int64]$Matches[2] + 1) }
  return ($version + ".1")
}

function Normalize-VersionText([string]$value) {
  if (-not $value) { return "" }
  $value = ($value -replace "[\r\n\t]", " ").Trim()
  if ($value.Length -gt 40) { $value = $value.Substring(0, 40).Trim() }
  return $value
}

# version.json in the package, or a version tag in the opening page.
function Find-PackageVersion([string]$filesDir, [string]$entryRel) {
  $found = @(Get-ChildItem -LiteralPath $filesDir -Recurse -File -Filter "version.json" -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Split('\').Length }, FullName)
  foreach ($file in $found) {
    try {
      $text = [System.IO.File]::ReadAllText($file.FullName, $utf8)
      if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
      $obj = $text | ConvertFrom-Json
      $ver = Normalize-VersionText ([string]$obj.version)
      if ($ver) { return $ver }
    } catch {}
  }
  if (-not $entryRel) { return "" }
  $entryPath = Join-Path $filesDir ($entryRel.Replace('/', '\'))
  if (-not (Test-Path -LiteralPath $entryPath -PathType Leaf)) { return "" }
  try {
    $fs = [System.IO.File]::Open($entryPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
      $buf = New-Object byte[] 12000
      $n = $fs.Read($buf, 0, $buf.Length)
    } finally { $fs.Close() }
    $head = $utf8.GetString($buf, 0, $n)
    $patterns = @(
      '<meta[^>]*name\s*=\s*"matrix-version"[^>]*content\s*=\s*"([^"]+)"',
      '<meta[^>]*name\s*=\s*"application-version"[^>]*content\s*=\s*"([^"]+)"',
      '<meta[^>]*content\s*=\s*"([^"]+)"[^>]*name\s*=\s*"matrix-version"',
      '<meta[^>]*content\s*=\s*"([^"]+)"[^>]*name\s*=\s*"application-version"',
      'var\s+APP_VERSION\s*=\s*"([^"]{1,40})"'
    )
    foreach ($pattern in $patterns) {
      $m = [regex]::Match($head, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
      if ($m.Success) {
        $ver = Normalize-VersionText $m.Groups[1].Value
        if ($ver) { return $ver }
      }
    }
  } catch {}
  return ""
}

# A package may include starter data. It is kept beside the system as a seed for
# a folder that has never saved anything, and it is never copied over saved data.
function Import-InitialDataSeed([string]$id, [string]$filesDir) {
  $found = @(Get-ChildItem -LiteralPath $filesDir -Recurse -File -Filter "initial-data.json" -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Split('\').Length }, FullName)
  if ($found.Count -eq 0) { return }
  $text = ""
  try {
    $text = [System.IO.File]::ReadAllText($found[0].FullName, $utf8)
    if ($text.Length -gt 0 -and [int][char]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
  } catch { return }
  # Only our own seed format is lifted out of the pages. Anything else stays in the project.
  if (-not (Test-StoreText $text)) { return }
  try {
    [System.IO.File]::WriteAllText((Join-Path (Join-Path $sideDir $id) "initial-data.json"), $text.Trim(), $utf8)
  } catch { return }
  foreach ($file in $found) { try { Remove-Item -LiteralPath $file.FullName -Force } catch {} }
}

function Get-SystemDataInfo([string]$id) {
  $path = Get-StorePath $id
  $bytes = 0L
  $revision = 0L
  $stamp = ""
  if (Test-Path -LiteralPath $path -PathType Leaf) {
    try { $bytes = (Get-Item -LiteralPath $path).Length } catch {}
    $info = Get-SystemStoreRevision $id
    if ($info.State -eq "ok") { $revision = [int64]$info.Revision }
    try { $stamp = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } catch {}
  }
  return @{ Bytes = $bytes; Revision = $revision; HasData = ($revision -gt 0); Stamp = $stamp }
}

function Get-SystemVersionInfo([string]$id) {
  if ($id.StartsWith("builtin-")) { return @{ Status = 400; Text = "builtin" } }
  $metaPath = Join-Path (Join-Path $sideDir $id) "meta.json"
  if (-not (Test-Path -LiteralPath $metaPath)) { return @{ Status = 404; Text = "missing" } }
  $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  $data = Get-SystemDataInfo $id
  $version = ""
  $updated = ""
  $added = ""
  if ($meta.PSObject.Properties.Name -contains "version") { $version = [string]$meta.version }
  if ($meta.PSObject.Properties.Name -contains "updated") { $updated = [string]$meta.updated }
  if ($meta.PSObject.Properties.Name -contains "added") { $added = [string]$meta.added }
  $reply = [ordered]@{
    id = $id
    title = [string]$meta.title
    version = $version
    suggested = (Step-SystemVersion $version)
    updated = $updated
    added = $added
    hasData = [bool]$data.HasData
    dataBytes = [int64]$data.Bytes
  }
  return @{ Status = 200; Text = ($reply | ConvertTo-Json -Compress) }
}

# Replaces one system's pages. The saved data (Side-Systems\<id>\data) is not opened
# for writing: a new version of the software comes in, and the projects, lists
# and details already stored stay.
function Install-SystemVersion([string]$id, [string]$fileName, [string]$versionText, [byte[]]$bytes) {
  $dir = Join-Path $sideDir $id
  $metaPath = Join-Path $dir "meta.json"
  $ext = [System.IO.Path]::GetExtension($fileName).ToLowerInvariant()
  $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  $previous = ""
  if ($meta.PSObject.Properties.Name -contains "version") { $previous = [string]$meta.version }
  $previousEntry = [string]$meta.entry
  $before = Get-SystemDataInfo $id

  $files = Join-Path $dir "files"
  $fresh = Join-Path $dir "files-new"
  if (Test-Path -LiteralPath $fresh) { Remove-Item -LiteralPath $fresh -Recurse -Force }
  New-Item -ItemType Directory -Path $fresh -Force | Out-Null
  try {
    if ($ext -eq ".zip") {
      try { Expand-SystemZip $bytes $fresh } catch { throw "bad-zip" }
      if (Test-MatrixPackage $fresh) { throw "matrix-package" }
    } else {
      [System.IO.File]::WriteAllBytes((Join-Path $fresh "index.html"), $bytes)
    }
    $entry = Find-SystemEntry $fresh $previousEntry
    if (-not $entry) { throw "no-entry" }
  } catch {
    $reason = [string]$_.Exception.Message
    try { Remove-Item -LiteralPath $fresh -Recurse -Force } catch {}
    if ($reason -eq "bad-zip" -or $reason -eq "no-entry" -or $reason -eq "matrix-package") { return @{ Status = 400; Text = $reason } }
    throw
  }

  $backupPath = ""
  try {
    if (Test-Path -LiteralPath $files) {
      $bin = Join-Path $backupDir "replaced-systems"
      if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
      $backupPath = Join-Path $bin ($id + "-" + (Get-Date).ToString("yyyyMMdd-HHmmss"))
      Move-Item -LiteralPath $files -Destination $backupPath
    }
    Rename-Item -LiteralPath $fresh -NewName "files"
  } catch {
    if ($backupPath -and (Test-Path -LiteralPath $backupPath) -and -not (Test-Path -LiteralPath $files)) {
      try { Move-Item -LiteralPath $backupPath -Destination $files } catch {}
    }
    try { if (Test-Path -LiteralPath $fresh) { Remove-Item -LiteralPath $fresh -Recurse -Force } } catch {}
    throw
  }

  Import-InitialDataSeed $id $files
  $detected = Find-PackageVersion $files $entry
  $typed = Normalize-VersionText $versionText
  # No number typed and none in the files: the next number, so the new version
  # never looks like the old one.
  $version = $(if ($typed) { $typed } elseif ($detected) { $detected } else { Step-SystemVersion $previous })
  Set-MetaField $meta "entry" ("files/" + $entry.Replace('\', '/'))
  Set-MetaField $meta "version" $version
  Set-MetaField $meta "updated" ((Get-Date).ToString("s"))
  if ($previous -and $previous -ne $version) { Set-MetaField $meta "previousVersion" $previous }
  if (-not ([string]$meta.icon).StartsWith("card-icon")) {
    $icon = Find-SystemIcon $files
    $meta.icon = $(if ($icon) { "files/" + $icon.Replace('\', '/') } else { "" })
  }
  Save-SystemMeta $dir $meta

  $after = Get-SystemDataInfo $id
  if ($before.Stamp -and $after.Stamp -and $before.Stamp -ne $after.Stamp) {
    # Someone saved while the pages were being replaced. That save is newer, so it stays.
    Write-Log ("system data was saved during the version update and was kept: " + $id)
  } elseif ($before.Stamp -and -not $after.Stamp) {
    Write-Log ("system data file missing after a version update: " + $id)
  }
  Write-Log ("system version updated: " + $id + " '" + $previous + "' -> '" + $version + "', data kept (" + $after.Bytes + " bytes)")

  $reply = [ordered]@{
    id = $id
    title = [string]$meta.title
    subtitle = [string]$meta.subtitle
    entry = [string]$meta.entry
    icon = [string]$meta.icon
    added = $(if ($meta.PSObject.Properties.Name -contains "added") { [string]$meta.added } else { "" })
    version = $version
    updated = [string]$meta.updated
    previousVersion = $previous
    dataKept = $true
    hasData = [bool]$after.HasData
    dataBytes = [int64]$after.Bytes
    backup = $(if ($backupPath) { "backups\replaced-systems\" + (Split-Path -Leaf $backupPath) } else { "" })
  }
  return @{ Status = 200; Text = ($reply | ConvertTo-Json -Compress) }
}

function Update-SystemVersion([System.Net.HttpListenerRequest]$req, [string]$id) {
  if ($id.StartsWith("builtin-")) { return @{ Status = 400; Text = "builtin" } }
  $metaPath = Join-Path (Join-Path $sideDir $id) "meta.json"
  if (-not (Test-Path -LiteralPath $metaPath)) { return @{ Status = 404; Text = "missing" } }
  $meta = [System.IO.File]::ReadAllText($metaPath, $utf8) | ConvertFrom-Json
  if (Test-LinkMeta $meta) { return @{ Status = 400; Text = "link" } }
  $fileName = Get-HeaderText $req "X-File-Name"
  if (-not $fileName) { return @{ Status = 400; Text = "no-file" } }
  $ext = [System.IO.Path]::GetExtension($fileName).ToLowerInvariant()
  if ($ext -ne ".zip" -and $ext -ne ".html" -and $ext -ne ".htm") { return @{ Status = 400; Text = "bad-type" } }
  $bytes = Read-RequestBytes $req $systemMax
  if ($bytes.Length -eq 0) { return @{ Status = 400; Text = "empty-file" } }
  return (Install-SystemVersion $id $fileName (Get-HeaderText $req "X-System-Version") $bytes)
}

# Drops a picture chosen for the card; the card goes back to the system's own icon.
function Reset-SystemIcon([string]$id) {
  $dir = Get-SystemDir $id
  if (-not $dir) { return @{ Status = 404; Text = "missing" } }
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

# Removal is a move into Matrix\data\backups\removed-systems, so it can be undone by hand.
# The whole folder goes, with the system's data and backups inside it: putting the
# folder back into Side-Systems brings the system back with its data.
# A built-in system is never removed: only the changes made to its card are
# (meta.json and card-icon.*), which restores the card's defaults.
function Remove-System([string]$id) {
  $dir = Get-SystemDir $id
  if (-not $dir -or -not (Test-Path -LiteralPath (Join-Path $dir "meta.json"))) { return @{ Status = 404; Text = "missing" } }
  $bin = Join-Path $backupDir "removed-systems"
  if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
  $dest = Join-Path $bin ($id + "-" + (Get-Date).ToString("yyyyMMdd-HHmmss"))
  if ($id.StartsWith("builtin-")) {
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Name -eq "meta.json" -or $_.Name -like "card-icon.*" })) {
      Move-Item -LiteralPath $f.FullName -Destination (Join-Path $dest $f.Name)
    }
  } else {
    Move-Item -LiteralPath $dir -Destination $dest
  }
  Clear-SystemsListCache
  Write-Log ("system removed: " + $id)
  return @{ Status = 204; Text = "" }
}

# ---- Data of added systems ---------------------------------------------------
# Added systems are web pages, and most keep their data in the browser's
# localStorage, which belongs to one browser on one computer. Every page of an
# added system is sent with matrix-storage.js at its top: a stand-in for
# localStorage that saves through the API below into
#   Side-Systems\<id>\data\hebet-data-storage.json
# so the data is in the project folder - shared by everyone who opens it, backed
# up, and kept by version updates.
# The file name starts with "hebet-data" on purpose: it is customer data that is
# never served as a plain file, shipped or overwritten.
# The file starts with {"format":"matrix-storage","revision":N, - the server only
# reads that start and never has to parse the data itself.
$storeName = "hebet-data-storage.json"
$storeMax = 60MB
$storeKeep = 60
$storeDailyKeep = 120
$storeHeader = '^\{"format":"matrix-storage","revision":(\d+),'
$script:storeLastBackup = @{}

function Test-AddedSystemId([string]$id) { return ($id -cmatch '^sys-[a-z0-9-]{4,60}$') }

function Get-StoreDir([string]$id) { return (Join-Path (Join-Path $sideDir $id) "data") }

function Get-StorePath([string]$id) { return (Join-Path (Get-StoreDir $id) $storeName) }

# The version before the last save, kept beside the file by every save.
function Get-StorePreviousPath([string]$id) { return (Join-Path (Get-StoreDir $id) "hebet-data-storage-previous.json") }

function Get-StoreBackupDir([string]$id) { return (Join-Path (Join-Path $sideDir $id) "backups") }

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
  try { return [HebetFast]::ReadText($path, $true) } catch { throw "read failed" }
}

# Writes the whole file or nothing: the text goes to a temporary file first and
# then replaces the old file in one step. With $previous, the replaced version is
# kept under that name (a rename, no extra copying).
function Write-FileSafely([string]$path, [string]$text, [string]$previous = "", [int]$attempts = 12) {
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
    for ($i = 0; $i -lt $attempts; $i++) {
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
        [HebetFast]::Drop($path)
        if ($previous) { [HebetFast]::Drop($previous) }
        return
      } catch {
        $reason = $_.Exception.Message
        if ($i + 1 -lt $attempts) { Start-Sleep -Milliseconds ([Math]::Min(40 * ($i + 1), 150)) }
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

# Copies the current file into Side-Systems\<id>\backups before it is replaced:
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
  $seed = Join-Path (Join-Path $sideDir $id) "initial-data.json"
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
  $dir = Get-StoreDir $id
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $path = Join-Path $dir $storeName
  if (Test-Path -LiteralPath $path) { return }
  Write-FileSafely $path ('{"format":"matrix-storage","revision":0,"saved":"' + (Get-Date).ToString("s") + '","keys":{}}')
}

function Save-SystemStore([string]$id, [string]$text, [int64]$baseRevision, [bool]$clash) {
  $text = $text.Trim()
  if (-not (Test-StoreText $text) -or $text.IndexOf("<") -ge 0) { return @{ Status = 400; Text = '{"reason":"invalid"}' } }
  $path = Get-StorePath $id
  $dir = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  # Exclusive lock across machines on a share: revision check + write must be one critical section.
  $lockPath = $path + ".lock"
  $lock = $null
  $got = $false
  for ($i = 0; $i -lt 40; $i++) {
    try {
      $lock = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
      $got = $true
      break
    } catch {
      Start-Sleep -Milliseconds 50
    }
  }
  if (-not $got) { return @{ Status = 503; Text = '{"reason":"busy"}' } }
  try {
    $current = Read-SystemStore $id
    if ($current.State -eq "error") { return @{ Status = 409; Text = '{"reason":"corrupt"}' } }
    if ($current.Revision -ne $baseRevision) {
      return @{ Status = 409; Text = ('{"reason":"stale","revision":' + $current.Revision + '}') }
    }
    $next = $current.Revision + 1
    $text = [regex]::Replace($text, $storeHeader, ('{"format":"matrix-storage","revision":' + $next + ','))
    if ($current.State -eq "ok") {
      $reason = ""
      if ($clash) { $reason = "clash" }
      elseif (($current.Text.Length - $text.Length) -gt 512 -and $text.Length -lt ($current.Text.Length * 0.8)) { $reason = "shrink" }
      Backup-SystemStore $id $path $reason
    }
    Write-FileSafely $path $text (Get-StorePreviousPath $id)
    return @{ Status = 200; Text = ('{"revision":' + $next + '}') }
  } finally {
    if ($lock) {
      try { $lock.Close() } catch {}
      try { [System.IO.File]::Delete($lockPath) } catch {}
    }
  }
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
  if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $sideDir $id) "meta.json"))) { return @{ Status = 404; Text = '{"reason":"missing"}' } }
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

# What a system page needs before its own scripts run: the saved data, the
# keys the system keeps per browser (<meta name="matrix-local-keys" content="a,b,c*">),
# and the ready signal the entry screen waits for (matrix-boot.js).
function Get-StorageBoot([string]$id, [string]$html) {
  $store = Read-SystemStore $id
  $local = @()
  $m = [regex]::Match($html, '<meta\s+name\s*=\s*["'']matrix-local-keys["'']\s+content\s*=\s*["'']([^"'']*)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if ($m.Success) { $local = @($m.Groups[1].Value.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
  # Keep local out of ConvertTo-Json: a single pattern must stay a JSON array.
  $cfg = [ordered]@{ system = $id; state = $store.State; revision = $store.Revision }
  if ($store.Reason) { $cfg.reason = $store.Reason }
  if ($store.Recovered) { $cfg.recovered = $store.Recovered }
  $json = ConvertTo-Json -InputObject $cfg -Compress
  $data = "null"
  if ($store.State -eq "ok") { $data = $store.Text }
  $json = $json.Substring(0, $json.Length - 1) + ',"local":' + (ConvertTo-JsonArray $local) + ',"store":' + $data + '}'
  # "<" never appears in JSON outside a string, and inside a string < means the same,
  # so nothing in the data can end the script element early.
  $json = $json.Replace("<", ("\" + "u003c"))
  return '<script>window.__MATRIX_STORAGE__=' + $json + ';</script><script src="/matrix-identity.js"></script><script src="/matrix-storage.js"></script><script src="/matrix-boot.js"></script>'
}

# The page plus its saved data, kept until the page file or the data file changes.
# Opening the same system again does not read both files from the share again.
$script:pageCache = @{}
function Get-SystemPageBytes([string]$full, [string]$id) {
  if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
  $htmlStamp = (Get-Item -LiteralPath $full).LastWriteTimeUtc.Ticks
  $store = Get-StorePath $id
  $storeStamp = 0L
  if (Test-Path -LiteralPath $store -PathType Leaf) { $storeStamp = (Get-Item -LiteralPath $store).LastWriteTimeUtc.Ticks }
  $key = $id + "|" + $full + "|" + $htmlStamp + "|" + $storeStamp
  if ($script:pageCache.ContainsKey($key)) { return $script:pageCache[$key] }
  $html = [HebetFast]::ReadText($full, $true)
  if (-not $html) { return $null }
  $html = Add-ToPageHead $html (Get-StorageBoot $id $html)
  $bytes = $utf8.GetBytes($html)
  $entry = @{
    Bytes = $bytes
    Etag = ('"' + $htmlStamp.ToString("x") + "-" + $storeStamp.ToString("x") + "-" + $bytes.Length.ToString("x") + '"')
  }
  if ($script:pageCache.Count -gt 24) { $script:pageCache = @{} }
  $script:pageCache[$key] = $entry
  return $entry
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
# in Matrix\config\admin.json; it ships with updates, so the admin
# password set in the project works at every client.
$adminFile = Join-Path $configDir "admin.json"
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

# Opening a system page is a plain page load that cannot carry the X-Admin-Token
# header, so admin mode also leaves the same token in a cookie. It is used only to
# let the admin open systems hidden from other users, never to change anything.
function Test-AdminViewer([System.Net.HttpListenerRequest]$req) {
  if (Test-AdminRequest $req) { return $true }
  $cookie = $req.Cookies["hebet-admin"]
  if (-not $cookie -or -not $cookie.Value) { return $false }
  $token = [string]$cookie.Value
  if (-not $script:adminTokens.ContainsKey($token)) { return $false }
  return ($script:adminTokens[$token] -ge (Get-Date))
}

function Get-AdminCookie([string]$token) {
  if (-not $token) { return "hebet-admin=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict" }
  return ("hebet-admin=" + $token + "; Path=/; HttpOnly; SameSite=Strict")
}

function Read-JsonBody([System.Net.HttpListenerRequest]$req) {
  try { return ((Read-RequestText $req) | ConvertFrom-Json) } catch { return $null }
}

function Get-JsonText($obj) { return ($obj | ConvertTo-Json -Compress) }

# Windows PowerShell 5.1 unwraps a one-item list in ConvertTo-Json ("a" instead of ["a"]).
# Build the array by hand so empty and single-item lists stay JSON arrays.
function ConvertTo-JsonArray {
  param($Items, [int]$Depth = 6)
  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($item in @($Items)) {
    if ($null -eq $item) { continue }
    $parts.Add((ConvertTo-Json -InputObject $item -Compress -Depth $Depth))
  }
  return "[" + ($parts -join ",") + "]"
}

# Plan for "תיקיית התוכנה": paths and candidates must stay arrays even when there is one.
function Get-AppLocationPlanJson([bool]$fresh) {
  $plan = Get-AppLocationPlan $fresh
  $base = [ordered]@{
    action = $plan.action
    reason = $plan.reason
    current = $plan.current
    currentVersion = $plan.currentVersion
    target = $plan.target
    targetVersion = $plan.targetVersion
    targetScript = $plan.targetScript
    changed = $plan.changed
    by = $plan.by
  }
  $json = ConvertTo-Json -InputObject $base -Compress -Depth 4
  return ($json.Substring(0, $json.Length - 1) + ',"paths":' + (ConvertTo-JsonArray $plan.paths) + ',"candidates":' + (ConvertTo-JsonArray $plan.candidates -Depth 4) + '}')
}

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
      $token = New-AdminToken
      return @{ Status = 200; Text = (Get-JsonText @{ token = $token }); Cookie = (Get-AdminCookie $token) }
    }
    "login" {
      if (-not $configured) { return @{ Status = 409; Text = "not-set" } }
      if (-not (Test-AdminPassword ([string]$body.password))) {
        Start-Sleep -Milliseconds 600
        Write-Log "admin login failed"
        return @{ Status = 401; Text = "wrong-password" }
      }
      $token = New-AdminToken
      return @{ Status = 200; Text = (Get-JsonText @{ token = $token }); Cookie = (Get-AdminCookie $token) }
    }
    "logout" {
      $token = $req.Headers["X-Admin-Token"]
      if ($token) { $script:adminTokens.Remove($token) }
      $c = $req.Cookies["hebet-admin"]
      if ($c -and $c.Value) { $script:adminTokens.Remove([string]$c.Value) }
      return @{ Status = 204; Text = ""; Cookie = (Get-AdminCookie "") }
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

# ---- The right copy of the Matrix ("תיקיית התוכנה") ---------------------------
# People open the Matrix from a browser bookmark (http://127.0.0.1:18765/). That
# address is served by whatever server is running on the computer, which may be
# one started from an older copy of the folder, or one started before the folder
# was updated. The admin writes the exact folder(s) where the Matrix lives; on
# every entry the loading screen asks /api/app-location/check, and when a newer
# copy is found there (or this server's own script was updated on disk), this
# server hands its address over to the right copy and the page reloads.
#
# The setting is kept in Matrix\data\app-location.json (the client's own: an update
# never overwrites it) and mirrored in %LOCALAPPDATA%\Matrix, so every copy of
# the folder on this computer knows it. The newer of the two wins.
$appLocationFile = Join-Path $stateDir "app-location.json"
$appLocationMirror = ""
if ($env:LOCALAPPDATA) { $appLocationMirror = Join-Path (Join-Path $env:LOCALAPPDATA "Matrix") "app-location.json" }
$script:appPlanCache = $null
$script:handOff = $null

function Read-AppLocationFile([string]$path) {
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  try {
    $cfg = [System.IO.File]::ReadAllText($path, $utf8) | ConvertFrom-Json
    if ($cfg -and $null -ne $cfg.paths) { return $cfg }
  } catch {}
  return $null
}

function Get-AppLocationConfig {
  $own = Read-AppLocationFile $appLocationFile
  $mirror = Read-AppLocationFile $appLocationMirror
  if (-not $own) { return $mirror }
  if (-not $mirror) { return $own }
  if ([string]$mirror.changed -gt [string]$own.changed) { return $mirror }
  return $own
}

function Get-AppLocationPaths($cfg) {
  if (-not $cfg) { return @() }
  return @(@($cfg.paths) | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() })
}

function Save-AppLocation([string[]]$paths) {
  $cfg = [ordered]@{
    paths = @($paths)
    changed = (Get-Date).ToString("s")
    by = $myAccount
  }
  $text = ConvertTo-Json -InputObject $cfg -Compress
  [System.IO.File]::WriteAllText($appLocationFile, $text, $utf8)
  if ($appLocationMirror) {
    try {
      $dir = Split-Path -Parent $appLocationMirror
      if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
      [System.IO.File]::WriteAllText($appLocationMirror, $text, $utf8)
    } catch { Write-Log ("app-location mirror: " + $_.Exception.Message) }
  }
  $script:appPlanCache = $null
}

# Keeps the mirror up to date, so a copy of the folder that has no setting of its
# own (for example a new folder the admin just pointed to) still knows it.
function Sync-AppLocationMirror {
  if (-not $appLocationMirror) { return }
  $own = Read-AppLocationFile $appLocationFile
  if (-not $own) { return }
  $mirror = Read-AppLocationFile $appLocationMirror
  if ($mirror -and [string]$mirror.changed -ge [string]$own.changed) { return }
  try {
    $dir = Split-Path -Parent $appLocationMirror
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($appLocationMirror, (ConvertTo-Json -InputObject $own -Compress), $utf8)
  } catch {}
}

function Get-VersionFromJson([string]$text) {
  $m = [regex]::Match([string]$text, '"version"\s*:\s*"([^"]*)"')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  return ""
}

function Get-OwnAppVersion {
  try { return (Get-VersionFromJson ([System.IO.File]::ReadAllText((Join-Path $configDir "version.json"), $utf8))) } catch { return "" }
}

# 1.10 is newer than 1.9. Missing parts count as 0 (1.1 = 1.1.0).
function Compare-AppVersion([string]$a, [string]$b) {
  $x = @([regex]::Matches([string]$a, '\d+') | ForEach-Object { [decimal]$_.Value })
  $y = @([regex]::Matches([string]$b, '\d+') | ForEach-Object { [decimal]$_.Value })
  $n = [Math]::Max($x.Count, $y.Count)
  for ($i = 0; $i -lt $n; $i++) {
    $p = 0; $q = 0
    if ($i -lt $x.Count) { $p = $x[$i] }
    if ($i -lt $y.Count) { $q = $y[$i] }
    if ($p -gt $q) { return 1 }
    if ($p -lt $q) { return -1 }
  }
  return 0
}

# One line of the setting -> what is there. %USERNAME%, %USERPROFILE% and the like
# are filled in for the person on this computer, so one setting fits everyone.
function Get-AppLocationCandidate([string]$raw) {
  $text = ([string]$raw).Trim().Trim('"').Trim()
  $expanded = [Environment]::ExpandEnvironmentVariables($text).TrimEnd('\')
  $c = [ordered]@{ input = $text; path = $expanded; found = $false; timeout = $false; dataDir = ""; script = ""; version = ""; current = $false }
  if (-not $expanded) { return $c }
  $full = $expanded
  try { $full = [System.IO.Path]::GetFullPath($expanded) } catch { return $c }
  $probe = [HebetFast]::ProbeData($full, 2500)
  if ($probe -eq "?timeout") { $c.timeout = $true; return $c }
  if (-not $probe) { return $c }
  # "<root>`n<server script>`n<version.json text>"
  $parts = @($probe -split "`n", 3)
  $c.found = $true
  $c.dataDir = $parts[0]
  $c.script = $(if ($parts.Count -gt 1) { $parts[1] } else { "" })
  $c.version = Get-VersionFromJson $(if ($parts.Count -gt 2) { $parts[2] } else { "" })
  $c.current = ((ConvertTo-HebetRoot $c.dataDir) -eq $wantedRoot)
  return $c
}

# What this server should do now: stay, switch to another folder, or restart
# itself because its own folder was updated after it started.
function Get-AppLocationPlan([bool]$fresh) {
  if (-not $fresh -and $script:appPlanCache -and ((Get-Date) - $script:appPlanCache.At).TotalSeconds -lt 15) {
    return $script:appPlanCache.Plan
  }
  $cfg = Get-AppLocationConfig
  $myVersion = Get-OwnAppVersion
  $candidates = @()
  foreach ($p in (Get-AppLocationPaths $cfg)) { $candidates += ,(Get-AppLocationCandidate $p) }
  $plan = [ordered]@{
    action = "stay"
    reason = ""
    current = $root
    currentVersion = $myVersion
    target = ""
    targetVersion = ""
    targetScript = ""
    paths = @(Get-AppLocationPaths $cfg)
    changed = $(if ($cfg) { [string]$cfg.changed } else { "" })
    by = $(if ($cfg) { [string]$cfg.by } else { "" })
    candidates = $candidates
  }
  $found = @($candidates | Where-Object { $_.found })
  $best = $null
  foreach ($c in $found) {
    if (-not $best -or (Compare-AppVersion $c.version $best.version) -gt 0) { $best = $c }
  }
  $currentListed = [bool](@($found | Where-Object { $_.current }).Count)
  if ($env:HEBET_NO_SWITCH -eq "1") {
    # Started again after a hand-off that did not come up: stay, so it cannot loop.
    $plan.reason = "fallback"
  } elseif ($best -and -not $best.current) {
    $cmp = Compare-AppVersion $best.version $myVersion
    # Never back to an older version. Same version: the listed folder wins over
    # a copy that is not in the list.
    if ($cmp -gt 0 -or ($cmp -eq 0 -and -not $currentListed)) {
      $plan.action = "switch"
      $plan.reason = $(if ($cmp -gt 0) { "newer" } else { "listed" })
      $plan.target = $best.dataDir
      $plan.targetScript = $best.script
      $plan.targetVersion = $best.version
    }
  }
  if ($plan.action -eq "stay" -and $plan.reason -ne "fallback") {
    $stampNow = Get-ScriptStamp
    if ($stampNow -and $myStamp -and $stampNow -ne $myStamp) {
      $plan.action = "restart"
      $plan.reason = "updated"
      $plan.target = $root
      $plan.targetScript = $scriptPath
      $plan.targetVersion = $myVersion
    }
  }
  $script:appPlanCache = @{ At = (Get-Date); Plan = $plan }
  return $plan
}

function Start-MatrixServer([string]$serverScript, [bool]$noSwitch) {
  $ps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $ps
  $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $serverScript + '"'
  $psi.WorkingDirectory = (Split-Path -Parent $serverScript)
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.EnvironmentVariables["HEBET_NO_BROWSER"] = "1"
  $psi.EnvironmentVariables["HEBET_PREFER_PORT"] = [string]$port
  $psi.EnvironmentVariables["HEBET_NO_SWITCH"] = $(if ($noSwitch) { "1" } else { "" })
  [void][System.Diagnostics.Process]::Start($psi)
}

# Runs after this server has let go of its port: starts the right copy on the
# same port and waits for it. If it does not come up, this folder starts again
# (and stays), so the bookmark is never left without a server.
function Start-HandOff([string]$target, [string]$targetScript) {
  Write-Log ("hand-off to " + $target)
  $wanted = ConvertTo-HebetRoot $target
  if (-not $targetScript) { $targetScript = Join-Path $target "Matrix\server\hebet-server.ps1" }
  try { Start-MatrixServer $targetScript $false } catch { Write-Log ("hand-off start failed: " + $_.Exception.Message) }
  for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Milliseconds 400
    try {
      $info = Read-HttpText ("http://127.0.0.1:$port/api/info")
      $parsed = $info.Text | ConvertFrom-Json
      if ((ConvertTo-HebetRoot ([string]$parsed.root)) -eq $wanted) { return }
    } catch {}
  }
  Write-Log "hand-off did not come up; starting this folder again"
  try { Start-MatrixServer $scriptPath $true } catch {}
}

function Invoke-AppLocationApi([System.Net.HttpListenerRequest]$req, [string]$rest) {
  # Everyone: asked by the loading screen on every entry.
  if ($rest -eq "/check" -and $req.HttpMethod -eq "GET") {
    $plan = Get-AppLocationPlan $false
    return @{ Status = 200; Text = (Get-JsonText ([ordered]@{
      action = $plan.action; reason = $plan.reason
      currentVersion = $plan.currentVersion; targetVersion = $plan.targetVersion
    })) }
  }
  if ($rest -eq "/switch" -and $req.HttpMethod -eq "POST") {
    if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
    $plan = Get-AppLocationPlan $true
    if ($plan.action -eq "stay") { return @{ Status = 409; Text = "nothing-to-do" } }
    $script:handOff = @{ Root = [string]$plan.target; Script = [string]$plan.targetScript }
    return @{ Status = 200; Text = (Get-JsonText ([ordered]@{ action = $plan.action; targetVersion = $plan.targetVersion })); Stop = $true }
  }
  # Admin: is the logon launcher installed on this computer?
  if ($rest -eq "/autostart" -and $req.HttpMethod -eq "GET") {
    if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
    return @{ Status = 200; Text = (ConvertTo-Json -InputObject (Get-AutostartStatus) -Compress -Depth 4) }
  }
  # Admin: see and change the folders.
  if ($rest -eq "" -and $req.HttpMethod -eq "GET") {
    if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
    return @{ Status = 200; Text = (Get-AppLocationPlanJson $true) }
  }
  if ($rest -eq "" -and $req.HttpMethod -eq "PUT") {
    if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
    if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
    $body = Read-JsonBody $req
    if (-not $body -or $null -eq $body.paths) { return @{ Status = 400; Text = "bad-request" } }
    $clean = @()
    foreach ($p in @($body.paths)) {
      $t = ([string]$p).Trim().Trim('"').Trim()
      if (-not $t) { continue }
      if ($t.Length -gt 400 -or $t -match '[\r\n<>|?*]') { return @{ Status = 400; Text = "bad-path" } }
      if ($clean -notcontains $t) { $clean += $t }
    }
    if ($clean.Count -gt 20) { return @{ Status = 400; Text = "too-many" } }
    Save-AppLocation $clean
    Write-Log ("app-location: " + ($clean -join " ; "))
    return @{ Status = 200; Text = (Get-AppLocationPlanJson $true) }
  }
  return $null
}

Sync-AppLocationMirror

# ---- Autostart: the bookmark works after every restart of the computer ------------
# People open the Matrix from a browser bookmark and do not know where the folder is.
# A bookmark only works while this server is running, and nothing started it after the
# computer was switched on ("This site can't be reached"). So every time this server
# starts it leaves, for the Windows user it runs under, in %LOCALAPPDATA%\Matrix:
#   launch.json            the project folders this server was started from (most recent first)
#   matrix-autostart.ps1   finds a reachable folder (a network folder may need a few minutes
#                          after logon), starts its server hidden, and stops when it is up
#   matrix-autostart.vbs   starts that script without a window
# and registers the .vbs to run at logon (HKCU\...\Run; the Startup folder if the Run
# key cannot be written). Nothing needs administrator rights, and nothing is written
# outside this user's profile. To turn it off for a user: create an empty file named
# "no-autostart" in %LOCALAPPDATA%\Matrix.
$autostartPs1 = @'
# Matrix autostart - written by the Matrix server (rewritten every time it starts).
# Runs at Windows logon: makes sure the Matrix server is running, so a browser bookmark
# (http://127.0.0.1:18765/) works without opening the launcher first.
# Create a file named "no-autostart" in this folder to turn it off.
$ErrorActionPreference = "SilentlyContinue"
$base = Join-Path $env:LOCALAPPDATA "Matrix"
if (Test-Path -LiteralPath (Join-Path $base "no-autostart")) { exit 0 }
$created = $false
$mutex = New-Object System.Threading.Mutex($true, "Local\HebetMatrixAutostart", [ref]$created)
if (-not $created) { exit 0 }
$utf8 = New-Object System.Text.UTF8Encoding $false
$logFile = Join-Path $base "autostart.log"
$lastLog = ""
function Log([string]$m) {
  if ($m -eq $script:lastLog) { return }
  $script:lastLog = $m
  try {
    if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).Length -gt 100000) { Remove-Item -LiteralPath $logFile -Force }
    [System.IO.File]::AppendAllText($logFile, ((Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + " " + $m + "`r`n"), $utf8)
  } catch {}
}
function Read-Json([string]$path) {
  try {
    if ([System.IO.File]::Exists($path)) { return ([System.IO.File]::ReadAllText($path, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json) }
  } catch {}
  return $null
}
$me = [string]$env:USERNAME

# A Matrix server of this Windows user answers on one of the three addresses.
function Test-Running {
  foreach ($p in @(18765, 18766, 18767)) {
    try {
      $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$p/api/info")
      $req.Timeout = 1500
      $req.ReadWriteTimeout = 1500
      $res = $req.GetResponse()
      try {
        if ($res.Headers["X-Hebet-Project"] -eq "1") {
          $reader = New-Object System.IO.StreamReader($res.GetResponseStream(), $utf8)
          $info = $reader.ReadToEnd() | ConvertFrom-Json
          $reader.Close()
          $owner = [string]$info.account
          if ($owner -and $owner.Split('\')[-1] -ieq $me) { return $true }
        }
      } finally { $res.Close() }
    } catch {}
  }
  return $false
}

# The folders to try: the ones the admin set in the Matrix, then the ones a server started from.
function Get-Candidates {
  $list = New-Object System.Collections.ArrayList
  $cfg = Read-Json (Join-Path $base "app-location.json")
  if ($cfg) {
    foreach ($p in @($cfg.paths)) {
      $t = [Environment]::ExpandEnvironmentVariables(([string]$p).Trim().Trim('"')).TrimEnd('\')
      if ($t) { [void]$list.Add($t) }
    }
  }
  $rec = Read-Json (Join-Path $base "launch.json")
  if ($rec) {
    foreach ($r in @($rec.roots)) {
      $t = ([string]$r.root).TrimEnd('\')
      if ($t) { [void]$list.Add($t) }
    }
  }
  return @($list | Select-Object -Unique)
}

# A network folder that does not answer must not hold this script: gives up after $ms.
function Test-FileWithin([string]$path, [int]$ms) {
  $ps = [powershell]::Create()
  [void]$ps.AddScript({ param($p) [System.IO.File]::Exists($p) }).AddArgument($path)
  $ar = $ps.BeginInvoke()
  if ($ar.AsyncWaitHandle.WaitOne($ms)) {
    $ok = $false
    try { $ok = [bool](@($ps.EndInvoke($ar))[0]) } catch {}
    try { $ps.Dispose() } catch {}
    return $ok
  }
  return $false
}

function Start-Server([string]$script) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
  $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script + '"'
  $psi.WorkingDirectory = Split-Path -Parent $script
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.EnvironmentVariables["HEBET_NO_BROWSER"] = "1"
  [void][System.Diagnostics.Process]::Start($psi)
}

$began = Get-Date
$deadline = $began.AddHours(3)
$starts = 0
while ((Get-Date) -lt $deadline) {
  if (Test-Running) { Log "server is running"; exit 0 }
  $found = ""
  foreach ($c in @(Get-Candidates)) {
    $script = Join-Path $c "Matrix\server\hebet-server.ps1"
    if (Test-FileWithin $script 4000) { $found = $script; break }
  }
  if ($found) {
    if ($starts -ge 5) { Log "the server did not come up after 5 starts; giving up"; exit 0 }
    $starts++
    Log ("starting " + $found)
    try { Start-Server $found } catch { Log ("could not start: " + $_.Exception.Message) }
    for ($i = 0; $i -lt 40; $i++) {
      Start-Sleep -Seconds 1
      if (Test-Running) { Log "server is running"; exit 0 }
    }
    Log "no answer from the server yet"
  } else {
    Log "no project folder reachable yet; waiting"
  }
  if (((Get-Date) - $began).TotalMinutes -lt 6) { Start-Sleep -Seconds 10 } else { Start-Sleep -Seconds 60 }
}
Log "gave up waiting for a project folder"
'@
$autostartVbs = @'
' Matrix autostart (written by the Matrix server): starts matrix-autostart.ps1 without a window.
On Error Resume Next
Dim sh, ps, dir
Set sh = CreateObject("WScript.Shell")
ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
dir = sh.ExpandEnvironmentStrings("%LOCALAPPDATA%") & "\Matrix"
sh.Run """" & ps & """ -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\matrix-autostart.ps1""", 0, False
'@

function Write-FileIfChanged([string]$path, [string]$text, [bool]$bom) {
  try {
    if ([System.IO.File]::Exists($path) -and ([System.IO.File]::ReadAllText($path, $utf8).TrimStart([char]0xFEFF) -ceq $text)) { return $false }
  } catch {}
  [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding $bom))
  return $true
}

function Register-MatrixAutostart {
  if (-not $env:LOCALAPPDATA) { return }
  $dir = Join-Path $env:LOCALAPPDATA "Matrix"
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  if (Test-Path -LiteralPath (Join-Path $dir "no-autostart")) { return }

  # The folders this server was started from, most recent first (a copy that is gone is skipped later).
  $launchFile = Join-Path $dir "launch.json"
  $roots = @([ordered]@{ root = $root; script = $scriptPath; seen = (Get-Date).ToString("s") })
  try {
    if (Test-Path -LiteralPath $launchFile -PathType Leaf) {
      $old = [System.IO.File]::ReadAllText($launchFile, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
      foreach ($r in @($old.roots)) {
        if ($r.root -and (ConvertTo-HebetRoot ([string]$r.root)) -ne $wantedRoot -and $roots.Count -lt 8) {
          $roots += [ordered]@{ root = [string]$r.root; script = [string]$r.script; seen = [string]$r.seen }
        }
      }
    }
  } catch {}
  [System.IO.File]::WriteAllText($launchFile, (ConvertTo-Json -InputObject ([ordered]@{ roots = @($roots) }) -Depth 4 -Compress), $utf8)

  $changed = $false
  $ps1Path = Join-Path $dir "matrix-autostart.ps1"
  $vbsPath = Join-Path $dir "matrix-autostart.vbs"
  if (Write-FileIfChanged $ps1Path $autostartPs1 $true) { $changed = $true }
  if (Write-FileIfChanged $vbsPath $autostartVbs $false) { $changed = $true }

  # At logon, for this Windows user only.
  $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
  $value = 'wscript.exe //nologo "' + $vbsPath + '"'
  $how = ""
  try {
    $cur = ""
    try { $cur = [string](Get-ItemProperty -LiteralPath $runKey -Name "MatrixServer" -ErrorAction Stop).MatrixServer } catch {}
    if ($cur -ne $value) {
      Set-ItemProperty -LiteralPath $runKey -Name "MatrixServer" -Value $value -ErrorAction Stop
      $changed = $true
    }
    $how = "Run key"
  } catch {
    # The Run key may be locked by policy: the Startup folder does the same.
    try {
      $startup = [Environment]::GetFolderPath("Startup")
      if ($startup -and (Test-Path -LiteralPath $startup)) {
        if (Write-FileIfChanged (Join-Path $startup "Matrix Server.vbs") $autostartVbs $false) { $changed = $true }
        $how = "Startup folder"
      }
    } catch {}
  }
  if ($how -eq "Run key") {
    # The Run key works: a copy in the Startup folder (from an earlier fallback) is not needed.
    try {
      $dup = Join-Path ([Environment]::GetFolderPath("Startup")) "Matrix Server.vbs"
      if (Test-Path -LiteralPath $dup -PathType Leaf) { Remove-Item -LiteralPath $dup -Force }
    } catch {}
  }
  if ($changed) { Write-Log ("autostart set up (" + $(if ($how) { $how } else { "FAILED: neither the Run key nor the Startup folder could be written" }) + "): " + $dir) }
}
try { Register-MatrixAutostart } catch { Write-Log ("autostart: " + $_.Exception.Message) }

# What the admin bar shows: is the small launcher (runs at Windows logon and starts this server
# without opening any folder) installed for this Windows user? Checked fresh on every request.
#   state: ok | disabled | broken      missing: what is wrong (the page words it)
function Get-AutostartStatus {
  $missing = @()
  $how = ""
  if (-not $env:LOCALAPPDATA) {
    return [ordered]@{ state = "broken"; how = ""; missing = @("no-profile"); log = "" }
  }
  $dir = Join-Path $env:LOCALAPPDATA "Matrix"
  if (Test-Path -LiteralPath (Join-Path $dir "no-autostart")) {
    return [ordered]@{ state = "disabled"; how = ""; missing = @(); log = $dir }
  }
  $ps1Path = Join-Path $dir "matrix-autostart.ps1"
  $vbsPath = Join-Path $dir "matrix-autostart.vbs"
  if (-not (Test-Path -LiteralPath $ps1Path -PathType Leaf) -or -not (Test-Path -LiteralPath $vbsPath -PathType Leaf)) { $missing += "files" }

  $expected = 'wscript.exe //nologo "' + $vbsPath + '"'
  $cur = ""
  try { $cur = [string](Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "MatrixServer" -ErrorAction Stop).MatrixServer } catch {}
  if ($cur -eq $expected) { $how = "run" }
  else {
    try {
      $startup = [Environment]::GetFolderPath("Startup")
      if ($startup -and (Test-Path -LiteralPath (Join-Path $startup "Matrix Server.vbs") -PathType Leaf)) { $how = "startup" }
    } catch {}
  }
  if (-not $how) { $missing += "registration" }

  $known = $false
  try {
    $launchFile = Join-Path $dir "launch.json"
    if (Test-Path -LiteralPath $launchFile -PathType Leaf) {
      $rec = [System.IO.File]::ReadAllText($launchFile, $utf8).TrimStart([char]0xFEFF) | ConvertFrom-Json
      foreach ($r in @($rec.roots)) {
        if ($r.root -and (ConvertTo-HebetRoot ([string]$r.root)) -eq $wantedRoot) { $known = $true; break }
      }
    }
  } catch {}
  if (-not $known) { $missing += "folder" }

  $state = "ok"
  if ($missing.Count -gt 0) { $state = "broken" }
  return [ordered]@{ state = $state; how = $how; missing = @($missing); log = $dir }
}

# ---- Home screen slider and flash messages ("מבזקון") -----------------------
# Matrix\content\hero\hero.json holds the slide order and the messages; the images sit
# beside it. Viewing is open to all; changes need admin mode.
$heroDir = Join-Path $contentDir "hero"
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
# Matrix\content\events\events.json holds every event. Viewing is open to all; changes
# need admin mode. Before each change the file is copied to backups\events.
$eventsDir = Join-Path $contentDir "events"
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
$linksFile = Join-Path $contentDir "footer-links.json"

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

# ---- Who opened the Matrix (the Windows sign-in) -----------------------------
# This server runs on each person's own computer, under the Windows account they
# signed in to that computer with, so it knows exactly which account is working.
# Every visit is noted in Matrix\data\logins: one file per account and computer, written
# only by that computer, so computers sharing the folder never write over each
# other. Only the admin can read the list (GET /api/logins).
$loginsDir = Join-Path $stateDir "logins"
$sessionGapMinutes = 30     # a visit after a longer break counts as a new login
$sessionKeep = 40           # past logins kept per account and computer

# Where the name comes from. On a domain network (signing in with a smart card
# and its PIN) the name on the Windows sign-in screen is the account's
# "displayName" in Active Directory, for example
#   "ישראל ישראלי - ז"י/חטיבה/מחלקה/יחידה/תפקיד"
# (SharePoint shows the same name: it copies it from Active Directory). The card
# only proves who is signing in; the name comes from the account it belongs to.
#   1) Windows keeps the sign-in screen's copy of that name in the registry:
#      read at once, with no network.
#   2) Active Directory itself is asked in the background (the server does not
#      wait for it), and its answer replaces the copy when it arrives.
#   3) Without a domain: the local account's full name, or else the user name.

# What was found while working out the name: shown to the admin in "בדיקת זיהוי".
$script:nameCheck = [ordered]@{ signin = @(); last = $null; directory = @(); tries = 0; state = "waiting" }

# The user name part of "DOMAIN\user", "user@domain" or "user", lower case.
function Get-UserPart([string]$text) {
  $t = ([string]$text).Trim()
  if ($t.Contains("\")) { $t = $t.Split('\')[-1] }
  if ($t.Contains("@")) { $t = $t.Split('@')[0] }
  return $t.ToLowerInvariant()
}

# The registry entry is this account when its SAM name or user name names it.
# Only the user name part is compared: the same domain can be written as "IDF"
# in one place and "idf.local" or "user@idf.local" in another.
function Test-SameUser([string]$a, [string]$b) {
  $x = Get-UserPart $a
  return ($x -and $x -eq (Get-UserPart $b))
}

function Get-SignInScreenName([string]$account) {
  $found = ""
  $base = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI"
  $seen = @()
  try {
    foreach ($key in @(Get-ChildItem -LiteralPath (Join-Path $base "SessionData") -ErrorAction Stop)) {
      $p = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
      if (-not $p) { continue }
      $sam = [string]$p.LoggedOnSAMUser
      $usr = [string]$p.LoggedOnUser
      $disp = ([string]$p.LoggedOnDisplayName).Trim()
      $mine = (Test-SameUser $sam $account) -or (Test-SameUser $usr $account)
      $seen += [ordered]@{ session = $key.PSChildName; sam = $sam; user = $usr; name = $disp; mine = [bool]$mine }
      if ($mine -and $disp -and -not $found) { $found = $disp }
    }
  } catch {}
  $script:nameCheck.signin = @($seen)
  try {
    $last = Get-ItemProperty -LiteralPath $base -ErrorAction Stop
    $lastMine = (Test-SameUser ([string]$last.LastLoggedOnSAMUser) $account) -or (Test-SameUser ([string]$last.LastLoggedOnUser) $account)
    $script:nameCheck.last = [ordered]@{ sam = [string]$last.LastLoggedOnSAMUser; name = ([string]$last.LastLoggedOnDisplayName).Trim(); mine = [bool]$lastMine }
    if (-not $found -and $lastMine -and ([string]$last.LastLoggedOnDisplayName).Trim()) { $found = ([string]$last.LastLoggedOnDisplayName).Trim() }
  } catch {}
  return $found
}

# "עדן בן ארי - ז"י/חטיבת ההפעלה/מחלקת ההדרכה/הבט/מנהל רשת" ->
#   name: "עדן בן ארי", unit: "ז"י/חטיבת ההפעלה/מחלקת ההדרכה/הבט/מנהל רשת"
function Set-DisplayName($me, [string]$full, [string]$source) {
  $full = ($full -replace '\s+', ' ').Trim()
  if (-not $full) { return }
  $name = $full
  $unit = ""
  $m = [regex]::Match($full, '^(.+?)\s+[-–—]\s+(.+)$')
  if ($m.Success) { $name = $m.Groups[1].Value.Trim(); $unit = $m.Groups[2].Value.Trim() }
  $me.full = $full
  $me.name = $name
  $me.unit = $unit
  $me.source = $source
}

function Get-CurrentWindowsUser {
  $account = ""
  try { $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name } catch {}
  if (-not $account) { $account = $env:USERDOMAIN + "\" + $env:USERNAME }
  $parts = $account.Split('\')
  $domain = $env:USERDOMAIN
  $user = $parts[$parts.Length - 1]
  if ($parts.Length -gt 1) { $domain = $parts[0] }
  $computer = $env:COMPUTERNAME
  $me = [ordered]@{
    account = $account; user = $user; personalNumber = $user; domain = $domain; computer = $computer
    name = $user; full = $user; unit = ""; title = ""; department = ""; source = "user"
  }
  $screen = Get-SignInScreenName $account
  if ($screen) { Set-DisplayName $me $screen "signin" }
  elseif ($domain -ieq $computer) {
    try {
      $local = [string]([ADSI]("WinNT://" + $computer + "/" + $user + ",user")).FullName
      if ($local.Trim()) { Set-DisplayName $me $local "local" }
    } catch {}
  }
  return $me
}

$script:me = Get-CurrentWindowsUser
$script:adLookup = $null
$script:adNextTry = [DateTime]::MinValue
$retryMinutes = @(1, 3, 10, 30, 60, 120)   # waits between tries while the domain does not answer

# Asks the domain for the account's name on a background thread, so a slow or
# unreachable domain controller never holds up the Matrix. Three ways are tried,
# because each one fails on some networks:
#   a) an LDAP search for the account in Active Directory (name, title, department)
#   b) .NET's UserPrincipal.Current
#   c) Windows' own GetUserNameEx(NameDisplay)
function Start-DirectoryLookup {
  if ($script:me.domain -ieq $script:me.computer) { $script:nameCheck.state = "local-account"; return }
  $script:nameCheck.tries = [int]$script:nameCheck.tries + 1
  $script:nameCheck.state = "asking"
  try {
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
      param([string]$user)
      $out = @{ errors = @() }
      try {
        $safe = $user -replace '\\', '\5c' -replace '\*', '\2a' -replace '\(', '\28' -replace '\)', '\29'
        $s = New-Object System.DirectoryServices.DirectorySearcher
        $s.Filter = "(&(objectCategory=person)(objectClass=user)(sAMAccountName=$safe))"
        $s.ClientTimeout = [TimeSpan]::FromSeconds(10)
        $s.ServerTimeLimit = [TimeSpan]::FromSeconds(10)
        $props = @("displayname", "title", "department")
        foreach ($p in $props) { [void]$s.PropertiesToLoad.Add($p) }
        $r = $s.FindOne()
        if ($r) {
          foreach ($p in $props) { if ($r.Properties[$p].Count) { $out[$p] = [string]$r.Properties[$p][0] } }
          if ($out["displayname"]) { $out.via = "ldap"; return $out }
          $out.errors += "ldap: the account has no display name"
        } else { $out.errors += "ldap: account not found" }
      } catch { $out.errors += ("ldap: " + $_.Exception.Message) }
      try {
        Add-Type -AssemblyName System.DirectoryServices.AccountManagement
        $u = [System.DirectoryServices.AccountManagement.UserPrincipal]::Current
        if ($u -and ([string]$u.DisplayName).Trim()) { $out["displayname"] = [string]$u.DisplayName; $out.via = "principal"; return $out }
        $out.errors += "principal: no display name"
      } catch { $out.errors += ("principal: " + $_.Exception.Message) }
      try {
        Add-Type -TypeDefinition 'using System; using System.Text; using System.Runtime.InteropServices; public static class HebetSecur { [DllImport("secur32.dll", CharSet = CharSet.Unicode)] public static extern bool GetUserNameEx(int f, StringBuilder n, ref uint size); }' -ErrorAction SilentlyContinue
        $size = [uint32]512
        $sb = New-Object System.Text.StringBuilder 512
        if ([HebetSecur]::GetUserNameEx(3, $sb, [ref]$size) -and $sb.ToString().Trim()) { $out["displayname"] = $sb.ToString(); $out.via = "windows"; return $out }
        $out.errors += ("windows: error " + [Runtime.InteropServices.Marshal]::GetLastWin32Error())
      } catch { $out.errors += ("windows: " + $_.Exception.Message) }
      return $out
    }).AddArgument([string]$script:me.user)
    $script:adLookup = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
  } catch {
    $script:adLookup = $null
    $script:nameCheck.directory = @("start: " + $_.Exception.Message)
  }
}

# Takes the domain's answer once it has arrived (called on each request). When
# the domain did not answer (no network yet, for example right after sign-in),
# it is asked again later.
function Update-FromDirectory {
  $job = $script:adLookup
  if (-not $job) {
    $tries = [int]$script:nameCheck.tries
    if ($script:nameCheck.state -eq "retry" -and (Get-Date) -ge $script:adNextTry -and $tries -le $retryMinutes.Count) { Start-DirectoryLookup }
    return
  }
  if (-not $job.Handle.IsCompleted) { return }
  $script:adLookup = $null
  try {
    $res = @($job.Ps.EndInvoke($job.Handle) | Where-Object { $_ })[0]
    $script:nameCheck.directory = @($res.errors)
    if ($res -and $res["displayname"]) {
      Set-DisplayName $script:me ([string]$res["displayname"]) "ad"
      if ($res["title"]) { $script:me.title = ([string]$res["title"]).Trim() }
      if ($res["department"]) { $script:me.department = ([string]$res["department"]).Trim() }
      $script:nameCheck.state = "ok:" + [string]$res.via
      $script:loginWritten = [DateTime]::MinValue   # write the full name at the next visit
    } else {
      $tries = [int]$script:nameCheck.tries
      if ($tries -le $retryMinutes.Count) {
        $script:nameCheck.state = "retry"
        $script:adNextTry = (Get-Date).AddMinutes($retryMinutes[[Math]::Min($tries, $retryMinutes.Count) - 1])
      } else { $script:nameCheck.state = "failed" }
      Write-Log ("name lookup: " + ($script:nameCheck.directory -join " | "))
    }
  } catch {
    $script:nameCheck.state = "retry"
    $script:adNextTry = (Get-Date).AddMinutes(3)
    Write-Log ("name lookup: " + $_.Exception.Message)
  } finally {
    try { $job.Ps.Dispose() } catch {}
  }
}

# Everything the admin needs to see why a computer shows the name it shows.
function Get-NameCheckJson {
  Update-FromDirectory
  $file = Get-ScriptStamp
  $out = [ordered]@{
    me = $script:me
    process = [ordered]@{ account = $myAccount; envUser = ($env:USERDOMAIN + "\" + $env:USERNAME); computer = $env:COMPUTERNAME; pid = $PID; started = $startedAt; upToDate = ($file -eq $myStamp) }
    signin = @($script:nameCheck.signin)
    last = $script:nameCheck.last
    directory = [ordered]@{ state = $script:nameCheck.state; tries = $script:nameCheck.tries; errors = @($script:nameCheck.directory); next = $(if ($script:nameCheck.state -eq "retry") { $script:adNextTry.ToString("s") } else { "" }) }
  }
  return (ConvertTo-Json -InputObject $out -Depth 5 -Compress)
}

Start-DirectoryLookup
$script:loginWritten = [DateTime]::MinValue
$script:loginRecord = $null

function Get-LoginFilePath {
  $key = ($script:me.account + "@" + $script:me.computer).ToLowerInvariant()
  $sha = [System.Security.Cryptography.SHA1]::Create()
  try { $hash = ([BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($key)))).Replace("-", "").Substring(0, 10).ToLowerInvariant() } finally { $sha.Dispose() }
  $safe = ($script:me.user + "-" + $script:me.computer) -replace '[^A-Za-z0-9._-]', '_'
  if ($safe.Length -gt 60) { $safe = $safe.Substring(0, 60) }
  return (Join-Path $loginsDir ($safe + "-" + $hash + ".json"))
}

# Notes that this account is using the Matrix now. $place: the screen it is on.
function Register-Visit([string]$place) {
  $now = Get-Date
  $nowText = $now.ToString("s")
  $place = Limit-Text $place 60
  $rec = $script:loginRecord
  $path = Get-LoginFilePath
  if (-not $rec) {
    if (Test-Path -LiteralPath $path) {
      try { $rec = [System.IO.File]::ReadAllText($path, $utf8) | ConvertFrom-Json } catch { $rec = $null }
    }
    if (-not $rec) { $rec = [pscustomobject]@{ first = $nowText; last = ""; visits = 0; sessions = @() } }
  }
  $newSession = $true
  $lastTime = [DateTime]::MinValue
  if ($rec.last -and [DateTime]::TryParse([string]$rec.last, [ref]$lastTime)) {
    $newSession = (($now - $lastTime).TotalMinutes -gt $sessionGapMinutes)
  }
  $sessions = @($rec.sessions | Where-Object { $_ })
  if ($newSession) {
    $sessions = @($sessions) + @([pscustomobject][ordered]@{ start = $nowText; end = $nowText; place = $place })
    if ($sessions.Count -gt $sessionKeep) { $sessions = @($sessions | Select-Object -Last $sessionKeep) }
    $visits = [int]$rec.visits + 1
  } else {
    $cur = $sessions[$sessions.Count - 1]
    $sessions[$sessions.Count - 1] = [pscustomobject][ordered]@{ start = [string]$cur.start; end = $nowText; place = $(if ($place) { $place } else { [string]$cur.place }) }
    $visits = [int]$rec.visits
  }
  $rec = [pscustomobject][ordered]@{
    account = $script:me.account
    user = $script:me.user
    personalNumber = $script:me.personalNumber
    domain = $script:me.domain
    computer = $script:me.computer
    name = $script:me.name
    full = $script:me.full
    unit = $script:me.unit
    title = $script:me.title
    department = $script:me.department
    source = $script:me.source
    first =$(if ($rec.first) { [string]$rec.first } else { $nowText })
    last = $nowText
    place = $(if ($place) { $place } else { [string]$rec.place })
    visits = $visits
    sessions = @($sessions)
  }
  $script:loginRecord = $rec
  # Within one login the file is refreshed at most once a minute.
  if ($newSession -or ($now - $script:loginWritten).TotalSeconds -ge 60) {
    try {
      if (-not (Test-Path -LiteralPath $loginsDir)) { New-Item -ItemType Directory -Path $loginsDir -Force | Out-Null }
      # A login note must not hold up the page. Two short tries, then the next visit.
      Write-FileSafely $path (ConvertTo-Json -InputObject $rec -Depth 5 -Compress) "" 2
      $script:loginWritten = $now
    } catch { Write-Log ("logins: " + $_.Exception.Message) }
  }
}

function Get-LoginsJson {
  $list = @()
  if (Test-Path -LiteralPath $loginsDir) {
    foreach ($f in @(Get-ChildItem -LiteralPath $loginsDir -Filter "*.json" -File)) {
      try {
        $r = [System.IO.File]::ReadAllText($f.FullName, $utf8) | ConvertFrom-Json
        if ($r -and $r.account) { $list += $r }
      } catch {}
    }
  }
  $list = @($list | Sort-Object { [string]$_.last } -Descending)
  # One login (or one session inside a row) must stay a JSON array for the admin page.
  $loginParts = New-Object System.Collections.Generic.List[string]
  foreach ($r in $list) {
    $sessions = @()
    if ($r.PSObject.Properties.Name -contains "sessions" -and $null -ne $r.sessions) {
      $sessions = @($r.sessions)
    }
    $copy = [ordered]@{}
    foreach ($p in $r.PSObject.Properties) {
      if ($p.Name -eq "sessions") { continue }
      $copy[$p.Name] = $p.Value
    }
    $one = ConvertTo-Json -InputObject $copy -Compress -Depth 5
    $loginParts.Add($one.Substring(0, $one.Length - 1) + ',"sessions":' + (ConvertTo-JsonArray $sessions -Depth 4) + '}')
  }
  $head = [ordered]@{ me = $script:me; now = (Get-Date).ToString("s"); gapMinutes = $sessionGapMinutes }
  $json = ConvertTo-Json -InputObject $head -Compress -Depth 5
  return ($json.Substring(0, $json.Length - 1) + ',"logins":[' + ($loginParts -join ",") + ']}')
}

# ---- Who may open which system -----------------------------------------------
# Matrix\data\permissions.json, set by the admin. A system with no rule (or mode "all")
# is open to everyone. A system in mode "only" is shown and opened only for the
# people on its list; everyone else does not see its card, and its pages and data
# are refused. An entry is whatever the admin typed, so a person can be added
# before they ever opened the Matrix:
#   a Windows user name     edenb
#   a full account          DOMAIN\edenb
#   a name                  עדן בן ארי   (as on the Windows sign-in screen, without the unit)
# The admin (admin mode in this browser) can always open every system.
# The file belongs to the client and never ships with an update.
$permissionsFile = Join-Path $stateDir "permissions.json"
$script:permCache = $null
$script:permStamp = [DateTime]::MinValue

function ConvertTo-PersonKey([string]$text) {
  return (($text -replace '\s+', ' ').Trim().Trim('"').Trim()).ToLowerInvariant()
}

# Returns a hashtable: system id -> @{ mode = "all"|"only"; users = @(...); changed; by }.
function Get-Permissions {
  $stamp = [DateTime]::MinValue
  if (Test-Path -LiteralPath $permissionsFile) { $stamp = (Get-Item -LiteralPath $permissionsFile).LastWriteTimeUtc }
  if ($script:permCache -and $stamp -eq $script:permStamp) { return $script:permCache }
  $rules = @{}
  if ($stamp -ne [DateTime]::MinValue) {
    try {
      $data = (Read-SharedText $permissionsFile) | ConvertFrom-Json
      if ($data -and $data.systems) {
        foreach ($p in $data.systems.PSObject.Properties) {
          if (-not (Test-SystemId $p.Name)) { continue }
          $mode = [string]$p.Value.mode
          if ($mode -ne "only") { $mode = "all" }
          $sideKind = [string]$p.Value.side.kind
          if ($sideKind -ne "link" -and $sideKind -ne "file") { $sideKind = "" }
          $rules[$p.Name] = @{
            mode = $mode
            users = @($p.Value.users | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() })
            managers = @($p.Value.managers | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() })
            sideKind = $sideKind
            sideUrl = $(if ($sideKind -eq "link") { [string]$p.Value.side.url } else { "" })
            changed = [string]$p.Value.changed
            by = [string]$p.Value.by
          }
        }
      }
    } catch {
      # A damaged file must not lock everyone out of a good copy, and it must not
      # open hidden systems. With no good copy, every system stays closed.
      Write-Log ("permissions: " + $_.Exception.Message)
      if ($script:permCache) { return $script:permCache }
      $script:permUnreadable = $true
      return @{}
    }
  }
  $script:permUnreadable = $false
  $script:permCache = $rules
  $script:permStamp = $stamp
  return $rules
}

# Every system id, used when the permissions file cannot be read.
function Get-KnownSystemIds {
  $ids = @()
  foreach ($m in @($script:modules)) { if ($m.SystemId) { $ids += ([string]$m.SystemId).ToLowerInvariant() } }
  if (Test-Path -LiteralPath $sideDir) {
    foreach ($dir in (Get-ChildItem -LiteralPath $sideDir -Directory)) {
      if ($dir.Name -match '^sys-[a-z0-9-]{4,60}$') { $ids += $dir.Name.ToLowerInvariant() }
    }
  }
  return $ids
}

# $forPage: the admin screen also gets the card picture's stamp (never written to the file).
function Get-PermissionsJson($rules, [switch]$forPage) {
  $out = [ordered]@{}
  foreach ($id in @($rules.Keys | Sort-Object)) {
    $r = $rules[$id]
    $entry = [ordered]@{ mode = $r.mode; users = @($r.users); managers = @($r.managers); changed = $r.changed; by = $r.by }
    if ($r.sideKind -eq "link" -and $r.sideUrl) { $entry["side"] = [ordered]@{ kind = "link"; url = $r.sideUrl } }
    elseif ($r.sideKind -eq "file") { $entry["side"] = [ordered]@{ kind = "file" } }
    if ($forPage -and $entry["side"]) {
      $stamp = Get-ManagerIconStamp $id
      if ($stamp) { $entry["side"]["icon"] = $stamp }
    }
    $out[$id] = $entry
  }
  return (ConvertTo-Json -InputObject ([ordered]@{ systems = $out }) -Depth 5 -Compress)
}

function Save-Permissions($rules) {
  Write-FileSafely $permissionsFile (Get-PermissionsJson $rules)
  $script:permCache = $null
}

# True when a list entry names this person: by account, user name or name.
function Test-PersonMatches([string]$entry, $who) {
  $e = ConvertTo-PersonKey $entry
  if (-not $e) { return $false }
  if ($e.Contains("\")) { return ($e -eq (ConvertTo-PersonKey ([string]$who.account))) }
  foreach ($v in @($who.user, $who.name, $who.full)) {
    if ($v -and $e -eq (ConvertTo-PersonKey ([string]$v))) { return $true }
  }
  return $false
}

# Ids of the systems the person working on this computer may not open.
function Get-BlockedSystems([System.Net.HttpListenerRequest]$req) {
  if (Test-AdminViewer $req) { return @() }
  Update-FromDirectory
  $rules = Get-Permissions
  if ($script:permUnreadable) { return @(Get-KnownSystemIds) }
  $blocked = @()
  foreach ($id in $rules.Keys) {
    $r = $rules[$id]
    if ($r.mode -ne "only") { continue }
    $ok = $false
    # A local manager of the system may always open it.
    foreach ($u in @($r.users) + @($r.managers)) { if (Test-PersonMatches $u $script:me) { $ok = $true; break } }
    if (-not $ok) { $blocked += $id.ToLowerInvariant() }
  }
  return $blocked
}

# ---- Local managers and the manager side ---------------------------------------
# A system can have local managers (same kind of entries as the permission list)
# and a "manager side": a link, or one HTML file saved in Matrix\data\manager-sides\<id>.html.
# Only its local managers (and the admin in admin mode) get the side: the home
# screen splits the card in two for them, and the file is served only to them.
$managerSidesDir = Join-Path $stateDir "manager-sides"
$managerSideMax = 30MB

function Get-ManagerSideFile([string]$id) { return (Join-Path $managerSidesDir ($id.ToLowerInvariant() + ".html")) }

# The picture on the "צד מנהל" card: Matrix\data\manager-sides\<id>-icon.<png|jpg|jpeg|gif|webp|svg>, or nothing.
$managerIconTypes = @(".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg")
function Get-ManagerSideIcon([string]$id) {
  if (-not (Test-Path -LiteralPath $managerSidesDir)) { return $null }
  foreach ($ext in $managerIconTypes) {
    $p = Join-Path $managerSidesDir ($id.ToLowerInvariant() + "-icon" + $ext)
    if (Test-Path -LiteralPath $p -PathType Leaf) { return (Get-Item -LiteralPath $p) }
  }
  return $null
}
function Remove-ManagerSideIcon([string]$id) {
  foreach ($ext in $managerIconTypes) {
    $p = Join-Path $managerSidesDir ($id.ToLowerInvariant() + "-icon" + $ext)
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
  }
}
# A version stamp for the picture's address, so a new picture is not hidden by the browser's copy.
function Get-ManagerIconStamp([string]$id) {
  $f = Get-ManagerSideIcon $id
  if (-not $f) { return "" }
  return [string]$f.LastWriteTimeUtc.Ticks
}

function Test-SystemManager([System.Net.HttpListenerRequest]$req, [string]$id) {
  if (Test-AdminViewer $req) { return $true }
  $rules = Get-Permissions
  $r = $rules[$id.ToLowerInvariant()]
  if (-not $r) { return $false }
  foreach ($u in @($r.managers)) { if (Test-PersonMatches $u $script:me) { return $true } }
  return $false
}

# The manager sides this person may open: a list of @{ id; kind; url }.
function Get-ManagedSides([System.Net.HttpListenerRequest]$req) {
  $list = New-Object System.Collections.Generic.List[object]
  $rules = Get-Permissions
  if ($script:permUnreadable) { return ,$list }
  foreach ($id in @($rules.Keys | Sort-Object)) {
    $r = $rules[$id]
    if ($r.sideKind -eq "link" -and -not $r.sideUrl) { continue }
    if ($r.sideKind -eq "file" -and -not (Test-Path -LiteralPath (Get-ManagerSideFile $id) -PathType Leaf)) { continue }
    if (-not $r.sideKind) { continue }
    if (-not (Test-SystemManager $req $id)) { continue }
    $item = [ordered]@{ id = $id.ToLowerInvariant(); kind = $r.sideKind }
    if ($r.sideKind -eq "link") { $item["url"] = $r.sideUrl }
    $stamp = Get-ManagerIconStamp $id
    if ($stamp) { $item["icon"] = $stamp }
    $list.Add($item)
  }
  return ,$list
}

# ---- Outlook mail to a system's local managers ---------------------------------
# Org addresses are built from the Windows account name:
#   ARMY\s5309913  ->  s5309913@army.idf.il
# The message is sent through Outlook on the computer that opened the request.
$script:orgMailDomain = "army.idf.il"

function Get-OrgMailFromAccount([string]$entry) {
  $text = ($entry -replace '\s+', ' ').Trim().Trim('"').Trim()
  if (-not $text) { return "" }
  if ($text -match '^[^@\s]+@[^@\s]+$') { return $text.ToLowerInvariant() }
  $sam = $text
  if ($text.Contains("\")) { $sam = ($text.Split("\")[-1]).Trim() }
  if ($sam -match '^[A-Za-z0-9._-]+$') { return ($sam.ToLowerInvariant() + "@" + $script:orgMailDomain) }
  return ""
}

# If the admin typed a Hebrew display name, try the login records for that person's
# Windows account, then build user@army.idf.il from it.
function Resolve-AccountFromLogins([string]$entry) {
  $want = ConvertTo-PersonKey $entry
  if (-not $want) { return "" }
  $nameOnly = $want
  if ($entry -match '^(.+?)\s+[-–—]\s+') { $nameOnly = (ConvertTo-PersonKey $Matches[1]) }
  if (-not (Test-Path -LiteralPath $loginsDir)) { return "" }
  foreach ($f in @(Get-ChildItem -LiteralPath $loginsDir -Filter "*.json" -File)) {
    try {
      $r = [System.IO.File]::ReadAllText($f.FullName, $utf8) | ConvertFrom-Json
      if (-not $r -or -not $r.account) { continue }
      $keys = @(
        (ConvertTo-PersonKey ([string]$r.account)),
        (ConvertTo-PersonKey ([string]$r.user)),
        (ConvertTo-PersonKey ([string]$r.name)),
        (ConvertTo-PersonKey ([string]$r.full))
      )
      $fullName = ([string]$r.full).Trim()
      if ($fullName -match '^(.+?)\s+[-–—]\s+') { $keys += (ConvertTo-PersonKey $Matches[1]) }
      foreach ($k in $keys) {
        if ($k -and ($k -eq $want -or $k -eq $nameOnly)) { return [string]$r.account }
      }
    } catch {}
  }
  return ""
}

# Turns one permissions entry (account, DOMAIN\user, email, or display name) into an address.
function Resolve-PersonMail([string]$entry) {
  $mail = Get-OrgMailFromAccount $entry
  if ($mail) { return $mail }
  $account = Resolve-AccountFromLogins $entry
  if ($account) { return (Get-OrgMailFromAccount $account) }
  return ""
}

function Get-SystemManagerMails([string]$systemId) {
  $rules = Get-Permissions
  $r = $rules[$systemId.ToLowerInvariant()]
  $seen = @{}
  $mails = New-Object System.Collections.Generic.List[string]
  $missing = New-Object System.Collections.Generic.List[string]
  if (-not $r) { return @{ mails = @(); missing = @() } }
  foreach ($entry in @($r.managers)) {
    $mail = Resolve-PersonMail ([string]$entry)
    if (-not $mail) { if ($entry) { $missing.Add([string]$entry) }; continue }
    $key = $mail.ToLowerInvariant()
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = 1
    $mails.Add($mail)
  }
  return @{ mails = @($mails); missing = @($missing) }
}

# Sends through Outlook on an STA thread (Outlook's COM object requires it).
function Send-OutlookMail([string[]]$to, [string]$subject, [string]$body, [string]$html) {
  if (-not $to -or $to.Count -eq 0) { return @{ ok = $false; error = "no-recipients" } }
  $rs = $null
  $ps = $null
  try {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = [System.Threading.ApartmentState]::STA
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
      param([string[]]$to, [string]$subject, [string]$body, [string]$html)
      $outlook = $null
      $created = $false
      $mail = $null
      try {
        try { $outlook = [Runtime.InteropServices.Marshal]::GetActiveObject("Outlook.Application") } catch {}
        if (-not $outlook) {
          $outlook = New-Object -ComObject Outlook.Application
          $created = $true
        }
        $mail = $outlook.CreateItem(0)
        $mail.To = ($to -join "; ")
        $mail.Subject = [string]$subject
        if ($html) {
          $mail.HTMLBody = [string]$html
        } else {
          $mail.Body = [string]$body
        }
        $mail.Send()
        return @{ ok = $true }
      } catch {
        return @{ ok = $false; error = [string]$_.Exception.Message }
      } finally {
        if ($mail) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($mail) } catch {} }
        if ($created -and $outlook) {
          try { $outlook.Quit() } catch {}
          try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($outlook) } catch {}
        }
      }
    }).AddArgument([string[]]$to).AddArgument([string]$subject).AddArgument([string]$body).AddArgument([string]$html)
    $res = @($ps.Invoke() | Where-Object { $_ })[0]
    if ($ps.HadErrors) {
      $err = (@($ps.Streams.Error | ForEach-Object { [string]$_ }) -join " | ")
      if (-not $res) { return @{ ok = $false; error = $(if ($err) { $err } else { "outlook-failed" }) } }
    }
    if (-not $res) { return @{ ok = $false; error = "outlook-failed" } }
    return $res
  } catch {
    return @{ ok = $false; error = [string]$_.Exception.Message }
  } finally {
    if ($ps) { try { $ps.Dispose() } catch {} }
    if ($rs) { try { $rs.Dispose() } catch {} }
  }
}

function Get-RequestNotifyName($payload) {
  $first = ([string]$payload.first).Trim()
  if ($first) { return $first }
  $name = ([string]$payload.name).Trim()
  if ($name -match '^(.+?)\s+[-–—]\s+') { $name = $Matches[1].Trim() }
  if ($name) { return ($name -split '\s+')[0] }
  $account = ([string]$payload.account).Trim()
  if ($account.Contains("\")) { $account = ($account.Split("\")[-1]).Trim() }
  return $account
}

function Get-RequestNotifyTopic($payload) {
  $topic = ([string]$payload.topic).Trim()
  if ($topic) { return $topic }
  return ([string]$payload.domain).Trim()
}

function Format-MailLinkHtml([string]$url, [string]$label) {
  if (-not $url) { return "" }
  $href = [System.Net.WebUtility]::HtmlEncode($url)
  $text = [System.Net.WebUtility]::HtmlEncode($(if ($label) { $label } else { $url }))
  return "<p style=`"margin:16px 0 0`"><a href=`"$href`">$text</a></p>"
}

function Build-RequesterNotifyText($payload) {
  $who = Get-RequestNotifyName $payload
  $topic = Get-RequestNotifyTopic $payload
  $link = ([string]$payload.link).Trim()
  $lines = @(
    ("שלום " + $who + ",")
    ""
    ("פתחת בקשה חדשה בנושא " + $topic)
    ""
    "תוכן הבקשה:"
    [string]$payload.text
  )
  if ($link) { $lines += @("", "קישור לבקשה:", $link) }
  $lines += @("", "בברכה,", "יום נעים")
  return ($lines -join "`r`n")
}

function Build-RequesterNotifyHtml($payload) {
  $enc = { param([string]$t) return [System.Net.WebUtility]::HtmlEncode([string]$t) }
  $who = & $enc (Get-RequestNotifyName $payload)
  $topic = & $enc (Get-RequestNotifyTopic $payload)
  $text = ((& $enc ([string]$payload.text)) -replace "`r?`n", "<br>")
  $linkHtml = Format-MailLinkHtml ([string]$payload.link) "קישור לבקשה"
  return @"
<div dir="rtl" style="font-family:'Segoe UI',Arial,sans-serif;font-size:14px;color:#111;line-height:1.6">
  <p style="margin:0 0 12px">שלום $who,</p>
  <p style="margin:0 0 12px">פתחת בקשה חדשה בנושא <b>$topic</b></p>
  <p style="margin:0 0 4px">תוכן הבקשה:</p>
  <p style="margin:0;white-space:pre-wrap">$text</p>
  $linkHtml
  <p style="margin:20px 0 0">בברכה,<br>יום נעים</p>
</div>
"@
}

function Build-ManagerNotifyText($payload) {
  $who = $(if (([string]$payload.name).Trim()) { ([string]$payload.name).Trim() } else { ([string]$payload.account).Trim() })
  if ($who -match '^(.+?)\s+[-–—]\s+') { $who = $Matches[1].Trim() }
  $topic = Get-RequestNotifyTopic $payload
  $link = ([string]$payload.managerLink).Trim()
  if (-not $link) { $link = ([string]$payload.link).Trim() }
  $lines = @(
    "שלום,"
    ""
    ("נפתחה בקשה חדשה מאת " + $who + " בנושא " + $topic)
    ""
    "תוכן הבקשה:"
    [string]$payload.text
  )
  if ($link) { $lines += @("", "קישור לבקשה:", $link) }
  $lines += @("", "בברכה,", "יום נעים")
  return ($lines -join "`r`n")
}

function Build-ManagerNotifyHtml($payload) {
  $enc = { param([string]$t) return [System.Net.WebUtility]::HtmlEncode([string]$t) }
  $whoRaw = $(if (([string]$payload.name).Trim()) { ([string]$payload.name).Trim() } else { ([string]$payload.account).Trim() })
  if ($whoRaw -match '^(.+?)\s+[-–—]\s+') { $whoRaw = $Matches[1].Trim() }
  $who = & $enc $whoRaw
  $topic = & $enc (Get-RequestNotifyTopic $payload)
  $text = ((& $enc ([string]$payload.text)) -replace "`r?`n", "<br>")
  $link = ([string]$payload.managerLink).Trim()
  if (-not $link) { $link = ([string]$payload.link).Trim() }
  $linkHtml = Format-MailLinkHtml $link "קישור לבקשה"
  return @"
<div dir="rtl" style="font-family:'Segoe UI',Arial,sans-serif;font-size:14px;color:#111;line-height:1.6">
  <p style="margin:0 0 12px">שלום,</p>
  <p style="margin:0 0 12px">נפתחה בקשה חדשה מאת <b>$who</b> בנושא <b>$topic</b></p>
  <p style="margin:0 0 4px">תוכן הבקשה:</p>
  <p style="margin:0;white-space:pre-wrap">$text</p>
  $linkHtml
  <p style="margin:20px 0 0">בברכה,<br>יום נעים</p>
</div>
"@
}

# POST /api/notify-managers
# { system, number?, name?, first?, account?, email?, domain?, office?, topic?, text?, link?, managerLink? }
# Emails the requester (confirmation) and the system's local managers (notice).
function Invoke-NotifyManagersApi([System.Net.HttpListenerRequest]$req) {
  if ($req.HttpMethod -ne "POST") { return $null }
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
  $body = Read-JsonBody $req
  if (-not $body) { return @{ Status = 400; Text = "invalid" } }
  $systemId = ([string]$body.system).Trim().ToLowerInvariant()
  if (-not (Test-SystemId $systemId)) { return @{ Status = 400; Text = "bad-system" } }
  # Only someone allowed to open the system may trigger a notice for it.
  if (@(Get-BlockedSystems $req) -contains $systemId -and -not (Test-AdminViewer $req)) {
    return @{ Status = 403; Text = "forbidden" }
  }

  $topic = Get-RequestNotifyTopic $body
  $n = ([string]$body.number).Trim()
  $subjectBase = "בקשה חדשה" + $(if ($topic) { " בנושא $topic" } else { "" }) + $(if ($n) { " #$n" } else { "" })
  if ($subjectBase.Length -gt 200) { $subjectBase = $subjectBase.Substring(0, 200) }

  $sent = 0
  $errors = New-Object System.Collections.Generic.List[string]
  $toRequester = ""
  $toManagers = @()

  # Confirmation to whoever opened the request.
  $requesterMail = ([string]$body.email).Trim()
  if ($requesterMail -notmatch '^[^@\s]+@[^@\s]+$') {
    $requesterMail = Resolve-PersonMail ($(if ([string]$body.account) { [string]$body.account } else { [string]$script:me.account }))
  } else {
    $requesterMail = $requesterMail.ToLowerInvariant()
  }
  if ($requesterMail) {
    $sendMe = Send-OutlookMail -to @($requesterMail) -subject $subjectBase `
      -body (Build-RequesterNotifyText $body) -html (Build-RequesterNotifyHtml $body)
    if ($sendMe.ok) {
      $sent++
      $toRequester = $requesterMail
    } else {
      $errors.Add("requester: " + [string]$sendMe.error)
      Write-Log ("notify-managers: requester outlook " + [string]$sendMe.error)
    }
  } else {
    $errors.Add("requester: no-address")
  }

  # Notice to the system's local managers.
  $resolved = Get-SystemManagerMails $systemId
  $mails = @($resolved.mails | Where-Object { $_ -and $_.ToLowerInvariant() -ne $toRequester })
  if ($mails.Count -gt 0) {
    $mgrSubject = "נפתחה " + $subjectBase
    if ($mgrSubject.Length -gt 200) { $mgrSubject = $mgrSubject.Substring(0, 200) }
    $sendMgr = Send-OutlookMail -to $mails -subject $mgrSubject `
      -body (Build-ManagerNotifyText $body) -html (Build-ManagerNotifyHtml $body)
    if ($sendMgr.ok) {
      $sent += $mails.Count
      $toManagers = @($mails)
    } else {
      $errors.Add("managers: " + [string]$sendMgr.error)
      Write-Log ("notify-managers: managers outlook " + [string]$sendMgr.error)
    }
  } elseif ($resolved.missing.Count) {
    Write-Log ("notify-managers: " + $systemId + " no manager addresses (missing: " + ($resolved.missing -join ", ") + ")")
  }

  $ok = ($sent -gt 0)
  Write-Log ("notify-managers: " + $systemId + " sent " + $sent + $(if ($toRequester) { " requester " + $toRequester } else { "" }) + $(if ($toManagers.Count) { " managers " + ($toManagers -join ", ") } else { "" }))
  return @{
    Status = 200
    Text = (ConvertTo-Json -InputObject ([ordered]@{
      ok = $ok
      sent = $sent
      requester = $toRequester
      managers = @($toManagers)
      missing = @($resolved.missing)
      errors = @($errors)
    }) -Compress)
  }
}

# GET: the card picture, for the system's local managers only. PUT / DELETE: admin.
function Invoke-ManagerIconApi([System.Net.HttpListenerRequest]$req, [System.Net.HttpListenerResponse]$res, [string]$id) {
  $method = $req.HttpMethod
  if ($method -eq "GET" -or $method -eq "HEAD") {
    Update-FromDirectory
    if (-not (Test-SystemManager $req $id)) { Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"; return }
    $f = Get-ManagerSideIcon $id
    if (-not $f) { Send-Text $res 404 "text/plain; charset=utf-8" "missing"; return }
    $type = Get-ContentType $f.FullName
    # An SVG must not run scripts when opened by itself.
    if ($f.Extension -ieq ".svg") { $res.Headers["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; sandbox" }
    Send-Bytes $res 200 $type ([System.IO.File]::ReadAllBytes($f.FullName))
    return
  }
  if (-not (Test-AdminRequest $req)) { Send-Text $res 401 "text/plain; charset=utf-8" "admin-required"; return }
  if (-not (Test-OwnPage $req)) { Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"; return }
  if ($method -eq "PUT") {
    $name = Get-HeaderText $req "X-File-Name"
    $ext = [System.IO.Path]::GetExtension($name).ToLowerInvariant()
    if ($managerIconTypes -notcontains $ext) { Send-Text $res 400 "text/plain; charset=utf-8" "bad-type"; return }
    $bytes = $null
    try { $bytes = Read-RequestBytes $req 5MB } catch { Send-Text $res 413 "text/plain; charset=utf-8" "too-large"; return }
    if (-not $bytes -or $bytes.Length -eq 0) { Send-Text $res 400 "text/plain; charset=utf-8" "empty-file"; return }
    if (-not (Test-Path -LiteralPath $managerSidesDir)) { New-Item -ItemType Directory -Path $managerSidesDir -Force | Out-Null }
    Remove-ManagerSideIcon $id
    $dest = Join-Path $managerSidesDir ($id.ToLowerInvariant() + "-icon" + $ext)
    [System.IO.File]::WriteAllBytes($dest + ".tmp", $bytes)
    Move-Item -LiteralPath ($dest + ".tmp") -Destination $dest -Force
    Write-Log ("manager side: " + $id + " icon (" + $bytes.Length + " bytes)")
    Send-Bytes $res 204 "" $null
    return
  }
  if ($method -eq "DELETE") {
    Remove-ManagerSideIcon $id
    Write-Log ("manager side: " + $id + " icon removed")
    Send-Bytes $res 204 "" $null
    return
  }
  Send-Text $res 405 "text/plain; charset=utf-8" "method"
}

function Invoke-ManagerSideApi([System.Net.HttpListenerRequest]$req, [System.Net.HttpListenerResponse]$res, [string]$rest) {
  $m = [regex]::Match($rest, '^/([a-z0-9-]+)(/icon)?$')
  if (-not $m.Success -or -not (Test-SystemId $m.Groups[1].Value)) { Send-Text $res 404 "text/plain; charset=utf-8" "missing"; return }
  $id = $m.Groups[1].Value
  $file = Get-ManagerSideFile $id
  $method = $req.HttpMethod
  if ($m.Groups[2].Success) { Invoke-ManagerIconApi $req $res $id; return }
  if ($method -eq "GET" -or $method -eq "HEAD") {
    Update-FromDirectory
    $r = (Get-Permissions)[$id]
    if (-not (Test-SystemManager $req $id)) { Send-Text $res 403 "text/html; charset=utf-8" (Get-NoAccessPage "צד המנהל"); return }
    if (-not $r -or $r.sideKind -ne "file" -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { Send-Text $res 404 "text/plain; charset=utf-8" "missing"; return }
    $bytes = [System.IO.File]::ReadAllBytes($file)
    Send-Bytes $res 200 "text/html; charset=utf-8" $bytes
    return
  }
  if (-not (Test-AdminRequest $req)) { Send-Text $res 401 "text/plain; charset=utf-8" "admin-required"; return }
  if (-not (Test-OwnPage $req)) { Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"; return }
  if ($method -eq "PUT") {
    $bytes = $null
    try { $bytes = Read-RequestBytes $req $managerSideMax } catch { Send-Text $res 413 "text/plain; charset=utf-8" "too-large"; return }
    if (-not $bytes -or $bytes.Length -eq 0) { Send-Text $res 400 "text/plain; charset=utf-8" "empty-file"; return }
    if (-not (Test-Path -LiteralPath $managerSidesDir)) { New-Item -ItemType Directory -Path $managerSidesDir -Force | Out-Null }
    $tmp = $file + ".tmp"
    [System.IO.File]::WriteAllBytes($tmp, $bytes)
    Move-Item -LiteralPath $tmp -Destination $file -Force
    Write-Log ("manager side: " + $id + " file (" + $bytes.Length + " bytes)")
    Send-Bytes $res 204 "" $null
    return
  }
  if ($method -eq "DELETE") {
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    Write-Log ("manager side: " + $id + " file removed")
    Send-Bytes $res 204 "" $null
    return
  }
  Send-Text $res 405 "text/plain; charset=utf-8" "method"
}

function Test-SystemBlocked([System.Net.HttpListenerRequest]$req, [string]$id) {
  return (@(Get-BlockedSystems $req) -contains $id.ToLowerInvariant())
}

# The page shown instead of a system this person may not open.
# A direct link to the system's file never runs the system: this screen says why
# and sends them to the Matrix home. The address is absolute so it still works
# from systems\<id>\files\.
function Get-NoAccessPage([string]$title) {
  $t = [System.Net.WebUtility]::HtmlEncode($title)
  $who = [System.Net.WebUtility]::HtmlEncode([string]$script:me.name)
  return @"
<!DOCTYPE html><html lang="he" dir="rtl"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>אין הרשאה · מטריקס</title>
<meta http-equiv="refresh" content="3;url=/portal.html">
<style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#07111f;font-family:"Segoe UI",Arial,sans-serif;color:#fff;text-align:center}
.box{max-width:24rem;margin:24px;padding:28px}h1{margin:0 0 10px;font-size:1.7rem}p{margin:0;color:rgba(255,255,255,.8);line-height:1.5}</style></head>
<body><div class="box"><h1>אין לך הרשאות. דבר עם המנהל.</h1><p>הכניסה ל$t חסומה. נכנסת בתור $who. חוזרים למטריקס.</p></div>
<script>setTimeout(function(){location.replace("/portal.html");},2800);</script></body></html>
"@
}

function Invoke-PermissionsApi([System.Net.HttpListenerRequest]$req, [string]$rest) {
  $method = $req.HttpMethod
  if (-not (Test-AdminRequest $req)) { return @{ Status = 401; Text = "admin-required" } }
  if ($rest -eq "" -and $method -eq "GET") { return @{ Status = 200; Text = (Get-PermissionsJson (Get-Permissions) -forPage) } }
  if (-not (Test-OwnPage $req)) { return @{ Status = 403; Text = "forbidden" } }
  $m = [regex]::Match($rest, '^/([a-z0-9-]+)$')
  if (-not $m.Success -or -not (Test-SystemId $m.Groups[1].Value) -or $method -ne "PUT") { return $null }
  $id = $m.Groups[1].Value
  $body = Read-JsonBody $req
  if (-not $body) { return @{ Status = 400; Text = "invalid" } }
  $mode = [string]$body.mode
  if ($mode -ne "only" -and $mode -ne "all") { return @{ Status = 400; Text = "invalid" } }
  function Get-CleanList($items) {
    $out = @()
    $seen = @{}
    foreach ($u in @($items | Select-Object -First 500)) {
      $text = ([string]$u -replace '\s+', ' ').Trim().Trim('"').Trim()
      if (-not $text) { continue }
      if ($text.Length -gt 150) { return $null }
      $key = ConvertTo-PersonKey $text
      if ($seen.ContainsKey($key)) { continue }
      $seen[$key] = 1
      $out += $text
    }
    return ,$out
  }
  $users = Get-CleanList $body.users
  if ($null -eq $users) { return @{ Status = 400; Text = "too-long" } }
  # Fresh from the file: another admin computer may have changed other systems meanwhile.
  $script:permCache = $null
  $rules = Get-Permissions
  $old = $rules[$id]
  # A page that does not send managers / side keeps what is saved.
  $managers = @()
  if ($body.PSObject.Properties["managers"]) {
    $managers = Get-CleanList $body.managers
    if ($null -eq $managers) { return @{ Status = 400; Text = "too-long" } }
  } elseif ($old) { $managers = @($old.managers) }
  $sideKind = ""; $sideUrl = ""
  if ($body.PSObject.Properties["side"]) {
    if ($body.side) {
      $sideKind = [string]$body.side.kind
      if ($sideKind -eq "link") {
        $sideUrl = ([string]$body.side.url).Trim()
        if ($sideUrl.Length -gt 2000 -or $sideUrl -notmatch '^https?://\S+$') { return @{ Status = 400; Text = "bad-url" } }
      } elseif ($sideKind -ne "file") { $sideKind = "" }
    }
  } elseif ($old) { $sideKind = [string]$old.sideKind; $sideUrl = [string]$old.sideUrl }
  if ($mode -eq "all" -and $users.Count -eq 0 -and $managers.Count -eq 0 -and -not $sideKind) { $rules.Remove($id) }
  else { $rules[$id] = @{ mode = $mode; users = @($users); managers = @($managers); sideKind = $sideKind; sideUrl = $sideUrl; changed = (Get-Date).ToString("s"); by = [string]$script:me.account } }
  Save-Permissions $rules
  # The side's file goes with the side: switching to a link or to none removes it.
  if ($sideKind -ne "file") {
    $sideFile = Get-ManagerSideFile $id
    if (Test-Path -LiteralPath $sideFile) { Remove-Item -LiteralPath $sideFile -Force -ErrorAction SilentlyContinue }
  }
  # No manager side, no card picture.
  if (-not $sideKind) { Remove-ManagerSideIcon $id }
  Write-Log ("permissions: " + $id + " " + $mode + " (" + $users.Count + ") managers " + $managers.Count + " side " + $sideKind)
  return @{ Status = 200; Text = (Get-PermissionsJson (Get-Permissions) -forPage) }
}

# Built-in systems plug in here. Tekken's module registers its page and /api/data;
# without the Tekken folder the Matrix simply runs without that system.
$tekkenModule = Join-Path $tekkenDir "server\tekken-module.ps1"
if (Test-Path -LiteralPath $tekkenModule -PathType Leaf) {
  try { . $tekkenModule } catch { Write-Log ("tekken module not loaded: " + $_.Exception.Message) }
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

      # The Windows account working on this computer, for the name in the top bars.
      # Each call also notes the visit in Matrix\data\logins.
      if ($path -eq "/api/whoami" -and $req.HttpMethod -eq "GET") {
        Update-FromDirectory
        if (Test-OwnPage $req) {
          # Read from the raw address as UTF-8 (QueryString decodes Hebrew wrongly).
          $place = ""
          $pm = [regex]::Match([string]$req.Url.Query, '[?&]place=([^&]*)')
          if ($pm.Success) { try { $place = [System.Uri]::UnescapeDataString($pm.Groups[1].Value.Replace("+", " ")) } catch {} }
          try { Register-Visit $place } catch { Write-Log ("logins: " + $_.Exception.Message) }
        }
        Send-Text $res 200 "application/json; charset=utf-8" (ConvertTo-Json -InputObject $script:me -Compress)
        continue
      }

      # The same identity, for the pages of every system (matrix-identity.js). It
      # does not note a visit; the page asks /api/whoami?place=... once for that.
      if ($path -eq "/api/me" -and $req.HttpMethod -eq "GET") {
        Update-FromDirectory
        Send-Text $res 200 "application/json; charset=utf-8" (ConvertTo-Json -InputObject $script:me -Compress)
        continue
      }

      # How this computer worked out who is signed in. Admin only.
      if ($path -eq "/api/whoami/check" -and $req.HttpMethod -eq "GET") {
        if (-not (Test-AdminRequest $req)) { Send-Text $res 401 "text/plain; charset=utf-8" "admin-required"; continue }
        try { Send-Text $res 200 "application/json; charset=utf-8" (Get-NameCheckJson) }
        catch {
          Write-Log ("name check: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      # Everyone who opened the Matrix from this folder. Admin only.
      if ($path -eq "/api/logins" -and $req.HttpMethod -eq "GET") {
        if (-not (Test-AdminRequest $req)) { Send-Text $res 401 "text/plain; charset=utf-8" "admin-required"; continue }
        Update-FromDirectory
        try { Send-Text $res 200 "application/json; charset=utf-8" (Get-LoginsJson) }
        catch {
          Write-Log ("logins: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      # Which systems are hidden from the person on this computer (empty for the admin).
      if ($path -eq "/api/access" -and $req.HttpMethod -eq "GET") {
        try {
          # A one-item list must stay a JSON array. ConvertTo-Json would unwrap it,
          # and the page would then treat this person as allowed.
          $ids = New-Object System.Collections.Generic.List[string]
          foreach ($item in @(Get-BlockedSystems $req)) { if ($item) { $ids.Add((ConvertTo-Json -InputObject ([string]$item) -Compress)) } }
          $adminJson = $(if (Test-AdminViewer $req) { "true" } else { "false" })
          # The manager sides this person may open (always a JSON array, as above).
          $sides = New-Object System.Collections.Generic.List[string]
          foreach ($item in (Get-ManagedSides $req)) { $sides.Add((ConvertTo-Json -InputObject $item -Compress)) }
          Send-Text $res 200 "application/json; charset=utf-8" ("{`"blocked`":[" + ($ids -join ",") + "],`"admin`":" + $adminJson + ",`"manage`":[" + ($sides -join ",") + "]}")
        } catch {
          Write-Log ("access: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      if ($path -eq "/api/permissions" -or $path.StartsWith("/api/permissions/")) {
        try {
          $result = Invoke-PermissionsApi $req $path.Substring(16)
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          Write-Log ("permissions: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      # Notify a system's local managers by Outlook (e.g. a new logistical request).
      if ($path -eq "/api/notify-managers" -and $req.HttpMethod -eq "POST") {
        try {
          $result = Invoke-NotifyManagersApi $req
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
        } catch {
          Write-Log ("notify-managers: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      if ($path.StartsWith("/api/manager-side/")) {
        try { Invoke-ManagerSideApi $req $res $path.Substring(17) }
        catch {
          Write-Log ("manager side: " + $_.Exception.Message)
          try { Send-Text $res 500 "text/plain; charset=utf-8" "failed" } catch {}
        }
        continue
      }

      if ($path.StartsWith("/api/admin/")) {
        try {
          $result = Invoke-AdminApi $req $path.Substring(11)
          if ($result -and $result.Cookie) { $res.Headers.Add("Set-Cookie", [string]$result.Cookie) }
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

      if ($path -eq "/api/app-location" -or $path.StartsWith("/api/app-location/")) {
        try {
          $result = Invoke-AppLocationApi $req $path.Substring(17)
          if (-not $result) { Send-Text $res 404 "text/plain; charset=utf-8" "missing" }
          elseif ($result.Status -eq 200) { Send-Text $res 200 "application/json; charset=utf-8" $result.Text }
          else { Send-Text $res $result.Status "text/plain; charset=utf-8" $result.Text }
          # The reply is out; now let go of the port so the right copy can take it.
          if ($result -and $result.Stop) { $stopRequested = $true }
        } catch {
          Write-Log ("app-location: " + $_.Exception.Message)
          $script:handOff = $null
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
        if (Test-SystemBlocked $req $storageMatch.Groups[1].Value) {
          Send-Text $res 403 "application/json; charset=utf-8" '{"reason":"no-access"}'
          continue
        }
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
            Send-Text $res 200 "application/json; charset=utf-8" (Get-SystemsJson (Get-BlockedSystems $req))
            continue
          }
          if ($path -eq "/api/systems/order" -and $req.HttpMethod -eq "GET") {
            Send-Text $res 200 "application/json; charset=utf-8" (Get-SystemOrderJson)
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
          if ($path -eq "/api/systems/order" -and $req.HttpMethod -eq "PUT") {
            $result = Set-SystemOrder $req
          } elseif ($path -eq "/api/systems" -and $req.HttpMethod -eq "POST") {
            $result = Add-System $req
          } else {
            $m = [regex]::Match($path, '^/api/systems/([^/]+)(/(icon|version))?$')
            if ($m.Success -and (Test-SystemId $m.Groups[1].Value)) {
              $sid = $m.Groups[1].Value
              $sub = $m.Groups[3].Value
              if ($sub -eq "icon" -and $req.HttpMethod -eq "PUT") { $result = Set-SystemIcon $req $sid }
              elseif ($sub -eq "icon" -and $req.HttpMethod -eq "DELETE") { $result = Reset-SystemIcon $sid }
              elseif ($sub -eq "version" -and $req.HttpMethod -eq "GET") { $result = Get-SystemVersionInfo $sid }
              elseif ($sub -eq "version" -and $req.HttpMethod -eq "POST") { $result = Update-SystemVersion $req $sid }
              elseif (-not $sub -and $req.HttpMethod -eq "PUT") { $result = Update-System $req $sid }
              elseif (-not $sub -and $req.HttpMethod -eq "DELETE") { $result = Remove-System $sid }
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

      # The API addresses of the built-in systems (for Tekken: /api/data) belong to
      # their modules. A module answers "" when the request is not its own.
      $moduleResult = ""
      foreach ($mod in @($script:modules)) {
        if (-not $mod.Handler) { continue }
        $answer = @(& $mod.Handler $ctx $req $res $path)
        if ($answer.Count -gt 0) { $moduleResult = [string]$answer[$answer.Count - 1] }
        if ($moduleResult) { break }
      }
      if ($moduleResult -eq "queued") { $ctx = $null; continue }
      if ($moduleResult) { continue }

      if ($req.HttpMethod -ne "GET" -and $req.HttpMethod -ne "HEAD") {
        Send-Text $res 405 "text/plain; charset=utf-8" "method"
        continue
      }

      $rel = $path.TrimStart("/")
      # The root opens the systems home screen; each system has its own page.
      if (-not $rel) { $rel = "portal.html" }
      $rel = $rel.Replace("/", "\")
      if ($rel.Contains("..")) {
        Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"
        continue
      }
      # Addresses are mapped onto the Matrix, Tekken and Side-Systems folders.
      # Data files are read only through the API, never as plain files.
      $resolved = Resolve-StaticPath $rel
      if ($resolved.Status -ne 200) {
        Send-Text $res $resolved.Status "text/plain; charset=utf-8" $(if ($resolved.Status -eq 403) { "forbidden" } else { "missing" })
        continue
      }
      $relLower = $rel.ToLowerInvariant()
      $full = [System.IO.Path]::GetFullPath($resolved.Full)
      if (-not $full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        Send-Text $res 403 "text/plain; charset=utf-8" "forbidden"
        continue
      }
      # Systems hidden from this person: their pages are not served.
      $blockedTitle = ""
      if ($resolved.SystemId -and (Test-SystemBlocked $req $resolved.SystemId)) {
        $blockedTitle = $(if ($resolved.SystemId -eq "builtin-tekken") { "תקן מצבה זרועי" } else { "מערכת הזו" })
      }
      if ($blockedTitle) {
        Send-Text $res 403 "text/html; charset=utf-8" (Get-NoAccessPage $blockedTitle)
        continue
      }      $type = Get-ContentType $full
      if (-not $type) {
        Send-Text $res 404 "text/plain; charset=utf-8" "missing"
        continue
      }
      $method = $req.HttpMethod
      $match = [string]$req.Headers["If-None-Match"]
      # Pages of an added system get their saved data and matrix-storage.js first.
      $systemPage = [regex]::Match($rel, '^systems\\(sys-[A-Za-z0-9-]{4,60})\\files\\.+\.html?$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
      if ($systemPage.Success -and $method -eq "GET") {
        $page = $null
        $pageFailed = $false
        try { $page = Get-SystemPageBytes $full $systemPage.Groups[1].Value.ToLowerInvariant() } catch { $pageFailed = $true }
        if ($pageFailed) {
          Send-Text $res 500 "text/plain; charset=utf-8" "failed"
          continue
        }
        if (-not $page) {
          Send-Text $res 404 "text/plain; charset=utf-8" "missing"
          continue
        }
        [HebetFast]::QueueBytes($ctx, $page.Bytes, $type, $page.Etag, "no-cache", $method, $match)
        $ctx = $null
        continue
      }
      [HebetFast]::QueueFile($ctx, $full, $type, (Get-StaticCacheControl $full), $method, $match, $false)
      $ctx = $null
    } catch {
      try { Write-Log $_.Exception.Message } catch {}
      try { if ($ctx) { $ctx.Response.Abort() } } catch {}
    }
  }
} finally {
  if ($listener -and $listener.IsListening) { $listener.Stop() }
  if ($listener) { $listener.Close() }
}

# The loading screen asked to move to the right copy of the Matrix (or to restart
# this one after an update). The port is free now.
if ($script:handOff -and $script:handOff.Root) { Start-HandOff ([string]$script:handOff.Root) ([string]$script:handOff.Script) }
