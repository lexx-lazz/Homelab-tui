#requires -Version 5.1

# ================= HOMELAB-TUI =================

$Global:ContentWidth = 62
$Global:ThemeNames   = @("Dark","Matrix","Synthwave","Light")
$Global:ThemeIndex   = 0
$Global:FontSize     = 24
$Global:StatusCache  = @{}

# MenuCols/MenuMinRows are the minimum the art needs - used to cap the font.
$Global:MenuCols   = $Global:ContentWidth + 4
$Global:AppMinCols = 80
$Global:AppMinRows = 25
$Global:MenuMinRows = 27   # rows the banner + a panel + the hint bar need

if ($PSScriptRoot) {
    $Global:ConfigPath = Join-Path $PSScriptRoot "homelab-tui.config.json"
} else {
    $Global:ConfigPath = $null
}

$Global:Themes = @{
    "Dark"      = @{ BG="Black"; Border="Cyan";        Title="White"; Shadow="DarkCyan";    Accent="Magenta";     Text="Gray";      Success="Green";     Warn="Yellow";     Danger="Red";     HiBG="Cyan";     HiFG="Black" }
    "Matrix"    = @{ BG="Black"; Border="Green";       Title="Green"; Shadow="DarkGreen";   Accent="Green";       Text="DarkGreen"; Success="Green";     Warn="Yellow";     Danger="Red";     HiBG="Green";    HiFG="Black" }
    "Synthwave" = @{ BG="Black"; Border="Magenta";     Title="Cyan";  Shadow="DarkMagenta"; Accent="Magenta";     Text="DarkCyan";  Success="Cyan";      Warn="Yellow";     Danger="Red";     HiBG="Magenta";  HiFG="Black" }
    "Light"     = @{ BG="White"; Border="DarkCyan";    Title="Black"; Shadow="Gray";        Accent="DarkMagenta"; Text="DarkGray";  Success="DarkGreen"; Warn="DarkYellow"; Danger="DarkRed"; HiBG="DarkCyan"; HiFG="White" }
}

# Servers live in the config file, not here - add them with [ + ] in the UI.
$Global:Servers = @()

# ==================== FORKING THIS? START HERE ====================
# Every assumption about a particular server lives in this one table. The rest
# of the file is UI and knows nothing about what the commands actually are.
# To point it at your own setup, edit these strings and nothing else.
$Global:Cmd = @{
    Btop      = "btop"                     # whatever your live-stats tool is
    SitesDir  = "/var/www/sites"           # one directory holding site checkouts
    Deploy    = "cd {0} && git pull"       # {0} = SitesDir/<the site you picked>
    Shutdown  = "sudo shutdown now"
    PiholeTui = "~/.local/bin/pihole-tui"  # installed by pihole-tui/install.sh
    Pihole    = "pihole"                   # docker container name
    ComposeDirs = "/srv/*/compose/*"       # one folder per compose file, for Game servers
}
# To add a whole new action: add one entry to $Global:ToolCatalog, then one
# case to the switch in Show-ServerScreen. Those are the only two places.
# ===================================================================

function Get-Theme { return $Global:Themes[$Global:ThemeNames[$Global:ThemeIndex]] }

# ---------------- Config (theme, font size, server list) ----------------
function Import-HlConfig {
    if (-not $Global:ConfigPath) { return }
    if (-not (Test-Path $Global:ConfigPath)) { return }
    try {
        $cfg = Get-Content -Raw -Path $Global:ConfigPath | ConvertFrom-Json
        if ($cfg.Theme) {
            $i = [Array]::IndexOf($Global:ThemeNames, [string]$cfg.Theme)
            if ($i -ge 0) { $Global:ThemeIndex = $i }
        }
        if ($cfg.FontSize) { $Global:FontSize = [int]$cfg.FontSize }
        # property-presence test, not truthiness - an empty list is falsy in PS
        if ($cfg.PSObject.Properties.Name -contains "Servers") {
            $list = @()
            foreach ($s in @($cfg.Servers)) {
                if (-not $s.IP) { continue }
                $name = $s.Name; if (-not $name) { $name = [string]$s.IP }
                $user = $s.User; if (-not $user) { $user = "root" }
                $entry = @{ Name = [string]$name; IP = [string]$s.IP; User = [string]$user }
                # optional per-server overrides, carried through untouched so
                # editing a server in the UI cannot silently drop them
                if ($s.PiholeContainer) { $entry.PiholeContainer = [string]$s.PiholeContainer }
                if ($s.PiholePort)      { $entry.PiholePort      = [int]$s.PiholePort }
                if ($s.PSObject.Properties.Name -contains "Tools") { $entry.Tools = @($s.Tools) }
                $list += $entry
            }
            $Global:Servers = $list
        }
    } catch { }
}

function Export-HlConfig {
    if (-not $Global:ConfigPath) { return }
    try {
        $list = @()
        foreach ($s in @($Global:Servers)) {
            $o = [ordered]@{ Name = $s.Name; IP = $s.IP; User = $s.User }
            if ($s.PiholeContainer) { $o.PiholeContainer = $s.PiholeContainer }
            if ($s.PiholePort)      { $o.PiholePort      = $s.PiholePort }
            if ($null -ne $s.Tools)  { $o.Tools           = @($s.Tools) }
            $list += [PSCustomObject]$o
        }
        $obj = [PSCustomObject]@{
            Theme    = $Global:ThemeNames[$Global:ThemeIndex]
            FontSize = $Global:FontSize
            Servers  = @($list)
        }
        $obj | ConvertTo-Json -Depth 5 | Set-Content -Path $Global:ConfigPath -Encoding UTF8
    } catch { }
}

