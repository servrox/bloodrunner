# Patched llama.cpp reference

This package manages the experimental reference as **upstream commit + checked patch**, rather than a duplicated source tree. No CUDA kernel is rewritten here.

- Upstream [sudoingX/llama.cpp](https://github.com/sudoingX/llama.cpp/tree/8326b562193de2755c46e908ac4809fec089aa58), revision `8326b562193de2755c46e908ac4809fec089aa58`, MIT.
- Preset [sudoingX/qwen4-35b-mtp](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc), revision `649abf0c5b60149034f8558efc8561bd0c250afc`, Apache-2.0. Preserve license and attribution for adapted tuning.
- Patch `patches/0001-msvc-cuda-constexpr.patch` moves the CUDA constexpr expressions into their owning template lambdas for Windows MSVC compatibility.

From this directory, explicitly clone the public source into a new disposable location and check/apply only against the pinned revision:

```sh
git clone --no-checkout https://github.com/sudoingX/llama.cpp.git source
git -C source checkout --detach 8326b562193de2755c46e908ac4809fec089aa58
sh apply-patch.sh source
```

The native Windows baseline used MSVC 19.44, CMake 3.31, Ninja, CUDA 12.9 and SM89. In a developer shell with those tools already available, reproduce the selected configuration in a fresh build directory (no existing installation overwritten):

```sh
cmake -S source -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CUDA_ARCHITECTURES=89 -DGGML_CUDA=ON -DGGML_NATIVE=OFF -DGGML_CUDA_FA=ON -DGGML_CUDA_GRAPHS=ON -DBUILD_SHARED_LIBS=OFF -DGGML_BACKEND_DL=OFF -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=ON
cmake --build build --target llama-server
```

This recipe records key observed settings; independent fresh Windows build and real-model qualification of this package remain pending. The prototype can reuse an existing exact verified build, CUDA runtime, separately obtained model weights and matching preset assets. Do not include those artifacts in Git.

The upstream license is retained here; see [reuse and provenance](../../apps/bloodrunner/docs/reuse.md).
