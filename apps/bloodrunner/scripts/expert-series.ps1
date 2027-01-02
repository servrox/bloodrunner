#requires -Version 7.4
# A private, resumable study. Never shut down WSL from a repository script.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$EngineRoot,
  [Parameter(Mandatory)][string]$ExpertServer,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
  [Parameter(Mandatory)][string]$RunRoot,
  [Parameter(Mandatory)][string]$Python,
  [switch]$RequireWslOffline,
  [switch]$Resume
)
$ErrorActionPreference='Stop'
$base=if ($Resume) { (Resolve-Path -LiteralPath $RunRoot).Path }
      else { (New-Item -ItemType Directory -Path $RunRoot).FullName }
$overlay=Split-Path (Resolve-Path -LiteralPath $ExpertServer).Path
$common=@{Bloodrunner=$Bloodrunner;EngineRoot=$EngineRoot;ExpertServer=$ExpertServer
  Revision=$Revision;RequireWslOffline=$RequireWslOffline}
function Check-Window {
  if (Test-Path -LiteralPath "$base/cancel") { throw 'Study cancelled between launches' }
  if ($RequireWslOffline -and (Get-Process vmmemWSL -ErrorAction SilentlyContinue)) { throw 'WSL active' }
}
function Study-Step($Name,$Options) {
  # Only an accepted directory counts. A partial attempt stays available for diagnosis.
  $old=@(Get-ChildItem -LiteralPath $base -Directory | Where-Object {
    $_.Name.StartsWith("$Name-") -and (Test-Path "$($_.FullName)/accepted") -and !(Test-Path "$($_.FullName)/invalid")
  })
  if ($old.Count -gt 1) {throw "Duplicate run for $Name"}
  if ($old.Count) {
    if ((Get-Content -Raw -LiteralPath "$($old[0].FullName)/accepted") -ne $Revision) {throw 'Supervisor revision changed'}
    return $old[0].FullName
  }
  Check-Window
  $dest=Join-Path $base "$Name-$([guid]::NewGuid().ToString('N'))"
  Write-Host "Starting $Name"
  try {
    & "$PSScriptRoot/expert-study.ps1" @common @Options -RunRoot $dest | Out-Host
    Check-Window
    if (Test-Path "$dest/pair.json") {
      & $Python -I -B "$PSScriptRoot/expert_compare.py" "$dest/pair.json" | Out-Null
      if ($LASTEXITCODE) {throw "Rejected pair $Name"}
    }
    Check-Window
    [IO.File]::WriteAllText("$dest/accepted",$Revision)
  } catch {
    if (Test-Path -LiteralPath $dest) {[IO.File]::WriteAllText("$dest/invalid",'Incomplete or interrupted')}
    throw
  }
  return $dest
}
$lock=[Threading.Mutex]::new($false,'Local\BloodrunnerExpertStudy')
$owned=$false
try {
  $owned=$lock.WaitOne(0)
  if (!$owned) {throw 'Another profile series is running'}
  foreach ($ctx in 32768,262144) {
    $reference=Study-Step "reference-$ctx" @{Smoke=$true;Context=$ctx;ExpertPolicy='reference'}
    $trace=Study-Step "routes-$ctx" @{CollectExpertTrace=$true;Context=$ctx}
    $profile="$trace/profile.json"
    if (!(Test-Path -LiteralPath $profile)) {
      Write-Host "Scoring calibration folds for context $ctx"
      & $Python -I -B "$PSScriptRoot/expert_replay.py" $trace "$overlay/moe-cache-tune.py" "$overlay/br_expert.dll" --reference "$reference/smoke.json" | Out-Host
      if ($LASTEXITCODE) {throw 'Offline replay failed'}
    }
    $options=@{Context=$ctx;ExpertProfile=$profile}
    $smoke=Study-Step "smoke-$ctx" ($options+@{Smoke=$true})
    if ((Get-Content -Raw -LiteralPath "$smoke/smoke.json"|ConvertFrom-Json).mode -ne 'profile') {
      throw 'Profile did not activate'
    }
    $depths=if ($ctx -eq 32768) {2048,32000} else {64000}
    foreach ($depth in $depths) {
      $repeats=if ($depth -eq 2048) {3} else {1}
      $pairs=@()
      for ($i=1;$i -le $repeats;$i++) {
        foreach ($order in 'forward','reverse') {
          $dir=Study-Step "pair-$depth-$i-$order" ($options+@{Depth=$depth;Reverse=($order -eq 'reverse')})
          $pairs+="$dir/pair.json"
        }
      }
      $summary=& $Python -I -B "$PSScriptRoot/expert_compare.py" @pairs
      if ($LASTEXITCODE) {throw 'Combined report rejected'}
      $summary|Set-Content -LiteralPath "$base/summary-$depth.json"
      Write-Host "Completed both orders for depth $depth"
    }
  }
} finally {
  if ($owned) {$lock.ReleaseMutex()}
  $lock.Dispose()
}
