#include "mist.h"

#include "mist_shaders.h"

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <hilog/log.h>
#include <native_vsync/native_vsync.h>
#include <native_window/external_window.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <utility>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3201
#define LOG_TAG "WPE_Mist"

namespace Mist {
namespace {

using Clock = std::chrono::steady_clock;

/** 由清到糊的级数；每一级的模糊半径约为上一级的两倍。 */
constexpr int kLevels = 7;
/** 糊的画面本来就没有细节，统一放在长边为此的画布上。 */
constexpr int kSoftEdge = 800;
/** 盖满后雾仍缓慢流动；超过这个时间还没有通知就自行散去，避免永远挡住页面。 */
constexpr float kLongestWaitMs = 2500.0F;
/** 散到这个程度时每一处都已不透明，可以换页；雾继续散开，不停顿。 */
constexpr float kCovered = 0.86F;
/** 时间最慢放慢到 1/50，供逐帧检查。 */
constexpr float kSlowest = 0.02F;

GLuint Compile(GLenum type, const char* source) {
    const GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok != 0) { return shader; }
    char text[512] = { 0 };
    glGetShaderInfoLog(shader, sizeof(text) - 1, nullptr, text);
    OH_LOG_ERROR(LOG_APP, "[MIST] compile failed: %{public}s", text);
    glDeleteShader(shader);
    return 0;
}

GLuint Link(const char* fragment) {
    const GLuint vs = Compile(GL_VERTEX_SHADER, kVertex);
    const GLuint fs = Compile(GL_FRAGMENT_SHADER, fragment);
    GLuint id = 0;
    if (vs != 0 && fs != 0) {
        id = glCreateProgram();
        glAttachShader(id, vs);
        glAttachShader(id, fs);
        glBindAttribLocation(id, 0, "aPos");
        glLinkProgram(id);
        GLint ok = 0;
        glGetProgramiv(id, GL_LINK_STATUS, &ok);
        if (ok == 0) {
            OH_LOG_ERROR(LOG_APP, "[MIST] link failed");
            glDeleteProgram(id);
            id = 0;
        }
    }
    if (vs != 0) { glDeleteShader(vs); }
    if (fs != 0) { glDeleteShader(fs); }
    return id;
}

class Stage {
public:
    static Stage& The() {
        static Stage* const stage = new Stage();
        return *stage;
    }

    void Attach(uint64_t surfaceId, int width, int height) {
        Post([&] { wanted_ = surfaceId; width_ = width; height_ = height; change_ = true; });
    }

    /** 等线程放手后才返回，surface 随后会被系统回收。 */
    void Detach() {
        std::unique_lock<std::mutex> lock(mutex_);
        if (!running_) { return; }
        wanted_ = 0;
        change_ = true;
        wake_.notify_all();
        gone_.wait_for(lock, std::chrono::milliseconds(500), [this] { return !change_; });
    }

    void Gather(Picture page, std::vector<float> params) {
        Post([&] { page_ = std::move(page); params_ = std::move(params); start_ = true; reveal_ = false; stop_ = false; });
        phase_ = Phase::GATHERING;
    }
    void Reveal() { Post([&] { reveal_ = true; }); }
    void Stop() { Post([&] { stop_ = true; }); }
    Phase Now() const { return phase_; }
    Stats Last() {
        std::lock_guard<std::mutex> lock(mutex_);
        return stats_;
    }

private:
    template <typename Change> void Post(Change change) {
        std::lock_guard<std::mutex> lock(mutex_);
        change();
        if (!running_) {
            running_ = true;
            std::thread([this] { Run(); }).detach();
        }
        wake_.notify_all();
    }

    static void OnBeat(long long /*timestamp*/, void* data) {
        auto* const stage = static_cast<Stage*>(data);
        {
            std::lock_guard<std::mutex> lock(stage->mutex_);
            stage->beats_++;
        }
        stage->wake_.notify_all();
    }

