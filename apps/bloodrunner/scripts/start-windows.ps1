param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$EngineRoot,
  [Parameter(Mandatory)][string]$RunRoot,
  [ValidateSet(32768,262144)][int]$Context = 262144,
  [ValidateRange(1,300)][int]$ReadySeconds = 120,
  [ValidateRange(1,3600)][int]$HoldSeconds = 600,
  [switch]$NoTimeout,
  [switch]$Draft3,
  [string]$ExpertServer,
  [string]$ExpertProfile,
  [ValidateSet('auto','reference','frequency','layer-balanced','hybrid-25','hybrid-50','hybrid-75')]
  [string]$ExpertPolicy='auto',
  [switch]$Smoke
)
$ErrorActionPreference = 'Stop'
if ($Draft3 -and $Context -ne 32768) { throw 'Draft 3 requires -Context 32768.' }
$experiment=$null
if (($ExpertProfile -or $ExpertServer) -and $ExpertPolicy -ne 'reference' -and !$Draft3) {
  throw 'The optional expert profile requires -Draft3'
}
# One Bloodrunner-managed inference run per Windows session. Never stop another owner's engine.
$mutex = [Threading.Mutex]::new($false,'Local\BloodrunnerInferenceOwner')
$owned = $false
$process = $null
$saved = @{}
$tuningPattern='^(PATH$|GGML_CUDA_KOPT_|GGML_SCHED_KOPT_|LLAMA_KOPT_|LLAMA_DRAFT_|LLAMA_MTP_TWO_SCHED$|LLAMA_SPEC_PROMPT_SKIP$|LLAMA_KPOOL_)'
. "$PSScriptRoot/engine.ps1"
function Cache-For([int]$free) {
  $cache = if ($free -ge 11962) { 5200 } else { [int]([math]::Floor(($free-6762)/64)*64) }
  if($free -lt 9000){$cache-=256}
  return [Math]::Max(256,[Math]::Min(5200,$cache))
}
try {
  $owned=$mutex.WaitOne(0)
  if(!$owned){throw 'Another Bloodrunner inference run owns the session mutex.'}
  $free=Ensure-FreeGpu
  $Bloodrunner=(Resolve-Path -LiteralPath $Bloodrunner).Path
  $RunRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunRoot)
  if(Test-Path -LiteralPath $RunRoot){throw 'Use a fresh run directory; existing results will not be overwritten.'}
  if ($Draft3) {
    $profile=& $Bloodrunner profile adaptive-mtp $Context $free 0 3 4096 8
    if ($LASTEXITCODE -ne 0 -or $profile -notmatch '^\d+ 3 4096 8$') {
      throw 'Draft 3 requires a Bloodrunner build with benchmark profiles. Omit -Draft3 for the reference preset.'
    }
  }
  $files=Get-EngineFiles $EngineRoot $Bloodrunner
  $exe=$files.exe; $weights=$files.weights; $curl=$files.curl; $cuda=$files.cuda
  Write-Output 'Both shards verified'
  $free=Ensure-FreeGpu
  $cache=Cache-For $free
  if ($Draft3) {
    $cache=[Math]::Min(2496,$cache)
    Write-Output 'Experimental 32K preset, draft 3, batch 4096, 8 threads'
  }
  New-Item -ItemType Directory -Path $RunRoot | Out-Null
  $stop=Join-Path $RunRoot 'stop'
  Get-ChildItem Env: | Where-Object Name -Match $tuningPattern | ForEach-Object {$saved[$_.Name]=$_.Value}
  Get-ChildItem Env: | Where-Object { $_.Name -match $tuningPattern -and $_.Name -ne 'PATH' } | ForEach-Object { Remove-Item -LiteralPath "Env:$($_.Name)" }
  $env:PATH="$cuda;$env:PATH"
  $kernels=Get-KernelSettings $files.vocab $Context
  if ($Draft3 -and $ExpertPolicy -ne 'reference' -and ($ExpertServer -or $ExpertProfile)) {
    . "$PSScriptRoot/expert-profile.ps1"
    if ($ExpertServer -and (Test-Path -LiteralPath $ExpertServer -PathType Leaf)) {
      $testExe=(Resolve-Path -LiteralPath $ExpertServer).Path
      $lib=Join-Path (Split-Path $testExe) 'br_expert.dll'
      if ((Split-Path -Leaf $testExe) -eq 'llama-server.exe' -and (Test-Path -LiteralPath $lib -PathType Leaf)) {
        $testFiles=$files.Clone()
        $testFiles.exe=$testExe
        $identity=Get-HotIdentity $testFiles $Bloodrunner $lib $kernels $Context $cache
        $experiment=Read-ExpertProfile $ExpertProfile $identity $ExpertPolicy
      }
    }
    if ($experiment) {
      $exe=$testExe
      $kernels.LLAMA_KOPT_BR_EXPERT='profile'
      $kernels.LLAMA_KOPT_BR_PROFILE=Join-Path $RunRoot 'priorities.txt'
      [IO.File]::WriteAllText($kernels.LLAMA_KOPT_BR_PROFILE,$experiment.payload,[Text.Encoding]::ASCII)
    } else {Write-Warning 'No matching expert configuration. Using the reference server.'}
  }
  foreach($switch in $kernels.GetEnumerator()){[Environment]::SetEnvironmentVariable($switch.Key,[string]$switch.Value,'Process')}
  for($attempt=1;$attempt -le 3;$attempt++){
    if(Test-Path -LiteralPath $stop){return}
    $free=Ensure-FreeGpu
    $cache=[Math]::Min($cache,(Cache-For $free))
    if ($experiment -and $cache -ne $identity.cache) {
      Write-Warning 'Cache allocation changed. Using the reference server.'
      $exe=$files.exe
      $experiment=$null
      Remove-Item Env:LLAMA_KOPT_BR_PROFILE,Env:LLAMA_KOPT_BR_EXPERT -ErrorAction SilentlyContinue
    }
    $stdout=Join-Path $RunRoot "attempt-$attempt.out"
    $stderr=Join-Path $RunRoot "attempt-$attempt.err"
    $argv=@('serve',$exe,$weights,(Split-Path -Parent $exe),$curl,$stop,$Context,$cache,$ReadySeconds,$HoldSeconds)
    if ($Draft3) { $argv[0]='serve-bench'; $argv+=@(3,4096,8) }
    if ($NoTimeout) { $argv[8]=0; $argv[9]=0 }
    if($argv | Where-Object {$_ -match '"'}) {throw 'Unexpected quote in argument'}
    Write-Output "Attempt ${attempt}: $free MiB free, adaptive cache $cache MiB, context $Context"
    $process=Start-Process -FilePath $Bloodrunner -ArgumentList (($argv|ForEach-Object {'"'+$_+'"'}) -join ' ') -WorkingDirectory $RunRoot -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $ready=$false
    $deadline=[DateTime]::UtcNow.AddSeconds($ReadySeconds+5)
    while(!$process.HasExited -and ($NoTimeout -or [DateTime]::UtcNow -lt $deadline)) {
      if(Test-Path -LiteralPath $stdout){
        $line=Get-Content -LiteralPath $stdout -Raw
        if($line -match 'READY http://127\.0\.0\.1:(\d+)/v1 PID=(\d+) MODEL=qwen4-35b-a3b-uncensored CTX=(\d+)'){
          $port=[int]$Matches[1];$childPid=[int]$Matches[2];$effective=[int]$Matches[3]
          if($effective -ne $Context -or $port -in @(1337,18089)){throw 'Invalid readiness evidence'}
          $listener=Get-NetTCPConnection -LocalPort $port -State Listen | Select-Object -First 1
          if($listener.OwningProcess -ne $childPid -or (Get-Process -Id $childPid).Path -ne $exe){throw 'Unexpected listener/child identity'}
          Write-Output "READY http://127.0.0.1:$port/v1 PID=$childPid MODEL=qwen4-35b-a3b-uncensored CTX=$effective ; stop file: $stop"
          if ($experiment) {
            if (Select-String -Quiet -LiteralPath $stderr -SimpleMatch "BR_HOT policy=$($experiment.mode) ") {
              Write-Output "Active expert policy $($experiment.name)"
            } else { Write-Warning 'Expert ranking inactive. Reference warmup used.' }
          }
          $ready=$true
          if($Smoke){
            & (Join-Path $PSScriptRoot '..\tests\live-smoke.ps1') -Port $port -ExpectedPid $childPid -Context $Context -RunRoot $RunRoot
            [IO.File]::WriteAllText($stop,'smoke complete')
          }
          break
        }
      }
      Start-Sleep -Milliseconds 200
      $process.Refresh()
    }
    if(!$ready -and !$process.HasExited){
      [IO.File]::WriteAllText($stop,'readiness deadline')
    }
    if ($NoTimeout) { $process.WaitForExit() }
    elseif(!$process.WaitForExit(($HoldSeconds+5)*1000)){throw 'Supervisor exceeded its bounded lifetime'}
    $process.Refresh()
    if($process.ExitCode -eq 0){
      if($Smoke -and !$ready){throw 'Cancelled before smoke acceptance'}
      $output=Get-Content -LiteralPath $stdout -Raw
      if($ready){
        if($output -notmatch "(?m)^STOPPED PID=$childPid PORT=$port\r?$" -or
           (Get-Process -Id $childPid -ErrorAction SilentlyContinue) -or
           (Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object LocalPort -eq $port)){
          throw 'Shutdown evidence missing or owned child/listener still present'
        }
      }
      Write-Output $output
      return
    }
    if($ready -or (Test-Path -LiteralPath $stop) -or $attempt -eq 3 -or $cache -le 512 -or !(Select-String -Quiet -LiteralPath $stderr -Pattern 'out of memory|failed to allocate|could not allocate')){
      throw "Bloodrunner failed: see $stderr"
    }
    $cache=[Math]::Max(256,$cache-512)
  }
} finally {
  if($process) {
    $process.Refresh()
    if(!$process.HasExited){
      if($stop){[IO.File]::WriteAllText($stop,'wrapper cleanup')}
      if(!$process.WaitForExit(5000)){ $process.Kill(); $process.WaitForExit(5000)|Out-Null }
    }
  }
  if($saved.Count -gt 0) {
    Get-ChildItem Env: | Where-Object Name -Match $tuningPattern | ForEach-Object {if(!$saved.ContainsKey($_.Name)){Remove-Item -LiteralPath "Env:$($_.Name)"}}
    foreach($key in $saved.Keys){[Environment]::SetEnvironmentVariable($key,$saved[$key],'Process')}
  }
  if($owned){$mutex.ReleaseMutex()}
  $mutex.Dispose()
}
