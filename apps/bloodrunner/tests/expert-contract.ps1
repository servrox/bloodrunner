param([Parameter(Mandatory)][string]$RunRoot)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/expert-profile.ps1"
. "$PSScriptRoot/../scripts/expert-workload.ps1"
. "$PSScriptRoot/../scripts/paired-engine.ps1"
$dir=(New-Item -ItemType Directory -Path $RunRoot).FullName
$meta=@{version=1;identity=@{shards="abc";context=32768};split=28;resident=1535;borrowed=632
  inputs=@('input')*16;scores=@(1)*10240;policy='hybrid-25';calibration_sha256='e'*64}
$meta|ConvertTo-Json -Depth 4|Set-Content -LiteralPath "$dir/profile.json"
$p=Read-ExpertProfile "$dir/profile.json" $meta.identity auto
if (!$p -or $p.mode -ne 25 -or $p.payload.Split(' ').Count -ne 7173) {throw 'Bad profile'}
if (Read-ExpertProfile "$dir/profile.json" @{shards='changed'} auto) {throw 'Accepted changed model'}
if (Read-ExpertProfile "$dir/missing" $meta.identity frequency) {throw 'Missing profile had effect'}
$log=@(
  'I BR_LAYOUT layers=40 experts=256 resident=1535 borrowed=632 original=12 moved=12 target=0'
  'I BR_HOT policy=25 preferred=383 layers=28 slots=1535'
  'I BR_EXPERT mode=profile layers=28 tokens=128 hits=87 uploads=4 bytes=6815744 single=0 split=8'
)
$log|Set-Content "$dir/fixture.log"
$e=Get-HotEvidence "$dir/fixture.log" profile 'digest' $p
if ($e.preferred -ne 383 -or $e.geometry.split -ne 28) {throw 'Bad profile evidence'}
$calibration=@(Get-ExpertCases $true 2048)
$validation=@(Get-ExpertCases $false 2048)
if ($calibration.Count -ne 19 -or $validation.Count -ne 9 -or
    ($calibration | Where-Object { $_.name -ne 'control' -and $_.name -in $validation.name })) {
  throw 'Task leakage'
}
$client=[pscustomobject]@{}
$client | Add-Member ScriptMethod PostAsync {
  param($path,$body,$token)
  $response=[Net.Http.HttpResponseMessage]::new()
  $response.Content=[Net.Http.StringContent]::new((@{tokens=1..100}|ConvertTo-Json -Compress))
  return [Threading.Tasks.Task]::FromResult($response)
}
$limit=[Threading.CancellationTokenSource]::new()
try {
  foreach ($depth in 2048,32000,64000) {
    $cases=@(Get-ExpertCases $false $depth)
    $ids=Get-ExpertTokens $client $limit $cases[-1]
    if ($ids.Count -ne $depth) {throw 'Wrong token count'}
  }
} finally {$limit.Dispose()}
'Expert profile activation, fallback and holdout PASS'
