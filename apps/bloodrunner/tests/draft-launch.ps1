param(
  [Parameter(Mandatory)][string]$Bloodrunner,
  [Parameter(Mandatory)][string]$Fixture,
  [Parameter(Mandatory)][string]$RunRoot
)
$ErrorActionPreference='Stop'
$root=(New-Item -ItemType Directory -Path $RunRoot).FullName
Copy-Item "$PSScriptRoot/../scripts/start-windows.ps1" $root
# Substitute only hardware and asset discovery in the isolated copy.
@'
function Ensure-FreeGpu { $available }
function Get-EngineFiles($EngineRoot,$Bloodrunner) {
  @{exe=$Fixture;weights="$root\fixture.gguf";cuda=$env:SystemRoot;curl="$env:SystemRoot\System32\curl.exe"}
}
function Get-KernelSettings($vocab,$Context) { @{} }
'@ | Set-Content "$root/engine.ps1"
[IO.File]::WriteAllText("$root\fixture.gguf",'fixture')
$common=@{Bloodrunner=$Bloodrunner;EngineRoot=$root;ReadySeconds=12;HoldSeconds=20}
try {
  & "$root/start-windows.ps1" @common -Draft3 -Context 262144 -RunRoot "$root/invalid"
  throw 'Accepted draft 3 with long context'
} catch { if ($_.Exception.Message -notlike 'Draft 3 requires -Context*') { throw } }
foreach ($case in @(
  @{name='default';available=12000;cache=5200;draft=2}
  @{name='short';available=12000;cache=2496;draft=3}
  @{name='constrained';available=9027;cache=2240;draft=3}
)) {
  $available=$case.available
  $dir=Join-Path $root $case.name
  $verified=$false
  & "$root/start-windows.ps1" @common -Context 32768 -Draft3:($case.draft -eq 3) -RunRoot $dir | ForEach-Object {
    if (!$verified -and $_ -match '^READY .* PID=(\d+) ') {
      $childId=[int]$Matches[1]
      $line=(Get-CimInstance Win32_Process -Filter "ProcessId=$childId").CommandLine.Replace('"','')
      foreach ($flag in "--spec-draft-n-max $($case.draft)","--moe-cache-mib $($case.cache)",'-b 4096','-ub 4096','-t 8','-tb 8') {
        if (!$line.Contains($flag)) { throw "Missing $flag" }
      }
      $verified=$true
      [IO.File]::WriteAllText("$dir\stop",'done')
    }
  }
  if (!$verified) { throw 'Fixture did not reach readiness' }
  "$($case.name) PASS"
}
