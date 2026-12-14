# Code Hunter helper
# Serves the site at http://localhost:8765 and types found codes into Roblox.
# Only this computer can reach it, and only the page it served (secret token).

$port = 8765
$openWait = 300   # ms to wait after clicking the "Codes" button, for the window to open (raise if it misses)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$htmlPath = Join-Path $here 'code-watcher.html'
$token = [guid]::NewGuid().ToString('N')

Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Threading;
using System.Runtime.InteropServices;
public static class Mouse {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  public struct POINT { public int X; public int Y; }
  public struct RECT { public int L; public int T; public int R; public int B; }
  [StructLayout(LayoutKind.Sequential)] public struct MONINFO { public int Size; public RECT Mon; public RECT Work; public uint Flags; }
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int s);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
  [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONINFO mi);
  // [window L,T,R,B, monitor L,T,R,B] of a window (what screen sharing sees)
  public static int[] Rects(IntPtr h) {
    RECT w;
    if (DwmGetWindowAttribute(h, 9, out w, Marshal.SizeOf(typeof(RECT))) != 0) GetWindowRect(h, out w);
    MONINFO mi = new MONINFO(); mi.Size = Marshal.SizeOf(typeof(MONINFO));
    GetMonitorInfo(MonitorFromWindow(h, 2), ref mi);
    return new int[] { w.L, w.T, w.R, w.B, mi.Mon.L, mi.Mon.T, mi.Mon.R, mi.Mon.B };
  }
  public static void Click(int x, int y) {
    SetCursorPos(x, y); Thread.Sleep(16);
    mouse_event(1, 2, 0, 0, UIntPtr.Zero); Thread.Sleep(16);   // small real mouse moves so Roblox notices
    mouse_event(1, -2, 0, 0, UIntPtr.Zero); Thread.Sleep(16);
    SetCursorPos(x, y); Thread.Sleep(16);
    mouse_event(2, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(30);
    mouse_event(4, 0, 0, 0, UIntPtr.Zero);
  }

  // ---- bring a window to the front (Windows blocks this unless we "press" Alt first)
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  public static bool Focus(IntPtr h) {
    if (IsIconic(h)) { ShowWindow(h, 9); Thread.Sleep(300); }
    if (GetForegroundWindow() == h) return true;
    Key(0x12, false); Key(0x12, true);          // Alt down/up unlocks SetForegroundWindow
    SetForegroundWindow(h);
    for (int i = 0; i < 20 && GetForegroundWindow() != h; i++) Thread.Sleep(10);   // wait only as long as needed
    return GetForegroundWindow() == h;
  }

  // ---- keyboard through SendInput with real scan codes (games ignore some fake keys)
  [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint data, flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public UNION u; }
  [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] i, int size);
  [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint type);
  [DllImport("user32.dll")] static extern short VkKeyScan(char c);
  public static void Key(int vk, bool up) {
    INPUT[] i = new INPUT[1];
    i[0].type = 1;
    i[0].u.ki.vk = (ushort)vk;
    i[0].u.ki.scan = (ushort)MapVirtualKey((uint)vk, 0);
    i[0].u.ki.flags = up ? 2u : 0u;
    SendInput(1, i, Marshal.SizeOf(typeof(INPUT)));
  }
  public static int Gap = 8;   // ms between key down/up (Roblox reads one frame ~16 ms)
  public static void Press(int vk) { Key(vk, false); Thread.Sleep(Gap); Key(vk, true); Thread.Sleep(Gap); }
  public static void Combo(int mod, int vk) { Key(mod, false); Thread.Sleep(Gap); Press(vk); Key(mod, true); Thread.Sleep(Gap); }
  public static void Type(string s) {
    foreach (char c in s) {
      short r = VkKeyScan(c);
      if (r == -1) continue;
      int vk = r & 0xff; bool shift = (r & 0x100) != 0;
      if (shift) { Key(0x10, false); Thread.Sleep(Gap); }
      Press(vk);
      if (shift) { Key(0x10, true); Thread.Sleep(Gap); }
    }
  }
}
"@
[Mouse]::SetProcessDPIAware() | Out-Null

