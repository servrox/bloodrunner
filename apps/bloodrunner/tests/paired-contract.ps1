param([string]$Bloodrunner,[string]$Fixture,[string]$RunRoot)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/paired-engine.ps1"
$Context=32768
$CacheMiB=2240
$Draft=3
$Batch=2048
$Threads=4
$IdleUntil=[DateTimeOffset]::UtcNow.AddMinutes(2)
$kernels=@{}
$checks=@{
  reference='2240 2 4096 8'
  'adaptive-cache'='2496 2 4096 8'
  'adaptive-batch'='2240 2 2048 8'
  'adaptive-mtp'='2240 3 4096 8'
  'adaptive-threads'='2240 2 4096 4'
  combined='2496 3 2048 4'
}
foreach ($mode in $checks.Keys) {
  $t=Get-Profile $mode 9027
  if ("$($t.cache) $($t.draft) $($t.batch) $($t.threads)" -ne $checks[$mode]) { throw "Bad profile $mode" }
}
$exact=Get-Profile combined 9691 2880
if ($exact.cache -ne 2880 -or $exact.draft -ne 3 -or $exact.batch -ne 2048 -or $exact.threads -ne 4) {
  throw 'Combined settings changed the exact cache budget'
}
if ((Get-Profile reference 9691).cache -ne 2240) { throw 'Trial cache leaked into reference' }
$root=(New-Item -ItemType Directory -Path $RunRoot).FullName
$files=@{exe=$Fixture;weights="$root\model fixture.gguf";cuda=$env:SystemRoot;curl="$env:SystemRoot\System32\curl.exe"}
[IO.File]::WriteAllText($files.weights,'fixture')
foreach ($candidate in 'patched','bloodrunner') {
  $dir=(New-Item -ItemType Directory -Path "$root/$candidate").FullName
  $code=Invoke-OwnedEngine $candidate (Get-Profile combined 9027) $dir {
    param($port,$childId)
    $state=Invoke-RestMethod "http://127.0.0.1:$port/props" -NoProxy -TimeoutSec 3
    if ($state.default_generation_settings.n_ctx -ne 32768) { throw 'Context mismatch' }
    $line=(Get-CimInstance Win32_Process -Filter "ProcessId=$childId").CommandLine.Replace('"','')
    foreach ($flag in '--spec-draft-n-max 3','--moe-cache-mib 2496','-ub 2048','-t 4') {
      if (!$line.Contains($flag)) { throw "Missing $flag" }
    }
  }
  if ($candidate -eq 'bloodrunner' -and $code -ne 0) { throw 'Bad exit' }
  # Exercise stop and failure cleanup with no runtime deadline.
  $NoTimeout=$true
  $failed=(New-Item -ItemType Directory -Path "$root/$candidate-failure").FullName
  try {
    Invoke-OwnedEngine $candidate (Get-Profile reference 9027) $failed { throw 'Simulated cancellation' }
    throw 'Cancellation ignored'
  } catch { if ($_.Exception.Message -ne 'Simulated cancellation') { throw } }
  $NoTimeout=$false
  "$candidate launch and cancellation PASS"
}

$rows=foreach ($candidate in 'patched','bloodrunner') {
  @{
    candidate=$candidate;engine_sha256='fixture';context=32768;prompt_tokens=2048
    input_sha256='test';seed=77;output_tokens=128
    snapshots=@(@{gpu='fixture';driver='0'})*5
    samples=@(@{output_sha256='fixture';decode_tps=168.574523;prefill_tps=200;ttft_ms=10;total_ms=1000})*3
    summary=@{decode_tps=100;prefill_tps=200;ttft_ms=10;total_ms=1000}
  }
}
$rows[1].samples[0].decode_tps=160.219210
Save-PairReport $rows $root | Out-Null
if (!(Select-String -Quiet -SimpleMatch -Path "$root/comparison.md" -Pattern '168.57 | 160.22 | -4.96%')) {
  throw 'Report must calculate changes before rounding'
}
if (!(Test-Path "$root/pair.json") -or !(Test-Path "$root/comparison.md")) { throw 'Report missing' }
$rows[1].samples[0].output_sha256='changed'
try { Save-PairReport $rows $root; throw 'Accepted different outputs' }
catch { if ($_.Exception.Message -ne 'Output token mismatch') { throw } }
'Paired report PASS'

$log=Join-Path $root 'expert.log'
$line='I BR_EXPERT mode=adaptive layers=29 tokens=128 hits=87 uploads=4 bytes=6815744 single=24 split=8'
@('unrelated',$line,$line) | Set-Content -LiteralPath $log
$expert=Get-ExpertEvidence $log adaptive 'test'
if ($expert.hits -ne 174 -or $expert.uploads -ne 8 -or $expert.single -ne 48 -or
    $expert.split -ne 16 -or $expert.layer_tokens -ne 256 -or $expert.bytes -ne 13631488) {
  throw 'Incorrect expert counters'
}
foreach ($invalid in 'unrelated', 'BR_EXPERT fallback', $line.Replace('adaptive','observe')) {
  $invalid | Set-Content -LiteralPath $log
  try { Get-ExpertEvidence $log adaptive 'test'; throw 'Invalid evidence accepted' }
  catch { if ($_.Exception.Message -notmatch 'Invalid expert telemetry|Missing or inconsistent expert') { throw } }
}
'Expert telemetry PASS'

$layout='I BR_LAYOUT layers=40 experts=256 resident=1535 borrowed=632 original=12 moved=6 target=44'
$counts=$line.Replace('adaptive','placement').Replace('single=24','single=0')
@($layout,$counts) | Set-Content -LiteralPath $log
$placed=Get-ExpertEvidence $log placement test 44
if ($placed.layout.moved -ne 6 -or $placed.layout.borrowed -ne 632) { throw 'Bad placement counters' }
foreach ($wrong in '', $layout.Replace('moved=6','moved=12'), $layout.Replace('target=44','target=40')) {
  @($wrong,$counts) | Set-Content -LiteralPath $log
  try { Get-ExpertEvidence $log placement test 44; throw 'Inactive placement accepted' }
  catch { if ($_.Exception.Message -ne 'Missing or inactive placement') { throw } }
}
'Placement telemetry PASS'
