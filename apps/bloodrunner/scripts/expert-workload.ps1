# Stable synthetic tasks. The ranking sees indices 1–8 only.
function Get-ExpertCases([bool]$Collect, [int]$Depth) {
  $chat=@(
    'Erläutere, wie eine Bibliothek ihre Öffnungszeiten gerecht auf die Stadtteile verteilen kann.'
    'Erstelle einen Tagesplan für eine Klassenfahrt mit zwei Pausen und einer Mittagspause.'
    'Schreibe eine freundliche Einladung zu einem Nachbarschaftsfest im Frühling.'
    'Fasse die Aufgaben einer Veranstaltungsleitung für ein kleines Kulturhaus zusammen.'
    'Beschreibe einem Kind, wie sich aus Wolken Regen bildet.'
    'Vergleiche kurze und lange Besprechungen für ein verteiltes Team.'
    'Formuliere eine höfliche Antwort auf eine fehlgeleitete Bestellung.'
    'Erkläre die Vor- und Nachteile eines gemeinsamen Kalenders.'
    'Entwirf eine Checkliste für einen Umzug in eine kleinere Wohnung.'
    'Erkläre mit einem Alltagsbeispiel, warum eine Metallbank kälter wirkt als Holz.'
    'Schlage eine faire Aufgabenverteilung für eine sechsköpfige Wohngemeinschaft vor.'
    'Schreibe eine kurze Rede zur Eröffnung eines öffentlichen Bücherschranks.'
  )
  $code=@(
    'Implement a stable merge of two sorted sequences in Python and analyze the complexity.'
    'Explain how to implement a bounded producer queue in Rust and show the shutdown path.'
    'Write SQL to find the newest event per source and handle tied timestamps.'
    'Implement a JavaScript promise pool with limited concurrency and list two test cases.'
    'Review a CSV parser which uses split on commas. Provide a correct Python alternative.'
    'Write Go code to join a slice of records by integer ID and explain duplicate handling.'
    'Implement an iterative tree traversal in C++ and explain ownership of child nodes.'
    'Show how to model an immutable state transition in TypeScript with union types.'
    'Implement a rolling median in Python and describe its space requirements.'
    'Design a small Rust iterator that emits equal-sized chunks, including a partial final chunk.'
    'Write a SQL query for consecutive daily activity streaks using window functions.'
    'Implement a Go worker pool that cancels on the first failure and drains its channels.'
  )
  $controls=if ($Collect) {3} else {1}
  for ($i=0; $i -lt $controls; $i++) {
    @{name='control';depth=2048;text='Describe how a compiler schedules independent operations. '}
  }
  $indices=if ($Collect) {1..8} elseif ($Depth -eq 2048) {9..12} else {9,10}
  foreach ($i in $indices) {
    @{name="chat-$i";text=$chat[$i-1];depth=$Depth}
    @{name="code-$i";text=$code[$i-1];depth=$Depth}
  }
}

function Get-ExpertTokens($Client,$Limit,$Case) {
  function Encode([string]$Text, [bool]$Special=$false) {
    $payload=@{content=$Text;add_special=$false;parse_special=$Special}|ConvertTo-Json -Compress
    $body=[Net.Http.StringContent]::new($payload,[Text.Encoding]::UTF8,'application/json')
    $reply=$null
    try {
      $reply=$Client.PostAsync('/tokenize',$body,$Limit.Token).GetAwaiter().GetResult()
      [void]$reply.EnsureSuccessStatusCode()
      $ids=($reply.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json).tokens
      if (!$ids.Count) {throw 'Empty tokenizer output'}
      return ,([int[]]$ids)
    } finally {if ($reply) {$reply.Dispose()}; $body.Dispose()}
  }
  if ($Case.name -eq 'control') {
    $ids=Encode ($Case.text * 512)
    return ,([int[]]$ids[0..2047])
  }
  $index=[int]($Case.name.Split('-')[1])
  $notes=foreach ($n in 1..160) {
    $v=($n*17+$index*31)%997
    if ($Case.name.StartsWith('chat')) { "Notiz $n aus Gruppe $index. Für die Planung sind $v Plätze erfasst." }
    else { "INFO worker=$index event=$n duration_ms=$v status=complete" }
  }
  $ids=Encode (($notes -join "`n")+"`n")
  $tail=Encode ("`n<|im_start|>user`n"+$Case.text+" /no_think<|im_end|>`n<|im_start|>assistant`n") $true
  $length=$Case.depth-$tail.Count
  if ($length -le 0) {throw 'Task exceeds input depth'}
  $prefix=($ids * [int][math]::Ceiling($length/$ids.Count))[0..($length-1)]
  return ,([int[]]($prefix+$tail))
}

function Get-TraceOffset($Path) {
  $file=[IO.File]::Open($Path,'Open','Read','ReadWrite')
  try {return $file.Length} finally {$file.Dispose()}
}

# Called inside benchmark.ps1 after loopback, ownership and model checks.
function Measure-ExpertCases {
  $collect=[bool]$TracePath
  if ($collect -eq [bool]$GpuTrace) {throw 'Trace collection and timed replay must be separate'}
  $cases=@(Get-ExpertCases $collect $Depth)
  $requests=foreach ($case in $cases) {
    $ids=Get-ExpertTokens $client $limit $case
    $payload=@{prompt=$ids;temperature=0;top_p=1;top_k=1;min_p=0;seed=77;n_predict=128
      stream=$true;cache_prompt=$false;ignore_eos=$true;return_tokens=$true;timings_per_token=$false}
    @{name=$case.name;depth=$case.depth;input_sha256=(Get-TokenDigest $ids);json=($payload|ConvertTo-Json -Compress)}
  }
  $samples=@()
  $gauges=@()
  $trace=$null
  $report=[ordered]@{candidate=$Candidate;revision=$Revision;engine_sha256=$exeHash;context=$Context
    prompt_tokens=$Depth;output_tokens=128;seed=77}
  try {
    if ($collect) { $report.startup=Get-TraceOffset $TracePath }
    else { $trace=Start-GpuTrace }
    foreach ($r in $requests) {
      Assert-Owner
      if (!$collect) { $gauges+=Get-Gauge }
      $sample=Invoke-Sample $client $r.json $limit.Token $r.depth 128
      if ($collect) {
        $samples+=@{case=$r.name;input_sha256=$r.input_sha256;output_sha256=$sample.output_sha256;end=(Get-TraceOffset $TracePath)}
      } elseif ($r.name -ne 'control') {
        $sample | Add-Member -NotePropertyName case -NotePropertyValue $r.name
        $sample | Add-Member -NotePropertyName input_sha256 -NotePropertyValue $r.input_sha256
        $samples+=$sample
      }
    }
    Assert-Owner
    if (!$collect) { $gauges+=Get-Gauge }
  } finally {if ($trace) { $csv=Stop-GpuTrace $trace }}
  if ($collect) { $report.requests=$samples }
  else {
    $report.samples=$samples
    $report.snapshots=$gauges
    $report.gpu_trace=@(Convert-GpuTrace $csv $samples)
    Assert-GpuCoverage $report.gpu_trace $samples
    # Another prefill flushes the final device counters outside the measured windows.
    [void](Invoke-Sample $client $requests[0].json $limit.Token 2048 128)
  }
  $dir=New-Item -ItemType Directory -Path $RunRoot
  $report|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $dir.FullName 'result.json')
}
