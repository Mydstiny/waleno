// NAPI：每个会话一条渲染线程和一个 GLES 3 上下文。预览按屏幕节拍连续绘制，导出按给定时间逐帧取图。
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <hilog/log.h>
#include <multimedia/image_framework/image/image_source_native.h>
#include <multimedia/image_framework/image/pixelmap_native.h>
#include <napi/native_api.h>
#include <native_window/external_window.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "ohos_platform.h"
#include "scene.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3201
#define LOG_TAG "WPE_Scene"

namespace {
using Clock = std::chrono::steady_clock;

bool DecodeImage(const wps::Bytes& file, wps::Bytes& rgba, int& width, int& height) {
    OH_ImageSourceNative* source = nullptr;
    OH_DecodingOptions* options = nullptr;
    OH_PixelmapNative* map = nullptr;
    OH_Pixelmap_ImageInfo* info = nullptr;
    bool ok = OH_ImageSourceNative_CreateFromData(const_cast<uint8_t*>(file.data()), file.size(), &source) == IMAGE_SUCCESS &&
        OH_DecodingOptions_Create(&options) == IMAGE_SUCCESS &&
        OH_DecodingOptions_SetPixelFormat(options, PIXEL_FORMAT_RGBA_8888) == IMAGE_SUCCESS &&
        OH_ImageSourceNative_CreatePixelmap(source, options, &map) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_Create(&info) == IMAGE_SUCCESS && OH_PixelmapNative_GetImageInfo(map, info) == IMAGE_SUCCESS;
    if (ok) {
        uint32_t w = 0, h = 0, stride = 0;
        int32_t alpha = 0;
        OH_PixelmapImageInfo_GetWidth(info, &w);
        OH_PixelmapImageInfo_GetHeight(info, &h);
        OH_PixelmapImageInfo_GetRowStride(info, &stride);
        OH_PixelmapImageInfo_GetAlphaType(info, &alpha);
        width = static_cast<int>(w);
        height = static_cast<int>(h);
        stride = stride < w * 4 ? w * 4 : stride;
        ok = w > 0 && h > 0 && w <= 16384 && h <= 16384;
        if (ok) {
            size_t size = static_cast<size_t>(stride) * h;
            wps::Bytes raw(size);
            ok = OH_PixelmapNative_ReadPixels(map, raw.data(), &size) == IMAGE_SUCCESS;
            rgba.resize(static_cast<size_t>(w) * h * 4);
            // 接口可能按紧凑行写出，以实际写入量为准。
            const size_t step = size == rgba.size() ? static_cast<size_t>(w) * 4 : stride;
            for (uint32_t y = 0; ok && y < h; y++) { std::copy_n(raw.data() + y * step, static_cast<size_t>(w) * 4, rgba.data() + static_cast<size_t>(y) * w * 4); }
            if (ok && alpha == PIXELMAP_ALPHA_TYPE_PREMULTIPLIED) {
                for (size_t i = 0; i < rgba.size(); i += 4) {
                    const int a = rgba[i + 3];
                    for (size_t k = 0; a > 0 && a < 255 && k < 3; k++) { rgba[i + k] = static_cast<uint8_t>(std::min(255, rgba[i + k] * 255 / a)); }
                }
            }
        }
    }
    if (info != nullptr) { OH_PixelmapImageInfo_Release(info); }
    if (map != nullptr) { OH_PixelmapNative_Release(map); }
    if (options != nullptr) { OH_DecodingOptions_Release(options); }
    if (source != nullptr) { OH_ImageSourceNative_Release(source); }
    return ok;
}

/** 交错像素转 NV12（BT.601 有限范围，与编码器标注一致）。r、b 为红蓝通道下标。 */
void PackNv12(const uint8_t* src, size_t stride, int w, int h, int r, int b, uint8_t* out) {
    uint8_t* uv = out + static_cast<size_t>(w) * static_cast<size_t>(h);
    for (int y = 0; y < h; y++) {
        const uint8_t* row = src + static_cast<size_t>(y) * stride;
        uint8_t* line = out + static_cast<size_t>(y) * static_cast<size_t>(w);
        for (int x = 0; x < w; x++) {
            const uint8_t* p = row + x * 4;
            line[x] = static_cast<uint8_t>(((66 * p[r] + 129 * p[1] + 25 * p[b] + 128) >> 8) + 16);
        }
    }
    for (int y = 0; y < h; y += 2) {
        const uint8_t* a = src + static_cast<size_t>(y) * stride;
        const uint8_t* c = a + stride;
        uint8_t* line = uv + static_cast<size_t>(y / 2) * static_cast<size_t>(w);
        for (int x = 0; x < w; x += 2) {
            const int i = x * 4;
            const int red = a[i + r] + a[i + 4 + r] + c[i + r] + c[i + 4 + r];
            const int green = a[i + 1] + a[i + 5] + c[i + 1] + c[i + 5];
            const int blue = a[i + b] + a[i + 4 + b] + c[i + b] + c[i + 4 + b];
            line[x] = static_cast<uint8_t>((-38 * red - 74 * green + 112 * blue + 512 + 131072) >> 10);
            line[x + 1] = static_cast<uint8_t>((112 * red - 94 * green - 18 * blue + 512 + 131072) >> 10);
        }
    }
}

class Session {
public:
    explicit Session(std::string path) : path_(std::move(path)), thread_([this]() { Run(); }) {}
    ~Session() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            stop_ = true;
        }
        wake_.notify_all();
        thread_.join();
    }
    /** 排队到渲染线程；会话结束时未执行的任务以 false 调用，保证回调必达。 */
    void Post(std::function<void(bool)> job) {
        std::lock_guard<std::mutex> lock(mutex_);
        jobs_.push_back(std::move(job));
        wake_.notify_all();
    }

    // 以下只在渲染线程使用。
    bool loaded = false;
    std::string report = "{}";

    bool Frame(double seconds, int w, int h, bool cover, bool nv12, wps::Bytes& out) {
        if (!loaded || w < 2 || h < 2 || w > 4096 || h > 4096 || !eglMakeCurrent(display_, idle_, idle_, context_)) { return false; }
        if (w != frameWidth_ || h != frameHeight_) {
            ReleaseFrame();
            glGenTextures(1, &frameTexture_);
            glBindTexture(GL_TEXTURE_2D, frameTexture_);
            glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, w, h);
            glGenFramebuffers(1, &frame_);
            glBindFramebuffer(GL_FRAMEBUFFER, frame_);
            glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, frameTexture_, 0);
            frameWidth_ = w;
            frameHeight_ = h;
        }
        framed_ = Clock::now();
        scene_->Pointer(0.5F, 0.5F);
        scene_->Draw(seconds, frame_, w, h, cover, false);
        glBindFramebuffer(GL_FRAMEBUFFER, frame_);
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        out.resize(static_cast<size_t>(w) * static_cast<size_t>(h) * 4);
        glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, out.data());
        if (glGetError() != GL_NO_ERROR) { return false; }
        if (nv12) {
            if (w % 2 != 0 || h % 2 != 0) { return false; }
            wps::Bytes packed(static_cast<size_t>(w) * static_cast<size_t>(h) * 3 / 2);
            PackNv12(out.data(), static_cast<size_t>(w) * 4, w, h, 0, 2, packed.data());
            out.swap(packed);
        }
        return true;
    }

    void Show(uint64_t surface, int w, int h, bool cover) {
        Hide();
        if (!loaded || OH_NativeWindow_CreateNativeWindowFromSurfaceId(surface, &window_) != 0 || window_ == nullptr) { window_ = nullptr; return; }
        OH_NativeWindow_NativeWindowHandleOpt(window_, SET_BUFFER_GEOMETRY, w, h);
        shown_ = eglCreateWindowSurface(display_, config_, reinterpret_cast<EGLNativeWindowType>(window_), nullptr);
        if (shown_ == EGL_NO_SURFACE) { Hide(); return; }
        width_ = w;
        height_ = h;
        cover_ = cover;
        last_ = Clock::now();
        dirty_ = true;
    }

    void Hide() {
        if (shown_ != EGL_NO_SURFACE) { eglMakeCurrent(display_, idle_, idle_, context_); eglDestroySurface(display_, shown_); }
        shown_ = EGL_NO_SURFACE;
        if (window_ != nullptr) { OH_NativeWindow_DestroyNativeWindow(window_); }
        window_ = nullptr;
    }

    std::string Sounds() const { return loaded ? scene_->Sounds() : "[]"; }
    bool SaveSound(size_t index, const std::string& path) const {
        wps::Bytes data;
        if (!loaded || !scene_->SoundFile(index, data) || data.empty()) { return false; }
        std::FILE* f = std::fopen(path.c_str(), "wb");
        if (f == nullptr) { return false; }
        const bool ok = std::fwrite(data.data(), 1, data.size(), f) == data.size();
        return std::fclose(f) == 0 && ok;
    }
    void Touch(float x, float y, bool down) {
        down_ = down;
        // 显示尺寸与场景比例不同时，触点仍按屏幕比例映射。
        aim_[0] = x;
        aim_[1] = y;
        dirty_ = true;
    }
    void Play(bool on) { playing_ = on; last_ = Clock::now(); dirty_ = true; }
    void Seek(double seconds) { clock_ = std::max(0.0, seconds); dirty_ = true; }

