#requires -Version 7.4
# Measure one already qualified, exclusively owned Windows endpoint. Never start or stop engines.
param(
  [Parameter(Mandatory)][ValidateSet('stock','patched','bloodrunner')][string]$Candidate,
  [Parameter(Mandatory)][ValidateRange(1,65535)][int]$Port,
  [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$ExpectedPid,
  [Parameter(Mandatory)][ValidateSet(32768,262144)][int]$Context,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
  [Parameter(Mandatory)][string]$RunRoot,
  [Parameter(Mandatory,ParameterSetName='Timed')][DateTimeOffset]$IdleUntil,
  [Parameter(Mandatory,ParameterSetName='Unlimited')][switch]$NoTimeout,
  [switch]$GpuTrace,
  [switch]$ExpertSuite,
  [switch]$RequireWslOffline,
  [string]$TracePath,
  [ValidateSet(2048,32000,64000,256000)][int]$Depth=2048
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/measurement.ps1"
. "$PSScriptRoot/gpu-trace.ps1"
function Remaining {
  if ($NoTimeout) { return }
  $left = ($IdleUntil - [DateTimeOffset]::UtcNow).TotalSeconds
  if ($left -le 1 -or $left -gt 600) { throw 'Require an active approved idle window of at most ten minutes' }
  [int][math]::Floor($left)
}
function Assert-Owner {
  if ($RequireWslOffline -and (Get-Process vmmemWSL -ErrorAction SilentlyContinue)) {throw 'WSL active during measurement'}
  if (Get-Process llama-server,strata-poly -ErrorAction SilentlyContinue | Where-Object Id -ne $ExpectedPid) { throw "Concurrent engine detected" }
  $listeners = @(Get-NetTCPConnection -LocalPort $Port -State Listen)
  if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1' -or
      $listeners[0].OwningProcess -ne $ExpectedPid -or $engine.HasExited) { throw 'Lost exclusive loopback endpoint' }
}
function Get-Gauge {
  $engine.Refresh()
  $reading = & nvidia-smi.exe --id=0 --query-gpu=name,driver_version,memory.used,utilization.gpu,power.draw,temperature.gpu,clocks.sm --format=csv,noheader,nounits
  if ($LASTEXITCODE -ne 0) { throw 'GPU telemetry unavailable' }
  $fields = $reading -split ',\s*'
  if ($fields.Count -ne 7) { throw 'Unexpected GPU telemetry' }
  [ordered]@{utc=[DateTimeOffset]::UtcNow;gpu=$fields[0];driver=$fields[1];vram_mib=$fields[2]
    gpu_percent=$fields[3];watts=$fields[4];celsius=$fields[5];sm_mhz=$fields[6]
    working_set_mib=[math]::Round($engine.WorkingSet64/1MB,1)}
}
if (!$IsWindows -or $Port -in 1337,18089 -or $Depth+128 -gt $Context) { throw 'Invalid platform, port or context' }
[void](Remaining)
if (Test-Path -LiteralPath $RunRoot) { throw 'Choose a new report directory' }
$engine = Get-Process -Id $ExpectedPid
if ($engine.Name -ne 'llama-server') { throw 'Unexpected engine' }
Assert-Owner
$exeHash = (Get-FileHash -LiteralPath $engine.Path).Hash
$handler = [Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$handler.AllowAutoRedirect = $false
$client = [Net.Http.HttpClient]::new($handler)
$client.BaseAddress = "http://127.0.0.1:$Port"
$client.Timeout = if ($NoTimeout) { [Threading.Timeout]::InfiniteTimeSpan } else { [TimeSpan]::FromSeconds(15) }
$limit = [Threading.CancellationTokenSource]::new()
if (!$NoTimeout) { $limit.CancelAfter([timespan]::FromSeconds((Remaining))) }
try {
  $models = $client.GetStringAsync('/v1/models',$limit.Token).GetAwaiter().GetResult() | ConvertFrom-Json
  $props = $client.GetStringAsync('/props',$limit.Token).GetAwaiter().GetResult() | ConvertFrom-Json
  if ($models.data[0].id -cne 'qwen4-35b-a3b-uncensored' -or $props.default_generation_settings.n_ctx -ne $Context) {
    throw 'Model or context mismatch'
  }
  if ($ExpertSuite) {
    . "$PSScriptRoot/expert-workload.ps1"
    Measure-ExpertCases
    return
  }
  $content = @{content=('Describe how a compiler schedules independent operations. ' * 512);add_special=$false} | ConvertTo-Json
  $body = [Net.Http.StringContent]::new($content,[Text.Encoding]::UTF8,'application/json')
  $reply = $client.PostAsync('/tokenize',$body,$limit.Token).GetAwaiter().GetResult()
  [void]$reply.EnsureSuccessStatusCode()
  $base = ($reply.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json).tokens
  if (!$base.Count) { throw 'Empty tokenizer output' }
  $tokens = ($base * [int][math]::Ceiling($Depth/$base.Count))[0..($Depth-1)]
  $request = [ordered]@{prompt=$tokens;temperature=0;top_p=1;top_k=1;min_p=0;seed=77;n_predict=128
    stream=$true;cache_prompt=$false;ignore_eos=$true;return_tokens=$true;timings_per_token=$false}
  $json = $request | ConvertTo-Json -Compress
  $samples = @()
  $gauges = @()
  $trace=$null
  try {
    if ($GpuTrace) { $trace=Start-GpuTrace }
    for ($i=0; $i -le 3; $i++) {
      Assert-Owner
      $gauges += Get-Gauge
      [void](Remaining)
      $sample = Invoke-Sample $client $json $limit.Token $Depth 128
      if ($i -gt 0) { $samples += $sample }
    }
    Assert-Owner
    $gauges += Get-Gauge
  } finally {
    if ($trace) { $csv=Stop-GpuTrace $trace }
  }
  if (@($samples.output_sha256 | Sort-Object -Unique).Count -ne 1) { throw 'Output drift across repetitions' }
  $report = [ordered]@{candidate=$Candidate;revision=$Revision;engine_sha256=$exeHash;context=$Context
    prompt_tokens=$Depth;output_tokens=128;input_sha256=(Get-TokenDigest $tokens);seed=77
    summary=(Get-Summary $samples);samples=$samples;snapshots=$gauges}
  if ($GpuTrace) {
    $report.gpu_trace=@(Convert-GpuTrace $csv $samples)
    Assert-GpuCoverage $report.gpu_trace $samples
  }
  $dir = New-Item -ItemType Directory -Path $RunRoot
  $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $dir.FullName 'result.json')
  $report.summary
} finally {
  $limit.Dispose()
  $client.Dispose()
}
