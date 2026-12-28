param([Parameter(Mandatory)][int]$Port,[Parameter(Mandatory)][int]$ExpectedPid,
      [Parameter(Mandatory)][int]$Context,[Parameter(Mandatory)][string]$RunRoot)
$ErrorActionPreference='Stop'
if($Port -le 0 -or $Port -gt 65535 -or $Port -in @(1337,18089)){throw 'Reserved/invalid port'}
$listener=Get-NetTCPConnection -LocalPort $Port -State Listen|Select-Object -First 1
if($listener.OwningProcess -ne $ExpectedPid){throw 'Endpoint not owned by expected child'}
$base="http://127.0.0.1:$Port"
$curl=Join-Path $env:SystemRoot 'System32\curl.exe'
function Get-Json([string]$path){
  $body=& $curl -q --noproxy '*' --proto '=http' --max-time 10 --fail --silent ($base+$path)
  if($LASTEXITCODE){throw "GET $path failed"}
  return ($body -join "`n")|ConvertFrom-Json
}
$model='qwen4-35b-a3b-uncensored'
if((Get-Json '/v1/models').data[0].id -ne $model){throw 'Model alias mismatch'}
if((Get-Json '/props').default_generation_settings.n_ctx -ne $Context){throw 'Context mismatch'}
function Post-Chat([string]$label,[hashtable]$request){
  $path=Join-Path $RunRoot "smoke-$label.json"
  if(Test-Path -LiteralPath $path){throw 'Existing smoke result'}
  [IO.File]::WriteAllText($path,($request|ConvertTo-Json -Depth 20 -Compress))
  $body=& $curl -q --noproxy '*' --proto '=http' --max-time 40 --fail --silent --no-buffer -H 'Content-Type: application/json' --data-binary "@$path" "$base/v1/chat/completions"
  if($LASTEXITCODE){throw "Chat $label failed"}
  return $body -join "`n"
}
$req=@{model=$model;messages=@(@{role='user';content='Reply with just OK. /no_think'});max_tokens=80;temperature=0;chat_template_kwargs=@{enable_thinking=$false}}
$answer=(Post-Chat 'plain' $req)|ConvertFrom-Json
if([string]::IsNullOrWhiteSpace($answer.choices[0].message.content)){throw 'Empty chat answer'}
Write-Output 'CHAT_OK'
$req.stream=$true
$sse=Post-Chat 'stream' $req
$events=@($sse -split "`n" | Where-Object {$_ -like 'data: *'})
if(!$events -or $events[-1] -ne 'data: [DONE]'){throw 'Missing SSE completion'}
$tokens=@($events|Where-Object {$_ -ne 'data: [DONE]'}|ForEach-Object {($_.Substring(6)|ConvertFrom-Json).choices[0].delta.content}|Where-Object {$_})
if(!$tokens){throw 'No streamed content'}
Write-Output 'STREAM_OK'
$req.stream=$false
$req.messages=@(@{role='user';content='Call ping with value 7.'})
$req.tools=@(@{type='function';function=@{name='ping';description='Return the value';parameters=@{type='object';properties=@{value=@{type='integer'}};required=@('value')}}})
$req.tool_choice='required'
$answer=(Post-Chat 'tool' $req)|ConvertFrom-Json
$fn=$answer.choices[0].message.tool_calls[0].function
if($fn.name -ne 'ping' -or ($fn.arguments|ConvertFrom-Json).value -ne 7){throw 'Tool arguments mismatch'}
Write-Output 'TOOL_OK'
