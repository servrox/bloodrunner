#requires -Version 7.4
# Private Windows study. Each invocation collects one trace or measures one independent pair.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$EngineRoot,
  [Parameter(Mandatory)][string]$ExpertServer,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
  [Parameter(Mandatory)][string]$RunRoot,
  [ValidateSet(32768,262144)][int]$Context=32768,
  [ValidateSet(2048,32000,64000)][int]$Depth=2048,
  [switch]$CollectExpertTrace,
  [string]$ExpertProfile,
  [ValidateSet('auto','reference','frequency','layer-balanced','hybrid-25','hybrid-50','hybrid-75')]
  [string]$ExpertPolicy='auto',
  [switch]$Reverse,
  [switch]$RequireWslOffline,
  [switch]$Smoke
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/engine.ps1"
. "$PSScriptRoot/paired-engine.ps1"
. "$PSScriptRoot/expert-profile.ps1"
$NoTimeout=$true
$CacheMiB=2496
$Draft=3
$Batch=4096
$Threads=8
if (!$IsWindows -or $Depth+128 -gt $Context) {throw 'Invalid platform or capacity'}
if ($CollectExpertTrace -and ($ExpertProfile -or $ExpertPolicy -ne 'auto' -or $Depth -ne 2048 -or $Reverse -or $Smoke)) {
  throw 'Trace collection requires an isolated, unprofiled 2K run'
}
function Assert-StudyIdle {
  if ($RequireWslOffline -and (Get-Process vmmemWSL -ErrorAction SilentlyContinue)) {throw 'WSL active'}
  $free=Ensure-FreeGpu
  $ram=(Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory).AvailableMBytes
  if ($free -lt 9258 -or $ram -lt 32768) {throw 'Insufficient memory for the matched profile'}
  return $free
}

$mutex=[Threading.Mutex]::new($false,'Local\BloodrunnerInferenceOwner')
$owned=$false
try {
  $owned=$mutex.WaitOne(0)
  if (!$owned) {throw 'Session occupied'}
  [void](Assert-StudyIdle)
  $Bloodrunner=(Resolve-Path -LiteralPath $Bloodrunner).Path
  $root=(New-Item -ItemType Directory -Path $RunRoot).FullName
  $files=Get-EngineFiles $EngineRoot $Bloodrunner
  $files.exe=(Get-Item -LiteralPath $ExpertServer).FullName
  if ((Split-Path -Leaf $files.exe) -ne 'llama-server.exe') {throw 'Expected isolated llama-server.exe'}
  $library=Join-Path (Split-Path $files.exe) 'br_expert.dll'
  $kernelBase=Get-KernelSettings $files.vocab $Context
  $identity=Get-HotIdentity $files $Bloodrunner $library $kernelBase $Context $CacheMiB
  $plan=if (!$CollectExpertTrace) {Read-ExpertProfile $ExpertProfile $identity $ExpertPolicy}
  $order=if ($CollectExpertTrace) {'patched'} elseif ($Smoke) {'bloodrunner'} elseif ($Reverse) {'bloodrunner','patched'} else {'patched','bloodrunner'}
  $id=[guid]::NewGuid().ToString()
  $reports=@()
  foreach ($candidate in $order) {
    $free=Assert-StudyIdle
    $profile=Get-Profile adaptive-mtp $free
    $dir=(New-Item -ItemType Directory -Path "$root/$candidate").FullName
    $kernels=$kernelBase.Clone()
    $mode='observe'
    $options=@{GpuTrace=$true}
    if ($CollectExpertTrace) {
      $kernels.LLAMA_MOE_CACHE_TRACE=Join-Path $root 'routing.mct'
      $options=@{TracePath=$kernels.LLAMA_MOE_CACHE_TRACE}
    } elseif ($plan -and $candidate -eq 'bloodrunner') {
      $mode='profile'
      $kernels.LLAMA_KOPT_BR_PROFILE=Join-Path $dir 'priorities.txt'
      [IO.File]::WriteAllText($kernels.LLAMA_KOPT_BR_PROFILE,$plan.payload,[Text.Encoding]::ASCII)
    }
    $kernels.LLAMA_KOPT_BR_EXPERT=$mode
    if ((Get-FileHash $library).Hash -ne $identity.library) {throw 'DLL changed'}
    $exitCode=Invoke-OwnedEngine $candidate $profile $dir {
      param($port,$childId)
      if (!$Smoke) { & "$PSScriptRoot/benchmark.ps1" -ExpertSuite -RequireWslOffline:$RequireWslOffline -Candidate $candidate -Port $port -ExpectedPid $childId -Context $Context -Depth $Depth -Revision $Revision -RunRoot "$dir/measurement" -NoTimeout @options | Out-Host }
      if ($Smoke -and $candidate -eq 'bloodrunner') {
        & "$PSScriptRoot/../tests/live-smoke.ps1" -Port $port -ExpectedPid $childId -Context $Context -RunRoot $dir | Out-Host
      }
    }
    $after=Assert-StudyIdle
    if ((Get-FileHash $library).Hash -ne $identity.library) {throw 'DLL changed'}
    if ($Smoke) {
      $evidence=Get-HotEvidence "$dir/stderr.log" $mode $identity.library $plan
      $evidence.identity=$identity
      $evidence | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$root/smoke.json"
      return
    }
    $r=Get-Content -Raw -LiteralPath "$dir/measurement/result.json"|ConvertFrom-Json -AsHashtable
    if ($r.engine_sha256 -ne $identity.engine) {throw 'Build changed'}
    $r.identity=$identity
    if ($CollectExpertTrace) {
      $layout=Get-HotLayout "$dir/stderr.log"
      foreach ($key in $layout.Keys) { $r[$key]=$layout[$key] }
      $r.trace_sha256=(Get-FileHash -LiteralPath $kernels.LLAMA_MOE_CACHE_TRACE).Hash
      $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath "$root/trace.json"
      return
    }
    $r.expert=Get-HotEvidence "$dir/stderr.log" $mode $identity.library $plan
    $r.launch=@{pair=$id;order=($order -join ',');profile=$profile;released=$true;exit_code=$exitCode
      free_before_mib=$free;free_after_mib=$after;policy='reference';profile_sha256=$null}
    if ($plan) {
      $r.launch.policy=$plan.name
      $r.launch.profile_sha256=$plan.hash
      if ($r.samples | Where-Object {$_.input_sha256 -in $plan.inputs}) {throw 'Calibration input in held-out set'}
    }
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath "$dir/result.json"
    $reports+=$r
  }
  for ($i=0; $i -lt $reports[0].samples.Count; $i++) {
    foreach ($key in 'case','input_sha256','output_sha256') {
      if ($reports[0].samples[$i][$key] -ne $reports[1].samples[$i][$key]) {throw "Mismatch in $key"}
    }
  }
  [void](Assert-StudyIdle)
  $reports|ConvertTo-Json -Depth 12|Set-Content -LiteralPath "$root/pair.json"
} finally {
  if ($owned) {$mutex.ReleaseMutex()}
  $mutex.Dispose()
}
