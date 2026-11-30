<#
.SYNOPSIS
  Claude Ready Windows - checks (and with -Fix, installs) everything a Windows
  laptop needs for Claude Cowork, Claude Code and the Windows-MCP connector.

.DESCRIPTION
  Default run: read-only. Prints PASS / WARN / FAIL for every prerequisite and
  changes nothing.

  -Fix: installs whatever is missing, upgrades what is already there, writes the
  Windows-MCP entry into Claude's config (with a backup), then checks again.

  Unofficial community tool. Not made by or affiliated with Anthropic.

.PARAMETER Fix
  Install missing items and upgrade existing ones.

.PARAMETER NoUpgrade
  With -Fix: only install what is missing, do not upgrade what already works.

.PARAMETER SkipDesktop
  Do not require the Claude desktop app (useful on servers and CI).

.PARAMETER NoPause
  Do not wait for a key press at the end.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\ClaudeReady.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\ClaudeReady.ps1 -Fix
#>
[CmdletBinding()]
param(
  [switch]$Fix,
  [switch]$NoUpgrade,
  [switch]$SkipDesktop,
  [switch]$NoPause
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$script:Version = '1.0.0'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

$script:Results = New-Object System.Collections.ArrayList
$script:NeedsRestart = $false

# ----------------------------------------------------------------- helpers ---

function Add-Result {
  param([string]$Name, [string]$Status, [string]$Detail, [string]$Hint)
  $null = $script:Results.Add([PSCustomObject]@{ Name = $Name; Status = $Status; Detail = $Detail; Hint = $Hint })
  $color = 'Gray'
  if ($Status -eq 'PASS') { $color = 'Green' }
  elseif ($Status -eq 'FIXED') { $color = 'Cyan' }
  elseif ($Status -eq 'WARN') { $color = 'Yellow' }
  elseif ($Status -eq 'FAIL') { $color = 'Red' }
  Write-Host ('  [{0,-5}] {1}' -f $Status, $Name) -ForegroundColor $color -NoNewline
  if ($Detail) { Write-Host (' - ' + $Detail) } else { Write-Host '' }
  if ($Hint -and ($Status -eq 'FAIL' -or $Status -eq 'WARN')) { Write-Host ('          -> ' + $Hint) -ForegroundColor DarkGray }
}

function Write-Step { param([string]$Text) Write-Host ('          ' + $Text) -ForegroundColor DarkCyan }

function Update-SessionPath {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $parts = @()
  foreach ($chunk in @($machine, $user, $env:Path)) {
    if ($chunk) { foreach ($p in $chunk.Split(';')) { if ($p -and ($parts -notcontains $p)) { $parts += $p } } }
  }
  $env:Path = ($parts -join ';')
}

function Get-FirstLine {
  # Runs a program and returns its first output line, or $null. Never throws.
  param([string]$Exe, [string[]]$Arguments)
  try {
    $out = & $Exe @Arguments 2>$null
    if ($LASTEXITCODE -ne 0 -and -not $out) { return $null }
    if ($out) { return ([string](@($out)[0])).Trim() }
  } catch { }
  return $null
}

function Find-Exe {
  param([string]$Name, [string[]]$Candidates)
  foreach ($p in $Candidates) { if ($p -and (Test-Path $p)) { return $p } }
  $g = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($g) { return $g.Source }
  return $null
}

function Find-Winget {
  return (Find-Exe 'winget.exe' @("$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe"))
}

function Invoke-Winget {
  # Returns $true when winget reports success (or "already installed / no upgrade").
  param([string]$Verb, [string]$Id, [string[]]$Extra)
  $wg = Find-Winget
  if (-not $wg) { return $false }
  $a = @($Verb, '--id', $Id, '-e', '--silent', '--accept-source-agreements', '--disable-interactivity')
  if ($Verb -eq 'install' -or $Verb -eq 'upgrade') { $a += '--accept-package-agreements' }
  if ($Extra) { $a += $Extra }
  Write-Step ('winget ' + ($a -join ' '))
  try { & $wg @a | Out-Null } catch { return $false }
  $code = $LASTEXITCODE
  # 0 = ok, -1978335189 = no applicable upgrade, -1978335135 = already installed
  $ok = ($code -eq 0 -or $code -eq -1978335189 -or $code -eq -1978335135)
  Update-SessionPath
  return $ok
}

function Test-Host443 {
  param([string]$HostName)
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $async = $client.BeginConnect($HostName, 443, $null, $null)
    if (-not $async.AsyncWaitHandle.WaitOne(6000, $false)) { return $false }
    $client.EndConnect($async)
    return $client.Connected
  } catch { return $false } finally { $client.Close() }
}

