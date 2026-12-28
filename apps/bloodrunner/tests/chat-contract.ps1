$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/check-chat.ps1"
function Reject([scriptblock]$test) {
  try { & $test } catch { return }
  throw "Invalid response accepted by $test"
}
$reply = '{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}]}' | ConvertFrom-Json
Assert-Reply $reply
$reply.choices[0].message.content = 'unrelated'
Reject { Assert-Reply $reply }
$stream = @'
data: {"choices":[{"delta":{"content":"O"}}]}

data: {"choices":[{"delta":{"content":"K"},"finish_reason":"stop"}]}

data: [DONE]
'@
Assert-Stream $stream
Reject { Assert-Stream ($stream.Replace('data: [DONE]', '')) }
Reject { Assert-Stream ($stream.Replace('"K"', '"X"')) }
Reject { Assert-Stream ($stream.Replace('"stop"', '"length"')) }
Reject { Assert-Stream ($stream + [char]10 + 'data: [DONE]') }
$fn = @{name='ping'; arguments='{"value":7}'}
$tool = @{choices=@(@{finish_reason='tool_calls';message=@{tool_calls=@(@{type='function';function=$fn})}})}
Assert-Ping $tool
foreach ($bad in ('{"value":"7"}','{"value":6}','{"value":7,"extra":1}','{"Value":7}')) {
  $fn.arguments = $bad
  Reject { Assert-Ping $tool }
}
'Chat contract PASS'
