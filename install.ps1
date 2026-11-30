<#
.SYNOPSIS
  One-line bootstrap for Claude Ready Windows. Needs nothing but the PowerShell
  that ships with Windows (no Git required).

  Check only (changes nothing):
    irm https://raw.githubusercontent.com/jatsrahul/claude-ready-windows/main/install.ps1 | iex

  Check and fix:
    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/jatsrahul/claude-ready-windows/main/install.ps1))) -Fix
#>
param([switch]$Fix, [switch]$NoUpgrade, [switch]$SkipDesktop, [switch]$NoPause)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

$repo = 'jatsrahul/claude-ready-windows'
$branch = 'main'
if ($env:CLAUDE_READY_BRANCH) { $branch = $env:CLAUDE_READY_BRANCH }
$target = Join-Path $env:USERPROFILE 'claude-ready-windows'
$zip = Join-Path $env:TEMP ('claude-ready-windows-' + [Guid]::NewGuid().ToString('N') + '.zip')
$unpack = Join-Path $env:TEMP ('claude-ready-windows-' + [Guid]::NewGuid().ToString('N'))

Write-Host ''
Write-Host " Downloading Claude Ready Windows to $target ..."
try {
  Invoke-WebRequest -Uri "https://github.com/$repo/archive/refs/heads/$branch.zip" -OutFile $zip -UseBasicParsing
  Expand-Archive -Path $zip -DestinationPath $unpack -Force
  $inner = Get-ChildItem -Path $unpack -Directory | Select-Object -First 1
  if (-not $inner) { throw 'the download was empty' }
  if (-not (Test-Path $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }
  Copy-Item -Path (Join-Path $inner.FullName '*') -Destination $target -Recurse -Force
} catch {
  Write-Host (' Download failed: ' + $_.Exception.Message) -ForegroundColor Red
  Write-Host ' Check the internet connection (github.com must be reachable) and try again.' -ForegroundColor Red
  return
} finally {
  Remove-Item $zip -Force -ErrorAction SilentlyContinue
  Remove-Item $unpack -Recurse -Force -ErrorAction SilentlyContinue
}

$script = Join-Path $target 'ClaudeReady.ps1'
$a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script)
if ($Fix -or $env:CLAUDE_READY_FIX -eq '1') { $a += '-Fix' }
if ($NoUpgrade) { $a += '-NoUpgrade' }
if ($SkipDesktop) { $a += '-SkipDesktop' }
$a += '-NoPause'
& powershell.exe @a
$global:LASTEXITCODE = $LASTEXITCODE