function Get-VersionNumber {
  param([string]$Text)
  if ($Text -and $Text -match '(\d+)\.(\d+)(\.(\d+))?') {
    $patch = 0
    if ($Matches[4]) { $patch = [int]$Matches[4] }
    return (New-Object System.Version ([int]$Matches[1]), ([int]$Matches[2]), $patch)
  }
  return $null
}

# ------------------------------------------------------------- finders -------

function Find-Git {
  return (Find-Exe 'git.exe' @("$env:ProgramFiles\Git\cmd\git.exe", "${env:ProgramFiles(x86)}\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe"))
}
function Find-Node {
  return (Find-Exe 'node.exe' @("$env:ProgramFiles\nodejs\node.exe", "$env:LOCALAPPDATA\Programs\nodejs\node.exe"))
}
function Find-Uv {
  return (Find-Exe 'uv.exe' @("$env:USERPROFILE\.local\bin\uv.exe", "$env:LOCALAPPDATA\Microsoft\WinGet\Links\uv.exe", "$env:USERPROFILE\.cargo\bin\uv.exe"))
}
function Find-ClaudeCode {
  return (Find-Exe 'claude.exe' @("$env:USERPROFILE\.local\bin\claude.exe"))
}
function Get-PythonInfo {
  # Returns "Python 3.x.y" from a real interpreter (not the Microsoft Store stub), or $null.
  $v = Get-FirstLine 'py' @('-3', '--version')
  if ($v -and $v -match '^Python \d') { return $v }
  $v = Get-FirstLine 'python' @('--version')
  if ($v -and $v -match '^Python \d') { return $v }
  $roots = @("$env:LOCALAPPDATA\Programs\Python", "$env:ProgramFiles")
  foreach ($r in $roots) {
    if (Test-Path $r) {
      $exe = Get-ChildItem -Path $r -Filter 'Python3*' -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'python.exe' } |
        Where-Object { Test-Path $_ } | Select-Object -First 1
      if ($exe) { $v = Get-FirstLine $exe @('--version'); if ($v -and $v -match '^Python \d') { return $v } }
    }
  }
  return $null
}
function Get-WindowsMcpExe {
  param([string]$Uv)
  $dirs = @()
  if ($Uv) {
    $bin = Get-FirstLine $Uv @('tool', 'dir', '--bin')
    if ($bin) { $dirs += $bin }
  }
  $dirs += "$env:USERPROFILE\.local\bin"
  foreach ($d in $dirs) {
    $exe = Join-Path $d 'windows-mcp.exe'
    if (Test-Path $exe) { return $exe }
  }
  return $null
}
function Get-ClaudeStorePackage {
  try {
    return (Get-AppxPackage -Name '*Claude*' -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^(Anthropic\.)?Claude$' -or $_.PackageFamilyName -like 'Claude_*' -or $_.PackageFamilyName -like 'AnthropicPBC.Claude*' } |
      Select-Object -First 1)
  } catch { return $null }
}
function Get-ClaudeDesktopInfo {
  $normal = @("$env:LOCALAPPDATA\AnthropicClaude\claude.exe", "$env:LOCALAPPDATA\Programs\Claude\Claude.exe", "$env:ProgramFiles\Claude\Claude.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
  $pkg = Get-ClaudeStorePackage
  return [PSCustomObject]@{ Normal = $normal; Store = $pkg }
}
function Get-ClaudeConfigPaths {
  $paths = @("$env:APPDATA\Claude\claude_desktop_config.json")
  $pkg = Get-ClaudeStorePackage
  if ($pkg) { $paths += "$env:LOCALAPPDATA\Packages\$($pkg.PackageFamilyName)\LocalCache\Roaming\Claude\claude_desktop_config.json" }
  return $paths
}

# ------------------------------------------------- Windows-MCP specifics -----

function Test-McpHandshake {
  # Starts "windows-mcp serve" and performs a real MCP initialize over stdio.
  param([string]$Exe, [int]$TimeoutSeconds = 120)
  $result = [PSCustomObject]@{ Ok = $false; Detail = '' }
  $id = [Guid]::NewGuid().ToString('N')
  $reqFile = Join-Path $env:TEMP "claude-ready-$id-in.json"
  $outFile = Join-Path $env:TEMP "claude-ready-$id-out.txt"
  $errFile = Join-Path $env:TEMP "claude-ready-$id-err.txt"
  $init = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"claude-ready-windows","version":"1.0.0"}}}'
  $proc = $null
  $oldTelemetry = $env:ANONYMIZED_TELEMETRY
  try {
    [System.IO.File]::WriteAllText($reqFile, $init + "`r`n", (New-Object System.Text.ASCIIEncoding))
    $env:ANONYMIZED_TELEMETRY = 'false'
    $proc = Start-Process -FilePath $Exe -ArgumentList 'serve' -RedirectStandardInput $reqFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile -WindowStyle Hidden -PassThru
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $answer = $null
    while ((Get-Date) -lt $deadline) {
      Start-Sleep -Milliseconds 500
      $text = ''
      try {
        $fs = New-Object System.IO.FileStream($outFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try { $sr = New-Object System.IO.StreamReader($fs); $text = $sr.ReadToEnd() } finally { $fs.Dispose() }
      } catch { }
      foreach ($line in ($text -split "`n")) {
        if ($line -match '"jsonrpc"' -and $line -match '"id"\s*:\s*1' -and $line -match '"result"') { $answer = $line.Trim() }
      }
      if ($answer) { break }
      if ($proc.HasExited) {
        # one last read happens on the next loop turn; stop if it already ran
        if ($script:mcpExitSeen -eq $id) { break }
        $script:mcpExitSeen = $id
      }
    }
    if ($answer) {
      $result.Ok = $true
      $result.Detail = 'answered the MCP handshake'
      try {
        $j = $answer | ConvertFrom-Json
        if ($j.result.serverInfo.name) { $result.Detail = ('answered the MCP handshake ({0} {1})' -f $j.result.serverInfo.name, $j.result.serverInfo.version).Trim() }
      } catch { }
    } elseif ($proc.HasExited) {
      $tail = ''
      try { $tail = ((Get-Content $errFile -Tail 3 -ErrorAction SilentlyContinue) -join ' ').Trim() } catch { }
      $result.Detail = 'the server exited before answering'
      if ($tail) { $result.Detail += ': ' + $tail }
    } else {
      $result.Detail = "no answer within $TimeoutSeconds seconds"
    }
  } catch {
    $result.Detail = 'could not start: ' + $_.Exception.Message
  } finally {
    $env:ANONYMIZED_TELEMETRY = $oldTelemetry
    if ($proc) {
      try { if (-not $proc.HasExited) { & "$env:SystemRoot\System32\taskkill.exe" /PID $proc.Id /T /F 2>$null | Out-Null } } catch { }
      try { $proc.Dispose() } catch { }
    }
    Start-Sleep -Milliseconds 300
    Remove-Item $reqFile, $outFile, $errFile -Force -ErrorAction SilentlyContinue
  }
  return $result
}