    void Run() {
        const char name[] = "wpe_mist";
        OH_NativeVSync* const vsync = OH_NativeVSync_Create(name, sizeof(name) - 1);
        std::unique_lock<std::mutex> lock(mutex_);
        for (;;) {
            wake_.wait(lock, [this] { return change_ || start_ || stop_; });
            if (change_) {
                const uint64_t id = wanted_;
                lock.unlock();
                CloseSurface();
                if (id != 0) { OpenSurface(id); }
                lock.lock();
                if (wanted_ == id) { change_ = false; }
                gone_.notify_all();
                continue;
            }
            stop_ = false;
            if (!start_) { continue; }
            start_ = false;
            const Picture page = std::move(page_);
            const std::vector<float> params = std::move(params_);
            lock.unlock();
            const bool ready = surface_ != EGL_NO_SURFACE && Upload(page);
            lock.lock();
            if (ready) { Play(lock, params, vsync); }
            if (!start_) { phase_ = Phase::IDLE; }
        }
    }

    /** 播放一次切换；进入和退出时都持有锁。 */
    void Play(std::unique_lock<std::mutex>& lock, const std::vector<float>& p, OH_NativeVSync* vsync) {
        const float scale = std::clamp(p[Param::SCALE], kSlowest, 1.0F);
        float time = 0;
        float reveal = -1;
        float covered = 0;
        Stats stats;
        float sum = 0;
        Clock::time_point last = Clock::now();
        while (!start_ && !stop_ && !change_) {
            const Clock::time_point now = Clock::now();
            const float wall = std::chrono::duration<float, std::milli>(now - last).count();
            last = now;
            if (stats.frames > 0) {
                sum += wall;
                stats.longest = std::max(stats.longest, wall);
            }
            // 掉帧时宁可慢一点也不跳：单帧最多推进 34 毫秒。
            const float step = stats.frames == 0 ? 0.0F : std::min(wall, 34.0F) * scale;
            time += step;
            const float gather = std::clamp(time / std::max(p[Param::GATHER_MS], 1.0F), 0.0F, 1.0F);
            if (reveal < 0 && gather >= kCovered) {
                covered += step;
                if (phase_ == Phase::GATHERING) { phase_ = Phase::COVERED; }
                if (reveal_ || covered > kLongestWaitMs) {
                    reveal = 0;
                    phase_ = Phase::REVEALING;
                }
            } else if (reveal >= 0) {
                reveal += step / std::max(p[Param::REVEAL_MS], 1.0F);
            }
            lock.unlock();
            const bool over = reveal >= 1;
            const bool drawn = over ? Clear() : Draw(p, gather, std::max(reveal, 0.0F), time / 1000.0F);
            stats.draw = std::max(stats.draw, std::chrono::duration<float, std::milli>(Clock::now() - now).count());
            lock.lock();
            stats.frames++;
            stats.average = sum / static_cast<float>(std::max(1, stats.frames - 1));
            stats_ = stats;
            if (over || !drawn) { return; }
            const uint64_t beat = beats_;
            if (vsync == nullptr || OH_NativeVSync_RequestFrame(vsync, OnBeat, this) != 0) {
                wake_.wait_for(lock, std::chrono::milliseconds(8));
            } else {
                wake_.wait_for(lock, std::chrono::milliseconds(50), [this, beat] { return beats_ != beat || start_ || stop_ || change_; });
            }
        }
        stop_ = false;
        if (!start_) {
            lock.unlock();
            Clear();
            lock.lock();
        }
    }

    bool OpenContext() {
        if (context_ != EGL_NO_CONTEXT) { return true; }
        display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (display_ == EGL_NO_DISPLAY || eglInitialize(display_, nullptr, nullptr) == EGL_FALSE) { return false; }
        const EGLint wanted[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE };
        EGLint count = 0;
        if (eglChooseConfig(display_, wanted, &config_, 1, &count) == EGL_FALSE || count < 1) { return false; }
        const EGLint three[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
        context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, three);
        return context_ != EGL_NO_CONTEXT;
    }