function Get-RobloxWindow {
  Get-Process -Name RobloxPlayerBeta, Windows10Universal -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1 -ExpandProperty MainWindowHandle
}

# A spot marked on the site's picture (0..1 across / down) -> real screen pixel.
# surface "window" = the picture is the Roblox window, "monitor" = the whole screen.
function Resolve-Spot($spot, [string]$surface) {
  if ($null -eq $spot) { return $null }
  if ($null -eq $spot.fx) { return @([int]$spot[0], [int]$spot[1]) }  # already a screen pixel [x, y]
  $h = $script:rbx
  if (-not $h) { throw "Roblox window not found - is the game open?" }
  $r = [Mouse]::Rects($h)
  if ($surface -eq 'monitor') { $L, $T, $R, $B = $r[4], $r[5], $r[6], $r[7] } else { $L, $T, $R, $B = $r[0], $r[1], $r[2], $r[3] }
  return @([int]($L + [double]$spot.fx * ($R - $L)), [int]($T + [double]$spot.fy * ($B - $T)))
}

function Resolve-All($req) {
  $script:rbx = Get-RobloxWindow   # look it up once per code
  return @{
    codes  = @($req.codes)
    open   = Resolve-Spot $req.open $req.surface
    box    = Resolve-Spot $req.box $req.surface
    redeem = Resolve-Spot $req.redeem $req.surface
  }
}

function Type-Code($req) {
  $h = $script:rbx
  if ($h) {
    if (-not [Mouse]::Focus($h)) { Write-Host "  could not bring Roblox to front - clicking it instead" -ForegroundColor DarkYellow }
  } else { Write-Host "  Roblox window not found" -ForegroundColor Red }
  $first = $true
  foreach ($code in $req.codes) {
    if (-not $first) { Start-Sleep -Milliseconds 500 }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if ($req.open -and $first) {
      [Mouse]::Click([int]$req.open[0], [int]$req.open[1]); Start-Sleep -Milliseconds $openWait   # window needs a moment to open
    }
    $first = $false
    [Mouse]::Click([int]$req.box[0], [int]$req.box[1]); Start-Sleep -Milliseconds 40
    [Mouse]::Combo(0x11, 0x41)   # Ctrl+A
    [Mouse]::Press(0x08)         # Backspace
    [Mouse]::Type($code)
    Start-Sleep -Milliseconds 30
    if ($req.redeem) { [Mouse]::Click([int]$req.redeem[0], [int]$req.redeem[1]) }
    else { [Mouse]::Press(0x0D) }   # Enter
    Write-Host ("  typed: " + $code + "  (" + $sw.ElapsedMilliseconds + " ms)") -ForegroundColor Yellow
  }
}

function Send-Resp($stream, [string]$status, [string]$ctype, [string]$text) {
  $body = [Text.Encoding]::UTF8.GetBytes($text)
  $hdr = "HTTP/1.1 $status`r`nContent-Type: $ctype`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n"
  $hb = [Text.Encoding]::ASCII.GetBytes($hdr)
  $stream.Write($hb, 0, $hb.Length)
  $stream.Write($body, 0, $body.Length)
}

function Read-Req($stream) {
  $buf = New-Object byte[] 16384
  $ms = New-Object IO.MemoryStream
  $hEnd = -1; $len = 0
  while ($true) {
    $n = $stream.Read($buf, 0, $buf.Length)
    if ($n -le 0) { break }
    $ms.Write($buf, 0, $n)
    $all = $ms.ToArray()
    if ($hEnd -lt 0) {
      $txt = [Text.Encoding]::ASCII.GetString($all)
      $hEnd = $txt.IndexOf("`r`n`r`n")
      if ($hEnd -ge 0 -and $txt.Substring(0, $hEnd) -match '(?im)^Content-Length:\s*(\d+)') { $len = [int]$matches[1] }
    }
    if ($hEnd -ge 0 -and $all.Length -ge $hEnd + 4 + $len) { break }
    if ($all.Length -gt 1MB) { break }
  }
  if ($hEnd -lt 0) { return $null }
  $all = $ms.ToArray()
  $head = [Text.Encoding]::ASCII.GetString($all, 0, $hEnd)
  $body = [Text.Encoding]::UTF8.GetString($all, $hEnd + 4, [Math]::Min($len, $all.Length - $hEnd - 4))
  $lines = $head -split "`r`n"
  $parts = $lines[0] -split ' '
  $headers = @{}
  foreach ($l in $lines[1..($lines.Length - 1)]) {
    $i = $l.IndexOf(':'); if ($i -gt 0) { $headers[$l.Substring(0, $i).Trim().ToLower()] = $l.Substring($i + 1).Trim() }
  }
  return @{ method = $parts[0]; path = $parts[1]; headers = $headers; body = $body }
}

