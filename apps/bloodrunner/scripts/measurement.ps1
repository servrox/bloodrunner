# The native /completion endpoint reports token IDs, cache use and speculative counts.
function Get-TokenDigest([int[]]$Tokens) {
  $bytes = [Text.Encoding]::ASCII.GetBytes(($Tokens -join ','))
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
}

function Read-Completion($Reader, $Clock, $Cancellation, [int]$InputCount, [int]$OutputCount) {
  $ids = [Collections.Generic.List[int]]::new()
  $first = $null
  $final = $null
  while ($true) {
    $line = $Reader.ReadLineAsync($Cancellation).AsTask().GetAwaiter().GetResult()
    if ($null -eq $line) { break }
    if (!$line.Trim() -or $line.StartsWith(':')) { continue }
    if (!$line.StartsWith('data:') -or $line.Length -gt 1048576) { throw 'Malformed event' }
    $json = $line.Substring(5).Trim()
    if ($json -ceq '[DONE]') { break }
    $elapsed = $Clock.Elapsed.TotalMilliseconds
    $row = $json | ConvertFrom-Json -ErrorAction Stop
    if ($row.error -or $final -or $row.truncated) { throw 'Error, duplicate final or truncated input' }
    foreach ($id in $row.tokens) {
      if ($id -isnot [long] -or $id -lt 0 -or $ids.Count -ge $OutputCount) { throw 'Unexpected token' }
      if ($null -eq $first) { $first = $elapsed }
      $ids.Add($id)
    }
    if ($row.stop -eq $true) { $final = $row }
  }
  $total = $Clock.Elapsed.TotalMilliseconds
  $t = $final.timings
  if (!$final -or !$t -or $ids.Count -ne $OutputCount -or $t.prompt_n -ne $InputCount -or
      $t.predicted_n -ne $OutputCount -or $t.prompt_per_second -le 0 -or $t.predicted_per_second -le 0) {
    throw "Invalid completion (final=$([bool]$final), IDs=$($ids.Count)/$OutputCount, predicted=$($t.predicted_n), prompt=$($t.prompt_n)/$InputCount, prefill=$($t.prompt_per_second), decode=$($t.predicted_per_second))"
  }
  if ($null -ne $t.draft_n -and ($null -eq $t.draft_n_accepted -or $t.draft_n_accepted -lt 0 -or
      $t.draft_n_accepted -gt $t.draft_n)) { throw 'Invalid speculative counts' }
  [pscustomobject]@{
    ttft_ms = $first
    total_ms = $total
    prefill_tps = $t.prompt_per_second
    decode_tps = $t.predicted_per_second
    drafted = $t.draft_n
    accepted = $t.draft_n_accepted
    output_sha256 = Get-TokenDigest $ids.ToArray()
  }
}

function Invoke-Sample($Client, $Request, $Cancellation, $InputCount, $OutputCount) {
  $body = [Net.Http.StringContent]::new($Request, [Text.Encoding]::UTF8, 'application/json')
  $message = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post, '/completion')
  $message.Content = $body
  $response = $reader = $null
  try {
    $started = [DateTimeOffset]::UtcNow
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $response = $Client.SendAsync($message, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $Cancellation).GetAwaiter().GetResult()
    [void]$response.EnsureSuccessStatusCode()
    $reader = [IO.StreamReader]::new($response.Content.ReadAsStream($Cancellation))
    $result = Read-Completion $reader $clock $Cancellation $InputCount $OutputCount
    $result | Add-Member -NotePropertyName started_utc -NotePropertyValue $started.ToString('o') -PassThru
  } finally {
    if ($reader) { $reader.Dispose() }
    if ($response) { $response.Dispose() }
    $message.Dispose()
  }
}

function Get-Median($Values) {
  $sorted = @($Values | Sort-Object)
  if (!$sorted.Count) { throw 'No samples' }
  ($sorted[[math]::Floor(($sorted.Count-1)/2)] + $sorted[[math]::Floor($sorted.Count/2)]) / 2
}

function Get-Summary($Samples) {
  $summary = [ordered]@{}
  foreach ($name in 'ttft_ms','total_ms','prefill_tps','decode_tps') {
    $summary[$name] = [math]::Round((Get-Median $Samples.$name), 2)
  }
  $drafts = ($Samples.drafted | Measure-Object -Sum).Sum
  $summary.mtp_percent = if ($drafts -gt 0) {
    [math]::Round(100 * ($Samples.accepted | Measure-Object -Sum).Sum / $drafts, 2)
  }
  $summary
}