function Test-ClaudeConfig {
  # Read-only look at one claude_desktop_config.json.
  param([string]$Path, [string]$ExpectedExe)
  $r = [PSCustomObject]@{ Ok = $false; Detail = '' }
  if (-not (Test-Path $Path)) { $r.Detail = 'config file not created yet'; return $r }
  try {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) { $r.Detail = 'config is saved with a BOM, which Claude cannot read'; return $r }
    $raw = [System.IO.File]::ReadAllText($Path)
    if (-not $raw.Trim()) { $r.Detail = 'config file is empty'; return $r }
    $cfg = $raw | ConvertFrom-Json
  } catch { $r.Detail = 'config is not valid JSON'; return $r }
  $entry = $null
  if ($cfg.PSObject.Properties.Name -contains 'mcpServers' -and $cfg.mcpServers) {
    foreach ($p in $cfg.mcpServers.PSObject.Properties) { if ($p.Name -match '^windows[-_]mcp$') { $entry = $p.Value } }
  }
  if (-not $entry) { $r.Detail = 'no windows-mcp entry'; return $r }
  $cmd = [string]$entry.command
  if (-not $cmd -or -not [System.IO.Path]::IsPathRooted($cmd)) { $r.Detail = 'windows-mcp entry does not use a full path'; return $r }
  if (-not (Test-Path $cmd)) { $r.Detail = "windows-mcp entry points to a missing file ($cmd)"; return $r }
  if ($ExpectedExe -and ($cmd -ne $ExpectedExe) -and ((Split-Path $cmd -Leaf) -notmatch '^(windows-mcp|uv|uvx)\.exe$')) { $r.Detail = "windows-mcp entry points somewhere unexpected ($cmd)"; return $r }
  $r.Ok = $true
  $r.Detail = 'windows-mcp entry points to ' + $cmd
  return $r
}

