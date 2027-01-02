function Get-Profile($Name, $FreeMiB, [int]$TrialCache=0) {
  $line = & $Bloodrunner profile $Name $Context $FreeMiB $CacheMiB $Draft $Batch $Threads
  if ($LASTEXITCODE -or $line -notmatch '^(\d+) (\d+) (\d+) (\d+)$') { throw 'Invalid Blood profile' }
  $profile=@{cache=[int]$Matches[1];draft=[int]$Matches[2];batch=[int]$Matches[3];threads=[int]$Matches[4]}
  if ($TrialCache) {
    # Ask the same Blood policy to validate an exact budget, without adding the 256 MiB step.
    $checked=& $Bloodrunner profile reference $Context $FreeMiB $TrialCache 2 4096 8
    if ($LASTEXITCODE -or $checked -ne "$TrialCache 2 4096 8") { throw 'Unsafe trial cache budget' }
    $profile.cache=$TrialCache
  }
  $profile
}

function Get-FreePort {
  do {
    $tcp=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
    try { $tcp.Start(); $number=$tcp.LocalEndpoint.Port } finally { $tcp.Stop() }
  } while ($number -in 1337,18089)
  $number
}

function Invoke-OwnedEngine($Candidate, $Profile, $Directory, [scriptblock]$Measure) {
  # Readiness probes can fail while the listener is still starting. Check exit codes explicitly.
  $PSNativeCommandUseErrorActionPreference=$false
  $direct = $Candidate -eq 'patched'
  $stop = Join-Path $Directory 'stop'
  $ready=0
  $hold=0
  if (!$NoTimeout) {
    $ready=120
    $hold=[int][math]::Floor(($IdleUntil-[DateTimeOffset]::UtcNow).TotalSeconds)
    if ($hold -lt 30 -or $hold -gt 600) { throw 'Insufficient idle window' }
  }
  $port = if ($direct) { Get-FreePort } else { 0 }
  $action = if ($direct) { 'engine-args' } else { 'serve-bench' }
  $last = if ($direct) { $port } else { $hold }
  $argv = @($action,$files.exe,$files.weights,(Split-Path $files.exe),$files.curl,$stop,
            $Context,$Profile.cache,$ready,$last,$Profile.draft,$Profile.batch,$Profile.threads)
  $info = [Diagnostics.ProcessStartInfo]::new($Bloodrunner)
  $info.WorkingDirectory=$Directory
  if ($direct) {
    $argv = @(& $Bloodrunner @argv)
    if ($LASTEXITCODE -or $argv[0] -cne '-m' -or $argv[1] -cne $files.weights) { throw 'Invalid engine arguments' }
    $info.FileName = $files.exe
    $info.WorkingDirectory = Split-Path $files.exe
  }
  $info.UseShellExecute=$false
  $info.CreateNoWindow=$true
  $info.RedirectStandardOutput=$true
  $info.RedirectStandardError=$true
  foreach ($value in $argv) { $info.ArgumentList.Add([string]$value) }
  $info.Environment.Clear()
  foreach ($key in 'SystemRoot','WINDIR','TEMP','TMP','USERPROFILE','HOME') {
    $value=[Environment]::GetEnvironmentVariable($key)
    if ($value) { $info.Environment[$key]=$value }
  }
  $info.Environment['PATH']="$($files.cuda);$env:PATH"
  foreach ($key in $kernels.Keys) { $info.Environment[$key]=[string]$kernels[$key] }
  $out=Join-Path $Directory 'stdout.log'
  $proc=$null
  $childId=0
  $stdout=[IO.File]::Open($out,'CreateNew','Write','Read')
  $stderr=[IO.File]::Open((Join-Path $Directory 'stderr.log'),'CreateNew','Write','Read')
  try {
    $proc=[Diagnostics.Process]::Start($info)
    $outTask=$proc.StandardOutput.BaseStream.CopyToAsync($stdout)
    $errTask=$proc.StandardError.BaseStream.CopyToAsync($stderr)
    $end=[DateTimeOffset]::UtcNow.AddSeconds(125)
    while (!$proc.HasExited -and ($NoTimeout -or ([DateTimeOffset]::UtcNow -lt $end -and [DateTimeOffset]::UtcNow -lt $IdleUntil))) {
      if ($direct) {
        $health= & $files.curl -q --noproxy '*' --proto '=http' --max-time 1 --silent --fail "http://127.0.0.1:$port/health"
        if (!$LASTEXITCODE -and ($health | ConvertFrom-Json).status -ceq 'ok') { $childId=$proc.Id; break }
      } else {
        $stdout.Flush()
        if ((Get-Content -LiteralPath $out -Raw) -match "READY http://127\.0\.0\.1:(\d+)/v1 PID=(\d+) MODEL=qwen4-35b-a3b-uncensored CTX=$Context\b") {
          $port=[int]$Matches[1]; $childId=[int]$Matches[2]; break
        }
      }
      Start-Sleep -Milliseconds 250
    }
    if (!$childId -or $proc.HasExited -or (Get-Process -Id $childId).Path -ne $files.exe) {
      throw 'Engine failed readiness or executable identity check'
    }
    $listener=@(Get-NetTCPConnection -LocalPort $port -State Listen)
    if ($listener.Count -ne 1 -or $listener[0].OwningProcess -ne $childId -or $listener[0].LocalAddress -ne '127.0.0.1') {
      throw 'Listener identity mismatch'
    }
    & $Measure $port $childId
    if ($proc.HasExited) { throw 'Engine exited before stop' }
  } finally {
    try {
      if ($proc) {
        if (!$direct) { [IO.File]::WriteAllText($stop,'done') }
        if (!$proc.HasExited -and ($direct -or !$proc.WaitForExit(5000))) { $proc.Kill() }
        if (!$proc.WaitForExit(5000)) { throw 'Owned process did not exit' }
        if ($outTask) { [void]$outTask.GetAwaiter().GetResult() }
        if ($errTask) { [void]$errTask.GetAwaiter().GetResult() }
        $exitCode=$proc.ExitCode
      }
    } finally { $stdout.Dispose(); $stderr.Dispose(); if ($proc) { $proc.Dispose() } }
    if ($childId -and ((Get-Process -Id $childId -ErrorAction SilentlyContinue) -or
        (Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object LocalPort -eq $port))) {
      throw 'Engine or listener still present after stop'
    }
  }
  if (!$direct -and ($exitCode -ne 0 -or (Get-Content -Raw -LiteralPath $out) -notmatch "STOPPED PID=$childId PORT=$port\b")) {
    throw 'Missing clean supervisor shutdown'
  }
  $exitCode
}