# ---------------- Console font / window sizing ----------------
$Global:ConsoleApiOk = $false
try {
    Add-Type -Namespace HL -Name Con -MemberDefinition @"
[StructLayout(LayoutKind.Sequential)]
public struct COORD { public short X; public short Y; }

[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct CONSOLE_FONT_INFO_EX {
    public uint  cbSize;
    public uint  nFont;
    public COORD dwFontSize;
    public int   FontFamily;
    public int   FontWeight;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string FaceName;
}

[DllImport("kernel32.dll", SetLastError = true)]
public static extern IntPtr GetStdHandle(int nStdHandle);

[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetCurrentConsoleFontEx(IntPtr hConsoleOutput, bool bMaximumWindow, ref CONSOLE_FONT_INFO_EX lpConsoleCurrentFontEx);
"@ -ErrorAction Stop
    $Global:ConsoleApiOk = $true
} catch {
    $Global:ConsoleApiOk = $false
}

function Set-ConsoleFontSize([int]$size) {
    if (-not $Global:ConsoleApiOk) { return }
    try {
        $handle = [HL.Con]::GetStdHandle(-11)
        $info = New-Object -TypeName "HL.Con+CONSOLE_FONT_INFO_EX"
        $info.cbSize     = [System.Runtime.InteropServices.Marshal]::SizeOf([type]"HL.Con+CONSOLE_FONT_INFO_EX")
        $info.FontFamily = 54          # FF_MODERN | TMPF_VECTOR | TMPF_TRUETYPE
        $info.FontWeight = 400
        $info.FaceName   = "Consolas"
        $coord = New-Object -TypeName "HL.Con+COORD"
        $coord.X = 0                   # 0 = let Windows pick the matching width
        $coord.Y = [int16]$size
        $info.dwFontSize = $coord
        [void][HL.Con]::SetCurrentConsoleFontEx($handle, $false, [ref]$info)
    } catch { }
}

function Set-ConsoleSize([int]$w, [int]$h) {
    try {
        $ui = $Host.UI.RawUI
        $phys = $ui.MaxPhysicalWindowSize
        if ($w -gt $phys.Width)  { $w = $phys.Width }
        if ($h -gt $phys.Height) { $h = $phys.Height }

        # shrink the window first so the buffer is free to change
        $cur = $ui.WindowSize
        $tmp = $ui.WindowSize
        $tmp.Width  = [Math]::Min($cur.Width,  $w)
        $tmp.Height = [Math]::Min($cur.Height, $h)
        $ui.WindowSize = $tmp

        $buf = $ui.BufferSize
        $buf.Width  = $w
        $buf.Height = 3000
        $ui.BufferSize = $buf

        $win = $ui.WindowSize
        $win.Width  = $w
        $win.Height = $h
        $ui.WindowSize = $win
    } catch { }
}

# Fill the screen. Panels stay 62 wide and sit at the left.
function Set-WindowFit {
    $phys = $Host.UI.RawUI.MaxPhysicalWindowSize
    Set-ConsoleSize $phys.Width $phys.Height
}

# btop won't draw under 80x24 and the menu window is narrower than that.
# Widen for the remote app, dropping the font only if 80x25 won't fit.
function Enter-AppConsole {
    $size = $Global:FontSize
    while ($true) {
        Set-ConsoleFontSize $size
        $phys = $Host.UI.RawUI.MaxPhysicalWindowSize
        if ($phys.Width -ge $Global:AppMinCols -and $phys.Height -ge $Global:AppMinRows) { break }
        if ($size -le 10) { break }
        $size = $size - 2
    }
    Set-WindowFit
    [Console]::CursorVisible = $true
}

function Exit-AppConsole {
    Set-ConsoleFontSize $Global:FontSize
    Set-WindowFit
    [Console]::CursorVisible = $false
    # ssh puts the console mode back to what it thinks is normal
    Set-CtrlCAsKey $true
    # a second Ctrl+C on the way out must not also leave the menu
    try { $Host.UI.RawUI.FlushInputBuffer() } catch { }
}

# Off, Ctrl+C is a signal that ends this script, even while it waits for ssh.
function Set-CtrlCAsKey([bool]$on) {
    try { [Console]::TreatControlCAsInput = $on } catch { }
}

function Test-MenuFits {
    $phys = $Host.UI.RawUI.MaxPhysicalWindowSize
    return ($phys.Height -ge $Global:MenuMinRows -and $phys.Width -ge $Global:MenuCols)
}

function Set-FontSize([int]$size) {
    $size = [Math]::Max(10, [Math]::Min(48, $size))
    $prev = $Global:FontSize
    Set-ConsoleFontSize $size
    # growing past what the screen can show would clip the banner - stay put
    if ($size -gt $prev -and -not (Test-MenuFits)) {
        Set-ConsoleFontSize $prev
        Set-WindowFit
        return
    }
    $Global:FontSize = $size
    Set-WindowFit
    Export-HlConfig
}

# Saved size may come from a bigger monitor - step down until the menu fits.
function Initialize-Font {
    $size = $Global:FontSize
    while ($true) {
        Set-ConsoleFontSize $size
        if ((Test-MenuFits) -or $size -le 10) { break }
        $size = $size - 2
    }
    $Global:FontSize = $size
    Set-WindowFit
}

function Set-ThemeConsole {
    $t = Get-Theme
    [Console]::BackgroundColor = $t.BG
    [Console]::ForegroundColor = $t.Text
    Clear-Host
}

# ---------------- Text helpers ----------------
function Seg($text, $color) { return @{ Text = [string]$text; Color = $color } }

function Fit($text, $n) {
    $s = [string]$text
    if ($s.Length -gt $n) { return $s.Substring(0, $n) }
    return $s.PadRight($n)
}

function Center-Text($text) {
    if ($text.Length -ge $Global:ContentWidth) { return $text.Substring(0, $Global:ContentWidth) }
    $total = $Global:ContentWidth - $text.Length
    $left  = [int][Math]::Floor($total / 2)
    return (" " * $left) + $text + (" " * ($total - $left))
}

# ---------------- Box drawing ----------------
function Write-TitleTop($t)    { Write-Host ("╔" + ("═" * $Global:ContentWidth) + "╗") -ForegroundColor $t.Border }
function Write-TitleBottom($t) { Write-Host ("╚" + ("═" * $Global:ContentWidth) + "╝") -ForegroundColor $t.Border }
function Write-PanelTop($t)    { Write-Host ("┌" + ("─" * $Global:ContentWidth) + "┐") -ForegroundColor $t.Border }
function Write-PanelMid($t)    { Write-Host ("├" + ("─" * $Global:ContentWidth) + "┤") -ForegroundColor $t.Border }
function Write-PanelBottom($t) { Write-Host ("└" + ("─" * $Global:ContentWidth) + "┘") -ForegroundColor $t.Border }

# -Selected discards the per-segment colors and inverts the whole row.
function Write-Row {
    param(
        $Segments,
        $t,
        [switch]$Selected,
        [string]$Left  = "│",
        [string]$Right = "│"
    )
    Write-Host $Left -ForegroundColor $t.Border -NoNewline
    if ($Selected) {
        $line = ""
        foreach ($s in $Segments) { $line += $s.Text }
        if ($line.Length -gt $Global:ContentWidth) { $line = $line.Substring(0, $Global:ContentWidth) }
        Write-Host $line.PadRight($Global:ContentWidth) -ForegroundColor $t.HiFG -BackgroundColor $t.HiBG -NoNewline
    } else {
        $used = 0
        foreach ($s in $Segments) {
            if ($used -ge $Global:ContentWidth) { break }
            $txt = $s.Text
            if ($used + $txt.Length -gt $Global:ContentWidth) { $txt = $txt.Substring(0, $Global:ContentWidth - $used) }
            if ($txt.Length -gt 0) { Write-Host $txt -ForegroundColor $s.Color -NoNewline }
            $used += $txt.Length
        }
        if ($used -lt $Global:ContentWidth) { Write-Host (" " * ($Global:ContentWidth - $used)) -NoNewline }
    }
    Write-Host $Right -ForegroundColor $t.Border
}

function Write-TextRow($text, $t, $color) {
    Write-Row @( (Seg $text $color) ) $t
}

function Write-TabRow($tabs, $active, $t) {
    Write-Host "│" -ForegroundColor $t.Border -NoNewline
    Write-Host " " -NoNewline
    $used = 1
    for ($i = 0; $i -lt $tabs.Count; $i++) {
        $label = " " + $tabs[$i] + " "
        if ($i -eq $active) {
            Write-Host $label -ForegroundColor $t.HiFG -BackgroundColor $t.HiBG -NoNewline
        } else {
            Write-Host $label -ForegroundColor $t.Text -NoNewline
        }
        $used += $label.Length
        if ($i -lt $tabs.Count - 1) {
            Write-Host "│" -ForegroundColor $t.Border -NoNewline
            $used++
        }
    }
    if ($used -lt $Global:ContentWidth) { Write-Host (" " * ($Global:ContentWidth - $used)) -NoNewline }
    Write-Host "│" -ForegroundColor $t.Border
}

# ---------------- Block-letter banner ----------------
$Global:Glyphs = @{
    "H" = @("██   ██","██   ██","███████","██   ██","██   ██")
    "O" = @(" █████ ","██   ██","██   ██","██   ██"," █████ ")
    "M" = @("██   ██","███ ███","██ █ ██","██   ██","██   ██")
    "E" = @("███████","██     ","█████  ","██     ","███████")
    "L" = @("██     ","██     ","██     ","██     ","███████")
    "A" = @(" █████ ","██   ██","███████","██   ██","██   ██")
    "B" = @("██████ ","██   ██","██████ ","██   ██","██████ ")
}

function Get-BannerRows($word) {
    $rows = @("","","","","")
    $chars = $word.ToCharArray()
    for ($i = 0; $i -lt $chars.Count; $i++) {
        $glyph = $Global:Glyphs["$($chars[$i])"]
        for ($r = 0; $r -lt 5; $r++) {
            if ($i -gt 0) { $rows[$r] = $rows[$r] + " " }
            $rows[$r] = $rows[$r] + $glyph[$r]
        }
    }
    return $rows
}

# Batches runs of one color into a single Write-Host. Per-character writes
# here are slow enough to see the banner draw.
function Write-BannerLine($main, $shadow, $t) {
    Write-Host "║" -ForegroundColor $t.Border -NoNewline
    $buf = ""
    $curColor = $t.Text
    for ($i = 0; $i -lt $Global:ContentWidth; $i++) {
        if ($main[$i] -eq "█") {
            $ch = "█"; $col = $t.Title
        } elseif ($shadow[$i] -eq "█") {
            $ch = "▒"; $col = $t.Shadow
        } else {
            $ch = " "; $col = $t.Text
        }
        if ($col -ne $curColor) {
            if ($buf.Length -gt 0) { Write-Host $buf -ForegroundColor $curColor -NoNewline }
            $buf = ""
            $curColor = $col
        }
        $buf = $buf + $ch
    }
    if ($buf.Length -gt 0) { Write-Host $buf -ForegroundColor $curColor -NoNewline }
    Write-Host "║" -ForegroundColor $t.Border
}

function Show-Title($t) {
    $rows  = Get-BannerRows "HOMELAB"
    $span  = $rows[0].Length + 1                      # +1 for the shadow offset
    $left  = [int][Math]::Max(0, [Math]::Floor(($Global:ContentWidth - $span) / 2))
    $pad   = " " * $left
    $blank = " " * $Global:ContentWidth

    Write-TitleTop $t
    for ($r = 0; $r -le 5; $r++) {
        if ($r -lt 5) { $main = ($pad + $rows[$r]).PadRight($Global:ContentWidth) } else { $main = $blank }
        if ($r -gt 0) { $shad = ($pad + " " + $rows[$r - 1]).PadRight($Global:ContentWidth) } else { $shad = $blank }
        Write-BannerLine $main $shad $t
    }
    Write-Row @( (Seg (Center-Text "░▒▓█ T U I █▓▒░") $t.Accent) ) $t -Left "║" -Right "║"
    Write-TitleBottom $t
    Write-Host ""
}

# ---------------- Status check (cached; [R] refreshes) ----------------
function Get-Status($ip, [switch]$Force) {
    if (-not $Force -and $Global:StatusCache.ContainsKey($ip)) { return $Global:StatusCache[$ip] }
    $ok = $false
    try {
        $ping  = New-Object System.Net.NetworkInformation.Ping
        $reply = $ping.Send($ip, 800)
        $ok    = ($reply.Status -eq "Success")
    } catch {
        $ok = $false
    }
    $Global:StatusCache[$ip] = $ok
    return $ok
}

function Get-StatusSegment($ip, $t) {
    if (Get-Status $ip) { return (Seg "█ ONLINE"  $t.Success) }
    return (Seg "░ OFFLINE" $t.Danger)
}

function Reset-StatusCache { $Global:StatusCache = @{} }

# ---------------- Server discovery ----------------
# Three sources, cheapest first: known_hosts, the ARP cache, then a port-22
# sweep. Keep the sweep on async BeginConnect - Test-NetConnection turns
# ~1 second into several minutes.

# Gateway interface only, so the sweep skips VirtualBox/Hyper-V/WSL adapters.
function Get-LanPrefix {
    try {
        $route = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction Stop |
                 Sort-Object RouteMetric | Select-Object -First 1
        if (-not $route) { return $null }
        $addr = Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $route.InterfaceIndex -ErrorAction Stop |
                Where-Object { $_.IPAddress -notlike "169.254.*" } | Select-Object -First 1
        if (-not $addr) { return $null }
        $o = $addr.IPAddress -split '\.'
        return @{ Prefix = ($o[0] + "." + $o[1] + "." + $o[2]); Self = $addr.IPAddress }
    } catch { return $null }
}

function Get-KnownHostEntries {
    $path = Join-Path $env:USERPROFILE ".ssh\known_hosts"
    if (-not (Test-Path $path)) { return @() }
    $out = @()
    foreach ($line in (Get-Content $path -ErrorAction SilentlyContinue)) {
        if (-not $line) { continue }
        if ($line.StartsWith("#")) { continue }
        $first = ($line -split '\s+')[0]
        if ($first.StartsWith("|")) { continue }        # HashKnownHosts entry - not readable
        foreach ($entry in ($first -split ',')) {
            if ($entry -match '^\[(.+)\]:\d+$') { $entry = $matches[1] }   # [host]:port form
            if ($entry -and ($out -notcontains $entry)) { $out += $entry }
        }
    }
    return $out
}

function Get-ArpHosts($prefix) {
    try {
        return @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object {
                $_.IPAddress -like "$prefix.*" -and
                $_.State -ne "Unreachable" -and
                $_.State -ne "Permanent" -and
                $_.LinkLayerAddress -and
                $_.LinkLayerAddress -ne "FF-FF-FF-FF-FF-FF"
            } | Select-Object -ExpandProperty IPAddress)
    } catch { return @() }
}

# Fires every connect at once, waits once, then collects. ~800ms for a /24.
function Get-OpenSshHosts($ips, $waitMs) {
    $probes = @()
    foreach ($ip in $ips) {
        try {
            $c = New-Object System.Net.Sockets.TcpClient
            $probes += [PSCustomObject]@{ IP = $ip; Client = $c; Async = $c.BeginConnect($ip, 22, $null, $null) }
        } catch { }
    }
    [System.Threading.Thread]::Sleep($waitMs)
    $open = @()
    foreach ($p in $probes) {
        try { if ($p.Async.AsyncWaitHandle.WaitOne(0) -and $p.Client.Connected) { $open += $p.IP } } catch { }
        try { $p.Client.Close() } catch { }
    }
    return $open
}

# Used to tell an actual server apart from something else with 22 open.
function Get-SshBanner($ip) {
    try {
        $c  = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect($ip, 22, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(800)) { $c.Close(); return "" }
        $c.EndConnect($ar)
        $s = $c.GetStream()
        $s.ReadTimeout = 1200
        $buf = New-Object byte[] 128
        $n = $s.Read($buf, 0, 128)
        $c.Close()
        return ([System.Text.Encoding]::ASCII.GetString($buf, 0, $n)).Trim()
    } catch { return "" }
}

function Test-ServerKnown($ip) {
    foreach ($s in @($Global:Servers)) { if ($s.IP -eq $ip) { return $true } }
    return $false
}

function Find-ServerCandidates {
    $sources = @{}
    foreach ($h in (Get-KnownHostEntries)) { if (-not $sources.ContainsKey($h)) { $sources[$h] = "known_hosts" } }

    $lan = Get-LanPrefix
    if ($lan) {
        foreach ($ip in (Get-ArpHosts $lan.Prefix)) {
            if ($ip -ne $lan.Self -and -not $sources.ContainsKey($ip)) { $sources[$ip] = "arp" }
        }
        $sweep = @()
        foreach ($i in 1..254) {
            $ip = $lan.Prefix + "." + $i
            if ($ip -ne $lan.Self) { $sweep += $ip }
        }
        foreach ($ip in (Get-OpenSshHosts $sweep 900)) {
            if (-not $sources.ContainsKey($ip)) { $sources[$ip] = "scan" }
        }
    }

    # one batched re-probe so known_hosts/arp entries get an accurate open flag
    $all  = @($sources.Keys)
    $open = @(Get-OpenSshHosts $all 900)

    $results = @()
    foreach ($ip in $all) {
        $isOpen = ($open -contains $ip)
        $banner = ""
        if ($isOpen) { $banner = Get-SshBanner $ip }
        $results += [PSCustomObject]@{
            IP      = $ip
            Source  = $sources[$ip]
            Open    = $isOpen
            Banner  = $banner
            Added   = (Test-ServerKnown $ip)
        }
    }
    return @($results | Sort-Object @{Expression={-not $_.Open}}, @{Expression={$_.Added}}, IP)
}

# ---------------- Key reading ----------------
# Single choke point for keyboard input - everything below goes through it.
# AllowCtrlC: without it ReadKey answers Ctrl+C by ending the whole script.
function Get-RawKey { return $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown,AllowCtrlC") }

# Ctrl+C means "back", like Escape. -Top is the first menu, where there is
# nothing to go back to and Escape quits - there it does nothing.
function Read-NavKey([switch]$Top) {
    $key = Get-RawKey
    if ([int]$key.Character -eq 3) { if ($Top) { return "" } else { return "Escape" } }
    if ($key.VirtualKeyCode -eq 38) { return "Up" }
    if ($key.VirtualKeyCode -eq 40) { return "Down" }
    if ($key.VirtualKeyCode -eq 37) { return "Left" }
    if ($key.VirtualKeyCode -eq 39) { return "Right" }
    if ($key.VirtualKeyCode -eq 13) { return "Enter" }
    if ($key.VirtualKeyCode -eq 9)  { return "Tab" }
    if ($key.VirtualKeyCode -eq 27) { return "Escape" }
    if ($key.VirtualKeyCode -eq 33) { return "PageUp" }
    if ($key.VirtualKeyCode -eq 34) { return "PageDown" }
    if ($key.VirtualKeyCode -eq 46) { return "Delete" }
    if ($key.Character) { return $key.Character.ToString().ToUpper() }
    return ""
}

function Pause-Screen($t) {
    Write-Host ""
    Write-Host "  ░▒▓ Press any key to continue ▓▒░" -ForegroundColor $t.Text
    $null = Get-RawKey
}

# ---------------- Theme tab ----------------
function Write-ThemePanel($t) {
    for ($i = 0; $i -lt $Global:ThemeNames.Count; $i++) {
        $name = $Global:ThemeNames[$i]
        $th   = $Global:Themes[$name]
        $sel  = ($i -eq $Global:ThemeIndex)
        if ($sel) { $marker = "██ " } else { $marker = "   " }
        $segs = @(
            (Seg $marker $t.Accent),
            (Seg $name.PadRight(12) $t.Text),
            (Seg "████" $th.Border),
            (Seg "████" $th.Accent),
            (Seg "████" $th.Success),
            (Seg "████" $th.Danger),
            (Seg "  ░▒▓█" $th.Title)
        )
        Write-Row $segs $t -Selected:$sel
    }
}

# Moving the selection applies the theme immediately - there is no confirm step.
function Invoke-ThemeKey($key) {
    if ($key -eq "Up") {
        if ($Global:ThemeIndex -gt 0) { $Global:ThemeIndex-- } else { $Global:ThemeIndex = $Global:ThemeNames.Count - 1 }
        Export-HlConfig
        return $true
    }
    if ($key -eq "Down") {
        $Global:ThemeIndex = ($Global:ThemeIndex + 1) % $Global:ThemeNames.Count
        Export-HlConfig
        return $true
    }
    return $false
}

# ---------------- Add / edit / delete servers ----------------
# Hand-rolled because Read-Host swallows Escape - there is no way to abandon
# one of its prompts. Returns $null when the user backs out.
# Enter on an empty buffer takes $default; with no default it keeps waiting.
function Read-Field($label, $default, $t) {
    Write-Host ""
    if ($default) {
        Write-Host ("  ▓ " + $label + " [" + $default + "] > ") -ForegroundColor $t.Accent -NoNewline
    } else {
        Write-Host ("  ▓ " + $label + " > ") -ForegroundColor $t.Accent -NoNewline
    }
    [Console]::CursorVisible = $true
    $buf = ""
    while ($true) {
        $k = Get-RawKey
        if ($k.VirtualKeyCode -eq 27 -or [int]$k.Character -eq 3) {   # Escape, Ctrl+C
            [Console]::CursorVisible = $false
            Write-Host ""
            return $null
        }
        if ($k.VirtualKeyCode -eq 13) {                       # Enter
            $val = $buf.Trim()
            if (-not $val) { $val = $default }
            if (-not $val) { continue }
            [Console]::CursorVisible = $false
            Write-Host ""
            return $val
        }
        if ($k.VirtualKeyCode -eq 8) {                        # Backspace
            if ($buf.Length -gt 0) {
                $buf = $buf.Substring(0, $buf.Length - 1)
                Write-Host "`b `b" -NoNewline
            }
            continue
        }
        $ch = $k.Character
        if ($ch -and [int]$ch -ge 32 -and [int]$ch -ne 127) {
            $buf = $buf + $ch
            Write-Host $ch -NoNewline -ForegroundColor $t.Text
        }
    }
}

# y / n / Escape. Escape and n both mean no.
function Read-Confirm($question, $t) {
    Write-Host ""
    Write-Host ("  ░▒▓ " + $question + " ") -ForegroundColor $t.Danger -NoNewline
    Write-Host "[y/n] " -ForegroundColor $t.Accent -NoNewline
    while ($true) {
        $k = Get-RawKey
        if ($k.VirtualKeyCode -eq 27 -or [int]$k.Character -eq 3) { Write-Host ""; return $false }
        $ch = "$($k.Character)".ToUpper()
        if ($ch -eq "Y") { Write-Host "y" -ForegroundColor $t.Success; return $true }
        if ($ch -eq "N") { Write-Host "n" -ForegroundColor $t.Text;    return $false }
    }
}

function Show-EntryHeader($title, $t) {
    Set-ThemeConsole
    Write-Host ""
    Show-Title $t
    Write-PanelTop $t
    Write-TabRow @($title) 0 $t
    Write-PanelMid $t
}

# $false means the user backed out and nothing was written.
function Add-ServerEntry($ip, $t) {
    $lastUser = "root"
    if (@($Global:Servers).Count -gt 0) { $lastUser = $Global:Servers[-1].User }

    Show-EntryHeader "NEW SERVER" $t
    Write-TextRow ("   ▓ Address : " + $ip) $t $t.Text
    Write-TextRow "   ░ [Esc] backs out at any prompt" $t $t.Shadow
    Write-PanelBottom $t

    $name = Read-Field "Name" $ip $t
    if ($null -eq $name) { return $false }
    $user = Read-Field "SSH user" $lastUser $t
    if ($null -eq $user) { return $false }
    if (-not (Read-Confirm ("Add " + $name + " (" + $user + "@" + $ip + ")?") $t)) { return $false }

    $Global:Servers = @($Global:Servers) + @(@{ Name = $name; IP = $ip; User = $user })
    Export-HlConfig
    Reset-StatusCache

    Write-Host ""
    Write-Host ("  █ Added " + $name + " (" + $user + "@" + $ip + ")") -ForegroundColor $t.Success
    Pause-Screen $t
    return $true
}

function Edit-ServerEntry($index, $t) {
    $s = $Global:Servers[$index]

    Show-EntryHeader "EDIT SERVER" $t
    Write-TextRow ("   ▓ Editing : " + $s.Name) $t $t.Text
    Write-TextRow "   ░ [Enter] keeps the current value, [Esc] backs out" $t $t.Shadow
    Write-PanelBottom $t

    $name = Read-Field "Name" $s.Name $t
    if ($null -eq $name) { return $false }
    $ip = Read-Field "Address" $s.IP $t
    if ($null -eq $ip) { return $false }
    $user = Read-Field "SSH user" $s.User $t
    if ($null -eq $user) { return $false }

    if ($name -eq $s.Name -and $ip -eq $s.IP -and $user -eq $s.User) { return $false }
    if (-not (Read-Confirm ("Save " + $name + " (" + $user + "@" + $ip + ")?") $t)) { return $false }

    # a copy, so Tools and the Pi-hole overrides survive the edit
    $new = $s.Clone()
    $new.Name = $name; $new.IP = $ip; $new.User = $user
    $Global:Servers[$index] = $new
    Export-HlConfig
    Reset-StatusCache

    Write-Host ""
    Write-Host ("  █ Saved " + $name + " (" + $user + "@" + $ip + ")") -ForegroundColor $t.Success
    Pause-Screen $t
    return $true
}

function Show-EditServerScreen($t) {
    if (@($Global:Servers).Count -eq 0) { return }
    $sel = 0

    while ($true) {
        $t = Get-Theme
        Show-EntryHeader "EDIT SERVER" $t
        for ($i = 0; $i -lt $Global:Servers.Count; $i++) {
            $s = $Global:Servers[$i]
            if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
            $segs = @(
                (Seg $marker $t.Accent),
                (Seg ((Fit $s.Name 20) + (Fit $s.IP 17) + (Fit $s.User 12)) $t.Text)
            )
            Write-Row $segs $t -Selected:($i -eq $sel)
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Edit    [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $Global:Servers.Count - 1) { $sel++ } }
        if ($key -eq "Enter") { [void](Edit-ServerEntry $sel $t) }
    }
}

function Show-AddServerScreen($t) {
    Show-EntryHeader "ADD SERVER" $t
    Write-TextRow "   ░▒▓ Scanning known hosts, ARP and port 22 ..." $t $t.Warn
    Write-PanelBottom $t
    $cands = Find-ServerCandidates
    $sel = 0
    $top = 0
    # a busy LAN can turn up 30+ ARP entries, so the list scrolls
    $pageSize = [Math]::Max(3, [Math]::Min(12, $Host.UI.RawUI.WindowSize.Height - 22))

    while ($true) {
        $t = Get-Theme
        Show-EntryHeader "ADD SERVER" $t

        if ($cands.Count -eq 0) {
            Write-TextRow "   ░ Nothing found - press [M] to enter one by hand." $t $t.Warn
        } else {
            if ($sel -lt $top) { $top = $sel }
            if ($sel -ge $top + $pageSize) { $top = $sel - $pageSize + 1 }
            $last = [Math]::Min($cands.Count - 1, $top + $pageSize - 1)
            for ($i = $top; $i -le $last; $i++) {
                $c = $cands[$i]
                if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
                if ($c.Added)     { $tag = "already added"; $tagColor = $t.Warn }
                elseif ($c.Open)  { $tag = $c.Banner;       $tagColor = $t.Success }
                else              { $tag = "no ssh";        $tagColor = $t.Shadow }
                $segs = @(
                    (Seg $marker $t.Accent),
                    (Seg (Fit $c.IP 16) $t.Text),
                    (Seg (Fit $c.Source 12) $t.Shadow),
                    (Seg (Fit $tag 22) $tagColor)
                )
                Write-Row $segs $t -Selected:($i -eq $sel)
            }
            if ($cands.Count -gt $pageSize) {
                Write-TextRow ("   ░ showing {0}-{1} of {2}" -f ($top + 1), ($last + 1), $cands.Count) $t $t.Shadow
            }
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Add    [M] Enter by hand" $t $t.Text
        Write-TextRow " ▓ [R] Rescan      [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "R") {
            Show-EntryHeader "ADD SERVER" $t
            Write-TextRow "   ░▒▓ Rescanning ..." $t $t.Warn
            Write-PanelBottom $t
            $cands = Find-ServerCandidates
            $sel = 0
            $top = 0
            continue
        }
        if ($key -eq "M") {
            Show-EntryHeader "ADD SERVER" $t
            Write-TextRow "   ▓ Hostname or IP - anything ssh can reach." $t $t.Text
            Write-TextRow "   ░ [Esc] backs out at any prompt" $t $t.Shadow
            Write-PanelBottom $t
            $ip = Read-Field "Address" "" $t
            if ($null -ne $ip -and (Add-ServerEntry $ip $t)) { return }
            continue
        }
        if ($cands.Count -eq 0) { continue }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $cands.Count - 1) { $sel++ } }
        if ($key -eq "Enter") {
            $c = $cands[$sel]
            if ($c.Added) { continue }
            if (Add-ServerEntry $c.IP $t) { return }   # backed out - stay on the list
        }
    }
}

