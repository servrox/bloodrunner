#requires -Version 7.4
# Run in an x64 MSVC developer shell, inside the fresh prepare.sh output.
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$Build,
    [Parameter(Mandatory)][string]$Cuda
)
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
$Source=(Resolve-Path -LiteralPath $Source).Path
$Build=(Resolve-Path -LiteralPath $Build).Path
$Cuda=(Resolve-Path -LiteralPath $Cuda).Path
# Supply the new translation unit before llama.lib so the archive member stays unused.
$inputs=@(
    'tools/server/CMakeFiles/llama-server.dir/main.cpp.obj',
    'tools/server/llama-server-impl.lib','tools/server/server-context.lib',
    'common/llama-common.lib','common/llama-common-base.lib','tools/mtmd/mtmd.lib',
    'src/llama.lib','ggml/src/ggml.lib','ggml/src/ggml-cpu.lib',
    'ggml/src/ggml-cuda/ggml-cuda.lib','ggml/src/ggml-base.lib',
    'vendor/wuffs/vendor-wuffs.lib','vendor/hash/vendor-hash.lib',
    'ui/apps/chat/llama-ui.lib','vendor/cpp-httplib/cpp-httplib.lib'
) | ForEach-Object { (Resolve-Path -LiteralPath (Join-Path $Build $_)).Path }
Push-Location $PSScriptRoot
try {
    if (Test-Path ./llama-server.exe) { throw 'Choose a fresh build directory' }
    & cl.exe /nologo /c /O2 /Ob2 /DNDEBUG /MD /EHsc /std:c++17 /utf-8 /bigobj /DWIN32 /D_WINDOWS `
        /DGGML_USE_CPU /DGGML_USE_CUDA /D_CRT_SECURE_NO_WARNINGS /I. "/I$Source\src" `
        "/I$Build\src" "/I$Source\include" "/I$Source\ggml\include" .\src\llama-moe-cache.cpp
    & cl.exe /nologo /c /O2 /Ob2 /DNDEBUG /MD /EHsc /std:c++17 /utf-8 /bigobj /DWIN32 /D_WINDOWS `
        /DGGML_USE_CPU /DGGML_USE_CUDA /DLLAMA_SUBPROCESS /D_CRT_SECURE_NO_WARNINGS `
        "/I$Source\tools\server" "/I$Build\tools\server" "/I$Source\tools\mtmd" `
        "/I$Source" "/I$Source\common" "/I$Source\vendor" "/I$Source\include" `
        "/I$Source\ggml\include" .\tools\server\server-context.cpp
    & link.exe /NOLOGO /MACHINE:X64 /INCREMENTAL:NO /SUBSYSTEM:CONSOLE /OUT:llama-server.exe `
        /MANIFEST:EMBED "/MANIFESTINPUT:$Source\common\win-app.manifest" llama-moe-cache.obj `
        server-context.obj br_expert.lib @inputs "/LIBPATH:$Cuda\lib\x64" cudart.lib cublas.lib cublasLt.lib cuda.lib `
        kernel32.lib user32.lib gdi32.lib winspool.lib shell32.lib ole32.lib oleaut32.lib `
        uuid.lib comdlg32.lib advapi32.lib
    Get-FileHash ./llama-server.exe,./br_expert.dll
} finally {
    Pop-Location
}
