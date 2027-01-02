#requires -Version 7.4
# Each setting gets a fresh paired reference. Reverse the order in a separate run.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$EngineRoot,
  [Parameter(Mandatory)][string]$RunRoot,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
  [Parameter(Mandatory)][ValidateSet('mtp','cache','cpu')][string]$Study,
  [Parameter(Mandatory,ParameterSetName='Timed')][DateTimeOffset]$IdleUntil,
  [Parameter(Mandatory,ParameterSetName='Unlimited')][switch]$NoTimeout,
  [switch]$Reverse
)
$ErrorActionPreference='Stop'
$steps=switch ($Study) {
  'mtp' {
    @{Label='draft-2';Preset='reference'}
    foreach ($n in 1,3,4) { @{Label="draft-$n";Preset='adaptive-mtp';Draft=$n} }
  }
  'cache' {
    foreach ($n in 2752,2880,3008) { @{Label="cache-$n";Preset='adaptive-cache';TrialCacheMiB=$n} }
  }
  'cpu' {
    foreach ($n in 1024,2048) { @{Label="batch-$n";Preset='adaptive-batch';Batch=$n} }
    foreach ($n in 4,12) { @{Label="threads-$n";Preset='adaptive-threads';Threads=$n} }
  }
}
if ($Reverse) { [array]::Reverse($steps) }
$common=@{
  Bloodrunner=$Bloodrunner;EngineRoot=$EngineRoot;Revision=$Revision
  Context=32768;Depth=2048;CacheMiB=2496;GpuTrace=$true;Reverse=$Reverse
}
if ($NoTimeout) { $common.NoTimeout=$true } else { $common.IdleUntil=$IdleUntil }
$root=(New-Item -ItemType Directory -Path $RunRoot).FullName
$first=$null
foreach ($step in $steps) {
  $label=$step.Label
  $step.Remove('Label')
  $directory=Join-Path $root $label
  Write-Host "Running $label"
  & "$PSScriptRoot/paired.ps1" @common @step -RunRoot $directory
  $rows=Get-Content -Raw -LiteralPath "$directory/pair.json" | ConvertFrom-Json
  if ($rows.Count -ne 2) { throw "Incomplete pair for $label" }
  if (!$first) { $first=$rows[0] }
  foreach ($row in $rows) {
    if (!$row.launch.released -or $row.engine_sha256 -ne $first.engine_sha256 -or
        $row.input_sha256 -ne $first.input_sha256 -or $row.launch.kernels -ne $first.launch.kernels -or
        $row.launch.vocab_sha256 -ne $first.launch.vocab_sha256 -or $row.samples.Count -ne 3 -or
        ($row.samples | Where-Object output_sha256 -ne $first.samples[0].output_sha256)) {
      throw "Workload, output or cleanup mismatch for $label"
    }
  }
}
Write-Host "Completed $Study sweep"