function Show-DeleteServerScreen($t) {
    if (@($Global:Servers).Count -eq 0) { return }
    $sel = 0

    while ($true) {
        $t = Get-Theme
        Show-EntryHeader "DELETE SERVER" $t
        for ($i = 0; $i -lt $Global:Servers.Count; $i++) {
            $s = $Global:Servers[$i]
            if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
            $segs = @(
                (Seg $marker $t.Danger),
                (Seg ((Fit $s.Name 20) + (Fit $s.IP 17) + (Fit $s.User 12)) $t.Text)
            )
            Write-Row $segs $t -Selected:($i -eq $sel)
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Remove from list    [B] Back" $t $t.Text
        Write-TextRow " ▓ This only forgets the entry - the server is untouched." $t $t.Shadow
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $Global:Servers.Count - 1) { $sel++ } }
        if ($key -eq "Enter") {
            $victim = $Global:Servers[$sel]
            Show-EntryHeader "DELETE SERVER" $t
            Write-TextRow ("   ▓ " + $victim.Name + "  (" + $victim.User + "@" + $victim.IP + ")") $t $t.Text
            Write-TextRow "   ░ [Esc] or [n] backs out" $t $t.Shadow
            Write-PanelBottom $t
            if (Read-Confirm "Remove this entry from the list?" $t) {
                $keep = @()
                for ($j = 0; $j -lt $Global:Servers.Count; $j++) {
                    if ($j -ne $sel) { $keep += $Global:Servers[$j] }
                }
                $Global:Servers = $keep
                Export-HlConfig
                Reset-StatusCache
                if (@($Global:Servers).Count -eq 0) { return }
                if ($sel -ge $Global:Servers.Count) { $sel = $Global:Servers.Count - 1 }
            }
        }
    }
}

