#requires -Version 7.4
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$EngineRoot,
  [Parameter(Mandatory)][string]$RunRoot,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
  [Parameter(Mandatory,ParameterSetName='Timed')][DateTimeOffset]$IdleUntil,
  [Parameter(Mandatory,ParameterSetName='Unlimited')][switch]$NoTimeout,
  [ValidateSet('reference','adaptive-cache','adaptive-mtp','adaptive-batch','adaptive-threads','combined')]
  [string]$Preset='reference',
  [ValidateSet(32768,262144)][int]$Context=32768,
  [ValidateSet(2048,32000,64000,256000)][int]$Depth=2048,
  [ValidateRange(0,5200)][int]$CacheMiB=0,
  [ValidateRange(0,5200)][int]$TrialCacheMiB=0,
  [ValidateRange(1,4)][int]$Draft=3,
  [ValidateSet(1024,2048,4096)][int]$Batch=2048,
  [ValidateSet(4,8,12)][int]$Threads=4,
  [string]$ExpertServer,
  [ValidateRange(1,256)][int]$ResidentSlotsPerLayer,
  [switch]$GpuTrace,
  [switch]$Reverse,
  [switch]$Replay
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/engine.ps1"
. "$PSScriptRoot/paired-engine.ps1"
function Assert-Window {
  if ($NoTimeout) { return }
  $left=($IdleUntil-[DateTimeOffset]::UtcNow).TotalSeconds
  if ($left -lt 30 -or $left -gt 600) { throw 'Require 30 to 600 seconds left in the approved window' }
}
function Assert-Available {
  Assert-Window
  $free=Ensure-FreeGpu
  $ram=(Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory).AvailableMBytes
  Write-Host "Available RAM $ram MiB, free VRAM $free MiB"
  if ($ram -lt 32768) { throw 'Insufficient available RAM for a clean comparison' }
  $free
}
if ($ResidentSlotsPerLayer -and !$ExpertServer) { throw 'Placement requires -ExpertServer' }
if ($ExpertServer -and (!$Replay -or !$GpuTrace -or $Preset -ne 'adaptive-mtp' -or $Draft -ne 3)) {
  throw 'Expert scheduling requires -Replay -GpuTrace -Preset adaptive-mtp -Draft 3'
}
if ($TrialCacheMiB -and ($TrialCacheMiB -lt 256 -or $Preset -notin 'adaptive-cache','combined')) {
  throw 'Trial cache requires a cache experiment and at least 256 MiB'
}
if (!$IsWindows -or $Depth+128 -gt $Context) { throw 'Invalid platform or capacity' }
$mutex=[Threading.Mutex]::new($false,'Local\BloodrunnerInferenceOwner')
$owned=$false
try {
  $owned=$mutex.WaitOne(0)
  if (!$owned) { throw 'Session already in use' }
  [void](Assert-Available)
  $Bloodrunner=(Resolve-Path -LiteralPath $Bloodrunner).Path
  $root=(New-Item -ItemType Directory -Path $RunRoot).FullName
  $files=Get-EngineFiles $EngineRoot $Bloodrunner
  if ($ExpertServer) {
    $files.exe=(Get-Item -LiteralPath $ExpertServer -ErrorAction Stop).FullName
    if ((Split-Path -Leaf $files.exe) -ne 'llama-server.exe') { throw 'Expected an experimental llama-server.exe' }
    $library=Join-Path (Split-Path $files.exe) 'br_expert.dll'
    $libraryHash=(Get-FileHash -LiteralPath $library).Hash
  }
  $kernels=Get-KernelSettings $files.vocab $Context
  $free=Assert-Available
  if (!$CacheMiB) { $CacheMiB=(Get-Profile reference $free).cache }
  $order=if ($Reverse) { 'bloodrunner','patched' } else { 'patched','bloodrunner' }
  $runId=[guid]::NewGuid().ToString()
  $reference=Get-Profile reference $free
  $trial=Get-Profile $Preset $free $TrialCacheMiB
  if ($Preset -ne 'reference' -and !($reference.Keys | Where-Object { $reference[$_] -ne $trial[$_] })) {
    throw 'Preset has no effect in this configuration'
  }
  $vocabHash=(Get-FileHash -LiteralPath $files.vocab).Hash
  $supervisorHash=(Get-FileHash -LiteralPath $Bloodrunner).Hash
  $kernelText=($kernels.Keys | Sort-Object | ForEach-Object { if ($_ -ne 'LLAMA_DRAFT_VOCAB') { "$_=$($kernels[$_])" } }) -join ','
  $reports=@()
  foreach ($candidate in $order) {
    $free=Assert-Available
    $mode=if ($candidate -eq 'patched' -and !$Replay) { 'reference' } else { $Preset }
    $cap=if ($mode -eq 'reference') { 0 } else { $TrialCacheMiB }
    $profile=Get-Profile $mode $free $cap
    $expected=if ($mode -eq 'reference') { $reference } else { $trial }
    foreach ($key in $expected.Keys) {
      if ($profile[$key] -ne $expected[$key]) { throw 'Memory drift changed profile' }
    }
    $dir=(New-Item -ItemType Directory -Path (Join-Path $root $candidate)).FullName
    Write-Host "Starting $candidate ($mode), cache $($profile.cache) MiB"
    if ($ExpertServer) {
      # Keep the treatment separate from the common kernel settings in the report.
      $kernels.Remove('LLAMA_KOPT_BR_RESIDENT_SLOTS')
      $kernels.LLAMA_KOPT_BR_EXPERT=if ($candidate -eq 'patched') { 'observe' }
        elseif ($ResidentSlotsPerLayer) {
          $kernels.LLAMA_KOPT_BR_RESIDENT_SLOTS=$ResidentSlotsPerLayer
          'placement'
        } else { 'adaptive' }
      if ((Get-FileHash -LiteralPath $library).Hash -ne $libraryHash) { throw 'Expert library changed' }
    }
    $exitCode=Invoke-OwnedEngine $candidate $profile $dir {
      param($port,$childId)
      $timing=if ($NoTimeout) { @{NoTimeout=$true} } else { @{IdleUntil=$IdleUntil} }
      & "$PSScriptRoot/benchmark.ps1" -Candidate $candidate -Port $port -ExpectedPid $childId -Context $Context -Depth $Depth -Revision $Revision -RunRoot "$dir/measurement" -GpuTrace:$GpuTrace @timing | Out-Host
    }
    $report=Get-Content -Raw -LiteralPath "$dir/measurement/result.json" | ConvertFrom-Json -AsHashtable
    $report.launch=[ordered]@{
      pair=$runId;order=($order -join ',');preset=$mode;profile=$profile;replay=[bool]$Replay
      shards=$files.shards;vocab_sha256=$vocabHash;kernels=$kernelText;supervisor_sha256=$supervisorHash
      free_before_mib=$free;free_after_mib=(Ensure-FreeGpu);exit_code=$exitCode;released=$true
    }
    if ($ExpertServer) {
      if ((Get-FileHash -LiteralPath $library).Hash -ne $libraryHash) { throw 'Expert library changed' }
      $report.launch.expert=Get-ExpertEvidence "$dir/stderr.log" $kernels.LLAMA_KOPT_BR_EXPERT $libraryHash $ResidentSlotsPerLayer
    }
    $reports+=$report
    $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$dir/result.json"
    if ($reports.Count -eq 1) { Start-Sleep -Seconds 2 }
  }
  Save-PairReport $reports $root
} finally {
  if ($owned) { $mutex.ReleaseMutex() }
  $mutex.Dispose()
}