private:
    void ReleaseFrame() {
        if (frame_ != 0) { glDeleteFramebuffers(1, &frame_); glDeleteTextures(1, &frameTexture_); }
        frame_ = 0;
        frameTexture_ = 0;
        frameWidth_ = 0;
    }

    bool OpenGl() {
        display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (display_ == EGL_NO_DISPLAY || !eglInitialize(display_, nullptr, nullptr)) { return false; }
        const EGLint wanted[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT | EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE };
        EGLint count = 0;
        const EGLint version[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
        const EGLint one[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
        if (!eglChooseConfig(display_, wanted, &config_, 1, &count) || count < 1) { return false; }
        context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, version);
        idle_ = eglCreatePbufferSurface(display_, config_, one);
        return context_ != EGL_NO_CONTEXT && idle_ != EGL_NO_SURFACE && eglMakeCurrent(display_, idle_, idle_, context_);
    }

    void Run() {
        const auto began = Clock::now();
        if (OpenGl()) {
            scene_ = std::make_unique<wps::Scene>();
            wps::Platform platform = wps::OhosPlatform();
            platform.image = DecodeImage;
            loaded = scene_->Load(path_, std::move(platform));
            report = scene_->Report();
        } else { report = "{\"issues\":[\"gpu\"]}"; }
        OH_LOG_INFO(LOG_APP, "loaded=%{public}d ms=%{public}d %{public}s", loaded ? 1 : 0,
            static_cast<int>(std::chrono::duration<double, std::milli>(Clock::now() - began).count()), report.c_str());
        for (;;) {
            std::function<void(bool)> job;
            {
                std::unique_lock<std::mutex> lock(mutex_);
                const bool live = shown_ != EGL_NO_SURFACE && (playing_ || dirty_);
                const auto awake = [this]() { return stop_ || !jobs_.empty(); };
                if (!live) { wake_.wait(lock, awake); }
                // 逐帧转换期间不重画窗口：两边时间不同，会让脚本和粒子每帧都从头补算。
                else if (!playing_ && Clock::now() - framed_ < std::chrono::milliseconds(1500)) { if (!wake_.wait_for(lock, std::chrono::milliseconds(1500), awake)) { continue; } }
                if (stop_) { break; }
                if (!jobs_.empty()) { job = std::move(jobs_.front()); jobs_.pop_front(); }
            }
            if (job) { job(true); continue; }
            Present();
        }
        std::deque<std::function<void(bool)>> left;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            left.swap(jobs_);
        }
        for (auto& job : left) { job(false); }
        if (context_ != EGL_NO_CONTEXT) {
            Hide();
            eglMakeCurrent(display_, idle_, idle_, context_);
            ReleaseFrame();
            scene_.reset();
            eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
            eglDestroySurface(display_, idle_);
            eglDestroyContext(display_, context_);
        }
        // 不调用 eglTerminate：玻璃控件和补帧共用同一个显示连接。
        eglReleaseThread();
    }

    void Present() {
        const auto now = Clock::now();
        // 切后台再回来时不快进。
        if (playing_) { clock_ += std::min(0.1, std::chrono::duration<double>(now - last_).count()); }
        last_ = now;
        dirty_ = false;
        for (int i = 0; i < 2; i++) { at_[i] += (aim_[i] - at_[i]) * 0.12F; }
        if (!playing_ && std::abs(aim_[0] - at_[0]) + std::abs(aim_[1] - at_[1]) > 0.002F) { dirty_ = true; }
        scene_->Pointer(at_[0], at_[1], down_);
        if (!eglMakeCurrent(display_, shown_, shown_, context_)) { Hide(); return; }
        eglSwapInterval(display_, 1);
        scene_->Draw(clock_, 0, width_, height_, cover_, true);
        if (!eglSwapBuffers(display_, shown_)) { Hide(); return; }
        const auto spent = Clock::now() - now;
        // 预览以 60 帧为上限，高刷屏上不多耗电。
        if (spent < std::chrono::milliseconds(15)) { std::this_thread::sleep_for(std::chrono::milliseconds(16) - spent); }
    }

    std::string path_;
    std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<std::function<void(bool)>> jobs_;
    bool stop_ = false;
    std::unique_ptr<wps::Scene> scene_;
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLConfig config_ = nullptr;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface idle_ = EGL_NO_SURFACE;
    EGLSurface shown_ = EGL_NO_SURFACE;
    OHNativeWindow* window_ = nullptr;
    int width_ = 0, height_ = 0;
    bool cover_ = true, playing_ = true, dirty_ = true;
    double clock_ = 0;
    bool down_ = false;
    float aim_[2] = { 0.5F, 0.5F }, at_[2] = { 0.5F, 0.5F };
    Clock::time_point last_ = Clock::now();
    /** 上一次离屏出帧的时间。 */
    Clock::time_point framed_ = Clock::now() - std::chrono::hours(1);
    GLuint frame_ = 0, frameTexture_ = 0;
    int frameWidth_ = 0, frameHeight_ = 0;
    std::thread thread_;
};