# ---------------- Main menu (server list) ----------------
$Global:MainTabs = @("SERVERS","THEMES")

$Global:RowActions = @(" [ + ] Add ", " [ e ] Edit ", " [ - ] Delete ")

# $col is which button is active - Left/Right moves it instead of changing tab.
function Write-ActionRow($col, $selected, $t) {
    $colors = @($t.Success, $t.Accent, $t.Danger)
    $lead   = "  "
    $width  = 0
    foreach ($l in $Global:RowActions) { $width += $l.Length }
    $slack  = $Global:ContentWidth - $lead.Length - $width
    $gap    = [int][Math]::Floor($slack / 2)

    Write-Host "│" -ForegroundColor $t.Border -NoNewline
    Write-Host $lead -NoNewline
    $used = $lead.Length
    for ($i = 0; $i -lt $Global:RowActions.Count; $i++) {
        $label = $Global:RowActions[$i]
        if ($selected -and $col -eq $i) {
            Write-Host $label -ForegroundColor $t.HiFG -BackgroundColor $t.HiBG -NoNewline
        } else {
            Write-Host $label -ForegroundColor $colors[$i] -NoNewline
        }
        $used += $label.Length
        if ($i -lt $Global:RowActions.Count - 1 -and $gap -gt 0) {
            Write-Host (" " * $gap) -NoNewline
            $used += $gap
        }
    }
    if ($used -lt $Global:ContentWidth) { Write-Host (" " * ($Global:ContentWidth - $used)) -NoNewline }
    Write-Host "│" -ForegroundColor $t.Border
}

function Show-MainMenu($selected, $tab, $actionCol) {
    $t = Get-Theme
    Set-ThemeConsole
    Write-Host ""
    Show-Title $t

    Write-PanelTop $t
    Write-TabRow $Global:MainTabs $tab $t
    Write-PanelMid $t

    if ($tab -eq 0) {
        $count = @($Global:Servers).Count
        if ($count -eq 0) {
            Write-TextRow "   ░ No servers yet - select [ + ] below to add one." $t $t.Warn
        }
        for ($i = 0; $i -lt $count; $i++) {
            $s = $Global:Servers[$i]
            if ($i -eq $selected) { $marker = "██ " } else { $marker = "   " }
            $segs = @(
                (Seg $marker $t.Accent),
                (Seg ("[{0}] " -f ($i + 1)) $t.Text),
                (Seg ((Fit $s.Name 20) + (Fit $s.IP 17)) $t.Text),
                (Get-StatusSegment $s.IP $t)
            )
            Write-Row $segs $t -Selected:($i -eq $selected)
        }
        Write-PanelMid $t
        Write-ActionRow $actionCol ($selected -eq $count) $t
    } else {
        Write-ThemePanel $t
    }

    Write-PanelBottom $t
    Write-Host ""
    Write-PanelTop $t
    Write-TextRow " ▓ [Up/Dn] Move    [Tab] Tabs    [Enter] Select" $t $t.Text
    Write-TextRow " ▓ [+] Add    [E] Edit    [-] Delete" $t $t.Text
    Write-TextRow " ▓ [R] Refresh    [PgUp/PgDn] Font    [Q] Quit" $t $t.Text
    Write-PanelBottom $t
}

# ---------------- Server detail (tabs: Actions / Info / Themes) ----------------
# ---------------- Per-server tool list ----------------
# Which actions a server offers. No Tools key in the config means all of them,
# so entries written before this existed keep working untouched.
$Global:ToolCatalog = @(
    @{ Key = "ssh";      Label = "Connect (SSH)" },
    @{ Key = "deploy";   Label = "Deploy site" },
    @{ Key = "btop";     Label = "Live stats (btop)" },
    @{ Key = "games";    Label = "Game servers" },
    @{ Key = "pihole";   Label = "Pi-hole" },
    @{ Key = "shutdown"; Label = "Shutdown" }
)

function Get-ServerTools($server) {
    if ($null -eq $server.Tools) {
        $all = @()
        foreach ($tool in $Global:ToolCatalog) { $all += $tool.Key }
        return $all
    }
    return @($server.Tools)
}

function Test-ServerTool($server, $key) {
    return ((Get-ServerTools $server) -contains $key)
}

function Get-ServerToolList($server) {
    $list = @()
    foreach ($tool in $Global:ToolCatalog) {
        if (Test-ServerTool $server $tool.Key) { $list += $tool }
    }
    return $list
}

function Get-ServerActions($server) {
    $labels = @()
    foreach ($tool in (Get-ServerToolList $server)) { $labels += $tool.Label }
    $labels += "Back"
    return $labels
}

function Set-ServerTool($server, $key, $on) {
    $keys = @(Get-ServerTools $server)
    if ($on) {
        if ($keys -notcontains $key) { $keys += $key }
    } else {
        $keys = @($keys | Where-Object { $_ -ne $key })
    }
    # rebuild in catalog order so the config file stays readable
    $ordered = @()
    foreach ($tool in $Global:ToolCatalog) {
        if ($keys -contains $tool.Key) { $ordered += $tool.Key }
    }
    $server.Tools = $ordered
    Export-HlConfig
}

function Write-ToolsPanel($server, $sel, $t) {
    for ($i = 0; $i -lt $Global:ToolCatalog.Count; $i++) {
        $tool = $Global:ToolCatalog[$i]
        if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
        if (Test-ServerTool $server $tool.Key) {
            $box = "[█] "
            $boxColor = $t.Success
        } else {
            $box = "[ ] "
            $boxColor = $t.Shadow
        }
        $segs = @(
            (Seg $marker $t.Accent),
            (Seg $box $boxColor),
            (Seg (Fit $tool.Label 22) $t.Text),
            (Seg $tool.Key $t.Shadow)
        )
        Write-Row $segs $t -Selected:($i -eq $sel)
    }
}

$Global:ServerTabs = @("ACTIONS","INFO","TOOLS","THEMES")