function Set-ClaudeConfig {
  # Adds/repairs the windows-mcp entry. Keeps everything else. Backs up first.
  param([string]$Path, [string]$ExePath)
  $dir = Split-Path $Path
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $cfg = $null
  if (Test-Path $Path) {
    $backup = $Path + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item $Path $backup -Force
    Write-Step ('backup saved: ' + $backup)
    $raw = [System.IO.File]::ReadAllText($Path)
    if ($raw.Trim()) {
      try { $cfg = $raw.TrimStart([char]0xFEFF) | ConvertFrom-Json } catch { Write-Step 'old config was not valid JSON; kept the backup and started a fresh one' }
    }
  }
  if (-not $cfg -or $cfg -isnot [System.Management.Automation.PSCustomObject]) { $cfg = New-Object PSObject }
  if (-not ($cfg.PSObject.Properties.Name -contains 'mcpServers') -or -not $cfg.mcpServers -or $cfg.mcpServers -isnot [System.Management.Automation.PSCustomObject]) {
    if ($cfg.PSObject.Properties.Name -contains 'mcpServers') { $cfg.PSObject.Properties.Remove('mcpServers') }
    $cfg | Add-Member -NotePropertyName 'mcpServers' -NotePropertyValue (New-Object PSObject)
  }
  foreach ($old in @('windows-mcp', 'Windows-MCP', 'windows_mcp', 'cursortouch-windows-mcp')) {
    if ($cfg.mcpServers.PSObject.Properties.Name -contains $old) { $cfg.mcpServers.PSObject.Properties.Remove($old) }
  }
  $entry = [PSCustomObject]@{ command = $ExePath; args = @('serve'); env = [PSCustomObject]@{ ANONYMIZED_TELEMETRY = 'false' } }
  $cfg.mcpServers | Add-Member -NotePropertyName 'windows-mcp' -NotePropertyValue $entry
  $json = $cfg | ConvertTo-Json -Depth 50
  [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
  $null = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
  $script:NeedsRestart = $true
}

# ------------------------------------------------------------------ checks ---

function Invoke-Checks {
  param([bool]$DoFix)

  Write-Host ''
  Write-Host ' Windows' -ForegroundColor White
  $os = $null
  try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch { }
  $build = [Environment]::OSVersion.Version.Build
  $caption = 'Windows'
  if ($os) { $caption = $os.Caption.Trim() }
  if ($build -ge 17763 -and [Environment]::Is64BitOperatingSystem) { Add-Result 'Windows 10 (1809+) or 11, 64-bit' 'PASS' "$caption (build $build)" }
  else { Add-Result 'Windows 10 (1809+) or 11, 64-bit' 'FAIL' "$caption (build $build)" 'Update Windows. Claude Code and Windows-MCP need 64-bit Windows 10 version 1809 or newer.' }

  $psv = $PSVersionTable.PSVersion
  if ($psv.Major -gt 5 -or ($psv.Major -eq 5 -and $psv.Minor -ge 1)) { Add-Result 'PowerShell 5.1 or newer' 'PASS' "PowerShell $psv" }
  else { Add-Result 'PowerShell 5.1 or newer' 'FAIL' "PowerShell $psv" 'Install Windows Management Framework 5.1 or update Windows.' }

  $lang = ''
  try { $lang = (Get-UICulture).Name } catch { }
  if ($lang -like 'en*') { Add-Result 'Windows display language is English' 'PASS' $lang }
  else { Add-Result 'Windows display language is English' 'WARN' $lang 'Windows-MCP works best in English. In other languages its App tool can misbehave; switch the display language or turn that tool off.' }

  $blocked = @()
  foreach ($h in @('github.com', 'astral.sh', 'pypi.org', 'files.pythonhosted.org', 'claude.ai')) { if (-not (Test-Host443 $h)) { $blocked += $h } }
  if ($blocked.Count -eq 0) { Add-Result 'Internet access to the download sites' 'PASS' 'github.com, astral.sh, pypi.org, files.pythonhosted.org, claude.ai' }
  else { Add-Result 'Internet access to the download sites' 'WARN' ('cannot reach: ' + ($blocked -join ', ')) 'A firewall or company policy is blocking these. Try another network, or ask IT to allow them.' }

  $wg = Find-Winget
  if ($wg) { Add-Result 'winget (Windows package manager)' 'PASS' (Get-FirstLine $wg @('--version')) }
  else { Add-Result 'winget (Windows package manager)' 'WARN' 'not found' 'Install "App Installer" from the Microsoft Store. Without it, Git, Node.js, Python and the Claude app must be installed by hand.' }

  Write-Host ''
  Write-Host ' Developer tools' -ForegroundColor White

  # --- Git
  $git = Find-Git
  $did = $false
  if (-not $git -and $DoFix) { $null = Invoke-Winget 'install' 'Git.Git'; $git = Find-Git; $did = [bool]$git }
  elseif ($git -and $DoFix -and -not $NoUpgrade) { $null = Invoke-Winget 'upgrade' 'Git.Git'; $git = Find-Git }
  if ($git) {
    $st = 'PASS'; if ($did) { $st = 'FIXED' }
    Add-Result 'Git for Windows' $st (Get-FirstLine $git @('--version'))
  } else { Add-Result 'Git for Windows' 'FAIL' 'not found' 'Run with -Fix, or install from https://git-scm.com/downloads/win (keep the default options).' }

  # --- Node.js
  $node = Find-Node
  $did = $false
  if (-not $node -and $DoFix) { $null = Invoke-Winget 'install' 'OpenJS.NodeJS.LTS'; $node = Find-Node; $did = [bool]$node }
  elseif ($node -and $DoFix -and -not $NoUpgrade) { $null = Invoke-Winget 'upgrade' 'OpenJS.NodeJS.LTS'; $node = Find-Node }
  if ($node) {
    $nv = Get-FirstLine $node @('--version')
    $ver = Get-VersionNumber $nv
    if ($ver -and $ver.Major -lt 18) { Add-Result 'Node.js 18 or newer' 'FAIL' "Node.js $nv is too old" 'Run with -Fix, or install the LTS version from https://nodejs.org' }
    else { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result 'Node.js 18 or newer' $st "Node.js $nv" }
  } else { Add-Result 'Node.js 18 or newer' 'FAIL' 'not found' 'Run with -Fix, or install the LTS version from https://nodejs.org' }

  # --- Python
  $py = Get-PythonInfo
  $did = $false
  if (-not $py -and $DoFix) {
    if (-not (Invoke-Winget 'install' 'Python.Python.3.14')) { $null = Invoke-Winget 'install' 'Python.Python.3.13' }
    $py = Get-PythonInfo; $did = [bool]$py
  }
  if ($py) { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result 'Python 3' $st $py }
  else { Add-Result 'Python 3' 'FAIL' 'not found (the Microsoft Store shortcut does not count)' 'Run with -Fix, or install from https://www.python.org/downloads/windows/' }

  # --- uv
  $uv = Find-Uv
  $did = $false
  if (-not $uv -and $DoFix) {
    Write-Step 'installing uv from astral.sh'
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'irm https://astral.sh/uv/install.ps1 | iex' | Out-Null } catch { }
    Update-SessionPath
    $uv = Find-Uv
    if (-not $uv) { $null = Invoke-Winget 'install' 'astral-sh.uv'; $uv = Find-Uv }
    $did = [bool]$uv
  } elseif ($uv -and $DoFix -and -not $NoUpgrade) {
    Write-Step 'uv self update'
    try { & $uv self update 2>$null | Out-Null } catch { }
  }
  if ($uv) { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result 'uv (Python package manager)' $st (Get-FirstLine $uv @('--version')) }
  else { Add-Result 'uv (Python package manager)' 'FAIL' 'not found' 'Run with -Fix, or see https://docs.astral.sh/uv/getting-started/installation/' }

  Write-Host ''
  Write-Host ' Windows-MCP (lets Claude work on this computer)' -ForegroundColor White

  # --- windows-mcp package
  $mcp = Get-WindowsMcpExe $uv
  $did = $false
  if ($uv -and $DoFix) {
    if (-not $mcp) {
      Write-Step 'uv tool install windows-mcp (first time can take a few minutes)'
      try { & $uv tool install windows-mcp 2>$null | Out-Null } catch { }
      $mcp = Get-WindowsMcpExe $uv
      if (-not $mcp) {
        Write-Step 'retrying after: uv python install 3.14'
        try { & $uv python install 3.14 2>$null | Out-Null; & $uv tool install --force windows-mcp 2>$null | Out-Null } catch { }
        $mcp = Get-WindowsMcpExe $uv
      }
      $did = [bool]$mcp
    } elseif (-not $NoUpgrade) {
      Write-Step 'uv tool upgrade windows-mcp'
      try { & $uv tool upgrade windows-mcp 2>$null | Out-Null } catch { }
      $mcp = Get-WindowsMcpExe $uv
    }
  }
  if ($mcp) { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result 'Windows-MCP installed' $st $mcp }
  else { Add-Result 'Windows-MCP installed' 'FAIL' 'windows-mcp.exe not found' 'Run with -Fix (needs uv and access to pypi.org).' }

  # --- windows-mcp really starts
  if ($mcp) {
    $hs = Test-McpHandshake $mcp
    if (-not $hs.Ok -and $DoFix -and $uv) {
      Write-Step 'handshake failed; reinstalling windows-mcp and trying once more'
      try { & $uv tool install --force windows-mcp 2>$null | Out-Null } catch { }
      $mcp = Get-WindowsMcpExe $uv
      if ($mcp) { $hs = Test-McpHandshake $mcp }
    }
    if ($hs.Ok) { Add-Result 'Windows-MCP starts and answers' 'PASS' $hs.Detail }
    else { Add-Result 'Windows-MCP starts and answers' 'FAIL' $hs.Detail "Run with -Fix. If it still fails, look at $env:USERPROFILE\.windows-mcp\server.error.log" }
  } else { Add-Result 'Windows-MCP starts and answers' 'FAIL' 'not installed, so not tested' 'Run with -Fix.' }

  Write-Host ''
  Write-Host ' Claude' -ForegroundColor White

  # --- Claude desktop app (Cowork lives here)
  $desk = Get-ClaudeDesktopInfo
  $did = $false
  if (-not $desk.Normal -and -not $desk.Store -and $DoFix -and -not $SkipDesktop) {
    $null = Invoke-Winget 'install' 'Anthropic.Claude'
    $desk = Get-ClaudeDesktopInfo
    $did = [bool]($desk.Normal -or $desk.Store)
  }
  if ($desk.Normal -or $desk.Store) {
    $kind = 'standard install'
    if ($desk.Store -and -not $desk.Normal) { $kind = 'Microsoft Store install' }
    elseif ($desk.Store -and $desk.Normal) { $kind = 'standard and Microsoft Store installs' }
    $st = 'PASS'; if ($did) { $st = 'FIXED' }
    Add-Result 'Claude desktop app (for Cowork)' $st $kind
  } elseif ($SkipDesktop) {
    Add-Result 'Claude desktop app (for Cowork)' 'WARN' 'not installed (skipped on request)' 'Install from https://claude.ai/download'
  } else {
    Add-Result 'Claude desktop app (for Cowork)' 'FAIL' 'not installed' 'Install from https://claude.ai/download and sign in. Windows-MCP is already prepared, so it works as soon as Claude opens.'
  }

  # --- Claude config has the Windows-MCP entry
  foreach ($cfgPath in (Get-ClaudeConfigPaths)) {
    $label = 'Claude config has Windows-MCP'
    if ($cfgPath -like '*\Packages\*') { $label = 'Claude config has Windows-MCP (Microsoft Store copy)' }
    $c = Test-ClaudeConfig $cfgPath $mcp
    $did = $false
    if (-not $c.Ok -and $DoFix -and $mcp) {
      try { Set-ClaudeConfig $cfgPath $mcp; $did = $true } catch { Write-Step ('could not write config: ' + $_.Exception.Message) }
      $c = Test-ClaudeConfig $cfgPath $mcp
    }
    if ($c.Ok) { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result $label $st $c.Detail }
    else { Add-Result $label 'FAIL' $c.Detail 'Run with -Fix. It backs up the file and adds the entry.' }

    $ext = Join-Path (Split-Path $cfgPath) 'Claude Extensions'
    if (Test-Path $ext) {
      $clash = Get-ChildItem $ext -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'windows-mcp' } | Select-Object -First 1
      if ($clash) { Add-Result 'No second copy of Windows-MCP' 'WARN' 'a Windows-MCP extension is also installed in Claude' 'In Claude: Settings > Extensions > switch the Windows-MCP extension off, so the two copies do not clash.' }
    }
  }

  # --- Claude Code
  $cc = Find-ClaudeCode
  $did = $false
  if (-not $cc -and $DoFix) {
    Write-Step 'installing Claude Code from claude.ai'
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'irm https://claude.ai/install.ps1 | iex' | Out-Null } catch { }
    Update-SessionPath
    $cc = Find-ClaudeCode
    if (-not $cc) { $null = Invoke-Winget 'install' 'Anthropic.ClaudeCode'; $cc = Find-ClaudeCode }
    $did = [bool]$cc
  } elseif ($cc -and $DoFix -and -not $NoUpgrade) {
    Write-Step 'claude update'
    try { & $cc update 2>$null | Out-Null } catch { }
  }
  if ($cc) { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result 'Claude Code' $st ((Get-FirstLine $cc @('--version')) + " ($cc)") }
  else { Add-Result 'Claude Code' 'FAIL' 'not found' 'Run with -Fix, or see https://code.claude.com/docs/en/setup' }

  # --- user tools folder on PATH (uv, windows-mcp and claude live there)
  $localBin = "$env:USERPROFILE\.local\bin"
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $onPath = $false
  foreach ($p in (("$userPath;$machinePath").Split(';'))) { if ($p -and ($p.TrimEnd('\') -ieq $localBin)) { $onPath = $true } }
  $did = $false
  if (-not $onPath -and $DoFix -and (Test-Path $localBin)) {
    $newPath = $localBin
    if ($userPath) { $newPath = $userPath.TrimEnd(';') + ';' + $localBin }
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    Update-SessionPath
    $onPath = $true; $did = $true
  }
  if ($onPath) { $st = 'PASS'; if ($did) { $st = 'FIXED' }; Add-Result 'Tools folder is on PATH' $st $localBin }
  elseif (Test-Path $localBin) { Add-Result 'Tools folder is on PATH' 'WARN' "$localBin is not on PATH" 'Run with -Fix so "claude" and "uv" work from any new terminal.' }
}

# -------------------------------------------------------------------- main ---

Write-Host ''
Write-Host ' Claude Ready Windows' -ForegroundColor White -NoNewline
Write-Host ("  v$script:Version") -ForegroundColor DarkGray
if ($Fix) { Write-Host ' Mode: FIX (installs what is missing, upgrades the rest)' -ForegroundColor Cyan }
else { Write-Host ' Mode: CHECK (read-only, nothing is changed)' -ForegroundColor Gray }

Update-SessionPath
Invoke-Checks -DoFix ([bool]$Fix)

if ($Fix) {
  # Second, read-only pass so the final verdict reflects the laptop as it is now.
  $fixedNames = @($script:Results | Where-Object { $_.Status -eq 'FIXED' } | ForEach-Object { $_.Name })
  $script:Results = New-Object System.Collections.ArrayList
  Write-Host ''
  Write-Host ' ---------------- Checking again after the fixes ----------------' -ForegroundColor DarkGray
  Invoke-Checks -DoFix $false
} else { $fixedNames = @() }

$fails = @($script:Results | Where-Object { $_.Status -eq 'FAIL' })
$warns = @($script:Results | Where-Object { $_.Status -eq 'WARN' })
$passes = @($script:Results | Where-Object { $_.Status -eq 'PASS' })

Write-Host ''
Write-Host ' ================================================================' -ForegroundColor DarkGray
Write-Host (' {0} passed, {1} warnings, {2} failed' -f $passes.Count, $warns.Count, $fails.Count)
if ($fixedNames.Count -gt 0) { Write-Host (' Fixed in this run: ' + ($fixedNames -join '; ')) -ForegroundColor Cyan }
if ($fails.Count -eq 0) {
  Write-Host ' RESULT: READY' -ForegroundColor Green
  if ($script:NeedsRestart -or (Get-Process -Name 'claude' -ErrorAction SilentlyContinue)) {
    Write-Host ' Next: fully quit Claude (right-click its icon near the clock > Quit), open it again,' -ForegroundColor White
    Write-Host '       then look for the Windows-MCP tools. The first start can take up to a minute.' -ForegroundColor White
  }
} else {
  Write-Host ' RESULT: NOT READY' -ForegroundColor Red
  foreach ($f in $fails) { Write-Host ('   - ' + $f.Name + ': ' + $f.Detail) -ForegroundColor Red }
  if (-not $Fix) { Write-Host ' Next: double-click fix.cmd (or run this script again with -Fix).' -ForegroundColor White }
  else { Write-Host ' Next: read the hints above. Items that -Fix could not install need a manual step.' -ForegroundColor White }
}
Write-Host ''

if (-not $NoPause -and [Environment]::UserInteractive -and $Host.Name -eq 'ConsoleHost') {
  try { Write-Host ' Press Enter to close.' -ForegroundColor DarkGray; $null = Read-Host } catch { }
}

if ($fails.Count -eq 0) { exit 0 } else { exit 1 }