function Save-PairReport($Reports,$Root) {
  . "$PSScriptRoot/measurement.ps1"
  $a=$Reports | Where-Object candidate -eq patched
  $b=$Reports | Where-Object candidate -eq bloodrunner
  foreach ($key in 'engine_sha256','context','prompt_tokens','input_sha256','output_tokens','seed') {
    if (!$a[$key] -or $a[$key] -ne $b[$key]) { throw "Mismatch in $key" }
  }
  foreach ($key in 'gpu','driver') {
    if (@($Reports.snapshots.$key | Sort-Object -Unique).Count -ne 1) { throw "Different $key" }
  }
  if (@($Reports.samples.output_sha256 | Sort-Object -Unique).Count -ne 1) { throw 'Output token mismatch' }
  $lines=@(
    "## $($a.prompt_tokens) tokens in $($a.context) context"
    ''
    '| Metric | Direct | Supervised | Supervised improvement |'
    '|---|---:|---:|---:|'
  )
  foreach ($key in 'decode_tps','prefill_tps','ttft_ms','total_ms') {
    $baseline=Get-Median $a.samples.$key
    $candidate=Get-Median $b.samples.$key
    if ($baseline -le 0 -or $candidate -le 0) { throw "Invalid $key" }
    $gain=100*($candidate/$baseline-1)
    if ($key.EndsWith('_ms')) { $gain=-$gain }
    $lines+="| $key | $([math]::Round($baseline,2)) | $([math]::Round($candidate,2)) | $([math]::Round($gain,2))% |"
  }
  $lines+='','Exploratory pair. Confirm in reverse order.'
  $Reports | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$Root/pair.json"
  $lines | Set-Content -LiteralPath "$Root/comparison.md"
  $lines
}

# Read only the counters returned by the existing cache downloads. An abrupt
# server stop can leave the last device interval unreported.
function Get-ExpertEvidence($Path, $Mode, $LibraryHash, [int]$Target=0) {
  $stats=[ordered]@{
    mode=$Mode;library_sha256=$LibraryHash
    layer_tokens=0L;hits=0L;uploads=0L;bytes=0L;single=0L;split=0L
  }
  $pattern='BR_EXPERT mode=(observe|adaptive|placement|profile) layers=\d+ tokens=(\d+) hits=(\d+) uploads=(\d+) bytes=(\d+) single=(\d+) split=(\d+)'
  foreach ($line in Get-Content -LiteralPath $Path) {
    if ($Target -and $line.Contains('BR_LAYOUT ')) {
      if ($stats.layout -or $line -cnotmatch 'BR_LAYOUT layers=(\d+) experts=(\d+) resident=(\d+) borrowed=(\d+) original=(\d+) moved=(\d+) target=(\d+)') {
        throw 'Ambiguous or invalid placement evidence'
      }
      $stats.layout=[ordered]@{
        layers=[int]$Matches[1];experts=[int]$Matches[2];resident=[int]$Matches[3];borrowed=[int]$Matches[4]
        original=[int]$Matches[5];moved=[int]$Matches[6];target=[int]$Matches[7]
      }
    }
    if (!$line.Contains('BR_EXPERT ')) { continue }
    if ($line -cnotmatch $pattern -or $Matches[1] -cne $Mode) { throw 'Invalid expert telemetry or policy fallback' }
    $stats.layer_tokens+=[long]$Matches[2]
    $stats.hits+=[long]$Matches[3]
    $stats.uploads+=[long]$Matches[4]
    $stats.bytes+=[long]$Matches[5]
    $stats.single+=[long]$Matches[6]
    $stats.split+=[long]$Matches[7]
  }
  if (!$stats.layer_tokens -or !($stats.single+$stats.split) -or ($Mode -eq 'observe' -and $stats.single)) {
    throw 'Missing or inconsistent expert execution evidence'
  }
  if ($Target) {
    $l=$stats.layout
    if (!$l -or $stats.single -or ($Mode -eq 'observe' -and ($l.target -or $l.moved -ne $l.original)) -or
        ($Mode -eq 'placement' -and ($l.target -ne $Target -or $l.moved -ge $l.original))) {
      throw 'Missing or inactive placement'
    }
  }
  $stats
}