std::map<uint32_t, std::shared_ptr<Session>> g_sessions;
uint32_t g_last = 0;

/** 跨线程完成 Promise。 */
struct Reply {
    napi_deferred deferred = nullptr;
    napi_threadsafe_function call = nullptr;
    bool ok = false;
    uint32_t id = 0;
    std::string text;
    wps::Bytes pixels;
    bool frame = false;
};

void Settle(napi_env env, napi_value /*callback*/, void* /*context*/, void* data) {
    std::unique_ptr<Reply> r(static_cast<Reply*>(data));
    if (env == nullptr) { return; }
    napi_value value = nullptr;
    if (r->frame) {
        void* bytes = nullptr;
        if (r->ok && napi_create_arraybuffer(env, r->pixels.size(), &bytes, &value) == napi_ok) { std::copy(r->pixels.begin(), r->pixels.end(), static_cast<uint8_t*>(bytes)); }
        else { napi_get_null(env, &value); }
    } else {
        napi_value field = nullptr;
        napi_create_object(env, &value);
        napi_create_uint32(env, r->id, &field);
        napi_set_named_property(env, value, "id", field);
        napi_get_boolean(env, r->ok, &field);
        napi_set_named_property(env, value, "ok", field);
        napi_create_string_utf8(env, r->text.c_str(), r->text.size(), &field);
        napi_set_named_property(env, value, "report", field);
    }
    napi_resolve_deferred(env, r->deferred, value);
}

