#include "gles_frame_interpolator.h"
#include <mutex>
#include <new>
#include <thread>

#if WPE_HAS_GRAPHICS_ACCELERATE
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <dlfcn.h>
#include <graphics_game_sdk/frame_generation_gles.h>

namespace {
template<class T> T LoadSymbol(void* library,const char* name) {
  return reinterpret_cast<T>(dlsym(library,name));
}
void DrainGlErrors() noexcept {
  for(int i=0;i<32&&glGetError()!=GL_NO_ERROR;++i) {}
}
struct Runtime {
  std::mutex mutex;
  bool loaded = false;
  void* library = nullptr;  // Process lifetime: vendor worker code must stay mapped.
  decltype(&HMS_FG_CreateContext_GLES) create = nullptr;
  decltype(&HMS_FG_SetAlgorithmMode_GLES) mode = nullptr;
  decltype(&HMS_FG_SetResolution_GLES) resolution = nullptr;
  decltype(&HMS_FG_SetIntegrationMode_GLES) integration = nullptr;
  decltype(&HMS_FG_Activate_GLES) activate = nullptr;
  decltype(&HMS_FG_Deactivate_GLES) deactivate = nullptr;
  decltype(&HMS_FG_DestroyContext_GLES) destroy = nullptr;
  decltype(&HMS_FG_Dispatch_GLES) dispatch = nullptr;
  // The optional API26 enum has C ABI int value0 for GLES GPU interpolation.
  // Do not require an API26 declaration when building with an older SDK.
  using Supported = bool(*)(int);
  Supported supported = nullptr;
  bool Load() {
    std::lock_guard<std::mutex> lock(mutex);
    if(!loaded) {
      loaded=true;library=dlopen("libframegeneration.so",RTLD_NOW|RTLD_LOCAL);
      if(library) {
        create=LoadSymbol<decltype(create)>(library,"HMS_FG_CreateContext_GLES");
        mode=LoadSymbol<decltype(mode)>(library,"HMS_FG_SetAlgorithmMode_GLES");
        resolution=LoadSymbol<decltype(resolution)>(library,"HMS_FG_SetResolution_GLES");
        integration=LoadSymbol<decltype(integration)>(library,"HMS_FG_SetIntegrationMode_GLES");
        activate=LoadSymbol<decltype(activate)>(library,"HMS_FG_Activate_GLES");
        deactivate=LoadSymbol<decltype(deactivate)>(library,"HMS_FG_Deactivate_GLES");
        destroy=LoadSymbol<decltype(destroy)>(library,"HMS_FG_DestroyContext_GLES");
        dispatch=LoadSymbol<decltype(dispatch)>(library,"HMS_FG_Dispatch_GLES");
        supported=LoadSymbol<Supported>(library,"HMS_FG_IsFrameGenerationSupported");
        if(!(create&&mode&&resolution&&integration&&activate&&deactivate&&destroy&&dispatch)) {
          // 必需符号缺失时立即关闭动态库并清空指针，避免句柄泄漏。
          dlclose(library);library=nullptr;
          create=nullptr;mode=nullptr;resolution=nullptr;integration=nullptr;
          activate=nullptr;deactivate=nullptr;destroy=nullptr;dispatch=nullptr;
          supported=nullptr;
        }
      }
    }
    return create&&mode&&resolution&&integration&&activate&&deactivate&&destroy&&dispatch;
  }
  EGLDisplay Display() {
    std::lock_guard<std::mutex> lock(mutex);
    EGLDisplay display=eglGetDisplay(EGL_DEFAULT_DISPLAY);
    EGLint major=0,minor=0;
    return display!=EGL_NO_DISPLAY&&eglInitialize(display,&major,&minor)?display:EGL_NO_DISPLAY;
  }
};
Runtime& SharedRuntime() { static Runtime runtime;return runtime; }
}
#endif