function Show-ServerScreen($server) {
    $tab = 0
    $actionSel = 0
    $toolSel   = 0

    while ($true) {
        $t = Get-Theme
        # rebuilt each frame - toggling a tool changes this list immediately
        $actions = Get-ServerActions $server
        if ($actionSel -ge $actions.Count) { $actionSel = $actions.Count - 1 }
        if ($actionSel -lt 0) { $actionSel = 0 }
        Set-ThemeConsole
        Write-Host ""
        Show-Title $t

        Write-PanelTop $t
        Write-TabRow $Global:ServerTabs $tab $t
        Write-PanelMid $t

        if ($tab -eq 0) {
            for ($i = 0; $i -lt $actions.Count; $i++) {
                if ($i -eq $actionSel) { $marker = "██ " } else { $marker = "   " }
                $segs = @(
                    (Seg $marker $t.Accent),
                    (Seg ("[{0}] {1}" -f ($i + 1), $actions[$i]) $t.Text)
                )
                Write-Row $segs $t -Selected:($i -eq $actionSel)
            }
        } elseif ($tab -eq 1) {
            Write-TextRow ("   ▓ Name   : " + $server.Name) $t $t.Text
            Write-TextRow ("   ▓ IP     : " + $server.IP)   $t $t.Text
            Write-TextRow ("   ▓ User   : " + $server.User) $t $t.Text
            Write-Row @(
                (Seg "   ▓ Status : " $t.Text),
                (Get-StatusSegment $server.IP $t)
            ) $t
        } elseif ($tab -eq 2) {
            Write-ToolsPanel $server $toolSel $t
        } else {
            Write-ThemePanel $t
        }

        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        if ($tab -eq 2) {
            Write-TextRow " ▓ [Up/Dn] Move    [Enter/Space] Toggle    [Tab] Switch tab" $t $t.Text
        } else {
            Write-TextRow " ▓ [Up/Dn] Move    [Tab] Switch tab    [Enter] Run" $t $t.Text
        }
        Write-TextRow " ▓ [R] Refresh     [PgUp/PgDn] Font     [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey

        if ($key -eq "Q") { Export-HlConfig; Set-CtrlCAsKey $false; [Console]::CursorVisible = $true; Clear-Host; exit }
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "R") { Reset-StatusCache; continue }
        if ($key -eq "PageUp"   -or $key -eq "]") { Set-FontSize ($Global:FontSize + 2); continue }
        if ($key -eq "PageDown" -or $key -eq "[") { Set-FontSize ($Global:FontSize - 2); continue }
        if ($key -eq "T") {
            $Global:ThemeIndex = ($Global:ThemeIndex + 1) % $Global:ThemeNames.Count
            Export-HlConfig
            continue
        }
        if ($key -eq "Tab" -or $key -eq "Right") { $tab = ($tab + 1) % $Global:ServerTabs.Count; continue }
        if ($key -eq "Left") { if ($tab -gt 0) { $tab-- } else { $tab = $Global:ServerTabs.Count - 1 }; continue }

        if ($tab -eq 2) {
            if ($key -eq "Up")   { if ($toolSel -gt 0) { $toolSel-- } }
            if ($key -eq "Down") { if ($toolSel -lt $Global:ToolCatalog.Count - 1) { $toolSel++ } }
            if ($key -eq "Enter" -or $key -eq " ") {
                $tool = $Global:ToolCatalog[$toolSel]
                Set-ServerTool $server $tool.Key (-not (Test-ServerTool $server $tool.Key))
            }
            continue
        }

        if ($tab -eq 3) {
            [void](Invoke-ThemeKey $key)
            if ($key -eq "Enter") { $tab = 0 }
            continue
        }

        if ($tab -eq 0) {
            if ($key -eq "Up")   { if ($actionSel -gt 0) { $actionSel-- } }
            if ($key -eq "Down") { if ($actionSel -lt $actions.Count - 1) { $actionSel++ } }
            if ($key -eq "Enter") {
                $tools  = Get-ServerToolList $server
                $target = $server.User + "@" + $server.IP
                # anything past the last tool is the trailing "Back" row
                if ($actionSel -ge $tools.Count) { return }
                # switch on the stable Key, never on the display label - a
                # label-matched dispatch breaks silently when you rename one
                switch ($tools[$actionSel].Key) {
                "ssh" {
                    Enter-AppConsole
                    ssh -t $target
                    Exit-AppConsole
                }
                "btop" {
                    Enter-AppConsole
                    ssh -t $target $Global:Cmd.Btop
                    Exit-AppConsole
                }
                "deploy" {
                    [Console]::CursorVisible = $true
                    Invoke-DeployMenu $server $t
                }
                "games" {
                    Show-GamesScreen $server $t
                }
                "pihole" {
                    Show-PiholeMenu $server $t
                }
                "shutdown" {
                    [Console]::CursorVisible = $true
                    Set-ThemeConsole
                    Write-Host ""
                    if (Read-Confirm ("Shut down " + $server.Name + "?") $t) {
                        ssh $target $Global:Cmd.Shutdown
                        Write-Host ""
                        Write-Host "  █ Shutdown sent." -ForegroundColor $t.Success
                        Reset-StatusCache
                    }
                    Pause-Screen $t
                }
                }
                [Console]::CursorVisible = $false
            }
        }
    }
}

# ---------------- Pi-hole ----------------
# Reads through the Pi-hole CLI's own API client inside the container
# (`pihole api`), so there is no app password to store or rotate anywhere.
$Global:PiholePortCache = @{}

# Both overridable per server in the config; these are the stock Pi-hole values.
function Get-PiholeContainer($server) {
    if ($server.PiholeContainer) { return [string]$server.PiholeContainer }
    return $Global:Cmd.Pihole
}

# Asks docker which host port maps to the container's port 80, so nobody has
# to hardcode 8080 (or 80, or whatever they picked) to match one setup.
function Get-PiholePort($server) {
    if ($server.PiholePort) { return [int]$server.PiholePort }
    if ($Global:PiholePortCache.ContainsKey($server.IP)) {
        return $Global:PiholePortCache[$server.IP]
    }
    $target = $server.User + "@" + $server.IP
    $cmd = "docker port " + (Get-PiholeContainer $server) + " 80/tcp 2>/dev/null | head -1"
    $raw = ssh -o BatchMode=yes -o ConnectTimeout=6 $target $cmd 2>$null
    $port = 80
    if ($raw) {
        $m = [regex]::Match(($raw -join ""), ':(\d+)\s*$')
        if ($m.Success) { $port = [int]$m.Groups[1].Value }
    }
    $Global:PiholePortCache[$server.IP] = $port
    return $port
}

function Get-PiholeUrl($server) {
    $port = Get-PiholePort $server
    if ($port -eq 80) { return "http://" + $server.IP + "/admin" }
    return "http://" + $server.IP + ":" + $port + "/admin"
}

# Both endpoints in one SSH call - the handshake costs about a second, so two
# separate calls double the wait for no reason.
function Get-PiholeSnapshot($target, $c) {
    $cmd = "docker exec " + $c + " pihole api stats/summary 2>/dev/null" +
           "; echo '<<SPLIT>>'; " +
           "docker exec " + $c + " pihole api dns/blocking 2>/dev/null"
    # -o options: fail fast instead of hanging the menu on a dead host, and
    # 2>$null keeps ssh's own errors from painting over the panel
    $raw = ssh -o BatchMode=yes -o ConnectTimeout=6 $target $cmd 2>$null
    if (-not $raw) { return $null }
    $parts = (($raw -join "`n") -split "<<SPLIT>>")
    $out = @{ Summary = $null; Blocking = $null }
    if ($parts.Count -ge 1) { try { $out.Summary  = $parts[0] | ConvertFrom-Json } catch { } }
    if ($parts.Count -ge 2) { try { $out.Blocking = $parts[1] | ConvertFrom-Json } catch { } }
    return $out
}

function Show-PiholeStatus($server, $t) {
    $target = $server.User + "@" + $server.IP

    Show-EntryHeader "PI-HOLE STATUS" $t
    Write-TextRow "   ░▒▓ Querying the container ..." $t $t.Warn
    Write-PanelBottom $t

    $snap = Get-PiholeSnapshot $target (Get-PiholeContainer $server)
    if ($null -eq $snap) {
        $sum = $null
        $blk = $null
    } else {
        $sum = $snap.Summary
        $blk = $snap.Blocking
    }

    Show-EntryHeader "PI-HOLE STATUS" $t
    if ($null -eq $sum) {
        Write-TextRow "   ░ No answer from the Pi-hole container." $t $t.Danger
        Write-TextRow ("   ░ Check: docker exec " + (Get-PiholeContainer $server) + " pihole status") $t $t.Shadow
        Write-PanelBottom $t
        Pause-Screen $t
        return
    }

    $q = $sum.queries
    $pct = [Math]::Round($q.percent_blocked, 1)

    if ($null -eq $blk) {
        $state = "unknown"
        $stateColor = $t.Shadow
    } elseif ($blk.blocking -eq "enabled") {
        $state = "enabled"
        $stateColor = $t.Success
    } else {
        $state = [string]$blk.blocking
        $stateColor = $t.Danger
    }

    Write-Row @( (Seg "   ▓ Blocking     : " $t.Text), (Seg ("█ " + $state) $stateColor) ) $t
    Write-TextRow ("   ▓ Queries      : " + ("{0:N0}" -f $q.total)) $t $t.Text
    Write-Row @(
        (Seg "   ▓ Blocked      : " $t.Text),
        (Seg ("{0:N0}" -f $q.blocked) $t.Danger),
        (Seg ("   " + $pct + "%") $t.Accent)
    ) $t
    Write-TextRow ("   ▓ Cached       : " + ("{0:N0}" -f $q.cached)) $t $t.Text
    Write-TextRow ("   ▓ Forwarded    : " + ("{0:N0}" -f $q.forwarded)) $t $t.Text
    Write-TextRow ("   ▓ Clients      : " + ("{0:N0}" -f $sum.clients.active) + " active") $t $t.Text
    Write-TextRow ("   ▓ Blocklist    : " + ("{0:N0}" -f $sum.gravity.domains_being_blocked) + " domains") $t $t.Text
    Write-TextRow ("   ▓ Web UI       : " + (Get-PiholeUrl $server)) $t $t.Shadow
    Write-PanelBottom $t
    Pause-Screen $t
}

function Show-PiholeMenu($server, $t) {
    $target  = $server.User + "@" + $server.IP
    $items   = @("Status", "Live dashboard", "Open web UI in browser", "Back")
    $sel     = 0

    while ($true) {
        $t = Get-Theme
        Show-EntryHeader "PI-HOLE" $t
        for ($i = 0; $i -lt $items.Count; $i++) {
            if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
            $segs = @(
                (Seg $marker $t.Accent),
                (Seg ("[{0}] {1}" -f ($i + 1), $items[$i]) $t.Text)
            )
            Write-Row $segs $t -Selected:($i -eq $sel)
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Run    [B] Back" $t $t.Text
        Write-TextRow ("   " + (Get-PiholeUrl $server)) $t $t.Shadow
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $items.Count - 1) { $sel++ } }
        if ($key -eq "Enter") {
            $choice = $items[$sel]
            if ($choice -eq "Back") { return }
            if ($choice -eq "Status") {
                Show-PiholeStatus $server $t
            }
            if ($choice -eq "Live dashboard") {
                Enter-AppConsole
                ssh -t $target $Global:Cmd.PiholeTui
                Exit-AppConsole
            }
            if ($choice -eq "Open web UI in browser") {
                # this runs on the Windows box, not over SSH, so it really can
                # open a browser - the remote TUI only prints the URL
                Start-Process (Get-PiholeUrl $server)
            }
        }
    }
}

function Invoke-DeployMenu($server, $t) {
    $target = $server.User + "@" + $server.IP
    $sitesRaw = ssh $target ("ls " + $Global:Cmd.SitesDir)
    $sites = @($sitesRaw -split "`n" | Where-Object { $_ -ne "" })

    if ($sites.Count -eq 0) {
        Write-Host ""
        Write-Host "  ░ No sites found." -ForegroundColor $t.Warn
        Pause-Screen $t
        return
    }

    $sel = 0
    while ($true) {
        $t = Get-Theme
        Set-ThemeConsole
        Write-Host ""
        Show-Title $t
        Write-PanelTop $t
        Write-TabRow @("SELECT SITE TO DEPLOY") 0 $t
        Write-PanelMid $t
        for ($i = 0; $i -lt $sites.Count; $i++) {
            if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
            $segs = @(
                (Seg $marker $t.Accent),
                (Seg ("[{0}] {1}" -f ($i + 1), $sites[$i]) $t.Text)
            )
            Write-Row $segs $t -Selected:($i -eq $sel)
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Deploy    [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $sites.Count - 1) { $sel++ } }
        if ($key -eq "Enter") {
            $site = $sites[$sel]
            Write-Host ""
            Write-Host ("  ▓ Deploying " + $site + " ...") -ForegroundColor $t.Success
            $remoteCmd = $Global:Cmd.Deploy -f ($Global:Cmd.SitesDir + "/" + $site)
            ssh $target $remoteCmd
            Pause-Screen $t
            return
        }
    }
}