napi_value Promise(napi_env env, std::unique_ptr<Reply>& reply) {
    napi_value promise = nullptr;
    napi_value name = nullptr;
    napi_create_promise(env, &reply->deferred, &promise);
    napi_create_string_utf8(env, "wpscene", NAPI_AUTO_LENGTH, &name);
    napi_create_threadsafe_function(env, nullptr, nullptr, name, 0, 1, nullptr, nullptr, nullptr, Settle, &reply->call);
    return promise;
}

void Finish(Reply* reply) {
    const napi_threadsafe_function call = reply->call;
    napi_call_threadsafe_function(call, reply, napi_tsfn_blocking);
    napi_release_threadsafe_function(call, napi_tsfn_release);
}

double Number(napi_env env, napi_value v) {
    double n = 0;
    return napi_get_value_double(env, v, &n) == napi_ok && std::isfinite(n) ? n : 0;
}

bool Flag(napi_env env, napi_value v) {
    bool b = false;
    return napi_get_value_bool(env, v, &b) == napi_ok && b;
}

std::string Text(napi_env env, napi_value v) {
    size_t n = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &n) != napi_ok || n > 8192) { return ""; }
    std::string s(n, '\0');
    napi_get_value_string_utf8(env, v, s.data(), n + 1, &n);
    return s;
}