    void OpenSurface(uint64_t id) {
        if (!OpenContext() || OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &window_) != 0 || window_ == nullptr) {
            OH_LOG_WARN(LOG_APP, "[MIST] no window");
            window_ = nullptr;
            return;
        }
        OH_NativeWindow_NativeWindowHandleOpt(window_, SET_BUFFER_GEOMETRY, width_, height_);
        surface_ = eglCreateWindowSurface(display_, config_, reinterpret_cast<EGLNativeWindowType>(window_), nullptr);
        if (surface_ == EGL_NO_SURFACE || eglMakeCurrent(display_, surface_, surface_, context_) == EGL_FALSE) {
            OH_LOG_WARN(LOG_APP, "[MIST] no surface 0x%{public}x", eglGetError());
            return;
        }
        eglSwapInterval(display_, 0);
        if (mist_ == 0) {
            // 上下文在本线程一直保留，着色器只编译一次，发生在第一次切换之前。
            shrink_ = Link(kShrink);
            grow_ = Link(kGrow);
            mist_ = Link(kMist);
            const float corners[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
            glGenBuffers(1, &quad_);
            glBindBuffer(GL_ARRAY_BUFFER, quad_);
            glBufferData(GL_ARRAY_BUFFER, sizeof(corners), corners, GL_STATIC_DRAW);
            glGenFramebuffers(1, &frame_);
        }
        Clear();
    }

    static void Smooth(GLenum kind) {
        glTexParameteri(kind, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(kind, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(kind, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(kind, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    }

    struct Layer {
        GLuint id = 0;
        int width = 0;
        int height = 0;
    };

    static Layer Make(int width, int height) {
        Layer layer{ 0, std::max(1, width), std::max(1, height) };
        glGenTextures(1, &layer.id);
        glBindTexture(GL_TEXTURE_2D, layer.id);
        // sRGB 纹理：取样时转为线性光，写入时自动转回，混色不会发灰。
        glTexStorage2D(GL_TEXTURE_2D, 1, GL_SRGB8_ALPHA8, layer.width, layer.height);
        Smooth(GL_TEXTURE_2D);
        return layer;
    }

    /** 用 program 把 from 画进当前帧缓冲。 */
    void Filter(GLuint program, const Layer& from, int width, int height) const {
        glViewport(0, 0, width, height);
        glUseProgram(program);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, from.id);
        glUniform1i(glGetUniformLocation(program, "uFrom"), 0);
        glUniform2f(glGetUniformLocation(program, "uTexel"), 1.0F / static_cast<float>(from.width), 1.0F / static_cast<float>(from.height));
        Quad();
    }

    void Into(const Layer& layer) const {
        glBindFramebuffer(GL_FRAMEBUFFER, frame_);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, layer.id, 0);
    }

    /** 逐级缩小，再把每一级平滑放大到同一尺寸，存成一组。 */
    void Soften(const Layer& page) {
        glDisable(GL_BLEND);
        std::vector<Layer> small;
        const Layer* from = &page;
        small.reserve(kLevels);
        for (int i = 0; i < kLevels; i++) {
            small.push_back(Make(from->width / 2, from->height / 2));
            Into(small.back());
            Filter(shrink_, *from, small.back().width, small.back().height);
            from = &small.back();
        }
        const float ratio = std::min(1.0F, static_cast<float>(kSoftEdge) / static_cast<float>(std::max(page.width, page.height)));
        const int width = std::max(1, static_cast<int>(static_cast<float>(page.width) * ratio));
        const int height = std::max(1, static_cast<int>(static_cast<float>(page.height) * ratio));
        glGenTextures(1, &soft_);
        glBindTexture(GL_TEXTURE_2D_ARRAY, soft_);
        glTexStorage3D(GL_TEXTURE_2D_ARRAY, 1, GL_SRGB8_ALPHA8, width, height, kLevels);
        Smooth(GL_TEXTURE_2D_ARRAY);
        for (int i = 0; i < kLevels; i++) {
            Layer now = small[static_cast<size_t>(i)];
            std::vector<Layer> steps;
            while (now.width * 2 < width) {
                steps.push_back(Make(now.width * 2, now.height * 2));
                Into(steps.back());
                Filter(grow_, now, steps.back().width, steps.back().height);
                now = steps.back();
            }
            glBindFramebuffer(GL_FRAMEBUFFER, frame_);
            glFramebufferTextureLayer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, soft_, 0, i);
            Filter(grow_, now, width, height);
            for (const Layer& step : steps) { glDeleteTextures(1, &step.id); }
        }
        for (const Layer& one : small) { glDeleteTextures(1, &one.id); }
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
    }

    void Drop() {
        if (picture_ != 0) { glDeleteTextures(1, &picture_); }
        if (soft_ != 0) { glDeleteTextures(1, &soft_); }
        picture_ = 0;
        soft_ = 0;
    }

    void CloseSurface() {
        if (display_ == EGL_NO_DISPLAY) { return; }
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface_ != EGL_NO_SURFACE) { eglDestroySurface(display_, surface_); }
        surface_ = EGL_NO_SURFACE;
        if (window_ != nullptr) { OH_NativeWindow_DestroyNativeWindow(window_); }
        window_ = nullptr;
    }

