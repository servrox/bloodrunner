# Run the stock driver against a stub in an isolated directory. No model or GPU.
param([Parameter(Mandatory)][string]$RunRoot)
$ErrorActionPreference='Stop'
$root=(New-Item -ItemType Directory -Path $RunRoot).FullName
Copy-Item "$PSScriptRoot/../scripts/sweep.ps1" $root
@'
param($Bloodrunner,$EngineRoot,$Revision,$Context,$Depth,$CacheMiB,$TrialCacheMiB,
      $Draft=2,$Batch=4096,$Threads=8,$Preset,$RunRoot,[switch]$GpuTrace,[switch]$Reverse,[switch]$NoTimeout)
if (!$GpuTrace -or !$NoTimeout -or $Depth -ne 2048 -or $Context -ne 32768 -or $CacheMiB -ne 2496) {throw 'Bad common flags'}
$experiment=Split-Path -Leaf $RunRoot
$selected=switch ($Preset) {
  'reference' { 'draft-2' }
  'adaptive-mtp' { "draft-$Draft" }
  'adaptive-cache' { "cache-$TrialCacheMiB" }
  'adaptive-batch' { "batch-$Batch" }
  'adaptive-threads' { "threads-$Threads" }
  default { throw 'Unknown preset' }
}
if ($selected -ne $experiment) {throw "Wrong flags for $experiment"}
$dir=New-Item -ItemType Directory -Path $RunRoot
$experiment | Add-Content "$($dir.Parent.FullName)/order"
$rows=foreach ($name in 'patched','bloodrunner') {
  @{candidate=$name;engine_sha256='fixture';input_sha256='tokens';samples=@(@{output_sha256='ok'})*3
    launch=@{released=$true;kernels='flags';vocab_sha256='vocab'}}
}
if ($Reverse) { [array]::Reverse($rows) }
$rows | ConvertTo-Json -Depth 8 | Set-Content "$RunRoot/pair.json"
'@ | Set-Content "$root/paired.ps1"
$expected=@{mtp='draft-2,draft-1,draft-3,draft-4';cpu='batch-1024,batch-2048,threads-4,threads-12';cache='cache-2752,cache-2880,cache-3008'}
foreach ($study in $expected.Keys) {
  foreach ($reverse in $false,$true) {
    $out="$root/$study-$reverse"
    & "$root/sweep.ps1" -Study $study -Reverse:$reverse -RunRoot $out -NoTimeout -EngineRoot fixture -Bloodrunner fixture -Revision ('a'*40)
    $order=Get-Content "$out/order"
    if ($reverse) { [array]::Reverse($order) }
    if (($order -join ',') -ne $expected[$study]) { throw "Bad sweep order $study" }
  }
}
'Sweep contract PASS'
