param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$Fixture,
  [Parameter(Mandatory)][string]$RunRoot
)
$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $RunRoot) { throw 'Use a fresh test directory.' }
New-Item -ItemType Directory -Path $RunRoot | Out-Null
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
function Wait-Until($predicate, [int]$seconds, [string]$what) {
  $end = [DateTime]::UtcNow.AddSeconds($seconds)
  do {
    if (& $predicate) { return }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $end)
  throw "Timeout: $what"
}
function Assert-Stopped([int]$childPid, [int]$port) {
  if ($childPid -gt 0 -and (Get-Process -Id $childPid -ErrorAction SilentlyContinue)) {
    throw "Fixture child $childPid is still running"
  }
  if ($port -gt 0 -and (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) {
    throw "Port $port is still listening"
  }
}
function Run-Case([string]$case, [string]$modelName, [bool]$expectReady, [bool]$cancel) {
  $dir = Join-Path $RunRoot $case
  New-Item -ItemType Directory -Path $dir | Out-Null
  $model = Join-Path $dir $modelName
  [IO.File]::WriteAllText($model,'TEST FIXTURE ONLY')
  $stop = Join-Path $dir 'stop'
  $stdout = Join-Path $dir 'stdout.log'
  $stderr = Join-Path $dir 'stderr.log'
  $args = @('serve',$Fixture,$model,(Split-Path -Parent $Fixture),$curl,$stop,'32768','256','8','30')
  if ($args | Where-Object { $_ -match '"' }) { throw 'Unexpected quote in test path' }
  $line = ($args | ForEach-Object { '"' + $_ + '"' }) -join ' '
  $proc = Start-Process -FilePath $Bloodrunner -ArgumentList $line -WorkingDirectory $dir -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
  $childPid = 0
  $port = 0
  try {
    Wait-Until {
      $proc.Refresh()
      if ($proc.HasExited) { return $true }
      if (!(Test-Path -LiteralPath $stderr)) { return $false }
      return ((Get-Content -LiteralPath $stderr -Raw) -match 'Starting owned llama-server PID (\d+) on loopback port (\d+)')
    } 10 "$case start"
    $log = Get-Content -LiteralPath $stderr -Raw
    if ($log -match 'Starting owned llama-server PID (\d+) on loopback port (\d+)') {
      $childPid = [int]$Matches[1]; $port=[int]$Matches[2]
      if ($port -eq 1337 -or $port -eq 18089) { throw 'Reserved port used' }
    }
    if ($expectReady) {
      Wait-Until {
        $proc.Refresh()
        if ($proc.HasExited) { return $true }
        if (!(Test-Path -LiteralPath $stdout)) { return $false }
        return ((Get-Content -LiteralPath $stdout -Raw) -match 'READY http://127\.0\.0\.1:(\d+)/v1')
      } 12 "$case readiness"
      $output = Get-Content -LiteralPath $stdout -Raw
      if ($output -notmatch 'READY http://127\.0\.0\.1:(\d+)/v1 PID=(\d+) MODEL=qwen4-35b-a3b-uncensored CTX=32768') {
        throw "$case failed to reach verified readiness: $(Get-Content -LiteralPath $stderr -Raw)"
      }
      if ([int]$Matches[1] -ne $port -or [int]$Matches[2] -ne $childPid) { throw 'Ready identity mismatch' }
      $listener = Get-NetTCPConnection -LocalPort $port -State Listen | Select-Object -First 1
      if ($listener.OwningProcess -ne $childPid) { throw 'Port is not owned by the launched fixture' }
      $child = Get-Process -Id $childPid
      if ($child.Path -ne $Fixture) { throw 'Executable identity mismatch' }
      [IO.File]::WriteAllText($stop,'stop')
    } elseif ($cancel) {
      [IO.File]::WriteAllText($stop,'stop')
    }
    if (!$proc.WaitForExit(15000)) { throw "$case did not exit" }
    $proc.Refresh()
    $output = Get-Content -LiteralPath $stdout -Raw
    $errors = Get-Content -LiteralPath $stderr -Raw
    if ($expectReady) {
      if ($proc.ExitCode -ne 0 -or $output -notmatch 'STOPPED PID=') { throw "$case did not stop cleanly" }
    } elseif ($cancel) {
      if ($proc.ExitCode -ne 0 -or $errors -notmatch 'CANCELLED before readiness') { throw "$case cancellation failed: $errors" }
    } else {
      if ($proc.ExitCode -eq 0 -or $output -match 'READY ') { throw 'Failed startup was reported ready' }
    }
    Assert-Stopped $childPid $port
    Write-Output "$case PASS (port $port, own child released)"
  } finally {
    $proc.Refresh()
    if (!$proc.HasExited) {
      $proc.Kill()
      $proc.WaitForExit(5000) | Out-Null
    }
  }
}
Run-Case 'start-stop' 'model fixture.gguf' $true $false
Run-Case 'restart' 'model fixture.gguf' $true $false
Run-Case 'failed-startup' 'fail.gguf' $false $false
Run-Case 'cancel-startup' 'hang.gguf' $false $true
