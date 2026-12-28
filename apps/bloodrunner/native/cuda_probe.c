/*
 * Minimal CUDA Driver API probe. The dynamic loading / primary-context pattern
 * follows the MIT-licensed llama.blood CUDA bridge (see docs/reuse.md).
 * No CUDA SDK link dependency; CUDA0 is not a fallback CPU implementation.
 */
#include <stddef.h>
#include <stdint.h>
#if defined(_WIN32)
/* Only the three loader calls from kernel32 are needed; avoid a CUDA/WinSDK
 * header dependency in this portable C ABI seam. Windows x64 calling convention. */
typedef void *library_handle;
typedef void (__stdcall *loader_proc)(void);
__declspec(dllimport) library_handle __stdcall LoadLibraryW(const wchar_t *);
__declspec(dllimport) loader_proc __stdcall GetProcAddress(library_handle, const char *);
__declspec(dllimport) int __stdcall FreeLibrary(library_handle);
#define open_driver() LoadLibraryW(L"nvcuda.dll")
#define symbol(h, n) GetProcAddress((h), (n))
#define close_driver(h) FreeLibrary(h)
#define CUDA_CALL __stdcall
#else
#include <dlfcn.h>
typedef void *library_handle;
#define open_driver() dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL)
#define symbol(h, n) dlsym((h), (n))
#define close_driver(h) dlclose(h)
#define CUDA_CALL
#endif
typedef int32_t result;
typedef int32_t device;
typedef uint64_t device_ptr;
typedef void *context;
typedef void *module;
typedef void *function;
typedef void *stream;
#define API(X) \
 X(init,"cuInit",(unsigned)) \
 X(get_device,"cuDeviceGet",(device*,int)) \
 X(get_attribute,"cuDeviceGetAttribute",(int*,int,device)) \
 X(retain,"cuDevicePrimaryCtxRetain",(context*,device)) \
 X(release,"cuDevicePrimaryCtxRelease_v2",(device)) \
 X(set_current,"cuCtxSetCurrent",(context)) \
 X(sync,"cuCtxSynchronize",(void)) \
 X(alloc,"cuMemAlloc_v2",(device_ptr*,size_t)) \
 X(free,"cuMemFree_v2",(device_ptr)) \
 X(upload,"cuMemcpyHtoD_v2",(device_ptr,const void*,size_t)) \
 X(download,"cuMemcpyDtoH_v2",(void*,device_ptr,size_t)) \
 X(load,"cuModuleLoadData",(module*,const void*)) \
 X(unload,"cuModuleUnload",(module)) \
 X(get_function,"cuModuleGetFunction",(function*,module,const char*)) \
 X(launch,"cuLaunchKernel",(function,unsigned,unsigned,unsigned,unsigned,unsigned,unsigned,unsigned,stream,void**,void**))

static const char vector_add_ptx[] =
 ".version 7.8\n.target sm_89\n.address_size 64\n"
 ".visible .entry add32(.param .u64 a,.param .u64 b,.param .u64 c){\n"
 ".reg .b32 %r<5>; .reg .b64 %rd<7>;\n"
 "ld.param.u64 %rd1,[a]; ld.param.u64 %rd2,[b]; ld.param.u64 %rd3,[c];\n"
 "mov.u32 %r1,%tid.x; mul.wide.u32 %rd4,%r1,4;\n"
 "add.u64 %rd5,%rd1,%rd4; add.u64 %rd6,%rd2,%rd4;\n"
 "ld.global.u32 %r2,[%rd5]; ld.global.u32 %r3,[%rd6]; add.u32 %r4,%r2,%r3;\n"
 "add.u64 %rd5,%rd3,%rd4; st.global.u32 [%rd5],%r4; ret; }\n";

/* result: 0 success, negative local validation/driver error, positive CUDA result.
 * caps receives major/minor. Only the exact 32-word test is supported.
 */
int32_t br_cuda_add(const uint32_t *a,size_t na,const uint32_t *b,size_t nb,
                    uint32_t *out,size_t no,uint32_t *caps,size_t nc) {
    if (!a || !b || !out || !caps || na!=32 || nb!=32 || no!=32 || nc!=2) return -1;
    library_handle h = open_driver();
    if (!h) return -2;
    struct {
#define DECL(field,name,args) result (CUDA_CALL *field) args;
        API(DECL)
#undef DECL
    } api;
    result rc = 0;
    device dev = 0;
    context ctx = NULL;
    module mod = NULL;
    function fn = NULL;
    device_ptr da=0, db=0, dc=0;
    int major=0, minor=0, retained=0;
    const size_t bytes = 32*sizeof(uint32_t);
#define LOAD(field,name,args) api.field = (result (CUDA_CALL *) args)symbol(h,name); if (!api.field) { rc=-3; goto done; }
    API(LOAD)
#undef LOAD
#define TRY(call) do { rc=(call); if(rc) goto done; } while(0)
    TRY(api.init(0));
    TRY(api.get_device(&dev,0));
    TRY(api.get_attribute(&major,75,dev)); /* COMPUTE_CAPABILITY_MAJOR */
    TRY(api.get_attribute(&minor,76,dev)); /* COMPUTE_CAPABILITY_MINOR */
    caps[0]=(uint32_t)major; caps[1]=(uint32_t)minor;
    if (major*10+minor < 89) { rc=-4; goto done; }
    TRY(api.retain(&ctx,dev)); retained=1;
    TRY(api.set_current(ctx));
    TRY(api.load(&mod,vector_add_ptx));
    TRY(api.get_function(&fn,mod,"add32"));
    TRY(api.alloc(&da,bytes)); TRY(api.alloc(&db,bytes)); TRY(api.alloc(&dc,bytes));
    TRY(api.upload(da,a,bytes)); TRY(api.upload(db,b,bytes));
    void *args[]={&da,&db,&dc};
    TRY(api.launch(fn,1,1,1,32,1,1,0,NULL,args,NULL));
    TRY(api.sync());
    TRY(api.download(out,dc,bytes));
done:
    /* All allocated buffers belong to the context retained by this call. */
    if(dc) api.free(dc);
    if(db) api.free(db);
    if(da) api.free(da);
    if(mod) api.unload(mod);
    if(retained) { api.set_current(NULL); api.release(dev); }
    close_driver(h);
    return rc;
#undef TRY
}
