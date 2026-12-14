#Requires -Version 5.1
# One-click installer for mandy-totalReplace (final delivery).
# No administrator rights are assumed. Source data is read-only; all writes go to the
# VODKA mods folder, the game folder backup/links, and a log beside this script.
[CmdletBinding()]
param(
  [string]$Vodka,
  [string]$Game,
  [switch]$DryRun,        # validate source and state, do not pack or install
  [switch]$NoHardlink     # skip game-folder hardlinks and rely on the loader redirect
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Repo = Split-Path -Parent $MyInvocation.MyCommand.Path
$Log = Join-Path $Repo 'install.log'
$AudioDir = Join-Path $Repo 'audio'
$ModBinDir = Join-Path $Repo 'mod'
$Vicerpf = Join-Path $Repo 'tools\vicerpf\vicerpf.exe'
$Checksums = Join-Path $Repo 'checksums.sha256'
$ExpectedCount = 48569
$ArchiveRel = @('pack\story000\story000.rpf', 'pack\story000_restofworld\story000_restofworld.rpf')
# Archives an earlier version of this mod rebuilt and this version leaves alone.
$RetiredRel = @('audio.rpf')

$script:BarActive = $false

function Write-Log([string]$Message) {
  $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  Add-Content -LiteralPath $Log -Value $line -Encoding UTF8
  # A progress bar leaves the cursor on its own line; finish that line before printing.
  if ($script:BarActive) { [Console]::WriteLine(''); $script:BarActive = $false }
  Write-Host $line
}

# The bar is redrawn in place with a carriage return, which only works while the whole line fits
# in the window. So the line is sized to the window and never reaches its last column.
function Write-Progress-Bar([int]$Percent, [string]$Stage) {
  $p = [Math]::Max(0, [Math]::Min(100, $Percent))
  $width = 80
  try { if ([Console]::WindowWidth -gt 0) { $width = [Console]::WindowWidth } } catch { }
  $room = [Math]::Max(20, $width - 1)
  $tail = ' {0,3}% | {1}' -f $p, $Stage
  $barLen = [Math]::Max(10, [Math]::Min(50, $room - $tail.Length - 2))
  $filled = [int][Math]::Floor($p * $barLen / 100)
  $text = '[' + ('█' * $filled) + ('░' * ($barLen - $filled)) + ']' + $tail
  if ($text.Length -gt $room) { $text = $text.Substring(0, $room) }
  [Console]::Write("`r" + $text.PadRight($room))
  $script:BarActive = $true
}

function Complete-Progress-Bar([string]$Stage) {
  Write-Progress-Bar 100 $Stage
  [Console]::WriteLine('')
  $script:BarActive = $false
}

# ConvertFrom-Json -AsHashtable does not exist in Windows PowerShell 5.1.
function Read-State([string]$Path) {
  $h = @{}
  if (-not (Test-Path -LiteralPath $Path)) { return $h }
  try {
    $o = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    foreach ($prop in $o.PSObject.Properties) { $h[$prop.Name] = $prop.Value }
  } catch { $h = @{} }
  return $h
}

function Test-Hardlink([string]$Path, [string]$Target) {
  try {
    $a = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $b = Get-Item -LiteralPath $Target -Force -ErrorAction Stop
    if ($a.PSProvider.Name -ne 'FileSystem' -or $b.PSProvider.Name -ne 'FileSystem') { return $false }
    $keyA = '{0}:{1}:{2}' -f $a.Length, $a.LastWriteTimeUtc.Ticks, $a.CreationTimeUtc.Ticks
    $keyB = '{0}:{1}:{2}' -f $b.Length, $b.LastWriteTimeUtc.Ticks, $b.CreationTimeUtc.Ticks
    return ($keyA -eq $keyB -and $a.LinkType -eq 'HardLink')
  } catch { return $false }
}

function Resolve-Game([string]$Start, [string]$VodkaPath) {
  if ($Start) {
    if (Test-Path -LiteralPath (Join-Path $Start 'game_scarlett_master.exe')) { return (Resolve-Path -LiteralPath $Start).Path }
  }
  $roots = @()
  if ($VodkaPath) { $roots += (Split-Path -Parent $VodkaPath) }
  $roots += @('E:\GAME\GTA6', 'D:\Games', 'C:\Games')
  foreach ($root in ($roots | Select-Object -Unique)) {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $exe = Get-ChildItem -LiteralPath $root -Filter 'game_scarlett_master.exe' -File -Recurse -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($exe) { return $exe.DirectoryName }
  }
  return $null
}

# Resolve VODKA first, then the game.
if (-not $Vodka) { $Vodka = 'E:\GAME\GTA6\vodka-win64' }
if (-not (Test-Path -LiteralPath $Vodka)) { throw "VODKA folder not found: $Vodka (pass -Vodka)" }
$VodkaResolved = (Resolve-Path -LiteralPath $Vodka).Path
if (-not $Game) { $Game = Resolve-Game '' $VodkaResolved }
if (-not $Game -or -not (Test-Path -LiteralPath (Join-Path $Game 'game_scarlett_master.exe'))) {
  throw "Game folder not found (looking for game_scarlett_master.exe). Pass -Game."
}
$GameResolved = (Resolve-Path -LiteralPath $Game).Path
$Exe = Join-Path $GameResolved 'game_scarlett_master.exe'
$Mods = Join-Path $VodkaResolved 'mods'
$Rpf = Join-Path $Mods 'rpf'
$Backup = Join-Path $GameResolved 'mandy-voice-backup'
$Marker = Join-Path $Mods 'mandy-voice-install-state.json'
$StageDir = Join-Path $Rpf 'mandy-voice-stage'
Write-Log "Repo: $Repo"
Write-Log "Game: $GameResolved"
Write-Log "VODKA: $VodkaResolved"
Write-Log "Backup: $Backup"
Write-Log "Built archives target: $Rpf"
Write-Host ''
Write-Host '*** BACKUP WARNING *** This installer replaces <game>\pack\story000\story000.rpf and' -ForegroundColor Yellow
Write-Host '    <game>\pack\story000_restofworld\story000_restofworld.rpf. Originals are backed up to' -ForegroundColor Yellow
Write-Host "    $Backup before replacement. Please also keep your own backup (see README.md). ***" -ForegroundColor Yellow
Write-Host ''

foreach ($p in @($AudioDir, $ModBinDir, $Vicerpf, $Checksums, $Exe)) {
  if (-not (Test-Path -LiteralPath $p)) { throw "Missing required path: $p" }
}

# -- Stage 1: integrity of the loose audio tree -------------------------------------------------
Write-Progress-Bar 1 'verifying audio manifest'
$allFiles = @(Get-ChildItem -LiteralPath $AudioDir -File -Recurse -Filter '*.opus' -ErrorAction Stop)
if ($allFiles.Count -ne $ExpectedCount) {
  throw "Audio file count is $($allFiles.Count), expected $ExpectedCount"
}
$checksumMap = @{}
foreach ($line in (Get-Content -LiteralPath $Checksums)) {
  if ($line -match '^([0-9a-fA-F]{64})  (.+)$') { $checksumMap[$Matches[2]] = $Matches[1].ToLowerInvariant() }
}
$i = 0
foreach ($file in $allFiles) {
  $i++
  if (($i % 500) -eq 0 -or $i -eq $allFiles.Count) {
    Write-Progress-Bar ([int](2 + 28 * $i / $allFiles.Count)) 'verifying audio checksums'
  }
  $rel = 'audio/' + $file.FullName.Substring($AudioDir.Length + 1).Replace('\', '/')
  if (-not $checksumMap.ContainsKey($rel)) { throw "Checksum missing for $rel" }
  $actual = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($actual -ne $checksumMap[$rel]) { throw "Checksum mismatch: $rel" }
}
Complete-Progress-Bar "audio verified ($ExpectedCount files)"
Write-Log "Verified $ExpectedCount opus files against checksums.sha256"

# vicerpf checks and rebuilds against the original archives in the game folder, so they must be
# there from here on. If an earlier run (finished or failed) left them in $Backup, put them back
# first. They are moved to $Backup again in stage 7, only after the rebuilt archives are verified.
function Restore-Original([string]$GamePath, [string]$Rel) {
  $backupPath = Join-Path $Backup $Rel
  if (-not (Test-Path -LiteralPath $backupPath)) { return }
  if (Test-Path -LiteralPath $GamePath) {
    # The original is in $Backup, so the game-path file is an earlier rebuild of ours.
    Remove-Item -LiteralPath $GamePath -Force
    Write-Log "Removed earlier rebuild from the game folder: $GamePath"
  }
  $parent = Split-Path -Parent $GamePath
  New-Item -ItemType Directory -Force -Path $parent | Out-Null
  Move-Item -LiteralPath $backupPath -Destination $GamePath -Force
  Write-Log "Restored original archive: $backupPath -> $GamePath"
}

# The loader redirects to every archive it finds under mods\rpf, so a rebuild left by an earlier
# version would still be played. Only remove one that this mod is known to have made.
function Remove-Retired([string]$Rel) {
  $built = Join-Path $Rpf $Rel
  $gamePath = Join-Path $GameResolved $Rel
  $hasBackup = Test-Path -LiteralPath (Join-Path $Backup $Rel)
  $listed = $state.ContainsKey('archives') -and (@($state['archives']) -contains $Rel)
  if ($hasBackup) {
    Restore-Original $gamePath $Rel
  } elseif ($listed -and (Test-Hardlink $gamePath $built)) {
    Write-Log "WARNING: $gamePath is an earlier rebuild and its original is not in $Backup. Restore it from your own backup."
  }
  if (-not (Test-Path -LiteralPath $built)) { return }
  if ($hasBackup -or $listed) {
    Remove-Item -LiteralPath $built -Force
    Write-Log "Removed rebuild from an earlier version: $built"
  } else {
    Write-Log "WARNING: $built is not part of this version, but the loader will still use it. Move it away if an earlier version of this mod made it."
  }
}

$state = Read-State $Marker
if ($DryRun) {
  Write-Log 'DryRun: originals are not moved back from the backup folder; the check below fails if they are there'
} else {
  foreach ($rel in $ArchiveRel) { Restore-Original (Join-Path $GameResolved $rel) $rel }
  foreach ($rel in $RetiredRel) { Remove-Retired $rel }
}

# -- Stage 2: validate tree with vicerpf --------------------------------------------------------
Write-Progress-Bar 31 'vicerpf mod check'
# vicerpf writes warnings to stderr; they must be logged, not turned into a script error.
$ErrorActionPreference = 'Continue'
& $Vicerpf --exe $Exe mod check $GameResolved $AudioDir 2>&1 | ForEach-Object { Write-Log "vicerpf check: $_" }
$checkExit = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($checkExit -ne 0) { throw "vicerpf mod check failed (exit $checkExit)" }
Write-Log 'vicerpf mod check: 0 errors'

if ($DryRun) {
  Complete-Progress-Bar 'dry run complete'
  Write-Log 'DryRun: no archives built, nothing installed'
  return
}

# -- Stage 3: pre-flight / idempotency ----------------------------------------------------------
New-Item -ItemType Directory -Force -Path $Mods, $Rpf, $Backup | Out-Null

# Always pack into a staging folder so a previous run's hardlinks/backup are never overwritten.
if (Test-Path -LiteralPath $StageDir) { Remove-Item -LiteralPath $StageDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

function Backup-Original([string]$GamePath, [string]$Rel) {
  $backupPath = Join-Path $Backup $Rel
  if (Test-Path -LiteralPath $backupPath) {
    Write-Log "Backup already exists: $backupPath"
    return $backupPath
  }
  if (-not (Test-Path -LiteralPath $GamePath)) { return $null }
  $built = Join-Path $Rpf $Rel
  if ((Test-Path -LiteralPath $built) -and (Test-Hardlink $GamePath $built)) {
    Write-Log "Game archive is already our hardlink, not backing it up: $GamePath"
    return $null
  }
  $parent = Split-Path -Parent $backupPath
  New-Item -ItemType Directory -Force -Path $parent | Out-Null
  Move-Item -LiteralPath $GamePath -Destination $backupPath -Force
  Write-Log "Backed up original archive: $GamePath -> $backupPath"
  return $backupPath
}

$archiveJobs = @()
foreach ($rel in $ArchiveRel) {
  $gamePath = Join-Path $GameResolved $rel
  if (-not (Test-Path -LiteralPath $gamePath)) { throw "Original archive not found in the game folder: $gamePath" }
  $archiveJobs += $rel
}

# -- Stage 4: pack archives locally into staging -------------------------------------------------
# vicerpf writes into the staging folder. Run it in a background job so the bar can report
# real output sizes while the long rebuild is in progress.
$expectedApprox = @{ 'pack\story000\story000.rpf' = 20.4GB; 'pack\story000_restofworld\story000_restofworld.rpf' = 0.2GB }
$totalExpected = 0L
foreach ($rel in $archiveJobs) { $totalExpected += [int64]$expectedApprox[$rel] }
$packLog = Join-Path $Repo 'pack.log'
$packJob = Start-Job -ScriptBlock {
  param($vicerpf, $exe, $game, $audio, $rpf, $log)
  $ErrorActionPreference = 'Continue'
  & $vicerpf --exe $exe mod pack $game $audio -o $rpf *>&1 | Out-File -LiteralPath $log -Encoding UTF8
  "PACK_EXIT=$LASTEXITCODE"
} -ArgumentList $Vicerpf, $Exe, $GameResolved, $AudioDir, $StageDir, $packLog

Write-Progress-Bar 35 'packing story000.rpf'
$tick = 0
while ($packJob.State -eq 'Running') {
  $total = 0L
  foreach ($rel in $archiveJobs) {
    # vicerpf writes each archive as <name>.partial and renames it when it is complete.
    $p = Join-Path $StageDir $rel
    if (Test-Path -LiteralPath $p) { $total += (Get-Item -LiteralPath $p).Length }
    elseif (Test-Path -LiteralPath "$p.partial") { $total += (Get-Item -LiteralPath "$p.partial").Length }
  }
  $pct = [int](35 + 50 * [Math]::Min(1.0, ($total / [double]$totalExpected)))
  Write-Progress-Bar $pct ('packing, {0:N1} of {1:N1} GB' -f ($total / 1GB), ($totalExpected / 1GB))
  $tick++
  if ($tick -eq 1 -or ($tick % 60) -eq 0) { Write-Log "Packing in progress ($pct%)" }
  Start-Sleep -Milliseconds 500
}
$packExit = $null
foreach ($o in @(Receive-Job -Job $packJob -ErrorAction SilentlyContinue)) {
  if ("$o" -match '^PACK_EXIT=(-?\d+)$') { $packExit = [int]$Matches[1] } else { Write-Log "vicerpf pack: $o" }
}
$packState = $packJob.State
if (Test-Path -LiteralPath $packLog) {
  Get-Content -LiteralPath $packLog | ForEach-Object { Write-Log "vicerpf pack: $_" }
}
Remove-Job -Job $packJob -Force
if ($null -eq $packExit) { throw "vicerpf mod pack did not finish (job state: $packState); see $packLog" }
if ($packExit -ne 0) { throw "vicerpf mod pack failed (exit $packExit); see $packLog" }
Complete-Progress-Bar 'archives packed'
Write-Log 'vicerpf mod pack completed'

# -- Stage 5: verify staged archives, then publish into mods\rpf ---------------------------------
Write-Progress-Bar 87 'verifying rebuilt archives'
foreach ($rel in $archiveJobs) {
  $staged = Join-Path $StageDir $rel
  if (-not (Test-Path -LiteralPath $staged)) { throw "Rebuilt archive missing in staging: $staged" }
  $ErrorActionPreference = 'Continue'
  & $Vicerpf --exe $Exe verify $staged 2>&1 | ForEach-Object { Write-Log "verify $rel : $_" }
  $verifyExit = $LASTEXITCODE
  $ErrorActionPreference = 'Stop'
  if ($verifyExit -ne 0) { throw "vicerpf verify failed for $rel (exit $verifyExit)" }
  $hash = (Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash.ToLowerInvariant()
  Write-Log "SHA256 $rel : $hash"
  $final = Join-Path $Rpf $rel
  if (Test-Path -LiteralPath $final) { Remove-Item -LiteralPath $final -Force }
  $parent = Split-Path -Parent $final
  New-Item -ItemType Directory -Force -Path $parent | Out-Null
  Move-Item -LiteralPath $staged -Destination $final -Force
  Write-Log "Published archive: $final"
}
if (Test-Path -LiteralPath $StageDir) { Remove-Item -LiteralPath $StageDir -Recurse -Force }

# -- Stage 6: install loader and model swap -----------------------------------------------------
Write-Progress-Bar 93 'installing loader and model swap'
foreach ($name in @('mandy-voice.asi', 'mandy-voice.ini', 'mandy-love.asi')) {
  $src = Join-Path $ModBinDir $name
  $dst = Join-Path $Mods $name
  $srcHash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
  if ((Test-Path -LiteralPath $dst) -and ((Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -eq $srcHash)) {
    Write-Log "Already installed: $dst"
  } else {
    Copy-Item -LiteralPath $src -Destination $dst -Force
    Write-Log "Installed: $dst"
  }
}
Get-ChildItem -LiteralPath $Mods -Filter 'vicerpf_mods.dll' -ErrorAction SilentlyContinue | ForEach-Object {
  $disabled = $_.FullName + '.disabled'
  if (-not (Test-Path -LiteralPath $disabled)) {
    Rename-Item -LiteralPath $_.FullName -NewName ($_.Name + '.disabled') -Force
    Write-Log "Disabled conflicting vicerpf loader: $($_.Name)"
  }
}

# -- Stage 7: point game at rebuilt archives ----------------------------------------------------
# The rebuilt archives are verified and published, so the originals can leave the game folder now.
foreach ($rel in $archiveJobs) {
  Backup-Original (Join-Path $GameResolved $rel) $rel | Out-Null
}
if (-not $NoHardlink) {
  foreach ($rel in $archiveJobs) {
    $built = Join-Path $Rpf $rel
    $backupPath = Join-Path $Backup $rel
    $gamePath = Join-Path $GameResolved $rel
    if (Test-Hardlink $gamePath $built) { Write-Log "Hardlink already in place: $gamePath"; continue }
    if (-not (Test-Path -LiteralPath $gamePath) -and (Test-Path -LiteralPath $backupPath)) {
      try {
        New-Item -ItemType HardLink -Path $gamePath -Target $built -Force -ErrorAction Stop | Out-Null
        Write-Log "Created hardlink: $gamePath -> $built"
      } catch {
        Write-Log "WARNING: hardlink failed for $gamePath ($($_.Exception.Message)). Original is safe in $backupPath; loader redirect will be used."
      }
    } elseif (Test-Path -LiteralPath $gamePath) {
      # The game-path file could not be moved to $Backup (one is already there), so it is
      # our own previous rebuild and is superseded: replace it with a hardlink to the
      # freshly built archive so both paths stay the same data.
      try {
        Remove-Item -LiteralPath $gamePath -Force
        New-Item -ItemType HardLink -Path $gamePath -Target $built -Force -ErrorAction Stop | Out-Null
        Write-Log "Re-pointed stale game archive to the new build: $gamePath"
      } catch {
        Write-Log "WARNING: could not re-point $gamePath ($($_.Exception.Message)); loader redirect will be used. Old copy is safe in $backupPath."
      }
    }
  }
} else {
  Write-Log 'NoHardlink: skipped game-folder links; loader redirect will be used.'
}

$state.installed = $true
$state.game = $GameResolved
$state.vodka = $VodkaResolved
$state.archives = $archiveJobs
$state.time = (Get-Date).ToString('o')
$state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Marker -Encoding UTF8

Complete-Progress-Bar 'install complete'
Write-Log 'Install complete. Start the game through VODKA. See mods\mandy-voice.log for details.'
