$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/measurement.ps1"
function Parse-Sample($data, $token = [Threading.CancellationToken]::None) {
  $stream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($data))
  $reader = [IO.StreamReader]::new($stream)
  try { Read-Completion $reader ([Diagnostics.Stopwatch]::StartNew()) $token 3 2 }
  finally { $reader.Dispose() }
}
$sample = @'
data: {"tokens":[],"stop":false}

data: {"tokens":[17],"stop":false}
data: {"tokens":[42],"stop":false}
data: {"stop":true,"truncated":false,"timings":{"prompt_n":3,"predicted_n":2,"prompt_per_second":100,"predicted_per_second":25,"draft_n":4,"draft_n_accepted":3}}
'@
$result = Parse-Sample $sample
# UTF-8 fragments can defer IDs into the next complete event or the final event.
foreach ($grouped in @(
  $sample.Replace('[17]','[]').Replace('[42]','[17,42]'),
  $sample.Replace('[42]','[]').Replace('{"stop":true','{"tokens":[42],"stop":true')
)) {
  if ((Parse-Sample $grouped).output_sha256 -ne $result.output_sha256) {throw 'Deferred IDs must stay ordered'}
}
$summary = Get-Summary @($result,$result,$result)
if ($summary.mtp_percent -ne 75 -or $summary.decode_tps -ne 25 -or
    $result.output_sha256 -cne (Get-TokenDigest @(17,42)) -or (Get-Median @(5,9,2,1)) -ne 3.5) { throw 'Bad metrics' }
foreach ($bad in @($sample.Replace('true','false'),$sample.Replace(':3,',':1,'),$sample.Replace('[42]','[]'),
                   $sample.Replace('accepted":3','accepted":5'),$sample.Replace('truncated":false','truncated":true'))) {
  try { Parse-Sample $bad } catch { continue }
  throw 'Accepted invalid sample'
}
$cancel = [Threading.CancellationToken]::new($true)
try { Parse-Sample $sample $cancel; throw 'Cancellation ignored' } catch [OperationCanceledException] { }
# Exercise HttpClient and streamed reads through an ephemeral loopback socket.
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$listener.Start()
$job = $null
$client = [Net.Http.HttpClient]::new()
$deadline = [Threading.CancellationTokenSource]::new(10000)
try {
  $client.BaseAddress = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"
  $job = Start-ThreadJob -ArgumentList $listener,$sample -ScriptBlock {
    param($listener,$sample)
    $socket = $listener.AcceptTcpClient()
    try {
      $io = $socket.GetStream()
      $reader = [IO.StreamReader]::new($io)
      if ($reader.ReadLine() -notlike 'POST /completion *') { throw 'Wrong endpoint' }
      while ($reader.ReadLine()) {}
      if ($reader.Read() -ne 123 -or $reader.Read() -ne 125) { throw 'Wrong request' }
      $headers = 'HTTP/1.1 200 OK','Content-Type: text/event-stream','Connection: close','',''
      $bytes = [Text.Encoding]::ASCII.GetBytes(($headers -join ([string][char]13 + [char]10)) + $sample)
      $io.Write($bytes,0,$bytes.Length)
    } finally { $socket.Dispose() }
  }
  $actual = Invoke-Sample $client '{}' $deadline.Token 3 2
  Receive-Job $job -Wait -ErrorAction Stop
  if ($actual.output_sha256 -ne $result.output_sha256) { throw 'HTTP output mismatch' }
} finally {
  $listener.Stop()
  $client.Dispose()
  $deadline.Dispose()
  if ($job) { Remove-Job $job -Force }
}
'Measurement contract PASS'

. "$PSScriptRoot/../scripts/gpu-trace.ps1"
$origin=[DateTimeOffset]::ParseExact('2027/01/02 12:00:00.000','yyyy/MM/dd HH:mm:ss.fff',[cultureinfo]::InvariantCulture)
$windows=@(
  @{started_utc=$origin.ToUniversalTime().ToString('o');ttft_ms=200;total_ms=400}
  @{started_utc=$origin.AddSeconds(1);ttft_ms=200;total_ms=400}
)
$lines=foreach ($ms in -50,0,200,400,800,1100,1300,1450) {
  $date=$origin.AddMilliseconds($ms).ToString('yyyy/MM/dd HH:mm:ss.fff',[cultureinfo]::InvariantCulture)
  "$date, P2, 2820, 10000, 93, 128.4, 215.0, 49, 11000, Active, Not Active, Not Active, Not Active, Not Active, 10"
}
$points=@(Convert-GpuTrace ($lines -join [char]10) $windows)
Assert-GpuCoverage $points $windows
$single=@(Convert-GpuTrace ($lines -join [char]10) @($windows[0]))
if ($single.Count -ne 2) { throw 'Missing single-window readings' }
if ($points.Count -ne 4 -or $points[1].phase -ne 'decode' -or $points[2].sample -ne 2 -or $points[1].power_cap -ne 'Active') {
  throw 'Incorrect GPU phase assignment'
}
try { Assert-GpuCoverage $points[0..2] $windows; throw 'Missing coverage accepted' }
catch { if ($_.Exception.Message -notlike 'No GPU clock reading*') { throw } }
'GPU trace contract PASS'
