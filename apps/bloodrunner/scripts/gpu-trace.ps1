# Capture the driver's own wall-clock timestamps. Parse only after the timed requests.
function Start-GpuTrace {
  $fields = 'timestamp,pstate,clocks.sm,clocks.mem,utilization.gpu,power.draw,enforced.power.limit,temperature.gpu,memory.used,' +
    'clocks_event_reasons.sw_power_cap,clocks_event_reasons.sw_thermal_slowdown,clocks_event_reasons.hw_slowdown,' +
    'clocks_event_reasons.hw_power_brake_slowdown,clocks_event_reasons.gpu_idle,clocks_event_reasons_counters.sw_power_cap'
  $info = [Diagnostics.ProcessStartInfo]::new((Get-Command nvidia-smi.exe -CommandType Application | Select-Object -First 1).Source)
  $info.UseShellExecute = $false
  $info.CreateNoWindow = $true
  $info.RedirectStandardOutput = $true
  $info.Arguments = "--id=0 --query-gpu=$fields --format=csv,noheader,nounits --loop-ms=100"
  $proc = [Diagnostics.Process]::Start($info)
  try {
    @{process=$proc; output=$proc.StandardOutput.ReadToEndAsync()}
  } catch {
    if (!$proc.HasExited) { $proc.Kill() }
    $proc.Dispose()
    throw
  }
}

function Stop-GpuTrace($Trace) {
  $proc=$Trace.process
  try {
    if (!$proc.HasExited) { $proc.Kill() }
    $proc.WaitForExit()
    $Trace.output.GetAwaiter().GetResult()
  } finally { $proc.Dispose() }
}

function Convert-GpuTrace([string]$Csv, $Samples) {
  $windows=@(foreach ($sample in $Samples) {
    $begin=[DateTimeOffset]$sample.started_utc
    @{start=$begin;first=$begin.AddMilliseconds($sample.ttft_ms);end=$begin.AddMilliseconds($sample.total_ms)}
  })
  foreach ($line in $Csv.Split([char]10)) {
    $f=$line.Trim() -split ',\s*'
    if ($f.Count -ne 15 -or $f[0] -notmatch '^\d{4}/') { continue }
    $stamp=[DateTimeOffset]::ParseExact($f[0], 'yyyy/MM/dd HH:mm:ss.fff', [cultureinfo]::InvariantCulture)
    for ($i=0; $i -lt $windows.Count; $i++) {
      $w=$windows[$i]
      if ($stamp -lt $w.start -or $stamp -ge $w.end) { continue }
      [pscustomobject]@{
        utc=$stamp.ToUniversalTime().ToString('o')
        sample=$i+1
        phase=if ($stamp -lt $w.first) { 'prefill' } else { 'decode' }
        pstate=$f[1];sm_mhz=$f[2];mem_mhz=$f[3];gpu_percent=$f[4];watts=$f[5]
        power_limit_w=$f[6];celsius=$f[7];vram_mib=$f[8];power_cap=$f[9]
        sw_thermal=$f[10];hw_slowdown=$f[11];power_brake=$f[12];gpu_idle=$f[13];power_cap_us=$f[14]
      }
      break
    }
  }
}

function Assert-GpuCoverage($Points,$Samples) {
  for ($i=1; $i -le $Samples.Count; $i++) {
    foreach ($phase in 'prefill','decode') {
      $hits=@($Points | Where-Object { $_.sample -eq $i -and $_.phase -eq $phase -and $_.sm_mhz -match '^\d+$' })
      if (!$hits.Count) { throw "No GPU clock reading for sample $i ($phase)" }
    }
  }
}
