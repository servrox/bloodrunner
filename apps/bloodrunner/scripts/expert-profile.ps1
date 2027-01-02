$ExpertModes=@{'frequency'=100;'layer-balanced'=0;'hybrid-25'=25;'hybrid-50'=50;'hybrid-75'=75}

function Get-HotIdentity($Files,$Bloodrunner,$Library,$KernelBase,$Context,$CacheMiB) {
  return [ordered]@{
    shards=$files.shards -join ',';vocab=(Get-FileHash -LiteralPath $files.vocab).Hash
    engine=(Get-FileHash -LiteralPath $files.exe).Hash;library=(Get-FileHash -LiteralPath $library).Hash
    supervisor=(Get-FileHash -LiteralPath $Bloodrunner).Hash;context=$Context
    cache=$CacheMiB;draft=3;batch=4096;threads=8
    kernels=($kernelBase.Keys|Sort-Object|ForEach-Object {if ($_ -ne 'LLAMA_DRAFT_VOCAB') {"$_=$($kernelBase[$_])"}}) -join ','
  }
}

function Read-ExpertProfile($Path, $Identity, $Policy) {
  if ($Policy -eq 'reference') { return }
  try {
    if (!$Path -or (Get-Item -LiteralPath $Path -ErrorAction Stop).Length -gt 1MB) {throw 'No bounded local profile'}
    $raw=[IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path)
    $model=[Text.Encoding]::UTF8.GetString($raw) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    foreach ($key in 'version','split','resident','borrowed') {
      if ($model[$key] -isnot [long]) {throw 'Expected integer layout'}
    }
    if ($model.version -ne 1 -or $model.split -lt 1 -or $model.split -ge 40 -or
        $model.resident -lt 256 -or $model.resident -gt 256*$model.split -or
        $model.borrowed -lt 256 -or $model.borrowed -gt 256*(40-$model.split) -or
        $model.scores.Count -ne 10240 -or $model.inputs.Count -ne 16 -or
        $model.calibration_sha256 -notmatch '^[A-F0-9]{64}$') {throw 'Bad layout'}
    foreach ($key in $Identity.Keys) {
      if ($model.identity[$key] -cne $Identity[$key]) {throw 'Configuration changed'}
    }
    if ($Policy -eq 'auto') {$Policy=$model.policy}
    if (!$ExpertModes.ContainsKey($Policy)) {throw 'Unknown policy'}
    foreach ($value in $model.scores) {
      if ($value -isnot [long] -or $value -lt 0 -or $value -gt 160000000) {throw 'Invalid score'}
    }
    $mode=$ExpertModes[$Policy]
    if (($model.scores | Measure-Object -Sum).Sum -le 0) {throw 'Empty ranking'}
    $count=256*$model.split
    $header="BRH1 $($model.split) $($model.resident) $($model.borrowed) $mode"
    $scores=$model.scores[0..($count-1)] -join ' '
    return @{name=$Policy;mode=$mode;payload="$header $scores";inputs=$model.inputs
      hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw))}
  } catch {
    Write-Warning 'Missing or incompatible expert profile. Using the reference policy.'
    return
  }
}

function Get-HotLayout($Log) {
  $line=@(Select-String -LiteralPath $Log -SimpleMatch 'BR_LAYOUT ')
  if ($line.Count -ne 1 -or $line[0].Line -cnotmatch 'BR_LAYOUT layers=40 experts=256 resident=(\d+) borrowed=(\d+) original=(\d+) moved=(\d+) target=0\b' -or
      $Matches[3] -ne $Matches[4]) {throw 'Unexpected or missing expert layout'}
  @{resident=[int]$Matches[1];borrowed=[int]$Matches[2];split=40-[int]$Matches[4]}
}

function Get-HotEvidence($Log,$Mode,$LibraryHash,$Plan) {
  $stats=Get-ExpertEvidence $Log $Mode $LibraryHash
  $stats.geometry=Get-HotLayout $Log
  $matchesHot=@(Select-String -LiteralPath $Log -SimpleMatch 'BR_HOT ')
  if ($Mode -eq 'profile') {
    if ($matchesHot.Count -ne 1 -or $matchesHot[0].Line -cnotmatch 'BR_HOT policy=(\d+) preferred=(\d+) layers=(\d+) slots=(\d+)' -or
        [int]$Matches[1] -ne $Plan.mode -or [int]$Matches[3] -ne $stats.geometry.split -or
        [int]$Matches[4] -ne $stats.geometry.resident) {throw 'Profile activation was not confirmed'}
    $stats.preferred=[int]$Matches[2]
  } elseif ($matchesHot.Count) {throw 'Profile leaked into reference'}
  if ($stats.single) {throw 'Unexpected single pass during profile evaluation'}
  return $stats
}
