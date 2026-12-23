<#
.SYNOPSIS
  Re-attach Claude Code (desktop app) sessions from other accounts to the account you are using now.

.DESCRIPTION
  On one Windows user, chat transcripts and project memory live in  ~\.claude\projects  and are shared by
  every Claude account. The desktop app's session LIST, however, is stored per account in
  %APPDATA%\Claude\claude-code-sessions\<accountId>\<orgId>\local_*.json  - so after switching account the
  sidebar looks empty even though nothing was lost.

  This script copies those local_*.json index files from the other accounts into the active account.
  Per session:  not in the target -> copied;  in both, same transcript, newer elsewhere -> the target's entry is
  refreshed (its archived state is kept);  in both but continued separately -> the target keeps its own version and
  the other one is added as an extra entry titled "[<account>] ...";  deleted in the target -> left deleted.
  Transcripts are never touched, and -Undo restores every refreshed entry.
  Default mode is a dry run. The active account is read from the app's config (lastKnownAccountUuid).

  ONE CLICK:  double-click  Sync-Claude-Sessions.bat   (runs with -OneClick)
  UNDO:       double-click  Undo-Sync-Claude-Sessions.bat   (runs with -Undo)

.PARAMETER OneClick
  Whole flow: show plan, ask Y/N, close the Claude desktop app, back up, copy, reopen the app.

.PARAMETER Undo
  Remove the session files added by the most recent run (from logs\copied-*.log) and restore the ones it refreshed.

.PARAMETER Yes
  Do not ask for confirmation (with -OneClick / -Undo).

.PARAMETER TargetAccount
  Override the target account (folder name or prefix). Default: lastKnownAccountUuid from the app config.

.PARAMETER TargetOrg
  Org folder (prefix) inside the target account. Default: the org with the newest session.

.PARAMETER SourceAccount
  Only copy from these account folders (prefixes). Default: every account other than the target.

.PARAMETER BackupDir
  With -Apply or -BackupOnly: write a timestamped backup of ~\.claude\projects and claude-code-sessions here.

.PARAMETER Apply
  Copy for real, without the automatic close/reopen of the app (the app must already be closed).

.PARAMETER BackupOnly
  Only make the backup (needs -BackupDir) and exit.

.PARAMETER Force
  With -Apply: continue even if a Claude process is running (not recommended).

.PARAMETER AllAccounts
  Sync every direction at once: each account that holds sessions receives the ones it lacks from the others.
  Needs no sign-in switching; the active account does not matter.

.PARAMETER DataRoot
  The app's data folder (the one that contains claude-code-sessions and config.json). Default: auto-detect.