    bool Upload(const Picture& page) {
        if (mist_ == 0 || shrink_ == 0 || grow_ == 0 || page.width <= 0 || page.height <= 0) { return false; }
        Drop();
        const Layer layer = Make(page.width, page.height);
        picture_ = layer.id;
        glPixelStorei(GL_UNPACK_ROW_LENGTH, page.stride / 4);
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, page.width, page.height, GL_RGBA, GL_UNSIGNED_BYTE, page.pixels.data());
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
        if (page.bgra) {
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_BLUE);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_RED);
        }
        Soften(layer);
        return glGetError() == GL_NO_ERROR;
    }

    void Quad() const {
        glBindBuffer(GL_ARRAY_BUFFER, quad_);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    }

    bool Clear() {
        if (surface_ == EGL_NO_SURFACE) { return false; }
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, width_, height_);
        glClearColor(0, 0, 0, 0);
        glClear(GL_COLOR_BUFFER_BIT);
        // 画面只在切换期间占用显存。
        Drop();
        return eglSwapBuffers(display_, surface_) != EGL_FALSE;
    }

    bool Draw(const std::vector<float>& p, float gather, float reveal, float seconds) {
        const float aspect = p[Param::ASPECT];
        glDisable(GL_BLEND);
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, width_, height_);
        glUseProgram(mist_);
        const auto at = [this](const char* name) { return glGetUniformLocation(mist_, name); };
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D_ARRAY, soft_);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, picture_);
        glUniform1i(at("uPage"), 0);
        glUniform1i(at("uSoft"), 1);
        glUniform1f(at("uTop"), static_cast<float>(kLevels));
        glUniform2f(at("uFrom"), p[Param::FROM_X], p[Param::FROM_Y]);
        glUniform1f(at("uAspect"), aspect);
        const float dx = std::max(p[Param::FROM_X], 1.0F - p[Param::FROM_X]) * aspect;
        const float dy = std::max(p[Param::FROM_Y], 1.0F - p[Param::FROM_Y]);
        glUniform1f(at("uFar"), std::sqrt(dx * dx + dy * dy));
        glUniform1f(at("uGather"), gather);
        glUniform1f(at("uReveal"), reveal);
        // 每次切换的流动方式略有不同。
        glUniform1f(at("uTime"), seconds + p[Param::FROM_X] * 31.0F + p[Param::FROM_Y] * 17.0F);
        glUniform4f(at("uKeep"), p[Param::KEEP_L], p[Param::KEEP_T], p[Param::KEEP_R], p[Param::KEEP_B]);
        glUniform1f(at("uKeepRadius"), p[Param::KEEP_RADIUS]);
        Quad();
        return eglSwapBuffers(display_, surface_) != EGL_FALSE;
    }

    std::mutex mutex_;
    std::condition_variable wake_;
    std::condition_variable gone_;
    bool running_ = false;
    bool change_ = false;
    bool start_ = false;
    bool reveal_ = false;
    bool stop_ = false;
    uint64_t wanted_ = 0;
    uint64_t beats_ = 0;
    Picture page_;
    std::vector<float> params_;
    Stats stats_;
    std::atomic<Phase> phase_{ Phase::IDLE };

    int width_ = 0;
    int height_ = 0;
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLConfig config_ = nullptr;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    OHNativeWindow* window_ = nullptr;
    GLuint shrink_ = 0;
    GLuint grow_ = 0;
    GLuint mist_ = 0;
    GLuint frame_ = 0;
    GLuint soft_ = 0;
    GLuint quad_ = 0;
    GLuint picture_ = 0;
};

}  // namespace

void Attach(uint64_t surfaceId, int width, int height) { Stage::The().Attach(surfaceId, width, height); }
void Detach() { Stage::The().Detach(); }
void Gather(Picture page, std::vector<float> params) { Stage::The().Gather(std::move(page), std::move(params)); }
void Reveal() { Stage::The().Reveal(); }
void Stop() { Stage::The().Stop(); }
Phase Now() { return Stage::The().Now(); }
Stats Last() { return Stage::The().Last(); }

}  // namespace Mist
