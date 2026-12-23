# Self-check on throwaway folders: powershell -NoProfile -ExecutionPolicy Bypass -File test-sync.ps1
$ErrorActionPreference = 'Stop'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('sync-test-' + [guid]::NewGuid())
$root = "$tmp\data\claude-code-sessions"; $proj = "$tmp\home\.claude\projects\p"
$A = 'aaaaaaaa-0000'; $B = 'bbbbbbbb-0000'
New-Item -ItemType Directory -Force "$root\$A\org", "$root\$B\org", $proj | Out-Null
Copy-Item "$PSScriptRoot\sync-claude-sessions.ps1" $tmp   # its logs then land in $tmp
function Put($acct, $id, $cli, $time, $arch = 'false') {
  [IO.File]::WriteAllText("$root\$acct\org\local_$id.json", "{`"sessionId`":`"local_$id`",`"cliSessionId`":`"$cli`",`"cwd`":`"C:\\`",`"lastActivityAt`":$time,`"isArchived`":$arch,`"title`":`"T $id`"}")
  if ($cli -ne 'gone') { [IO.File]::WriteAllText("$proj\$cli.jsonl", '') }
}
function Get-Entry($id) { Get-Content "$root\$A\org\local_$id.json" -Raw | ConvertFrom-Json }
function Assert($ok, $what) { if (-not $ok) { throw "FAIL: $what" }; "ok   $what" }
function Sync([string[]]$more) {
  $old = $env:USERPROFILE; $env:USERPROFILE = "$tmp\home"
  try { & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File "$tmp\sync-claude-sessions.ps1" -DataRoot "$tmp\data" @more | Out-String }
  finally { $env:USERPROFILE = $old }
}
try {
  Put $B new c1 5
  Put $A stale c2 1 'true'; Put $B stale c2 9
  Put $A fresh c3 9;        Put $B fresh c3 1
  Put $A split c4 5;        Put $B split c5 9
  Put $B dead c6 5;         [IO.File]::WriteAllText("$root\$A\org\deleted_dead", '1')
  Put $B lost gone 5
  $go = '-TargetAccount', $A, '-Apply', '-Force'
  $out = Sync $go
  Assert ($out -match '2 to copy, 1 to update, 3 skipped') 'plan counts'
  Assert ((Get-Entry new).cliSessionId -eq 'c1') 'missing session copied'
  Assert ((Get-Entry stale).lastActivityAt -eq 9 -and (Get-Entry stale).isArchived) 'stale entry refreshed, archived state kept'
  Assert ((Get-Entry fresh).lastActivityAt -eq 9) 'newer target entry untouched'
  Assert ((Get-Entry split).cliSessionId -eq 'c4') 'split session: own version kept'
  Assert ((Get-Entry c5).title -eq '[bbbbbbbb] T split' -and (Get-Entry c5).sessionId -eq 'local_c5') 'split session: other version added'
  Assert (-not (Test-Path "$root\$A\org\local_dead.json")) 'deleted session stays deleted'
  Assert ((Sync $go) -match '0 to copy, 0 to update') 'second run does nothing'
  Assert ((Sync ('-TargetAccount', $B)) -match 'COPY \(other version\)' ) 'reverse direction offers the other branch'
  $src = Get-Content "$tmp\sync-claude-sessions.ps1" -Raw   # undo refuses to run inside the app and would close it
  [IO.File]::WriteAllText("$tmp\sync-claude-sessions.ps1", $src.Replace('if (Test-InsideClaude)', 'if ($false)').Replace('$wasRunning = Stop-ClaudeDesktop', '$wasRunning = $false'))
  $null = Sync ('-Undo', '-Yes')
  Assert ((Get-Entry stale).lastActivityAt -eq 1) 'undo restores refreshed entry'
  Assert (-not (Test-Path "$root\$A\org\local_new.json") -and -not (Test-Path "$root\$A\org\local_c5.json")) 'undo removes added entries'
  'ALL PASSED'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