#>
[CmdletBinding()]
param(
  [string]$DataRoot,
  [switch]$AllAccounts,
  [switch]$OneClick,
  [switch]$Undo,
  [switch]$Yes,
  [string]$TargetAccount,
  [string]$TargetOrg,
  [string[]]$SourceAccount,
  [string]$BackupDir,
  [switch]$Apply,
  [switch]$BackupOnly,
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# Where the desktop app keeps its data has moved between versions:
#   newer Store builds (5.x):  %LOCALAPPDATA%\Claude-Data\claude_<id>
#   older Store builds (2.x):  %LOCALAPPDATA%\Packages\Claude_<id>\LocalCache\Roaming\Claude
#                              (shown to processes inside the app as %APPDATA%\Claude)
#   non-Store installs:        %APPDATA%\Claude
# An update can leave an old copy behind, so when several exist the one the app wrote to last wins.
function Resolve-ClaudeDataRoot {
  if ($DataRoot) {
    if (Test-Path -LiteralPath (Join-Path $DataRoot 'claude-code-sessions')) { return (Resolve-Path -LiteralPath $DataRoot).Path }
    throw "-DataRoot '$DataRoot' has no claude-code-sessions folder."
  }
  $cands = @()
  $cd = Join-Path $env:LOCALAPPDATA 'Claude-Data'
  if (Test-Path -LiteralPath $cd) { $cands += @(Get-ChildItem -LiteralPath $cd -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) }
  $pk = Join-Path $env:LOCALAPPDATA 'Packages'
  if (Test-Path -LiteralPath $pk) {
    $cands += @(Get-ChildItem -LiteralPath $pk -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue |
      ForEach-Object { Join-Path $_.FullName 'LocalCache\Roaming\Claude' })
  }
  $cands += (Join-Path $env:APPDATA 'Claude')

  $best = $null; $bestTime = [datetime]::MinValue
  foreach ($c in $cands) {
    if (-not (Test-Path -LiteralPath (Join-Path $c 'claude-code-sessions'))) { continue }
    $t = [datetime]::MinValue
    $cfg = Join-Path $c 'config.json'
    if (Test-Path -LiteralPath $cfg) { $t = (Get-Item -LiteralPath $cfg).LastWriteTime }
    $f = Get-ChildItem -LiteralPath (Join-Path $c 'claude-code-sessions') -Recurse -File -Filter 'local_*.json' -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($f -and $f.LastWriteTime -gt $t) { $t = $f.LastWriteTime }
    if (-not $best -or $t -gt $bestTime) { $best = $c; $bestTime = $t }
  }
  if ($best) { return $best }
  throw ('Claude data folder not found. Looked in: ' + ($cands -join '; ') + '. Pass -DataRoot <folder> if yours is elsewhere.')
}

# the desktop app (Store build) and the Claude Code binary it manages; a CLI you installed yourself is left alone
function Test-ClaudeAppPath([string]$path) {
  if (-not $path) { return $false }
  return ($path -like '*\WindowsApps\Claude_*' -or $path -like '*\Claude\claude-code\*' -or $path -like '*\Claude-Data\*\claude-code\*')
}
try { $dataRoot = Resolve-ClaudeDataRoot }
catch { Write-Host ''; Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red; exit 1 }

$sessionsRoot = Join-Path $dataRoot 'claude-code-sessions'
$configPath   = Join-Path $dataRoot 'config.json'
$projectsRoot = Join-Path $env:USERPROFILE '.claude\projects'
$logDir       = Join-Path $PSScriptRoot 'logs'

# ---- helpers ----------------------------------------------------------------------------------------------
function Get-ClaudeProcs {
  @(Get-Process -Name 'claude' -ErrorAction SilentlyContinue | Where-Object { Test-ClaudeAppPath $_.Path })
}

function Test-InsideClaude {
  $id = $PID
  for ($i = 0; $i -lt 25 -and $id; $i++) {
    $p = Get-CimInstance Win32_Process -Filter "ProcessId=$id" -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if (Test-ClaudeAppPath $p.ExecutablePath) { return $true }
    $id = $p.ParentProcessId
  }
  return $false
}

function Stop-ClaudeDesktop {
  $procs = Get-ClaudeProcs
  if ($procs.Count -eq 0) { return $false }
  foreach ($p in $procs) { if ($p.MainWindowHandle -ne 0) { [void]$p.CloseMainWindow() } }
  $deadline = (Get-Date).AddSeconds(8)
  while ((Get-Date) -lt $deadline -and (Get-ClaudeProcs).Count -gt 0) { Start-Sleep -Milliseconds 500 }
  foreach ($p in (Get-ClaudeProcs)) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch {} }
  Start-Sleep -Seconds 2
  if ((Get-ClaudeProcs).Count -gt 0) { throw 'Could not close the Claude desktop app. Close it by hand and run again.' }
  return $true
}

function Start-ClaudeDesktop {
  $id = 'Claude_pzs8sxrjxfjjc!Claude'
  try { $a = Get-StartApps | Where-Object { $_.Name -eq 'Claude' } | Select-Object -First 1; if ($a) { $id = $a.AppID } } catch {}
  Start-Process -FilePath 'explorer.exe' -ArgumentList ('shell:AppsFolder\' + $id)
}

function Restart-ClaudeDesktop([string]$okMessage) {
  try { Start-ClaudeDesktop; Write-Host $okMessage }
  catch { Write-Host 'Could not reopen Claude automatically - start it from the Start menu.' }
}

function Get-ActiveAccountId {
  if (-not (Test-Path -LiteralPath $configPath)) { return $null }
  $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
  return [string]$cfg.lastKnownAccountUuid
}

function Copy-Tree([string]$src, [string]$dst) {
  & robocopy $src $dst /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE) for $src" }
}

