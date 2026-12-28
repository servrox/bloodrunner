# Pure response checks shared by live smoke and offline regression tests.
function Assert-Reply($answer) {
  if ($answer.error -or @($answer.choices).Count -ne 1 -or
      $answer.choices[0].finish_reason -cne 'stop' -or
      ([string]$answer.choices[0].message.content).Trim() -cne 'OK') {
    throw 'Expected one complete OK reply'
  }
}

function Assert-Stream([string]$body) {
  $done = $false
  $finished = $false
  $text = [Text.StringBuilder]::new()
  foreach ($line in $body.Split([char]10)) {
    if (!$line.Trim() -or $line.StartsWith(':')) { continue }
    if ($done -or !$line.StartsWith('data:')) { throw 'Unexpected SSE record' }
    $data = $line.Substring(5).Trim()
    if ($data -ceq '[DONE]') { $done = $true; continue }
    $eventData = $data | ConvertFrom-Json -ErrorAction Stop
    if ($eventData.error) { throw 'SSE error' }
    if ($eventData.usage -and $eventData.choices.Count -eq 0) { continue }
    if ($finished -or @($eventData.choices).Count -ne 1) { throw 'Unexpected SSE choice' }
    $choice = $eventData.choices[0]
    [void]$text.Append([string]$choice.delta.content)
    if ($choice.finish_reason) {
      if ($choice.finish_reason -cne 'stop') { throw 'Interrupted stream' }
      $finished = $true
    }
  }
  if (!$done -or !$finished -or $text.ToString().Trim() -cne 'OK') { throw 'Incomplete or incorrect SSE reply' }
}

function Assert-Ping($answer) {
  $choice = $answer.choices[0]
  $calls = $choice.message.tool_calls
  if ($answer.error -or $answer.choices.Count -ne 1 -or $choice.finish_reason -cne 'tool_calls' -or
      $calls.Count -ne 1 -or $calls[0].type -cne 'function' -or $calls[0].function.name -cne 'ping') {
    throw 'Expected one ping tool call'
  }
  $params = $calls[0].function.arguments | ConvertFrom-Json -AsHashtable -ErrorAction Stop
  if ($params -isnot [Collections.IDictionary] -or $params.Count -ne 1 -or
      $params.Keys -cnotcontains 'value' -or $params.value -isnot [long] -or $params.value -ne 7) {
    throw 'Expected integer ping value 7'
  }
}