try {
  $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, $port)
  $listener.Start()
} catch {
  Write-Host "Port $port is busy - is the helper already open in another window?" -ForegroundColor Red
  Read-Host "Press Enter to close"
  exit
}

Write-Host "=============================================" -ForegroundColor Green
Write-Host " Code Hunter helper is running." -ForegroundColor Green
Write-Host " Keep this window open (you can minimize it)." -ForegroundColor Green
Write-Host " Site: http://localhost:$port/" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Start-Process "http://localhost:$port/"

$okHosts = @("localhost:$port", "127.0.0.1:$port")
while ($true) {
  $client = $listener.AcceptTcpClient()
  try {
    $stream = $client.GetStream()
    $stream.ReadTimeout = 3000
    $req = Read-Req $stream
    if (-not $req) { continue }
    if ($okHosts -notcontains $req.headers['host']) { Send-Resp $stream '403 Forbidden' 'text/plain' 'no'; continue }
    $path = ($req.path -split '\?')[0]

    if ($req.method -eq 'GET' -and ($path -eq '/' -or $path -eq '/index.html')) {
      $html = [IO.File]::ReadAllText($htmlPath, [Text.Encoding]::UTF8).Replace('__HELPER_TOKEN__', $token)
      Send-Resp $stream '200 OK' 'text/html; charset=utf-8' $html
      continue
    }
    if ($req.headers['x-token'] -ne $token) { Send-Resp $stream '403 Forbidden' 'text/plain' 'bad token'; continue }

    if ($req.method -eq 'GET' -and $path -eq '/ping') {
      Send-Resp $stream '200 OK' 'application/json' '{"ok":true}'
    }
    elseif ($req.method -eq 'POST' -and $path -eq '/pos') {
      $w = 4; try { $w = [int](($req.body | ConvertFrom-Json).wait) } catch {}
      Start-Sleep -Seconds ([Math]::Min([Math]::Max($w, 1), 10))
      $p = New-Object Mouse+POINT
      [Mouse]::GetCursorPos([ref]$p) | Out-Null
      Write-Host "  saved position: $($p.X), $($p.Y)"
      Send-Resp $stream '200 OK' 'application/json' ("{""x"":$($p.X),""y"":$($p.Y)}")
    }
    elseif ($req.method -eq 'POST' -and $path -eq '/type') {
      $raw = $req.body | ConvertFrom-Json
      if (-not $raw.box -or -not $raw.codes) { Send-Resp $stream '400 Bad Request' 'text/plain' 'missing box/codes'; continue }
      try { $data = Resolve-All $raw }
      catch { Send-Resp $stream '409 Conflict' 'application/json' ('{"error":' + (ConvertTo-Json ([string]$_.Exception.Message)) + '}'); continue }
      Send-Resp $stream '200 OK' 'application/json' '{"ok":true}'
      $stream.Flush(); $client.Close()
      Write-Host ("CODE: " + ($data.codes -join ' / ')) -ForegroundColor Cyan
      try { Type-Code $data } catch { Write-Host ("  TYPING FAILED: " + $_.Exception.Message) -ForegroundColor Red }
    }
    else { Send-Resp $stream '404 Not Found' 'text/plain' 'not found' }
  } catch {
    # timeouts from idle browser connections are normal
  } finally {
    $client.Close()
  }
}