function Backup-ClaudeData([string]$dest) {
  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  Copy-Tree $projectsRoot (Join-Path $dest 'projects')
  Copy-Tree $sessionsRoot (Join-Path $dest 'claude-code-sessions')
  return $dest
}

function Select-OrgDir($acctDir, [string]$orgPrefix) {
  $orgs = @(Get-ChildItem -LiteralPath $acctDir.FullName -Directory)
  if ($orgPrefix) { $orgs = @($orgs | Where-Object { $_.Name -like "$orgPrefix*" }) }
  if ($orgs.Count -eq 0) { throw 'No matching org folder inside the target account.' }
  foreach ($filter in @('local_*.json', '*')) {
    $best = $null; $bestTime = [datetime]::MinValue
    foreach ($o in $orgs) {
      $f = Get-ChildItem -LiteralPath $o.FullName -File -Filter $filter -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if ($f -and $f.LastWriteTime -gt $bestTime) { $best = $o; $bestTime = $f.LastWriteTime }
    }
    if ($best) { return $best.FullName }
  }
  return $orgs[0].FullName
}

function Confirm-OrExit([string]$question) {
  if ($Yes) { return $true }
  $a = Read-Host $question
  return ($a -match '^(y|yes)$')
}

function Invoke-Main {
  foreach ($p in @($sessionsRoot, $projectsRoot)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "Not found: $p" }
  }

  if ($BackupOnly) {
    if (-not $BackupDir) { throw '-BackupOnly needs -BackupDir' }
    Write-Host ('Backup written to: ' + (Backup-ClaudeData (Join-Path $BackupDir ('claude-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss')))))
    return
  }

  # ---- undo -----------------------------------------------------------------------------------------------
  if ($Undo) {
    $last = Get-ChildItem -LiteralPath $logDir -Filter 'copied-*.log' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $last) { Write-Host 'No sync log found - nothing to undo.'; return }
    $files = @(Get-Content -LiteralPath $last.FullName -Encoding UTF8 | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    $files = @($files | Where-Object { $_.StartsWith($sessionsRoot, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $_ -Leaf) -like 'local_*.json' })
    Write-Host ('Undo the sync from log ' + $last.Name + ':')
    $oldDir = Join-Path $logDir ($last.BaseName -replace '^copied-', 'replaced-')
    foreach ($f in $files) {
      $verb = 'remove '; if (Test-Path -LiteralPath (Join-Path $oldDir $f.Substring($sessionsRoot.Length))) { $verb = 'restore' }
      Write-Host ('  ' + $verb + ' ' + $f)
    }
    if ($files.Count -eq 0) { Write-Host '  (those files are already gone)'; Rename-Item -LiteralPath $last.FullName -NewName ($last.Name + '.undone'); return }
    if (-not (Confirm-OrExit 'Type Y and press Enter to undo them (the Claude desktop app will be closed and reopened)')) { Write-Host 'Cancelled. Nothing was changed.'; return }
    if (Test-InsideClaude) { throw 'Run this by double-clicking the .bat file in File Explorer, not from inside the Claude app.' }
    $wasRunning = Stop-ClaudeDesktop
    foreach ($f in $files) {
      $old = Join-Path $oldDir $f.Substring($sessionsRoot.Length)
      if (Test-Path -LiteralPath $old) { Copy-Item -LiteralPath $old -Destination $f -Force } else { Remove-Item -LiteralPath $f }
    }
    Rename-Item -LiteralPath $last.FullName -NewName ($last.Name + '.undone')
    Write-Host ('Undid {0} file(s).' -f $files.Count)
    if ($wasRunning) { Restart-ClaudeDesktop 'Claude desktop reopened.' }
    return
  }

  # ---- inventory ------------------------------------------------------------------------------------------
  function Read-Sessions {
    foreach ($f in (Get-ChildItem -LiteralPath $sessionsRoot -Recurse -File -Filter 'local_*.json')) {
      try { $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }
      catch { Write-Host ('WARNING: unreadable, ignored: ' + $f.FullName) -ForegroundColor Yellow; continue }
      $parts = $f.FullName.Substring($sessionsRoot.Length).TrimStart('\').Split('\')
      [pscustomobject]@{
        File = $f; Account = $parts[0]; Org = $parts[1]; Name = $f.Name
        Cli = [string]$j.cliSessionId; Activity = [long]$j.lastActivityAt; Title = [string]$j.title; Cwd = [string]$j.cwd
      }
    }
  }
  $sessions = @(Read-Sessions)
  $accountDirs = @(Get-ChildItem -LiteralPath $sessionsRoot -Directory)

  Write-Host ('Claude data: ' + $dataRoot)
  Write-Host 'Accounts found:'
  foreach ($a in $accountDirs) {
    $mine = @($sessions | Where-Object { $_.Account -eq $a.Name })
    $last = ''
    if ($mine.Count -gt 0) { $last = ($mine | Sort-Object { $_.File.LastWriteTime } -Descending | Select-Object -First 1).File.LastWriteTime.ToString('yyyy-MM-dd HH:mm') }
    Write-Host ('  {0}  sessions={1}  last={2}' -f $a.Name, $mine.Count, $last)
  }

  # ---- target account(s) ------------------------------------------------------------------------------------
  $how = ''
  $wanted = $TargetAccount
  if ($AllAccounts) {
    $targetAccts = @($accountDirs | Where-Object { $n = $_.Name; @($sessions | Where-Object { $_.Account -eq $n }).Count -gt 0 })
    if ($targetAccts.Count -lt 2) { Write-Host 'Fewer than two accounts hold sessions - nothing to sync between.'; return }
  } elseif ($wanted) { $how = '(from -TargetAccount)' }
  else {
    $wanted = Get-ActiveAccountId
    if ($wanted) { $how = '(active account, from the app config)' }
  }
  if ($AllAccounts) { }
  elseif ($wanted) {
    $hit = @($accountDirs | Where-Object { $_.Name -like "$wanted*" })
    if ($hit.Count -ne 1) { throw "Account '$wanted' has no session folder yet (matched $($hit.Count)). Open the Code tab once in the app with that account, then run again." }
    $targetAcct = $hit[0]
  } else {
    if ($Apply -or $OneClick) { throw 'Cannot tell which account is active. Pass -TargetAccount <id>.' }
    if ($sessions.Count -eq 0) { throw 'No sessions found at all.' }
    $newest = $sessions | Sort-Object { $_.File.LastWriteTime } -Descending | Select-Object -First 1
    $targetAcct = $accountDirs | Where-Object { $_.Name -eq $newest.Account }
    $how = '(GUESSED from newest session - verify!)'
  }
  if (-not $AllAccounts) { $targetAccts = @($targetAcct) }

  # ---- plan -------------------------------------------------------------------------------------------------
  function Read-Transcripts {
    $t = @{}
    foreach ($d in (Get-ChildItem -LiteralPath $projectsRoot -Directory)) {
      foreach ($f in (Get-ChildItem -LiteralPath $d.FullName -Filter '*.jsonl' -File)) { $t[$f.BaseName] = $true }
    }
    return $t
  }
  $transcripts = Read-Transcripts

  function Get-PlanFor($acct) {
    $dir = Select-OrgDir $acct $TargetOrg
    Write-Host ('Target: {0}\{1}  {2}' -f $acct.Name, (Split-Path $dir -Leaf), $how)
    $have = @{}; $haveCli = @{}; $deleted = @{}
    foreach ($s in ($sessions | Where-Object { $_.Account -eq $acct.Name })) {
      $have[$s.Name] = @{ Cli = $s.Cli; Activity = $s.Activity; Path = $s.File.FullName }
      if ($s.Cli) { $haveCli[$s.Cli] = $true }
    }
    # the app leaves  deleted_<id>  behind when the user deletes a session
    foreach ($f in (Get-ChildItem -LiteralPath $acct.FullName -Recurse -File -Filter 'deleted_*')) { $deleted['local_' + $f.Name.Substring(8) + '.json'] = $true }
    $sources = @($sessions | Where-Object { $_.Account -ne $acct.Name })
    if ($SourceAccount) {
      $sources = @($sources | Where-Object { $acc = $_.Account; @($SourceAccount | Where-Object { $acc -like "$_*" }).Count -gt 0 })
    }
    # newest first, so when several accounts offer the same session the latest version is the one taken
    foreach ($s in ($sources | Sort-Object Activity -Descending)) {
      $action = ''; $dest = Join-Path $dir $s.Name; $mine = $have[$s.Name]
      if (-not $s.Cli -or -not $transcripts.ContainsKey($s.Cli)) { $status = 'SKIP (transcript missing)' }
      elseif ($mine -and $mine.Cli -eq $s.Cli) {
        if ($s.Activity -gt $mine.Activity) { $status = $action = 'UPDATE'; $dest = $mine.Path }
        else { $status = 'SKIP (up to date)' }
      }
      elseif ($haveCli.ContainsKey($s.Cli)) { $status = 'SKIP (up to date)' }
      elseif ($deleted.ContainsKey($s.Name)) { $status = 'SKIP (deleted in target)' }
      elseif ($mine) {
        # continued separately in both accounts: named after its transcript, so a later run recognises it
        $dest = Join-Path $dir ('local_' + $s.Cli + '.json')
        if ($deleted.ContainsKey((Split-Path $dest -Leaf))) { $status = 'SKIP (deleted in target)' }
        elseif (Test-Path -LiteralPath $dest) { $status = 'SKIP (name in use)' }
        else { $status = 'COPY (other version)'; $action = 'BRANCH' }
      }
      else { $status = $action = 'COPY' }
      if ($action) {
        $haveCli[$s.Cli] = $true
        if ($action -ne 'BRANCH') { $have[$s.Name] = @{ Cli = $s.Cli; Activity = $s.Activity; Path = $dest } }
      }
      [pscustomobject]@{
        Status = $status; Title = $s.Title; Cwd = $s.Cwd
        CwdExists = ($s.Cwd -and (Test-Path -LiteralPath $s.Cwd)); From = $s.Account.Substring(0, 8); To = $acct.Name.Substring(0, 8)
        Src = $s.File.FullName; Dest = $dest; Action = $action
      }
    }
  }

  # what the target file should contain; edited as text so every other field stays byte-for-byte
  function Get-NewContent($p) {
    $raw = [IO.File]::ReadAllText($p.Src)
    if ($p.Action -eq 'UPDATE') {
      $arch = [bool]([IO.File]::ReadAllText($p.Dest) | ConvertFrom-Json).isArchived
      if ([bool]($raw | ConvertFrom-Json).isArchived -ne $arch) {
        $raw = ([regex]'("isArchived"\s*:\s*)(true|false)').Replace($raw, ('${1}' + "$arch".ToLower()), 1)
      }
      if ([bool]($raw | ConvertFrom-Json).isArchived -ne $arch) { throw "Could not keep the archived state of $($p.Dest)" }
    } elseif ($p.Action -eq 'BRANCH') {
      $newId = [IO.Path]::GetFileNameWithoutExtension($p.Dest)
      $raw = $raw.Replace([IO.Path]::GetFileNameWithoutExtension($p.Src), $newId)
      $raw = ([regex]'("title"\s*:\s*")').Replace($raw, ('${1}[' + $p.From + '] '), 1)
      if (($raw | ConvertFrom-Json).sessionId -ne $newId) { throw "Could not build a separate entry from $($p.Src)" }
    }
    $null = $raw | ConvertFrom-Json   # must still parse
    return $raw
  }

  Write-Host ''
  $plan = @(foreach ($a in $targetAccts) { Get-PlanFor $a })
  if ($plan.Count -eq 0) { Write-Host 'Nothing to do: no sessions in other accounts.'; return }
  ($plan | Select-Object Status, Title, Cwd, CwdExists, From, To | Format-Table -AutoSize | Out-String -Width 240) | Write-Host
  $todo = @($plan | Where-Object { $_.Action })
  $nUpd = @($todo | Where-Object { $_.Action -eq 'UPDATE' }).Count
  Write-Host ('{0} to copy, {1} to update, {2} skipped.' -f ($todo.Count - $nUpd), $nUpd, ($plan.Count - $todo.Count))

  if (-not $Apply -and -not $OneClick) {
    Write-Host ''
    Write-Host 'DRY RUN - nothing was changed. For the one-click flow, double-click Sync-Claude-Sessions.bat'
    return
  }
  if ($todo.Count -eq 0) { Write-Host 'Everything is already synced.'; return }

  # ---- apply ------------------------------------------------------------------------------------------------
  $backupDest = $null
  $wasRunning = $false
  if ($OneClick) {
    if (-not (Confirm-OrExit 'Type Y and press Enter to continue (the Claude desktop app will be closed and reopened - save your work first)')) {
      Write-Host 'Cancelled. Nothing was changed.'; return
    }
    if (Test-InsideClaude) { throw 'Run this by double-clicking the .bat file in File Explorer, not from inside the Claude app.' }
    $backupDest = Join-Path $PSScriptRoot 'backup'
    Write-Host 'Closing Claude desktop ...'
    $wasRunning = Stop-ClaudeDesktop
  } else {
    if ((Get-ClaudeProcs).Count -gt 0 -and -not $Force) {
      throw 'A Claude process is running. Close the desktop app (also from the tray) and retry, or use -OneClick.'
    }
    if ($BackupDir) { $backupDest = Join-Path $BackupDir ('claude-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
  }

  if ($backupDest) { Write-Host 'Backing up chats and session list ...'; Write-Host ('Backup written to: ' + (Backup-ClaudeData $backupDest)) }

  if ($wasRunning) {
    # the app may have saved sessions while the question was open or while closing: plan again from what is on disk now
    Write-Host 'Checking again now that the app is closed ...'
    $sessions = @(Read-Sessions); $transcripts = Read-Transcripts
    $todo = @(foreach ($a in $targetAccts) { Get-PlanFor $a }) | Where-Object { $_.Action }
    $todo = @($todo)
  }

  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $log = Join-Path $logDir "copied-$stamp.log"
  foreach ($p in $todo) {
    $content = Get-NewContent $p
    if ($p.Action -eq 'UPDATE') {
      $old = Join-Path (Join-Path $logDir "replaced-$stamp") $p.Dest.Substring($sessionsRoot.Length)
      New-Item -ItemType Directory -Force -Path (Split-Path $old) | Out-Null
      Copy-Item -LiteralPath $p.Dest -Destination $old
    }
    Add-Content -LiteralPath $log -Value $p.Dest -Encoding UTF8
    [IO.File]::WriteAllText($p.Dest, $content)   # UTF-8 without BOM, like the app
  }
  Write-Host ''
  Write-Host ('Copied or updated {0} session file(s).' -f $todo.Count)
  if ($OneClick) {
    if ($wasRunning) { Restart-ClaudeDesktop 'Claude desktop reopened - the old sessions should now be in the sidebar.' }
    else { Write-Host 'Start Claude desktop - the old sessions should now be in the sidebar.' }
    Write-Host 'Not what you wanted? Double-click Undo-Sync-Claude-Sessions.bat'
  } else {
    Write-Host ('Start Claude desktop. To undo, run with -Undo (log: ' + $log + ')')
  }
}

try { Invoke-Main }
catch {
  Write-Host ''
  Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
  exit 1
}