template <size_t N>
std::array<napi_value, N> Arguments(napi_env env, napi_callback_info info) {
    std::array<napi_value, N> out{};
    size_t n = N;
    napi_get_cb_info(env, info, &n, out.data(), nullptr, nullptr);
    return out;
}

std::shared_ptr<Session> Find(napi_env env, napi_value id) {
    const auto found = g_sessions.find(static_cast<uint32_t>(Number(env, id)));
    return found == g_sessions.end() ? nullptr : found->second;
}

napi_value SceneOpen(napi_env env, napi_callback_info info) {
    const auto a = Arguments<1>(env, info);
    auto session = std::make_shared<Session>(Text(env, a[0]));
    const uint32_t id = ++g_last;
    g_sessions[id] = session;
    auto reply = std::make_unique<Reply>();
    const napi_value promise = Promise(env, reply);
    Reply* r = reply.release();
    Session* s = session.get();
    session->Post([r, s, id](bool alive) {
        r->id = id;
        r->ok = alive && s->loaded;
        r->text = alive ? s->report : "{}";
        Finish(r);
    });
    return promise;
}

napi_value SceneFrame(napi_env env, napi_callback_info info) {
    const auto a = Arguments<6>(env, info);
    const auto session = Find(env, a[0]);
    auto reply = std::make_unique<Reply>();
    reply->frame = true;
    const napi_value promise = Promise(env, reply);
    Reply* r = reply.release();
    if (!session) { Finish(r); return promise; }
    Session* s = session.get();
    const double seconds = Number(env, a[1]);
    const int w = static_cast<int>(Number(env, a[2])), h = static_cast<int>(Number(env, a[3]));
    const bool cover = Flag(env, a[4]), nv12 = Flag(env, a[5]);
    session->Post([r, s, seconds, w, h, cover, nv12](bool alive) {
        r->ok = alive && s->Frame(seconds, w, h, cover, nv12, r->pixels);
        Finish(r);
    });
    return promise;
}

napi_value SceneShow(napi_env env, napi_callback_info info) {
    const auto a = Arguments<5>(env, info);
    if (const auto session = Find(env, a[0])) {
        Session* s = session.get();
        const uint64_t surface = std::strtoull(Text(env, a[1]).c_str(), nullptr, 10);
        const int w = static_cast<int>(Number(env, a[2])), h = static_cast<int>(Number(env, a[3]));
        const bool cover = Flag(env, a[4]);
        session->Post([s, surface, w, h, cover](bool alive) { if (alive && surface != 0 && w > 1 && h > 1 && w <= 8192 && h <= 8192) { s->Show(surface, w, h, cover); } });
    }
    return nullptr;
}

napi_value SceneHide(napi_env env, napi_callback_info info) {
    const auto a = Arguments<1>(env, info);
    if (const auto session = Find(env, a[0])) {
        // Surface 即将销毁，必须等渲染线程停止使用它。
        auto done = std::make_shared<std::pair<std::mutex, std::condition_variable>>();
        auto finished = std::make_shared<bool>(false);
        Session* s = session.get();
        session->Post([s, done, finished](bool alive) {
            if (alive) { s->Hide(); }
            std::lock_guard<std::mutex> lock(done->first);
            *finished = true;
            done->second.notify_all();
        });
        std::unique_lock<std::mutex> lock(done->first);
        done->second.wait_for(lock, std::chrono::milliseconds(500), [&]() { return *finished; });
    }
    return nullptr;
}

napi_value ScenePlay(napi_env env, napi_callback_info info) {
    const auto a = Arguments<2>(env, info);
    if (const auto session = Find(env, a[0])) {
        Session* s = session.get();
        const bool on = Flag(env, a[1]);
        session->Post([s, on](bool alive) { if (alive) { s->Play(on); } });
    }
    return nullptr;
}