namespace movingclip {
struct GlesFrameInterpolator::Impl {
  bool attempted=false,ready=false;
  int width=0,height=0;
  size_t bytes=0;
  std::thread::id owner;
#if WPE_HAS_GRAPHICS_ACCELERATE
  Runtime* runtime=nullptr;
  EGLDisplay display=EGL_NO_DISPLAY,previousDisplay=EGL_NO_DISPLAY;
  EGLContext context=EGL_NO_CONTEXT,previousContext=EGL_NO_CONTEXT;
  EGLSurface surface=EGL_NO_SURFACE,previousDraw=EGL_NO_SURFACE,previousRead=EGL_NO_SURFACE;
  EGLenum previousApi=EGL_OPENGL_ES_API;
  FG_Context_GLES* fg=nullptr;
  bool active=false,switched=false,eglTouched=false;
  GLuint color=0,depth=0,output=0,fbo=0;
  void Close() noexcept {
    if(!eglTouched||owner!=std::this_thread::get_id())return;  // Destruction belongs to the owner worker.
    if(switched) {
      eglBindAPI(EGL_OPENGL_ES_API);
      const bool bound=(eglGetCurrentContext()==context)||eglMakeCurrent(display,surface,surface,context);
      if(bound) {
        if(active&&fg&&runtime)runtime->deactivate(fg);
        active=false;
        if(fg&&runtime) { runtime->destroy(&fg);fg=nullptr; }
        const bool stillBound=(eglGetCurrentContext()==context)||eglMakeCurrent(display,surface,surface,context);
        if(stillBound) {
          if(fbo)glDeleteFramebuffers(1,&fbo);
          if(color)glDeleteTextures(1,&color);
          if(depth)glDeleteTextures(1,&depth);
          if(output)glDeleteTextures(1,&output);
        }
        eglMakeCurrent(display,EGL_NO_SURFACE,EGL_NO_SURFACE,EGL_NO_CONTEXT);
      } else {
        active=false;fg=nullptr;
      }
    }
    // 无论前面 eglMakeCurrent 是否成功，都必须释放 EGL 资源并恢复原有上下文。
    if(display!=EGL_NO_DISPLAY&&surface!=EGL_NO_SURFACE)eglDestroySurface(display,surface);
    if(display!=EGL_NO_DISPLAY&&context!=EGL_NO_CONTEXT)eglDestroyContext(display,context);
    eglBindAPI(previousApi);
    if(switched&&previousDisplay!=EGL_NO_DISPLAY&&previousContext!=EGL_NO_CONTEXT) {
      eglMakeCurrent(previousDisplay,previousDraw,previousRead,previousContext);
    }
    // No eglTerminate: another renderer in this App may still own this display.
    ready=false;active=false;fg=nullptr;switched=false;eglTouched=false;
    context=EGL_NO_CONTEXT;surface=EGL_NO_SURFACE;color=depth=output=fbo=0;
  }
  ~Impl() { Close(); }
#endif
};

GlesFrameInterpolator::GlesFrameInterpolator():impl_(new(std::nothrow) Impl()) {}
GlesFrameInterpolator::~GlesFrameInterpolator()=default;
bool GlesFrameInterpolator::Ready() const { return impl_&&impl_->ready; }

bool GlesFrameInterpolator::Open(int width,int height) {
  if(!impl_) { error_="memory";return false; }
  auto& p=*impl_;
  if(p.attempted) { error_="alreadyOpened";return false; }
  if(width<2||height<2||width>4096||height>4096||width%2||height%2) { error_="badDimensions";return false; }
  p.attempted=true;p.width=width;p.height=height;p.bytes=static_cast<size_t>(width)*height*4;
  p.owner=std::this_thread::get_id();
#if WPE_HAS_GRAPHICS_ACCELERATE
  p.runtime=&SharedRuntime();
  if(!p.runtime->Load()||(p.runtime->supported&&!p.runtime->supported(0))) { error_="gpuUnavailable";return false; }
  p.previousApi=eglQueryAPI();p.previousDisplay=eglGetCurrentDisplay();p.previousContext=eglGetCurrentContext();
  p.previousDraw=eglGetCurrentSurface(EGL_DRAW);p.previousRead=eglGetCurrentSurface(EGL_READ);
  p.eglTouched=true;
  p.display=p.runtime->Display();
  if(p.display==EGL_NO_DISPLAY) { error_="eglUnavailable";return false; }
  EGLint attrs[]={EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES3_BIT,
    EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
  EGLConfig config=nullptr;EGLint count=0;
  if(!eglBindAPI(EGL_OPENGL_ES_API)||!eglChooseConfig(p.display,attrs,&config,1,&count)||count<1) { error_="eglConfig";p.Close();return false; }
  EGLint contextAttrs[]={EGL_CONTEXT_CLIENT_VERSION,3,EGL_NONE},surfaceAttrs[]={EGL_WIDTH,8,EGL_HEIGHT,8,EGL_NONE};
  p.context=eglCreateContext(p.display,config,EGL_NO_CONTEXT,contextAttrs);
  p.surface=eglCreatePbufferSurface(p.display,config,surfaceAttrs);
  if(p.context==EGL_NO_CONTEXT||p.surface==EGL_NO_SURFACE||!eglMakeCurrent(p.display,p.surface,p.surface,p.context)) { error_="eglContext";p.Close();return false; }
  p.switched=true;p.fg=p.runtime->create();
  FG_AlgorithmModeInfo algorithm{FG_PREDICTION_MODE_INTERPOLATION,FG_ME_MODE_BASIC};
  FG_ResolutionInfo resolution{{static_cast<uint32_t>(width),static_cast<uint32_t>(height)},{0,0},{0,0}};
  FG_IntegrationInfo integration{FG_PRESENT_BY_GAME,false,false,false};
  if(!p.fg||p.runtime->mode(p.fg,&algorithm)!=FG_SUCCESS||p.runtime->resolution(p.fg,&resolution)!=FG_SUCCESS||
    p.runtime->integration(p.fg,&integration)!=FG_SUCCESS||p.runtime->activate(p.fg)!=FG_SUCCESS) { error_="frameGenerationContext";p.Close();return false; }
  p.active=true;
  if(eglGetCurrentContext()!=p.context&&!eglMakeCurrent(p.display,p.surface,p.surface,p.context)) { error_="eglContext";p.Close();return false; }
  // 清理历史 GL 错误标志，避免第三方驱动激活残留影响后续错误判定。
  DrainGlErrors();
  auto texture=[&](GLuint& id,GLenum format) {
    glGenTextures(1,&id);glBindTexture(GL_TEXTURE_2D,id);glTexStorage2D(GL_TEXTURE_2D,1,format,width,height);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
  };
  texture(p.color,GL_RGBA8);texture(p.output,GL_RGBA8);texture(p.depth,GL_DEPTH24_STENCIL8);
  try {
    std::vector<uint32_t> depth(static_cast<size_t>(width)*height,0x7fffff00u);
    glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);glPixelStorei(GL_UNPACK_ALIGNMENT,4);
    glPixelStorei(GL_UNPACK_ROW_LENGTH,0);glPixelStorei(GL_UNPACK_SKIP_ROWS,0);glPixelStorei(GL_UNPACK_SKIP_PIXELS,0);
    glTexSubImage2D(GL_TEXTURE_2D,0,0,0,width,height,GL_DEPTH_STENCIL,GL_UNSIGNED_INT_24_8,depth.data());
  } catch(const std::bad_alloc&) { error_="memory";p.Close();return false; }
  glGenFramebuffers(1,&p.fbo);glBindFramebuffer(GL_FRAMEBUFFER,p.fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,p.output,0);
  if(glCheckFramebufferStatus(GL_FRAMEBUFFER)!=GL_FRAMEBUFFER_COMPLETE||glGetError()!=GL_NO_ERROR) { error_="textureAllocation";p.Close();return false; }
  p.ready=true;error_.clear();return true;
#else
  error_="gpuUnavailable";return false;
#endif
}

InterpolationResult GlesFrameInterpolator::Push(const uint8_t* rgba,size_t bytes,std::vector<uint8_t>& midpoint) {
  midpoint.clear();
  if(!Ready())return {InterpolationStep::Unavailable,0};
  auto& p=*impl_;
  if(p.owner!=std::this_thread::get_id()) { error_="wrongThread";return {InterpolationStep::InvalidInput,0}; }
  if(!rgba||bytes!=p.bytes) { error_="invalidBuffer";return {InterpolationStep::InvalidInput,0}; }
#if WPE_HAS_GRAPHICS_ACCELERATE
  if(eglGetCurrentContext()!=p.context) {
    // 线程 EGL 上下文发生切换时重新绑定本上下文，避免直接失效。
    if(!eglBindAPI(EGL_OPENGL_ES_API)||!eglMakeCurrent(p.display,p.surface,p.surface,p.context)) {
      error_="contextChanged";p.ready=false;return {InterpolationStep::Failed,0};
    }
  }
  DrainGlErrors();
  glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);glPixelStorei(GL_UNPACK_ALIGNMENT,4);
  glPixelStorei(GL_UNPACK_ROW_LENGTH,0);glPixelStorei(GL_UNPACK_SKIP_ROWS,0);glPixelStorei(GL_UNPACK_SKIP_PIXELS,0);
  glBindTexture(GL_TEXTURE_2D,p.color);glTexSubImage2D(GL_TEXTURE_2D,0,0,0,p.width,p.height,GL_RGBA,GL_UNSIGNED_BYTE,rgba);
  FG_DispatchDescription_GLES description{};
  description.inputColor=p.color;description.inputDepthStencil=p.depth;description.outputColor=p.output;
  for(int i:{0,5,10,15}) { description.viewProj.data[i]=1;description.invViewProj.data[i]=1; }
  glFinish();const int code=p.runtime->dispatch(p.fg,&description);glFinish();
  const bool clean=glGetError()==GL_NO_ERROR;
  if(clean&&code==FG_COLLECTING_PREVIOUS_FRAMES) { error_.clear();return {InterpolationStep::History,code}; }
  if(!clean||code!=FG_SUCCESS) { error_="frameGenerationFailed";p.ready=false;return {InterpolationStep::Failed,code}; }
  try { midpoint.resize(p.bytes); } catch(const std::bad_alloc&) { error_="memory";p.ready=false;return {InterpolationStep::Failed,code}; }
  glBindBuffer(GL_PIXEL_PACK_BUFFER,0);glPixelStorei(GL_PACK_ALIGNMENT,4);
  glPixelStorei(GL_PACK_ROW_LENGTH,0);glPixelStorei(GL_PACK_SKIP_ROWS,0);glPixelStorei(GL_PACK_SKIP_PIXELS,0);
  glBindFramebuffer(GL_FRAMEBUFFER,p.fbo);glReadBuffer(GL_COLOR_ATTACHMENT0);
  glReadPixels(0,0,p.width,p.height,GL_RGBA,GL_UNSIGNED_BYTE,midpoint.data());
  if(glGetError()!=GL_NO_ERROR) { error_="readback";p.ready=false;midpoint.clear();return {InterpolationStep::Failed,code}; }
  error_.clear();return {InterpolationStep::Frame,code};
#else
  return {InterpolationStep::Unavailable,0};
#endif
}
}  // namespace movingclip
