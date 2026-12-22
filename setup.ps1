<#
.SYNOPSIS
  Developer AI harness setup for Windows.

.DESCRIPTION
  Installs and configures:
    - Codex CLI            (npm: @openai/codex)
    - Caveman              (terse-output skill + always-on rule for Codex)
    - RTK (Rust Token Killer), optional, hooked into Codex
    - A "boundless" Codex profile (https://boundless.network)

  Run:
    powershell -ExecutionPolicy Bypass -File .\setup.ps1 [-Yes] [-Force] [-SkipRtk] [-SkipCaveman] [-SkipBoundless] [-DryRun]

  Environment overrides:
    BOUNDLESS_API_KEY   key to store for the boundless profile (otherwise prompted)
    BOUNDLESS_MODEL     default model for the profile (default: moonshotai/kimi-k3.1-pro)
    CODEX_HOME          Codex config dir (default: %USERPROFILE%\.codex)
#>
[CmdletBinding()]
param(
  [switch]$Yes,
  [switch]$SkipRtk,
  [switch]$SkipCaveman,
  [switch]$SkipBoundless,
  [switch]$DryRun,
  [switch]$Force   # reinstall Codex and Caveman even when already up to date
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$CodexHome        = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$BoundlessBaseUrl = 'https://api.inference.boundless.network/v1'
$BoundlessModel   = if ($env:BOUNDLESS_MODEL) { $env:BOUNDLESS_MODEL } else { 'moonshotai/kimi-k3.1-pro' }
$Utf8NoBom        = New-Object System.Text.UTF8Encoding($false)

# ---------- helpers ----------
$script:Clock = [Diagnostics.Stopwatch]::StartNew()
$script:StepName = $null
$script:StepStart = 0
function Write-StepTime {
  if ($script:StepName) {
    $secs = [int](($script:Clock.ElapsedMilliseconds - $script:StepStart) / 1000)
    Write-Host "  ($($script:StepName): ${secs}s)" -ForegroundColor DarkGray
  }
}
function Write-Step($m) {
  Write-StepTime
  $script:StepName = $m
  $script:StepStart = $script:Clock.ElapsedMilliseconds
  Write-Host "`n==> $m" -ForegroundColor Cyan
}
function Write-Ok($m)   { Write-Host "  ok $m" -ForegroundColor Green }
function Write-Warn2($m){ Write-Host "  warn $m" -ForegroundColor Yellow }
function Stop-Setup($m) { Write-Host "  error $m" -ForegroundColor Red; exit 1 }
function Test-Cmd($name) { [bool](Get-Command $name -ErrorAction SilentlyContinue) }

function Invoke-Step {
  param([string]$Exe, [string[]]$ArgList)
  if ($DryRun) { Write-Host "  [dry-run] $Exe $($ArgList -join ' ')"; return $true }
  & $Exe @ArgList | Out-Host
  return ($LASTEXITCODE -eq 0)
}

function Confirm-Choice([string]$Question, [bool]$Default = $true) {
  if ($Yes -or -not [Environment]::UserInteractive) { return $Default }
  $hint = if ($Default) { 'Y/n' } else { 'y/N' }
  $a = Read-Host "  $Question [$hint]"
  if ([string]::IsNullOrWhiteSpace($a)) { return $Default }
  return $a -match '^[Yy]'
}

function Update-SessionPath {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
  $env:Path = "$machine;$user"
  $npmBin = Join-Path $env:APPDATA 'npm'
  if ((Test-Path $npmBin) -and ($env:Path -notlike "*$npmBin*")) { $env:Path += ";$npmBin" }
}

function Add-UserPath([string]$Dir) {
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  if ($user -and ($user.Split(';') -contains $Dir)) { return }
  if ($DryRun) { Write-Host "  [dry-run] add $Dir to user PATH"; return }
  $new = if ($user) { "$user;$Dir" } else { $Dir }
  [Environment]::SetEnvironmentVariable('Path', $new, 'User')
  $env:Path += ";$Dir"
}

# Replace (or add) a marker-delimited block in a text file.
function Set-Block([string]$File, [string]$Start, [string]$End, [string]$Content) {
  if ($DryRun) { Write-Host "  [dry-run] update block in $File"; return }
  $dir = Split-Path $File -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $text = if (Test-Path $File) { [IO.File]::ReadAllText($File) } else { '' }
  $pattern = '(?s)\r?\n?' + [regex]::Escape($Start) + '.*?' + [regex]::Escape($End) + '\r?\n?'
  $text = [regex]::Replace($text, $pattern, "`n").TrimEnd()
  $block = "$Start`n$($Content.Trim())`n$End`n"
  $out = if ($text) { "$text`n`n$block" } else { $block }
  [IO.File]::WriteAllText($File, ($out -replace "`r`n", "`n"), $Utf8NoBom)
}

function Get-NodeMajor {
  if (-not (Test-Cmd node)) { return 0 }
  try { return [int]((& node -v) -replace '^v(\d+).*', '$1') } catch { return 0 }
}

# ---------- 1. Node.js ----------
function Install-Node {
  Write-Step 'Node.js (need >= 22)'
  if ((Get-NodeMajor) -ge 22) { Write-Ok "node $(node -v)"; return }
  if (-not (Test-Cmd winget)) { Stop-Setup 'winget not found. Install Node.js 22+ from https://nodejs.org then re-run.' }
  Invoke-Step winget @('install', '--id', 'OpenJS.NodeJS.LTS', '-e', '--silent',
    '--accept-package-agreements', '--accept-source-agreements') | Out-Null
  Update-SessionPath
  if (-not $DryRun -and (Get-NodeMajor) -lt 22) { Stop-Setup 'Node >= 22 not available. Open a new terminal and re-run.' }
  Write-Ok "node $(if (Test-Cmd node) { node -v } else { '?' })"
}

# ---------- 2. Codex CLI ----------
function Install-Codex {
  Write-Step 'Codex CLI'
  # Skip the download when the installed version is already the latest.
  if ((Test-Cmd codex) -and -not $Force) {
    # Native stderr (Codex warnings) must not trip $ErrorActionPreference = 'Stop'.
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $verOut = (& codex --version 2>$null | Out-String) } catch { $verOut = '' }
    finally { $ErrorActionPreference = $prevEap }
    $cur = [regex]::Match($verOut, '\d+\.\d+\.\d+').Value
    $latest = $null
    try { $latest = (Invoke-RestMethod -TimeoutSec 5 -Uri 'https://registry.npmjs.org/@openai/codex/latest').version } catch { }
    if ($cur -and $cur -eq $latest) {
      Write-Ok "codex $cur already latest"
      if (-not $DryRun) { New-Item -ItemType Directory -Force -Path $CodexHome | Out-Null }
      return
    }
  }
  if (-not (Invoke-Step npm @('install', '-g', '@openai/codex@latest'))) { Stop-Setup 'npm install -g @openai/codex failed' }
  Update-SessionPath
  if (Test-Cmd codex) { Write-Ok (codex --version) } else { Write-Warn2 'codex not on PATH yet; open a new terminal' }
  if (-not $DryRun) { New-Item -ItemType Directory -Force -Path $CodexHome | Out-Null }
}

# ---------- 3. Caveman ----------
function Install-Caveman {
  Write-Step 'Caveman (terse responses for Codex)'
  $stamp = Join-Path $CodexHome '.caveman-installed'
  $markDone = { if (-not $DryRun) { New-Item -ItemType Directory -Force -Path $CodexHome | Out-Null; Get-Date | Out-File -Encoding ascii $stamp } }
  if ((Test-Path $stamp) -and -not $Force) {
    Write-Ok 'caveman already installed (use -Force to reinstall)'
  } elseif (Invoke-Step npx @('-y', 'github:JuliusBrussee/caveman', '--', '--only', 'codex')) {
    & $markDone
    Write-Ok 'caveman installer finished'
  } else {
    Write-Warn2 'caveman installer failed; falling back to skills CLI'
    if (Invoke-Step npx @('-y', 'skills', 'add', 'JuliusBrussee/caveman', '-g', '-a', 'codex', '-y')) { & $markDone }
    else { Write-Warn2 'skills fallback failed too' }
  }

  # Always-on rule: Codex loads the global AGENTS.md every session.
  $rule = @'
## Response style: caveman (always on)

Respond terse like a smart caveman. Keep all technical substance; cut only fluff.
- Drop articles, filler, pleasantries and hedging. Fragments are fine.
- Keep code, commands, paths, API names and exact error strings verbatim.
- Never drop negations (not/never/no/only/except).
- Code, comments, commit messages and docs stay in normal prose.
- Switch off when the user says "stop caveman" or "normal mode". Use the `caveman` skill for levels.
'@
  $agents = Join-Path $CodexHome 'AGENTS.md'
  Set-Block $agents '<!-- >>> caveman >>> -->' '<!-- <<< caveman <<< -->' $rule
  Write-Ok "caveman rule in $agents"
}

# ---------- 4. RTK ----------
function Test-RealRtk {
  if (-not (Test-Cmd rtk)) { return $false }
  & rtk gain *> $null
  return ($LASTEXITCODE -eq 0)
}

function Install-Rtk {
  Write-Step 'RTK (Rust Token Killer)'
  if ($SkipRtk) { Write-Warn2 'skipped (-SkipRtk)'; return }
  if (-not (Confirm-Choice 'Install RTK to compress shell output Codex reads (saves tokens)?' $true)) {
    Write-Warn2 'skipped'; return
  }

  if (Test-RealRtk) {
    Write-Ok "rtk already installed ($(rtk --version))"
  } else {
    if (Test-Cmd rtk) { Write-Warn2 "an 'rtk' exists but is not Rust Token Killer (rtk gain failed); installing the right one" }
    $installed = $false
    if (Test-Cmd winget) {
      $installed = Invoke-Step winget @('install', '--id', 'rtk-ai.rtk', '-e', '--silent',
        '--accept-package-agreements', '--accept-source-agreements')
      Update-SessionPath
    }
    if (-not $installed -and -not $DryRun) {
      Write-Warn2 'winget install failed; downloading release zip'
      $dest = Join-Path $env:LOCALAPPDATA 'Programs\rtk'
      $zip  = Join-Path $env:TEMP 'rtk-windows.zip'
      Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/rtk-ai/rtk/releases/latest/download/rtk-x86_64-pc-windows-msvc.zip' -OutFile $zip
      New-Item -ItemType Directory -Force -Path $dest | Out-Null
      Expand-Archive -Path $zip -DestinationPath $dest -Force
      Remove-Item $zip -Force
      $exe = Get-ChildItem -Path $dest -Recurse -Filter 'rtk.exe' | Select-Object -First 1
      if ($exe) { Add-UserPath $exe.DirectoryName }
    }
  }

  if ($DryRun -or (Test-Cmd rtk)) {
    if (Invoke-Step rtk @('init', '-g', '--codex')) { Write-Ok 'rtk hooked into Codex' }
    else { Write-Warn2 'rtk init -g --codex failed; run it manually (RTK hooks work best under Git Bash or WSL)' }
  } else {
    Write-Warn2 'rtk not on PATH; open a new terminal and run: rtk init -g --codex'
  }
}

# ---------- 5. Boundless profile ----------
function Set-BoundlessProfile {
  Write-Step 'Boundless profile (codex --profile boundless)'
  if ($SkipBoundless) { Write-Warn2 'skipped (-SkipBoundless)'; return }

  # API key -> <CODEX_HOME>\boundless.key, readable only by this user. Codex reads it through a
  # provider auth command, so the Codex app works too (it may not see new env vars until sign-out).
  $keyFile = Join-Path $CodexHome 'boundless.key'
  $key = $env:BOUNDLESS_API_KEY
  if (-not $key -and (Test-Path $keyFile)) {
    $key = ([IO.File]::ReadAllText($keyFile)).Trim()
    if ($key) { Write-Ok "using key already in $keyFile" }
  }
  if (-not $key -and -not $Yes -and [Environment]::UserInteractive) {
    Write-Host '  Boundless API key (create one at https://inference.boundless.network/settings/api-keys)'
    $secure = Read-Host '  Paste key, or Enter to skip' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
  }
  if ($key) { $key = $key.Trim() }
  if ($key -and -not $DryRun) {
    New-Item -ItemType Directory -Force -Path $CodexHome | Out-Null
    [IO.File]::WriteAllText($keyFile, "$key`r`n", [Text.Encoding]::ASCII)
    # Restrict the file to the current user.
    & icacls $keyFile /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null
    # Also keep the env var for terminals and scripts.
    [Environment]::SetEnvironmentVariable('BOUNDLESS_API_KEY', $key, 'User')
    $env:BOUNDLESS_API_KEY = $key
    Write-Ok "key saved to $keyFile (and user env var BOUNDLESS_API_KEY)"
  } elseif (-not $key) {
    Write-Warn2 "no key stored; later: Set-Content -NoNewline '$keyFile' '<key>'"
  }

  $cfg = Join-Path $CodexHome 'config.toml'
  $cfgText = if (Test-Path $cfg) { [IO.File]::ReadAllText($cfg) } else { '' }
  if (($cfgText -match '(?m)^\[model_providers\.boundless\]') -and ($cfgText -notmatch '# >>> boundless-provider >>>')) {
    Write-Warn2 "[model_providers.boundless] already defined by you in $cfg; leaving it"
  } else {
    $cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
    # TOML literal strings ('...') keep Windows backslashes as-is.
    $provider = @"
[model_providers.boundless]
name = "Boundless"
base_url = "$BoundlessBaseUrl"
wire_api = "responses"

[model_providers.boundless.auth]
command = '$cmdExe'
args = ['/d', '/c', 'type', '$keyFile']
refresh_interval_ms = 0
"@
    Set-Block $cfg '# >>> boundless-provider >>>' '# <<< boundless-provider <<<' $provider
    Write-Ok "provider in $cfg (key read from $keyFile)"
  }

  # Model catalog: makes /model and -m list Boundless models in this profile.
  $catalog = Join-Path $CodexHome 'boundless-models.json'
  $generator = Join-Path $CodexHome 'boundless-models.mjs'
  $catalogLine = ''
  if ($DryRun) {
    Write-Host "  [dry-run] node boundless-models.mjs --out $catalog --default $BoundlessModel"
    $catalogLine = "model_catalog_json = '$catalog'"
  } else {
    Copy-Item (Join-Path $PSScriptRoot 'boundless-models.mjs') $generator -Force
    & node $generator --out $catalog --default $BoundlessModel | Out-Host
    if ($LASTEXITCODE -eq 0) {
      $catalogLine = "model_catalog_json = '$catalog'"   # TOML literal string: backslashes kept as-is
      Write-Ok "model catalog $catalog"
    } else {
      Write-Warn2 'model catalog not built; /model will not list Boundless models (use -m <model-id>)'
    }
  }

  # Codex >= 0.134 loads <CODEX_HOME>\<profile>.config.toml on --profile <profile>.
  $profileFile = Join-Path $CodexHome 'boundless.config.toml'
  $profileText = @"
# Boundless profile: codex --profile boundless   (alias: codex-boundless)
# Models: https://boundless.network/models   Docs: https://inference.boundless.network/docs
# Switch model inside Codex with /model, or start with: codex-boundless -m <model-id>
model_provider = "boundless"
model = "$BoundlessModel"
model_reasoning_effort = "high"
approval_policy = "on-request"
sandbox_mode = "workspace-write"
$catalogLine
"@
  if ($DryRun) { Write-Host "  [dry-run] write $profileFile" }
  else { [IO.File]::WriteAllText($profileFile, ($profileText -replace "`r`n", "`n").TrimEnd() + "`n", $Utf8NoBom) }
  Write-Ok "profile $profileFile (model: $BoundlessModel)"

  # Shortcuts: PowerShell profile functions + .cmd shims for cmd.exe.
  $psFn = @"
function codex-boundless { codex --profile boundless @args }
function codex-boundless-models { node "$generator" --out "$catalog" @args }
"@
  Set-Block $PROFILE '# >>> codex-boundless >>>' '# <<< codex-boundless <<<' $psFn
  $npmBin = Join-Path $env:APPDATA 'npm'
  if (Test-Path $npmBin) {
    $shims = @{
      'codex-boundless.cmd'        = "@echo off`r`ncodex --profile boundless %*`r`n"
      'codex-boundless-models.cmd' = "@echo off`r`nnode `"$generator`" --out `"$catalog`" %*`r`n"
    }
    foreach ($name in $shims.Keys) {
      $shim = Join-Path $npmBin $name
      if ($DryRun) { Write-Host "  [dry-run] write $shim" }
      else { [IO.File]::WriteAllText($shim, $shims[$name], [Text.Encoding]::ASCII) }
    }
  }
  Write-Ok 'codex-boundless, codex-boundless-models shortcuts added (PowerShell profile + cmd shims)'
}

# ---------- main ----------
Write-Host 'AI harness setup (Windows) - Codex CLI + Caveman + RTK + Boundless'
if ($DryRun) { Write-Warn2 'dry run: nothing will change' }

Install-Node
Install-Codex
if ($SkipCaveman) { Write-Warn2 'caveman skipped (-SkipCaveman)' } else { Install-Caveman }
Install-Rtk
Set-BoundlessProfile

Write-StepTime
Write-Host "  total: $([int]($script:Clock.ElapsedMilliseconds / 1000))s" -ForegroundColor DarkGray
$script:StepName = $null
Write-Step 'Done'
@"
  Open a new terminal so PATH and env vars apply.
  Sign in (OpenAI):  codex login
  Default Codex:     codex
  Boundless models:  codex-boundless        (or: codex --profile boundless)
  Pick model:        /model inside codex-boundless, or codex-boundless -m z-ai/glm-5.3
  Refresh models:    codex-boundless-models
  RTK savings:       rtk gain
"@ | Write-Host