napi_value SceneSeek(napi_env env, napi_callback_info info) {
    const auto a = Arguments<2>(env, info);
    if (const auto session = Find(env, a[0])) {
        Session* s = session.get();
        const double at = Number(env, a[1]);
        session->Post([s, at](bool alive) { if (alive) { s->Seek(at); } });
    }
    return nullptr;
}

napi_value ScenePointer(napi_env env, napi_callback_info info) {
    const auto a = Arguments<4>(env, info);
    if (const auto session = Find(env, a[0])) {
        Session* s = session.get();
        const bool down = Flag(env, a[3]);
        const float x = static_cast<float>(Number(env, a[1])), y = static_cast<float>(Number(env, a[2]));
        session->Post([s, x, y, down](bool alive) { if (alive) { s->Touch(x, y, down); } });
    }
    return nullptr;
}

/** 场景声音清单（JSON），或把第 index 个声音写到 path。 */
napi_value SceneSound(napi_env env, napi_callback_info info) {
    const auto a = Arguments<3>(env, info);
    const auto session = Find(env, a[0]);
    auto reply = std::make_unique<Reply>();
    const napi_value promise = Promise(env, reply);
    Reply* r = reply.release();
    if (!session) { Finish(r); return promise; }
    Session* s = session.get();
    const double index = Number(env, a[1]);
    const std::string path = Text(env, a[2]);
    session->Post([r, s, index, path](bool alive) {
        if (alive && index < 0) { r->text = s->Sounds(); r->ok = true; }
        else { r->ok = alive && s->SaveSound(static_cast<size_t>(index), path); }
        Finish(r);
    });
    return promise;
}

napi_value PackFrame(napi_env env, napi_callback_info info) {
    const auto a = Arguments<5>(env, info);
    void* bytes = nullptr;
    size_t size = 0;
    const int w = static_cast<int>(Number(env, a[1])), h = static_cast<int>(Number(env, a[2])), stride = static_cast<int>(Number(env, a[3]));
    napi_value out = nullptr;
    void* target = nullptr;
    if (napi_get_arraybuffer_info(env, a[0], &bytes, &size) != napi_ok || w < 2 || h < 2 || w > 4096 || h > 4096 || w % 2 != 0 || h % 2 != 0 ||
        stride < w * 4 || stride > 65536 || size < static_cast<size_t>(stride) * static_cast<size_t>(h - 1) + static_cast<size_t>(w) * 4 ||
        napi_create_arraybuffer(env, static_cast<size_t>(w) * static_cast<size_t>(h) * 3 / 2, &target, &out) != napi_ok) {
        napi_get_null(env, &out);
        return out;
    }
    const bool bgra = Flag(env, a[4]);
    PackNv12(static_cast<const uint8_t*>(bytes), static_cast<size_t>(stride), w, h, bgra ? 2 : 0, bgra ? 0 : 2, static_cast<uint8_t*>(target));
    return out;
}

napi_value SceneClose(napi_env env, napi_callback_info info) {
    const auto a = Arguments<1>(env, info);
    const auto found = g_sessions.find(static_cast<uint32_t>(Number(env, a[0])));
    if (found != g_sessions.end()) {
        // 析构会等渲染线程收尾，放到别的线程做，不卡界面。
        std::shared_ptr<Session> last = std::move(found->second);
        g_sessions.erase(found);
        std::thread([last = std::move(last)]() mutable { last.reset(); }).detach();
    }
    return nullptr;
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor methods[] = {
        { "sceneOpen", nullptr, SceneOpen, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sceneFrame", nullptr, SceneFrame, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sceneShow", nullptr, SceneShow, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sceneHide", nullptr, SceneHide, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "scenePlay", nullptr, ScenePlay, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sceneSeek", nullptr, SceneSeek, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "scenePointer", nullptr, ScenePointer, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sceneSound", nullptr, SceneSound, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "packFrame", nullptr, PackFrame, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sceneClose", nullptr, SceneClose, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods);
    return exports;
}

napi_module g_module = { 1, 0, nullptr, Init, "wpscene", nullptr, { nullptr } };
}  // namespace

extern "C" __attribute__((constructor)) void RegisterSceneModule(void) { napi_module_register(&g_module); }