# ---------------- Game servers ----------------
# Finds every game server on a box, running or not, and opens a tool menu that
# depends on the game. What a game offers is $Global:GameCatalog; what each
# tool runs on the server is $Global:GameScript.

# Needs: "up" / "down" hides a tool unless the server is in that state.
$Global:GameCatalog = @(
    @{ Key = "minecraft"; Label = "Minecraft"; Image = "itzg/minecraft-server"; Tools = @(
        @{ Key = "players";  Label = "Players online";      Needs = "up" },
        @{ Key = "mobs";     Label = "Mobs loaded";         Needs = "up" },
        @{ Key = "perf";     Label = "Performance";         Needs = "up" },
        @{ Key = "say";      Label = "Send a chat message"; Needs = "up" },
        @{ Key = "console";  Label = "Server console";      Needs = "up" },
        @{ Key = "log";      Label = "Live log";            Needs = "up" },
        @{ Key = "backups";  Label = "Backups";             Needs = "any" },
        @{ Key = "start";    Label = "Start";               Needs = "down" },
        @{ Key = "restart";  Label = "Restart";             Needs = "up" },
        @{ Key = "stop";     Label = "Stop";                Needs = "up" }
    ) },
    # no remote console exists for Valheim, so no mobs, chat or console here
    @{ Key = "valheim"; Label = "Valheim"; Image = "lloesche/valheim-server"; Tools = @(
        @{ Key = "players";  Label = "Players online";      Needs = "up" },
        @{ Key = "perf";     Label = "Performance";         Needs = "up" },
        @{ Key = "log";      Label = "Live log";            Needs = "up" },
        @{ Key = "backups";  Label = "Backups";             Needs = "any" },
        @{ Key = "start";    Label = "Start";               Needs = "down" },
        @{ Key = "restart";  Label = "Restart";             Needs = "up" },
        @{ Key = "stop";     Label = "Stop";                Needs = "up" }
    ) }
)

# Bash, run on the server. {C} = container, {D} = its compose folder.
# Output is one record per line, fields split by "|".
$Global:GameScript = @{

    # name|game|folder|memory setting|state|health|reply to "list"
    Find = @'
emit() {
  local st h pl=""
  st=$(docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null) || st=absent
  h=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$1" 2>/dev/null)
  if [ "$2" = minecraft ] && [ "$st" = running ]; then
    pl=$(timeout 6 docker exec "$1" rcon-cli list 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\r|' | tr '\n' ' ')
  fi
  echo "$1|$2|$3|$4|$st|$h|$pl"
}
game() { case "$1" in {IMAGES} *) return 1;; esac; }
seen=" "
for d in {DIRS}; do
  f="$d/compose.yml"; [ -f "$f" ] || continue
  mem=$(grep -oE '\bMEMORY[:=] *"?[0-9]+[GgMm]' "$f" | grep -oE '[0-9]+[GgMm]$' | head -1)
  while read -r img name; do
    g=$(game "$img") || continue
    seen="$seen$name "; emit "$name" "$g" "${d%/}" "$mem"
  done < <(awk '$1=="image:"{i=$2} $1=="container_name:"{print i, $2}' "$f" | tr -d "\"'\r")
done
while read -r name img; do
  g=$(game "$img") || continue
  case "$seen" in *" $name "*) continue;; esac
  emit "$name" "$g" "" ""
done < <(docker ps -a --format '{{.Names}} {{.Image}}')
true
'@

    # name|dimension|x y z|health
    MinecraftPlayers = @'
r() { timeout 10 docker exec {C} rcon-cli "$1" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\r'; }
l=$(r list | tr '\n' ' '); case "$l" in *online:*) echo "#ok";; *) exit 0;; esac
echo "${l##*online:}" | tr ',' '\n' | grep -oE '[A-Za-z0-9_]+ *$' | tr -d ' ' | while read -r p; do
  dim=$(r "data get entity $p Dimension" < /dev/null | grep -oE '"[^"]+"' | tail -1 | tr -d '"')
  pos=$(r "data get entity $p Pos" < /dev/null | grep -oE '\[-?[0-9][^]]*\]' | tail -1 | tr -d '[]d,' | awk '{printf "%d %d %d",$1,$2,$3}')
  hp=$(r "data get entity $p Health" < /dev/null | grep -oE '[0-9.]+f *$' | tr -d 'f ')
  echo "$p|$dim|$pos|$hp"
done
'@

    # Valheim answers no queries, so this replays joins and leaves from the log
    ValheimPlayers = @'
docker logs --since "$(docker inspect -f '{{.State.StartedAt}}' {C})" {C} 2>&1 | tr -d '\r' | awk '
  /Game server connected/       { split("",on); split("",nm); id="" }
  /Got handshake from client/   { id=$NF; on[id]=1 }
  /Got character ZDOID from/    { n=$0; sub(/.*ZDOID from /,"",n); sub(/ : .*/,"",n)
                                  for (k in nm) if (nm[k]==n) next
                                  if (id in on && !(id in nm)) nm[id]=n }
  /Closing socket/              { delete on[$NF]; delete nm[$NF] }
  END { print "#ok"; for (k in on) print ((k in nm) ? nm[k] : "joining ...") "|||" }'
'@

    # count|type id. Modded servers have an entity list command; vanilla does
    # not, so there each mob type in the server jar is counted in one batch.
    MinecraftMobs = @'
r() { timeout 20 docker exec -i {C} rcon-cli 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g; s/^\(> \)*//' | tr -d '\r'; }
dims="minecraft:overworld minecraft:the_nether minecraft:the_end"
more=$(echo 'execute as @a run data get entity @s Dimension' | r | grep -oE '"[a-z0-9_.-]+:[a-z0-9_./-]+"' | tr -d '"')
dims=$(printf '%s\n' $dims $more | sort -u)
for cmd in neoforge forge; do
  out=$(for d in $dims; do echo "execute in $d run $cmd entity list"; done | r)
  if echo "$out" | grep -q '^ *Total:'; then
    echo "#ok"
    echo "$out" | awk 'match($0,/^ *[0-9]+: [a-z0-9_.-]+:/){n=$1; sub(/:$/,"",n); c[$2]+=n} END{for(t in c) print c[t] "|" t}' | grep -v '|minecraft:player$' | sort -t'|' -k1,1nr -k2
    exit 0
  fi
done
src=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' {C})
jar=$(ls -t "$src"/versions/*/server-*.jar 2>/dev/null | head -1); [ -n "$jar" ] || exit 0
types=$(python3 -c "
import re, sys, zipfile
hits = (re.fullmatch(r'data/minecraft/loot_tables?/entities/([a-z_]+)\.json', n) for n in zipfile.ZipFile(sys.argv[1]).namelist())
print(' '.join(sorted({m.group(1) for m in hits if m} - {'player', 'armor_stand', 'mannequin'} | {'item'})))" "$jar")
res=$(for t in $types; do echo "execute if entity @e[type=$t]"; done | r | grep -E '^Test (passed|failed)')
[ "$(echo "$res" | wc -l)" = "$(echo $types | wc -w)" ] || exit 0
echo "#ok"
paste -d'|' <(echo "$res" | sed -E 's/.*[Cc]ount: *([0-9]+).*/\1/; s/^Test failed.*/0/') <(printf 'minecraft:%s\n' $types) | grep -v '^0|' | sort -t'|' -k1,1nr -k2
'@

    # key|value
    Performance = @'
r() { timeout 10 docker exec {C} rcon-cli "$1" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\r' | tr '\n' ' '; }
docker stats --no-stream --format 'cpu|{{.CPUPerc}}
mem|{{.MemUsage}}' {C}
echo "started|$(docker inspect -f '{{.State.StartedAt}}' {C})"
echo "free|$(free -m | awk '/^Mem:/{print $7}')"
echo "cores|$(nproc)"
if [ "{GAME}" = minecraft ]; then
  q=$(r "tick query")
  ms=$(echo "$q" | grep -oE 'per tick: [0-9.]+' | grep -oE '[0-9.]+$')
  [ -n "$ms" ] || ms=$(r "forge tps" | grep -oE 'Overall.*' | grep -oE '[0-9.]+ ?ms' | tail -1 | tr -d ' ms')
  echo "mspt|$ms"
  echo "p95|$(echo "$q" | grep -oE 'P95: [0-9.]+' | grep -oE '[0-9.]+$')"
fi
'@

    # date|name, newest first. Folders come from the compose file, so it also
    # works while the server is down. /backups is the mc-backup container,
    # /config/backups is Valheim's own, simplebackups is the Minecraft mod.
    Backups = @'
f="{D}/compose.yml"; [ -f "$f" ] || exit 0
echo "#ok"
dirs=$(tr -d "\"'\r" < "$f" | awk '$1=="-"{split($2,p,":")
  if(p[2]=="/backups") print p[1]; if(p[2]=="/config") print p[1] "/backups"; if(p[2]=="/data") print p[1] "/simplebackups"}' | sort -u)
for b in $dirs; do [ -d "$b" ] && echo "#dir|$b"; done
for b in $dirs; do
  case "$b" in
    */simplebackups) find "$b" -name '*.zip' -printf '%TY-%Tm-%Td %TH:%TM|%f\n' 2>/dev/null;;
    *) find "$b" -mindepth 1 -maxdepth 1 ! -name '.*' ! -type l -printf '%TY-%Tm-%Td %TH:%TM|%f\n' 2>/dev/null;;
  esac
done | sort -t'|' -k2 -r | head -60
'@

    # rcon-cli has its own prompt, but Ctrl+C does not leave it. No double
    # quotes in here: PowerShell 5.1 drops them. set -f keeps a "*" as typed.
    Console = 'set -f; while read -erp \>\  c; do [[ -z $c ]] && continue; [[ $c = exit ]] && break; history -s $c; rcon-cli $c; echo; done'

    Free = @'
free -m | awk '/^Mem:/{print $7}'
'@
}

# Sends a script as base64: quotes survive PowerShell 5.1's argument passing,
# and the CRs this CRLF file puts in the text above never reach bash.
# $null means the box did not answer.
function Get-RemoteCommand($script) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($script -replace "`r", ""))
    return "echo " + [Convert]::ToBase64String($bytes) + " | base64 -d | bash"
}

function Invoke-Remote($server, $script) {
    $target = $server.User + "@" + $server.IP
    $raw = ssh -o BatchMode=yes -o ConnectTimeout=6 $target (Get-RemoteCommand $script) 2>$null
    if ($LASTEXITCODE -eq 255) { return $null }
    return ,@($raw | Where-Object { $_ })
}

function Expand-GameScript($name, $game) {
    return $Global:GameScript[$name].Replace("{C}", $game.Name).Replace("{D}", $game.Dir).Replace("{GAME}", $game.Game)
}

