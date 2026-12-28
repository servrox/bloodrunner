param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$EngineRoot,
  [Parameter(Mandatory)][string]$RunRoot,
  [ValidateSet(32768,262144)][int]$Context = 262144,
  [ValidateRange(1,300)][int]$ReadySeconds = 120,
  [ValidateRange(1,3600)][int]$HoldSeconds = 600,
  [switch]$Smoke
)
$ErrorActionPreference = 'Stop'
# One Bloodrunner-managed inference run per Windows session. Never stop another owner's engine.
$mutex = [Threading.Mutex]::new($false,'Local\BloodrunnerInferenceOwner')
$owned = $false
$process = $null
$saved = @{}
$tuningPattern='^(PATH$|GGML_CUDA_KOPT_|GGML_SCHED_KOPT_|LLAMA_KOPT_|LLAMA_DRAFT_|LLAMA_MTP_TWO_SCHED$|LLAMA_SPEC_PROMPT_SKIP$|LLAMA_KPOOL_)'
function Ensure-FreeGpu {
  if(Get-Process llama-server,strata-poly -ErrorAction SilentlyContinue) { throw 'Existing inference workload detected; refusing to start.' }
  $gpu = & nvidia-smi.exe --id=0 --query-gpu=memory.free,compute_cap --format=csv,noheader,nounits
  $gpuOk = $?
  $line = $gpu | Select-Object -First 1
  if (!$gpuOk -or !$line) { throw 'Could not query the native GPU.' }
  $fields = $line.Split(',')
  if($fields.Count -ne 2 -or $fields[1].Trim() -ne '8.9') { throw 'The preset requires a native SM 8.9 CUDA device.' }
  $free=[int]$fields[0].Trim()
  if($free -lt 8500) { throw "Only $free MiB VRAM free; requires at least 8500 MiB. No existing workload interrupted." }
  return $free
}
function Cache-For([int]$free) {
  $cache = if ($free -ge 11962) { 5200 } else { [int]([math]::Floor(($free-6762)/64)*64) }
  if($free -lt 9000){$cache-=256}
  return [Math]::Max(256,[Math]::Min(5200,$cache))
}
try {
  $owned=$mutex.WaitOne(0)
  if(!$owned){throw 'Another Bloodrunner inference run owns the session mutex.'}
  $free=Ensure-FreeGpu
  $EngineRoot=(Resolve-Path -LiteralPath $EngineRoot).Path
  $Bloodrunner=(Resolve-Path -LiteralPath $Bloodrunner).Path
  $RunRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunRoot)
  $exe=Join-Path $EngineRoot 'build\bin\llama-server.exe'
  $weightsDir=Join-Path $EngineRoot 'weights'
  $weights=Join-Path $weightsDir 'Qwen4-35B-A3B-Uncensored-Heretic-v3-UD-IQ4_XS-00001-of-00002.gguf'
  $second=Join-Path $weightsDir ([IO.Path]::GetFileName($weights).Replace('00001-of-','00002-of-'))
  $vocab=Join-Path $EngineRoot 'presets\rtx-3060\draft_vocab.txt'
  $cuda=Join-Path $EngineRoot 'cuda-12.9.1\bin'
  $curl=Join-Path $env:SystemRoot 'System32\curl.exe'
  foreach($p in @($Bloodrunner,$exe,$weights,$second,$vocab,$curl)){if(!(Test-Path -LiteralPath $p -PathType Leaf)){throw "Missing required file: $p"}}
  if(!(Test-Path -LiteralPath $cuda -PathType Container)){throw 'Missing the dedicated CUDA runtime directory.'}
  if(Test-Path -LiteralPath $RunRoot){throw 'Use a fresh run directory; existing results will not be overwritten.'}
  $expected=@('40C7BDD2FD62BECB73F69E1A2B921892047DEFF976376091CEBA6419F8064E01','419B93856E79A6F2338160D98D3B6B75042C57786AF92C3010405B7B808DC4B4')
  $shards=@($weights,$second)
  for($i=0;$i -lt 2;$i++){
    if((Get-FileHash -LiteralPath $shards[$i] -Algorithm SHA256).Hash -ne $expected[$i]){throw "Shard $($i+1) SHA-256 mismatch"}
    Write-Output "Shard $($i+1) verified"
  }
  if((Get-FileHash -LiteralPath $exe).Hash -ne '5BAE72F3D17980B7FF81C7EAA166C20B0CF627B358363987F178DEF91229B70D'){
    Write-Warning 'Engine differs from the original Windows reference. Record the actual binary hash before comparing builds.'
  }
  $free=Ensure-FreeGpu
  $cache=Cache-For $free
  New-Item -ItemType Directory -Path $RunRoot | Out-Null
  $stop=Join-Path $RunRoot 'stop'
  Get-ChildItem Env: | Where-Object Name -Match $tuningPattern | ForEach-Object {$saved[$_.Name]=$_.Value}
  Get-ChildItem Env: | Where-Object { $_.Name -match $tuningPattern -and $_.Name -ne 'PATH' } | ForEach-Object { Remove-Item -LiteralPath "Env:$($_.Name)" }
  $env:PATH="$cuda;$env:PATH"
  # Adapted from the pinned sudoingX native preset; no tuning in the generic process supervisor.
  $kernels=@{
    LLAMA_DRAFT_VOCAB=$vocab; LLAMA_DRAFT_VOCAB_N=32768
    LLAMA_DRAFT_LAYER_GPU=1; LLAMA_DRAFT_ATTN_WINDOW=32768; LLAMA_KOPT_DRAFT_RING=1
    LLAMA_MTP_TWO_SCHED=1; LLAMA_SPEC_PROMPT_SKIP=1
    GGML_CUDA_KOPT_MISS_LATE=1; GGML_CUDA_KOPT_MOE_SWAP=1; GGML_CUDA_KOPT_MOE_RPB4=3; GGML_CUDA_KOPT_MMVQ1=1
    GGML_CUDA_KOPT_R2MM_FEW1=1; GGML_CUDA_KOPT_R2MM_LB=1; GGML_CUDA_KOPT_R2MM_RPB8=1
    GGML_CUDA_KOPT_HCPRE=1; GGML_CUDA_KOPT_HCSILU=1; GGML_CUDA_KOPT_HCUP=1; GGML_CUDA_KOPT_GNORM=1
    GGML_CUDA_KOPT_SHGATE=1; GGML_CUDA_KOPT_SHGLU=1; GGML_CUDA_KOPT_SMALLK=3; GGML_CUDA_KOPT_GDN_LB=5
    GGML_CUDA_KOPT_LI_DEC=1; GGML_CUDA_KOPT_LI_DEC_Q=1; LLAMA_KPOOL_STRIDED=1; GGML_CUDA_KOPT_FA_ROWS_DEQ=1
    GGML_CUDA_KOPT_TOPK=1; GGML_CUDA_KOPT_TOPKV=1; GGML_CUDA_KOPT_TOPK_CHUNK_MIB=16; GGML_CUDA_KOPT_ROWS=1
    GGML_CUDA_KOPT_GRAPH_KEY=1; GGML_CUDA_KOPT_WARM1=2; GGML_SCHED_KOPT_LATE_SYNC=1; LLAMA_KOPT_NOYIELD=1
  }
  if($Context -gt 32768){$kernels.LLAMA_KOPT_QSA_LIMIT=1;$kernels.LLAMA_KOPT_QSA_CHUNK=256;$kernels.LLAMA_KOPT_DRAFT_UB=512}
  foreach($switch in $kernels.GetEnumerator()){[Environment]::SetEnvironmentVariable($switch.Key,[string]$switch.Value,'Process')}
  for($attempt=1;$attempt -le 3;$attempt++){
    if(Test-Path -LiteralPath $stop){return}
    $free=Ensure-FreeGpu
    $cache=[Math]::Min($cache,(Cache-For $free))
    $stdout=Join-Path $RunRoot "attempt-$attempt.out"
    $stderr=Join-Path $RunRoot "attempt-$attempt.err"
    $argv=@('serve',$exe,$weights,(Split-Path -Parent $exe),$curl,$stop,$Context,$cache,$ReadySeconds,$HoldSeconds)
    if($argv | Where-Object {$_ -match '"'}) {throw 'Unexpected quote in argument'}
    Write-Output "Attempt ${attempt}: $free MiB free, adaptive cache $cache MiB, context $Context"
    $process=Start-Process -FilePath $Bloodrunner -ArgumentList (($argv|ForEach-Object {'"'+$_+'"'}) -join ' ') -WorkingDirectory $RunRoot -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $ready=$false
    $deadline=[DateTime]::UtcNow.AddSeconds($ReadySeconds+5)
    while(!$process.HasExited -and [DateTime]::UtcNow -lt $deadline) {
      if(Test-Path -LiteralPath $stdout){
        $line=Get-Content -LiteralPath $stdout -Raw
        if($line -match 'READY http://127\.0\.0\.1:(\d+)/v1 PID=(\d+) MODEL=qwen4-35b-a3b-uncensored CTX=(\d+)'){
          $port=[int]$Matches[1];$childPid=[int]$Matches[2];$effective=[int]$Matches[3]
          if($effective -ne $Context -or $port -in @(1337,18089)){throw 'Invalid readiness evidence'}
          $listener=Get-NetTCPConnection -LocalPort $port -State Listen | Select-Object -First 1
          if($listener.OwningProcess -ne $childPid -or (Get-Process -Id $childPid).Path -ne $exe){throw 'Unexpected listener/child identity'}
          Write-Output "READY http://127.0.0.1:$port/v1 PID=$childPid MODEL=qwen4-35b-a3b-uncensored CTX=$effective ; stop file: $stop"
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
    if(!$process.WaitForExit(($HoldSeconds+5)*1000)){throw 'Supervisor exceeded its bounded lifetime'}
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
