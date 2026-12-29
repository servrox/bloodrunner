function Ensure-FreeGpu {
  if(Get-Process llama-server,strata-poly -ErrorAction SilentlyContinue) { throw 'Existing inference workload detected; refusing to start.' }
  $gpu = & nvidia-smi.exe --id=0 --query-gpu=memory.free,compute_cap --format=csv,noheader,nounits
  $gpuOk = $?
  $line = $gpu | Select-Object -First 1
  if (!$gpuOk -or !$line) { throw 'Could not query the native GPU.' }
  $fields = $line.Split(',')
  if($fields.Count -ne 2 -or $fields[1].Trim() -ne '8.9') { throw 'The preset requires a native SM 8.9 CUDA device.' }
  $free=[int]$fields[0].Trim()
  if($free -lt 8500) { throw "Only $free MiB VRAM free; requires at least 8500 MiB. No existing workload interrupted." }
  return $free
}

function Get-EngineFiles($EngineRoot,$Bloodrunner) {
  $EngineRoot=(Resolve-Path -LiteralPath $EngineRoot).Path
  $Bloodrunner=(Resolve-Path -LiteralPath $Bloodrunner).Path
  $exe=Join-Path $EngineRoot 'build\bin\llama-server.exe'
  $weightsDir=Join-Path $EngineRoot 'weights'
  $weights=Join-Path $weightsDir 'Qwen4-35B-A3B-Uncensored-Heretic-v3-UD-IQ4_XS-00001-of-00002.gguf'
  $second=Join-Path $weightsDir ([IO.Path]::GetFileName($weights).Replace('00001-of-','00002-of-'))
  $vocab=Join-Path $EngineRoot 'presets\rtx-3060\draft_vocab.txt'
  $cuda=Join-Path $EngineRoot 'cuda-12.9.1\bin'
  $curl=Join-Path $env:SystemRoot 'System32\curl.exe'
  foreach($p in @($Bloodrunner,$exe,$weights,$second,$vocab,$curl)){if(!(Test-Path -LiteralPath $p -PathType Leaf)){throw "Missing required file: $p"}}
  if(!(Test-Path -LiteralPath $cuda -PathType Container)){throw 'Missing the dedicated CUDA runtime directory.'}
  $expected=@('40C7BDD2FD62BECB73F69E1A2B921892047DEFF976376091CEBA6419F8064E01','419B93856E79A6F2338160D98D3B6B75042C57786AF92C3010405B7B808DC4B4')
  $shards=@($weights,$second)
  for($i=0;$i -lt 2;$i++){
    if((Get-FileHash -LiteralPath $shards[$i] -Algorithm SHA256).Hash -ne $expected[$i]){throw "Shard $($i+1) SHA-256 mismatch"}
  }
  if((Get-FileHash -LiteralPath $exe).Hash -ne '5BAE72F3D17980B7FF81C7EAA166C20B0CF627B358363987F178DEF91229B70D'){
    Write-Warning 'Engine differs from the original Windows reference. Record the actual binary hash before comparing builds.'
  }
  return @{exe=$exe;weights=$weights;vocab=$vocab;cuda=$cuda;curl=$curl;shards=$expected}
}

function Get-KernelSettings($vocab,$Context) {
  # Adapted from the pinned sudoingX native preset; no tuning in the generic process supervisor.
  $kernels=@{
    LLAMA_DRAFT_VOCAB=$vocab; LLAMA_DRAFT_VOCAB_N=32768
    LLAMA_DRAFT_LAYER_GPU=1; LLAMA_DRAFT_ATTN_WINDOW=32768; LLAMA_KOPT_DRAFT_RING=1
    LLAMA_MTP_TWO_SCHED=1; LLAMA_SPEC_PROMPT_SKIP=1
    GGML_CUDA_KOPT_MISS_LATE=1; GGML_CUDA_KOPT_MOE_SWAP=1; GGML_CUDA_KOPT_MOE_RPB4=3; GGML_CUDA_KOPT_MMVQ1=1
    GGML_CUDA_KOPT_R2MM_FEW1=1; GGML_CUDA_KOPT_R2MM_LB=1; GGML_CUDA_KOPT_R2MM_RPB8=1
    GGML_CUDA_KOPT_HCPRE=1; GGML_CUDA_KOPT_HCSILU=1; GGML_CUDA_KOPT_HCUP=1; GGML_CUDA_KOPT_GNORM=1
    GGML_CUDA_KOPT_SHGATE=1; GGML_CUDA_KOPT_SHGLU=1; GGML_CUDA_KOPT_SMALLK=3; GGML_CUDA_KOPT_GDN_LB=5
    GGML_CUDA_KOPT_LI_DEC=1; GGML_CUDA_KOPT_LI_DEC_Q=1; LLAMA_KPOOL_STRIDED=1; GGML_CUDA_KOPT_FA_ROWS_DEQ=1
    GGML_CUDA_KOPT_TOPK=1; GGML_CUDA_KOPT_TOPKV=1; GGML_CUDA_KOPT_TOPK_CHUNK_MIB=16; GGML_CUDA_KOPT_ROWS=1
    GGML_CUDA_KOPT_GRAPH_KEY=1; GGML_CUDA_KOPT_WARM1=2; GGML_SCHED_KOPT_LATE_SYNC=1; LLAMA_KOPT_NOYIELD=1
  }
  if($Context -gt 32768){$kernels.LLAMA_KOPT_QSA_LIMIT=1;$kernels.LLAMA_KOPT_QSA_CHUNK=256;$kernels.LLAMA_KOPT_DRAFT_UB=512}
  return $kernels
}