# Data rows only, or $null when the script never reached its "#ok" line - that
# keeps "nobody is on" apart from "the server did not answer".
function Get-GameRows($server, $game, $name) {
    $lines = Invoke-Remote $server (Expand-GameScript $name $game)
    if ($null -eq $lines -or $lines -notcontains "#ok") { return $null }
    return ,@($lines | Where-Object { $_ -ne "#ok" })
}

function Get-GameType($key) {
    foreach ($g in $Global:GameCatalog) { if ($g.Key -eq $key) { return $g } }
    return $null
}

# $null = box unreachable, empty = no game servers on it.
function Get-GameServers($server) {
    $images = ""
    foreach ($g in $Global:GameCatalog) { $images += $g.Image + "|" + $g.Image + ":*) echo " + $g.Key + ";; " }
    $script = $Global:GameScript.Find.Replace("{IMAGES}", $images).Replace("{DIRS}", $Global:Cmd.ComposeDirs)
    $lines = Invoke-Remote $server $script
    if ($null -eq $lines) { return $null }
    $list = @()
    foreach ($line in $lines) {
        $f = $line -split '\|'
        if ($f.Count -lt 7) { continue }
        # these two end up inside remote commands
        if ($f[0] -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { continue }
        if ($f[2] -notmatch '^[A-Za-z0-9_./-]*$') { continue }
        $on = $null; $max = $null
        if ($f[6] -match '(\d+)\D+?(\d+) players online') { $on = [int]$matches[1]; $max = [int]$matches[2] }
        $list += @{ Name = $f[0]; Game = $f[1]; Dir = $f[2]; Memory = $f[3]; State = $f[4]; Health = $f[5]; Online = $on; Max = $max }
    }
    return ,@($list | Sort-Object @{Expression={$_.State -ne "running"}}, @{Expression={$_.Name}})
}

function Test-GameUp($game) { return ($game.State -eq "running" -or $game.State -eq "restarting") }

function Get-GameStateSegment($game, $t) {
    if ($game.State -eq "restarting") { return (Seg "▒ CRASHING" $t.Danger) }
    if ($game.State -ne "running")    { return (Seg "░ OFFLINE" $t.Danger) }
    if ($null -ne $game.Online)       { return (Seg ("█ ONLINE  " + $game.Online + "/" + $game.Max + " on") $t.Success) }
    # Valheim has no player query, so running is all there is to say
    if ($game.Game -ne "minecraft")   { return (Seg "█ RUNNING" $t.Success) }
    if ($game.Health -eq "starting")  { return (Seg "▒ STARTING" $t.Warn) }
    return (Seg "▒ NOT ANSWERING" $t.Warn)
}

# Scrolling read-only list. $load returns @{ Rows; Note } or $null on failure;
# a row is an array of segments. [R] runs $load again.
function Show-GameList($title, $server, $game, $load, $t) {
    $top  = 0
    $data = $null
    $dirty = $true
    while ($true) {
        $t = Get-Theme
        if ($dirty) {
            Show-EntryHeader $title $t
            Write-TextRow ("   ░▒▓ Asking " + $game.Name + " ...") $t $t.Warn
            Write-PanelBottom $t
            $data  = & $load $server $game $t
            $dirty = $false
            $top   = 0
        }
        $rows = @()
        if ($null -ne $data) { $rows = @($data.Rows) }
        $page = [Math]::Max(5, $Host.UI.RawUI.WindowSize.Height - 22)
        $maxTop = [Math]::Max(0, $rows.Count - $page)
        if ($top -gt $maxTop) { $top = $maxTop }

        Show-EntryHeader $title $t
        if ($null -eq $data) {
            Write-TextRow ("   ░ No answer from " + $game.Name + ".") $t $t.Danger
            Write-TextRow "   ░ It may still be starting up - [R] tries again." $t $t.Shadow
        } else {
            Write-TextRow ("   ▓ " + $data.Note) $t $t.Accent
            $last = [Math]::Min($rows.Count, $top + $page) - 1
            for ($i = $top; $i -le $last; $i++) { Write-Row $rows[$i].Segs $t }
            if ($rows.Count -gt $page) {
                Write-TextRow ("   ░ showing {0}-{1} of {2}" -f ($top + 1), ($last + 1), $rows.Count) $t $t.Shadow
            }
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Scroll    [R] Refresh    [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape" -or $key -eq "Enter") { return }
        if ($key -eq "R")        { $dirty = $true }
        if ($key -eq "Up")       { if ($top -gt 0) { $top-- } }
        if ($key -eq "Down")     { if ($top -lt $maxTop) { $top++ } }
        if ($key -eq "PageUp")   { $top = [Math]::Max(0, $top - $page) }
        if ($key -eq "PageDown") { $top = [Math]::Min($maxTop, $top + $page) }
    }
}

# "minecraft:zombie_villager" -> "Zombie villager"
function Format-GameId($id) {
    $s = (($id -split ':')[-1] -replace '[_/]', ' ').Trim()
    if (-not $s) { return $id }
    return $s.Substring(0, 1).ToUpper() + $s.Substring(1)
}

function Get-GamePlayers($server, $game, $t) {
    $name = "MinecraftPlayers"
    if ($game.Game -eq "valheim") { $name = "ValheimPlayers" }
    $lines = Get-GameRows $server $game $name
    if ($null -eq $lines) { return $null }
    $rows = @()
    foreach ($line in $lines) {
        $f = $line -split '\|'
        $where = ""
        if ($f[1]) { $where = Format-GameId $f[1] }
        $hp = ""
        if ($f[3]) { $hp = [string][Math]::Ceiling([double]::Parse($f[3], [Globalization.CultureInfo]::InvariantCulture)) + " hp" }
        $rows += @{ Segs = @(
            (Seg ("   " + (Fit $f[0] 18)) $t.Text),
            (Seg (Fit $where 15) $t.Shadow),
            (Seg (Fit $f[2] 18) $t.Text),
            (Seg $hp $t.Success)
        ) }
    }
    $note = "Nobody is on."
    if ($rows.Count -gt 0) { $note = [string]$rows.Count + " online" }
    return @{ Rows = $rows; Note = $note }
}

function Get-GameMobs($server, $game, $t) {
    $lines = Get-GameRows $server $game "MinecraftMobs"
    if ($null -eq $lines) { return $null }
    $rows = @(); $total = 0
    foreach ($line in $lines) {
        $f = $line -split '\|'
        $n = [int]$f[0]
        $total += $n
        $rows += @{ Segs = @(
            (Seg ("{0,8}  " -f $n) $t.Accent),
            (Seg (Fit (Format-GameId $f[1]) 30) $t.Text),
            (Seg (Fit ($f[1] -split ':')[0] 20) $t.Shadow)
        ) }
    }
    return @{ Rows = $rows; Note = ("{0:N0} loaded, {1} kinds (only areas that are loaded)" -f $total, $rows.Count) }
}

function Get-GameBackups($server, $game, $t) {
    $lines = Get-GameRows $server $game "Backups"
    if ($null -eq $lines) { return $null }
    $rows = @(); $dir = $null
    foreach ($line in $lines) {
        $f = $line -split '\|'
        if ($f[0] -eq "#dir") { $dir = $f[1]; continue }
        $rows += @{ Segs = @( (Seg ("   " + (Fit $f[1] 40)) $t.Text), (Seg $f[0] $t.Shadow) ) }
    }
    $note = "No backups are set up for this server."
    if ($dir) { $note = [string]$rows.Count + " backups, newest first" }
    if ($rows.Count -ge 60) { $note = "Newest 60 backups" }
    return @{ Rows = $rows; Note = $note }
}

function Get-GamePerf($server, $game, $t) {
    $lines = Invoke-Remote $server (Expand-GameScript "Performance" $game)
    if ($null -eq $lines) { return $null }
    $v = @{}
    foreach ($line in $lines) { $f = $line -split '\|', 2; if ($f.Count -eq 2) { $v[$f[0]] = $f[1].Trim() } }
    if (-not $v.cpu) { return $null }
    $inv  = [Globalization.CultureInfo]::InvariantCulture
    $rows = @()
    $note = "Running"
    if ($v.mspt) {
        $ms  = [double]::Parse($v.mspt, $inv)
        $tps = 20.0
        if ($ms -gt 50) { $tps = 1000 / $ms }
        $color = $t.Success; $note = "Running at full speed"
        if ($tps -lt 19) { $color = $t.Warn;   $note = "Running a bit slow" }
        if ($tps -lt 15) { $color = $t.Danger; $note = "Lagging" }
        $rows += @{ Segs = @( (Seg "   ▓ Speed       : " $t.Text), (Seg ("{0:N1} of 20 TPS" -f $tps) $color) ) }
        $rows += @{ Segs = @( (Seg ("   ▓ Tick time   : {0:N1} ms  (lag starts at 50)" -f $ms) $t.Text) ) }
        if ($v.p95) { $rows += @{ Segs = @( (Seg ("   ▓ Slow ticks  : " + $v.p95 + " ms  (1 in 20 is slower)") $t.Text) ) } }
    } elseif ($game.Game -eq "minecraft") {
        $note = "Running, but the console is not answering"
    }
    $cpu = [double]::Parse(($v.cpu -replace '%', ''), $inv)
    $rows += @{ Segs = @( (Seg ("   ▓ CPU         : {0:N1} of {1} cores" -f ($cpu / 100), $v.cores) $t.Text) ) }
    $rows += @{ Segs = @( (Seg ("   ▓ Memory      : " + (($v.mem -split '/')[0].Trim() -replace 'iB', 'B')) $t.Text) ) }
    $rows += @{ Segs = @( (Seg ("   ▓ Free on box : {0:N1} GB" -f ([int]$v.free / 1024)) $t.Text) ) }
    $began = [datetime]::MinValue
    if ([datetime]::TryParse($v.started, $inv, [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$began)) {
        $up = [datetime]::UtcNow - $began
        $rows += @{ Segs = @( (Seg ("   ▓ Up for      : {0}d {1}h {2}m" -f [int][Math]::Floor($up.TotalDays), $up.Hours, $up.Minutes) $t.Text) ) }
    }
    return @{ Rows = $rows; Note = $note }
}

function Send-GameMessage($server, $game, $t) {
    Show-EntryHeader "SEND A CHAT MESSAGE" $t
    Write-TextRow ("   ▓ Everyone on " + $game.Name + " will see it.") $t $t.Text
    Write-TextRow "   ░ [Esc] backs out" $t $t.Shadow
    Write-PanelBottom $t
    $msg = Read-Field "Message" "" $t
    if ($null -eq $msg) { return }
    $quoted = "'say " + $msg.Replace("'", "'\''") + "'"
    $out = Invoke-Remote $server ("timeout 10 docker exec " + $game.Name + " rcon-cli " + $quoted + " >/dev/null 2>&1 && echo sent")
    Write-Host ""
    if ($null -ne $out -and $out -contains "sent") { Write-Host "  █ Sent." -ForegroundColor $t.Success }
    else { Write-Host "  ░ Not sent - the server did not answer." -ForegroundColor $t.Danger }
    Pause-Screen $t
}

function Get-GamePowerCommand($game, $action) {
    if (-not $game.Dir) { return "docker " + $action + " " + $game.Name }
    $verb = @{ start = "up -d"; stop = "stop"; restart = "restart" }[$action]
    return "cd " + $game.Dir + " && docker compose " + $verb
}

# Who is on is checked fresh here, not taken from the menu: stopping a server
# under someone is the one mistake this screen exists to prevent.
# $false means the user backed out and nothing was run.
function Invoke-GamePower($server, $game, $action, $t) {
    $title = $action.ToUpper() + " SERVER"
    Show-EntryHeader $title $t
    Write-TextRow "   ░▒▓ Checking first ..." $t $t.Warn
    Write-PanelBottom $t

    $warn = @(); $info = @()
    if ($action -eq "start") {
        $free = Invoke-Remote $server $Global:GameScript.Free
        if ($null -ne $free -and $free.Count -gt 0) {
            $gb = [int]$free[0] / 1024
            $info += ("Free memory on the box: {0:N1} GB" -f $gb)
            if ($game.Memory -match '^(\d+)([GgMm])$') {
                $need = [double]$matches[1]
                if ($matches[2] -match '[Mm]') { $need = $need / 1024 }
                $info += ("This server is set to use: {0:N1} GB, plus some overhead" -f $need)
                # Java uses a few GB past its setting once a modded world is loaded
                if ($gb -lt $need + 3) { $warn += "That may not fit. The box could run out of memory." }
            }
        }
    } else {
        $who = Get-GamePlayers $server $game $t
        if ($null -eq $who)               { $warn += "Could not check who is on." }
        elseif (@($who.Rows).Count -gt 0) {
            $names = @($who.Rows | ForEach-Object { $_.Segs[0].Text.Trim() }) -join ", "
            $warn += [string]@($who.Rows).Count + " ON RIGHT NOW: " + $names
        }
        else { $info += "Nobody is on." }
    }

    Show-EntryHeader $title $t
    Write-TextRow ("   ▓ " + $game.Name) $t $t.Text
    foreach ($l in $info) { Write-TextRow ("   ▓ " + $l) $t $t.Text }
    foreach ($l in $warn) { Write-TextRow ("   █ " + $l) $t $t.Danger }
    Write-TextRow "   ░ [Esc] or [n] backs out" $t $t.Shadow
    Write-PanelBottom $t
    $verb = $action.Substring(0, 1).ToUpper() + $action.Substring(1)
    if (-not (Read-Confirm ($verb + " " + $game.Name + "?") $t)) { return $false }

    Write-Host ""
    if ($action -ne "start") { Write-Host "  ▓ Saving and shutting down can take a few minutes ..." -ForegroundColor $t.Text }
    $target = $server.User + "@" + $server.IP
    ssh -o BatchMode=yes -o ConnectTimeout=6 $target (Get-GamePowerCommand $game $action) | Out-Host
    $ok = ($LASTEXITCODE -eq 0)
    Write-Host ""
    if ($ok) { Write-Host ("  █ " + $verb + " done.") -ForegroundColor $t.Success }
    else     { Write-Host ("  ░ " + $verb + " failed - the lines above say why.") -ForegroundColor $t.Danger }
    Pause-Screen $t
    return $true
}

function Invoke-GameTool($server, $game, $key, $t) {
    $target = $server.User + "@" + $server.IP
    switch ($key) {
        "players" { Show-GameList "PLAYERS ONLINE" $server $game ${function:Get-GamePlayers} $t }
        "mobs"    { Show-GameList "MOBS LOADED"    $server $game ${function:Get-GameMobs}    $t }
        "perf"    { Show-GameList "PERFORMANCE"    $server $game ${function:Get-GamePerf}    $t }
        "backups" { Show-GameList "BACKUPS"        $server $game ${function:Get-GameBackups} $t }
        "say"     { Send-GameMessage $server $game $t }
        "console" {
            Enter-AppConsole
            Clear-Host
            Write-Host ("  ▓ " + $game.Name + " console - type a command like: list") -ForegroundColor $t.Accent
            Write-Host "  ▓ [Ctrl+C] comes back here. The server keeps running." -ForegroundColor $t.Accent
            ssh -t $target ("docker exec -it " + $game.Name + " bash -c '" + $Global:GameScript.Console + "'")
            Exit-AppConsole
        }
        "log" {
            Enter-AppConsole
            Clear-Host
            Write-Host "  ▓ Live log - [Ctrl+C] comes back here. The server keeps running." -ForegroundColor $t.Accent
            ssh -t $target ("docker logs -f --tail 100 " + $game.Name)
            Exit-AppConsole
        }
    }
}

function Show-GameMenu($server, $game, $t) {
    $sel = 0
    while ($true) {
        $t     = Get-Theme
        $type  = Get-GameType $game.Game
        $state = "down"
        if (Test-GameUp $game) { $state = "up" }
        $tools = @($type.Tools | Where-Object { $_.Needs -eq "any" -or $_.Needs -eq $state })
        if ($sel -gt $tools.Count) { $sel = $tools.Count }

        Show-EntryHeader $game.Name.ToUpper() $t
        Write-Row @( (Seg ("   ▓ " + (Fit $type.Label 14)) $t.Text), (Get-GameStateSegment $game $t) ) $t
        Write-PanelMid $t
        for ($i = 0; $i -le $tools.Count; $i++) {
            $label = "Back"
            if ($i -lt $tools.Count) { $label = $tools[$i].Label }
            if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
            Write-Row @( (Seg $marker $t.Accent), (Seg ("[{0}] {1}" -f ($i + 1), $label) $t.Text) ) $t -Selected:($i -eq $sel)
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Run    [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $tools.Count) { $sel++ } }
        if ($key -eq "Enter") {
            if ($sel -ge $tools.Count) { return }
            $tool = $tools[$sel].Key
            if (@("start", "stop", "restart") -contains $tool) {
                # once it ran, the state - and with it this menu - is stale
                if (Invoke-GamePower $server $game $tool $t) { return }
            } else {
                Invoke-GameTool $server $game $tool $t
            }
        }
    }
}

function Show-GamesScreen($server, $t) {
    $sel   = 0
    $games = $null
    $dirty = $true
    while ($true) {
        $t = Get-Theme
        if ($dirty) {
            Show-EntryHeader "GAME SERVERS" $t
            Write-TextRow ("   ░▒▓ Looking on " + $server.Name + " ...") $t $t.Warn
            Write-PanelBottom $t
            $games = Get-GameServers $server
            $dirty = $false
        }
        $count = @($games).Count
        if ($null -eq $games) { $count = 0 }
        if ($sel -ge $count) { $sel = [Math]::Max(0, $count - 1) }

        Show-EntryHeader "GAME SERVERS" $t
        if ($null -eq $games) {
            Write-TextRow ("   ░ " + $server.Name + " did not answer.") $t $t.Danger
        } elseif ($count -eq 0) {
            Write-TextRow "   ░ No game servers on this box." $t $t.Warn
        }
        for ($i = 0; $i -lt $count; $i++) {
            if ($i -eq $sel) { $marker = "██ " } else { $marker = "   " }
            Write-Row @(
                (Seg $marker $t.Accent),
                (Seg ("[{0}] " -f ($i + 1)) $t.Text),
                (Seg (Fit $games[$i].Name 32) $t.Text),
                (Get-GameStateSegment $games[$i] $t)
            ) $t -Selected:($i -eq $sel)
        }
        Write-PanelBottom $t
        Write-Host ""
        Write-PanelTop $t
        Write-TextRow " ▓ [Up/Dn] Move    [Enter] Open    [R] Refresh    [B] Back" $t $t.Text
        Write-PanelBottom $t

        $key = Read-NavKey
        if ($key -eq "B" -or $key -eq "Escape") { return }
        if ($key -eq "R")    { $dirty = $true }
        if ($key -eq "Up")   { if ($sel -gt 0) { $sel-- } }
        if ($key -eq "Down") { if ($sel -lt $count - 1) { $sel++ } }
        if ($key -eq "Enter" -and $count -gt 0) {
            Show-GameMenu $server $games[$sel] $t
            $dirty = $true
        }
    }
}

# ================= MAIN LOOP =================

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
Import-HlConfig
Initialize-Font

[Console]::CursorVisible = $false
Set-CtrlCAsKey $true
$mainSel   = 0
$mainTab   = 0
$actionCol = 0     # 0 = [ + ], 1 = [ - ] on the action row

while ($true) {
    $count = @($Global:Servers).Count
    if ($mainSel -gt $count) { $mainSel = $count }
    if ($mainSel -lt 0) { $mainSel = 0 }
    $onActionRow = ($mainSel -eq $count)

    Show-MainMenu $mainSel $mainTab $actionCol
    $key = Read-NavKey -Top

    if ($key -eq "Q" -or $key -eq "Escape") { Export-HlConfig; Set-CtrlCAsKey $false; [Console]::CursorVisible = $true; Clear-Host; break }
    if ($key -eq "R") { Reset-StatusCache; continue }
    if ($key -eq "PageUp"   -or $key -eq "]") { Set-FontSize ($Global:FontSize + 2); continue }
    if ($key -eq "PageDown" -or $key -eq "[") { Set-FontSize ($Global:FontSize - 2); continue }
    if ($key -eq "T") {
        $Global:ThemeIndex = ($Global:ThemeIndex + 1) % $Global:ThemeNames.Count
        Export-HlConfig
        continue
    }
    if ($key -eq "Tab") { $mainTab = ($mainTab + 1) % $Global:MainTabs.Count; continue }

    if ($mainTab -eq 1) {
        if ($key -eq "Left" -or $key -eq "Right") { $mainTab = 0; continue }
        [void](Invoke-ThemeKey $key)
        if ($key -eq "Enter") { $mainTab = 0 }
        continue
    }

    # --- SERVERS tab ---
    if ($key -eq "+" -or $key -eq "=") { Show-AddServerScreen (Get-Theme); continue }
    if ($key -eq "E") { Show-EditServerScreen (Get-Theme); continue }
    if ($key -eq "-" -or $key -eq "_" -or $key -eq "Delete") { Show-DeleteServerScreen (Get-Theme); continue }

    if ($key -eq "Left" -or $key -eq "Right") {
        # on the action row the arrows walk the buttons; elsewhere they change tab
        if ($onActionRow) {
            if ($key -eq "Left") {
                if ($actionCol -gt 0) { $actionCol-- }
            } else {
                if ($actionCol -lt $Global:RowActions.Count - 1) { $actionCol++ }
            }
        } else {
            $mainTab = ($mainTab + 1) % $Global:MainTabs.Count
        }
        continue
    }

    if ($key -eq "Up")   { if ($mainSel -gt 0) { $mainSel-- } }
    if ($key -eq "Down") { if ($mainSel -lt $count) { $mainSel++ } }
    if ($key -eq "Enter") {
        [Console]::CursorVisible = $false
        if ($onActionRow) {
            switch ($actionCol) {
                0 { Show-AddServerScreen    (Get-Theme) }
                1 { Show-EditServerScreen   (Get-Theme) }
                2 { Show-DeleteServerScreen (Get-Theme) }
            }
        } else {
            Show-ServerScreen $Global:Servers[$mainSel]
        }
    }
}
