#include "ohos_platform.h"

#include <ark_runtime/jsvm.h>
#include <multimedia/image_framework/image/pixelmap_native.h>
#include <multimedia/player_framework/avimage_generator.h>
#include <native_drawing/drawing_bitmap.h>
#include <native_drawing/drawing_brush.h>
#include <native_drawing/drawing_canvas.h>
#include <native_drawing/drawing_color.h>
#include <native_drawing/drawing_font.h>
#include <native_drawing/drawing_font_mgr.h>
#include <native_drawing/drawing_memory_stream.h>
#include <native_drawing/drawing_text_blob.h>
#include <native_drawing/drawing_typeface.h>
#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdlib>
#include <mutex>
#include <thread>

namespace wps {
namespace {
/** 每个场景一个虚拟机，和渲染线程同生共死；没有注入任何本地函数。 */
class Script : public ScriptEngine {
public:
    Script() {
        static std::once_flag once;
        std::call_once(once, []() { JSVM_InitOptions options{}; OH_JSVM_Init(&options); });
        JSVM_CreateVMOptions limits{};
        limits.maxOldGenerationSize = 64 * 1024 * 1024;
        limits.maxYoungGenerationSize = 16 * 1024 * 1024;
        ok_ = OH_JSVM_CreateVM(&limits, &vm_) == JSVM_OK && OH_JSVM_OpenVMScope(vm_, &vmScope_) == JSVM_OK &&
            OH_JSVM_CreateEnv(vm_, 0, nullptr, &env_) == JSVM_OK && OH_JSVM_OpenEnvScope(env_, &envScope_) == JSVM_OK;
    }
    ~Script() override {
        if (envScope_ != nullptr) { OH_JSVM_CloseEnvScope(env_, envScope_); }
        if (env_ != nullptr) { OH_JSVM_DestroyEnv(env_); }
        if (vmScope_ != nullptr) { OH_JSVM_CloseVMScope(vm_, vmScope_); }
        if (vm_ != nullptr) { OH_JSVM_DestroyVM(vm_); }
    }
    bool Run(const std::string& source, std::string& out) override {
        if (!ok_) { return false; }
        JSVM_HandleScope scope = nullptr;
        OH_JSVM_OpenHandleScope(env_, &scope);
        JSVM_Value text = nullptr, value = nullptr;
        JSVM_Script script = nullptr;
        bool cached = false;
        bool done = OH_JSVM_CreateStringUtf8(env_, source.data(), source.size(), &text) == JSVM_OK &&
            OH_JSVM_CompileScript(env_, text, nullptr, 0, false, &cached, &script) == JSVM_OK && OH_JSVM_RunScript(env_, script, &value) == JSVM_OK;
        if (!done) { bool thrown = false; if (OH_JSVM_IsExceptionPending(env_, &thrown) == JSVM_OK && thrown) { OH_JSVM_GetAndClearLastException(env_, &value); } }
        JSVM_Value string = nullptr;
        size_t size = 0;
        if (value != nullptr && OH_JSVM_CoerceToString(env_, value, &string) == JSVM_OK && OH_JSVM_GetValueStringUtf8(env_, string, nullptr, 0, &size) == JSVM_OK) {
            out.resize(size + 1);
            OH_JSVM_GetValueStringUtf8(env_, string, out.data(), size + 1, &size);
            out.resize(size);
        } else { done = false; }
        OH_JSVM_CloseHandleScope(env_, scope);
        return done;
    }
private:
    bool ok_ = false;
    JSVM_VM vm_ = nullptr;
    JSVM_VMScope vmScope_ = nullptr;
    JSVM_Env env_ = nullptr;
    JSVM_EnvScope envScope_ = nullptr;
};

/** 取帧由系统媒体服务完成，它读不到本进程的匿名内存，所以写成缓存目录里的临时文件；打开后立即删除名字，进程退出即回收。 */
int TemporaryFile(const Bytes& data) {
    char name[] = "/data/storage/el2/base/cache/wps-film-XXXXXX";
    const int fd = mkstemp(name);
    if (fd < 0) { return -1; }
    unlink(name);
    size_t at = 0;
    while (at < data.size()) {
        const ssize_t n = write(fd, data.data() + at, data.size() - at);
        if (n <= 0) { close(fd); return -1; }
        at += static_cast<size_t>(n);
    }
    lseek(fd, 0, SEEK_SET);
    return fd;
}

/** 从 moov/mvhd 读时长；读不到时按 10 秒循环。 */
double Mp4Seconds(const Bytes& d) {
    static const uint8_t tag[4] = { 'm', 'v', 'h', 'd' };
    const auto hit = std::search(d.begin(), d.end(), std::begin(tag), std::end(tag));
    const size_t at = static_cast<size_t>(hit - d.begin()) + 4;
    const auto u32 = [&](size_t i) { return i + 4 <= d.size() ? (static_cast<uint32_t>(d[i]) << 24) | (static_cast<uint32_t>(d[i + 1]) << 16) | (static_cast<uint32_t>(d[i + 2]) << 8) | d[i + 3] : 0U; };
    if (hit == d.end() || at + 32 > d.size()) { return 10; }
    const bool wide = d[at] == 1;
    const double scale = u32(at + (wide ? 20 : 12)), length = wide ? u32(at + 24) * 4294967296.0 + u32(at + 28) : u32(at + 16);
    const double seconds = scale > 0 ? length / scale : 0;
    return seconds > 0.04 && seconds < 36000 ? seconds : 10;
}

/**
 * 视频贴图取帧。系统按时间点解码一帧要几十毫秒，全部放在每个视频自己的线程里：
 * 导出时等到准确的那一帧，并趁渲染其他图层时提前取下一帧；实时预览不等待，画面先沿用上一帧。
 */
class Film : public VideoFrames {
public:
    explicit Film(const Bytes& data) : seconds_(Mp4Seconds(data)), fd_(TemporaryFile(data)) {
        generator_ = fd_ >= 0 ? OH_AVImageGenerator_Create() : nullptr;
        ready_ = generator_ != nullptr && OH_AVImageGenerator_SetFDSource(generator_, fd_, 0, static_cast<int64_t>(data.size())) == AV_ERR_OK;
    }
    ~Film() override {
        {
            std::lock_guard<std::mutex> hold(lock_);
            stop_ = true;
        }
        wake_.notify_all();
        if (worker_.joinable()) { worker_.join(); }
        if (generator_ != nullptr) { OH_AVImageGenerator_Release(generator_); }
        if (fd_ >= 0) { close(fd_); }
    }
    bool Ready() const { return ready_; }
    double Seconds() const override { return seconds_; }
    bool At(double seconds, bool wait, Bytes& rgba, int& width, int& height) override {
        const auto frame = static_cast<long long>(std::llround(seconds * 30));
        std::unique_lock<std::mutex> hold(lock_);
        if (!worker_.joinable()) { worker_ = std::thread([this]() { Work(); }); }
        if (!wait) {
            Ask(frame);
            if (doneFrame_ < 0) { return false; }
        } else {
            if (doneFrame_ != frame && workFrame_ != frame) { Ask(frame); }
            finished_.wait(hold, [&]() {
                if (doneFrame_ == frame || failFrame_ == frame) { return true; }
                if (wantFrame_ < 0 && workFrame_ < 0) { Ask(frame); }
                return false;
            });
            if (doneFrame_ != frame) { return false; }
        }
        const bool ok = !picture_.empty();
        rgba.swap(picture_);
        picture_.clear();
        width = width_;
        height = height_;
        doneFrame_ = -1;
        if (wait) {
            const long long step = std::clamp<long long>(frame - lastFrame_, 1, 3);
            lastFrame_ = frame;
            Ask(static_cast<double>(frame + step) / 30 < seconds_ ? frame + step : 0);
        }
        return ok;
    }
private:
    /** 调用时必须持有 lock_；只保留最近一次请求。 */
    void Ask(long long frame) {
        wantFrame_ = frame;
        wake_.notify_one();
    }

    void Work() {
        for (;;) {
            long long frame = 0;
            {
                std::unique_lock<std::mutex> hold(lock_);
                wake_.wait(hold, [this]() { return stop_ || wantFrame_ >= 0; });
                if (stop_) { return; }
                frame = workFrame_ = wantFrame_;
                wantFrame_ = -1;
            }
            Bytes picture;
            int w = 0, h = 0;
            const bool ok = Fetch(static_cast<double>(frame) / 30, picture, w, h);
            {
                std::lock_guard<std::mutex> hold(lock_);
                workFrame_ = -1;
                if (ok) { picture_ = std::move(picture); width_ = w; height_ = h; doneFrame_ = frame; failFrame_ = -1; } else { failFrame_ = frame; }
            }
            finished_.notify_all();
        }
    }

    bool Fetch(double seconds, Bytes& rgba, int& width, int& height) {
        OH_PixelmapNative* map = nullptr;
        if (OH_AVImageGenerator_FetchFrameByTime(generator_, static_cast<int64_t>(seconds * 1e6), OH_AVIMAGE_GENERATOR_QUERY_CLOSEST, &map) != AV_ERR_OK || map == nullptr) { return false; }
        OH_Pixelmap_ImageInfo* info = nullptr;
        uint32_t w = 0, h = 0, stride = 0;
        int32_t format = 0;
        bool ok = OH_PixelmapImageInfo_Create(&info) == IMAGE_SUCCESS && OH_PixelmapNative_GetImageInfo(map, info) == IMAGE_SUCCESS;
        if (ok) {
            OH_PixelmapImageInfo_GetWidth(info, &w);
            OH_PixelmapImageInfo_GetHeight(info, &h);
            OH_PixelmapImageInfo_GetRowStride(info, &stride);
            OH_PixelmapImageInfo_GetPixelFormat(info, &format);
            ok = w > 0 && h > 0 && w <= 8192 && h <= 8192;
        }
        if (ok) {
            size_t size = static_cast<size_t>(std::max<uint32_t>(stride, w * 4)) * h;
            Bytes raw(size);
            ok = OH_PixelmapNative_ReadPixels(map, raw.data(), &size) == IMAGE_SUCCESS;
            raw.resize(std::min(size, raw.size()));
            if (format == PIXEL_FORMAT_NV12 || format == PIXEL_FORMAT_NV21) { ok = ok && Yuv(raw, w, h, format == PIXEL_FORMAT_NV21, rgba); }
            else if (format == PIXEL_FORMAT_RGBA_8888 || format == PIXEL_FORMAT_BGRA_8888) { ok = ok && Rgb(raw, w, h, format == PIXEL_FORMAT_BGRA_8888, rgba); }
            else { ok = false; }
            width = static_cast<int>(w);
            height = static_cast<int>(h);
        }
        if (info != nullptr) { OH_PixelmapImageInfo_Release(info); }
        OH_PixelmapNative_Release(map);
        return ok;
    }

    static bool Rgb(const Bytes& raw, uint32_t w, uint32_t h, bool swap, Bytes& rgba) {
        const size_t row = static_cast<size_t>(w) * 4, step = raw.size() / h;
        if (step < row) { return false; }
        rgba.resize(row * h);
        for (size_t y = 0; y < h; y++) { std::copy_n(raw.data() + y * step, row, rgba.data() + y * row); }
        for (size_t i = 0; i < rgba.size(); i += 4) { if (swap) { std::swap(rgba[i], rgba[i + 2]); } rgba[i + 3] = 255; }
        return true;
    }

    /** 半平面 YUV 转 RGB：高度 720 以上按 BT.709，其余按 BT.601，均为有限范围。 */
    static bool Yuv(const Bytes& raw, uint32_t w, uint32_t h, bool swap, Bytes& rgba) {
        // 读出的数据紧密排列，返回的字节数却按四通道计，不能用它反推行宽。
        const size_t step = (static_cast<size_t>(w) + 1) & ~static_cast<size_t>(1);
        if (raw.size() < step * (h + (h + 1) / 2)) { return false; }
        const bool hd = h >= 720;
        const int rv = hd ? 1836 : 1634, gu = hd ? 218 : 401, gv = hd ? 546 : 833, bu = hd ? 2163 : 2066;
        const auto clip = [](int v) { return static_cast<uint8_t>(std::clamp((v + 512) >> 10, 0, 255)); };
        rgba.resize(static_cast<size_t>(w) * h * 4);
        for (size_t y = 0; y < h; y++) {
            const uint8_t* light = raw.data() + y * step;
            const uint8_t* tone = raw.data() + (h + y / 2) * step;
            uint8_t* out = rgba.data() + y * w * 4;
            for (size_t x = 0; x < w; x++, out += 4) {
                const size_t c = std::min(x & ~static_cast<size_t>(1), step - 2);
                const int l = 1192 * (light[x] - 16), u = tone[c + (swap ? 1 : 0)] - 128, v = tone[c + (swap ? 0 : 1)] - 128;
                out[0] = clip(l + rv * v);
                out[1] = clip(l - gu * u - gv * v);
                out[2] = clip(l + bu * u);
                out[3] = 255;
            }
        }
        return true;
    }

    double seconds_;
    int fd_;
    OH_AVImageGenerator* generator_ = nullptr;
    bool ready_ = false;
    /** 保护以下请求与结果；取帧器只由工作线程使用。帧号按每秒 30 帧计，-1 表示没有。 */
    std::mutex lock_;
    std::condition_variable wake_, finished_;
    std::thread worker_;
    bool stop_ = false;
    long long wantFrame_ = -1, workFrame_ = -1, doneFrame_ = -1, failFrame_ = -1, lastFrame_ = -1;
    Bytes picture_;
    int width_ = 0, height_ = 0;
};

/** 字体缺字时逐字改用系统回退字体，中英文混排不会出现方框。 */
bool Letters(const TextRequest& r, Bytes& rgba, int& width, int& height) {
    OH_Drawing_Typeface* face = nullptr;
    if (r.font != nullptr) {
        // 数据交给流复制并接管。
        OH_Drawing_MemoryStream* stream = OH_Drawing_MemoryStreamCreate(r.font->data(), r.font->size(), true);
        face = stream != nullptr ? OH_Drawing_TypefaceCreateFromStream(stream, 0) : nullptr;
    }
    if (face == nullptr) { face = OH_Drawing_TypefaceCreateDefault(); }
    OH_Drawing_Font* font = OH_Drawing_FontCreate();
    OH_Drawing_FontSetTypeface(font, face);
    OH_Drawing_FontSetTextSize(font, r.pixels);
    OH_Drawing_FontMgr* manager = OH_Drawing_FontMgrCreate();
    OH_Drawing_Font_Metrics metrics{};
    OH_Drawing_FontGetMetrics(font, &metrics);
    const float up = -metrics.ascent, step = std::max(1.0F, metrics.descent - metrics.ascent + metrics.leading);

    struct Run { std::string text; OH_Drawing_Font* font; float width; };
    std::vector<std::vector<Run>> lines;
    std::vector<OH_Drawing_Font*> extra;
    std::vector<OH_Drawing_Typeface*> faces;
    float widest = 1;
    for (const std::string& line : r.lines) {
        std::vector<Run> runs;
        for (size_t i = 0; i < line.size();) {
            const auto c = static_cast<unsigned char>(line[i]);
            const size_t n = std::min<size_t>(line.size() - i, c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4);
            const std::string one = line.substr(i, n);
            i += n;
            OH_Drawing_Font* use = font;
            uint16_t glyph = 0;
            OH_Drawing_FontTextToGlyphs(font, one.data(), static_cast<uint32_t>(one.size()), TEXT_ENCODING_UTF8, &glyph, 1);
            if (glyph == 0 && one != " " && one != "\t") {
                int32_t code = n == 1 ? c : n == 2 ? c & 0x1F : n == 3 ? c & 0x0F : c & 0x07;
                for (size_t k = 1; k < n; k++) { code = (code << 6) | (static_cast<unsigned char>(one[k]) & 0x3F); }
                const OH_Drawing_FontStyleStruct style{ FONT_WEIGHT_400, FONT_WIDTH_NORMAL, FONT_STYLE_NORMAL };
                OH_Drawing_Typeface* other = OH_Drawing_FontMgrMatchFamilyStyleCharacter(manager, nullptr, style, nullptr, 0, code);
                if (other != nullptr) {
                    use = OH_Drawing_FontCreate();
                    OH_Drawing_FontSetTypeface(use, other);
                    OH_Drawing_FontSetTextSize(use, r.pixels);
                    extra.push_back(use);
                    faces.push_back(other);
                }
            }
            if (!runs.empty() && runs.back().font == use) { runs.back().text += one; } else { runs.push_back({ one, use, 0 }); }
        }
        float total = 0;
        for (Run& run : runs) { OH_Drawing_FontMeasureText(run.font, run.text.data(), run.text.size(), TEXT_ENCODING_UTF8, nullptr, &run.width); total += run.width; }
        widest = std::max(widest, total);
        lines.push_back(std::move(runs));
    }
    width = std::clamp(static_cast<int>(std::ceil(widest)) + 2, 1, 4096);
    height = std::clamp(static_cast<int>(std::ceil(step * static_cast<float>(lines.size()))) + 2, 1, 4096);
    OH_Drawing_Bitmap* bitmap = OH_Drawing_BitmapCreate();
    const OH_Drawing_BitmapFormat format{ COLOR_FORMAT_RGBA_8888, ALPHA_FORMAT_PREMUL };
    OH_Drawing_BitmapBuild(bitmap, static_cast<uint32_t>(width), static_cast<uint32_t>(height), &format);
    OH_Drawing_Canvas* canvas = OH_Drawing_CanvasCreate();
    OH_Drawing_CanvasBind(canvas, bitmap);
    OH_Drawing_CanvasClear(canvas, 0);
    OH_Drawing_Brush* brush = OH_Drawing_BrushCreate();
    OH_Drawing_BrushSetColor(brush, 0xFFFFFFFF);
    OH_Drawing_BrushSetAntiAlias(brush, true);
    OH_Drawing_CanvasAttachBrush(canvas, brush);
    for (size_t i = 0; i < lines.size(); i++) {
        float total = 0;
        for (const Run& run : lines[i]) { total += run.width; }
        float x = 1 + (r.align < 0 ? 0 : (static_cast<float>(width) - 2 - total) * (r.align > 0 ? 1.0F : 0.5F));
        for (const Run& run : lines[i]) {
            OH_Drawing_TextBlob* blob = OH_Drawing_TextBlobCreateFromText(run.text.data(), run.text.size(), run.font, TEXT_ENCODING_UTF8);
            if (blob != nullptr) { OH_Drawing_CanvasDrawTextBlob(canvas, blob, x, 1 + up + step * static_cast<float>(i)); OH_Drawing_TextBlobDestroy(blob); }
            x += run.width;
        }
    }
    const auto* p = static_cast<const uint8_t*>(OH_Drawing_BitmapGetPixels(bitmap));
    const bool ok = p != nullptr;
    if (ok) {
        rgba.assign(static_cast<size_t>(width) * static_cast<size_t>(height) * 4, 255);
        for (size_t i = 3; i < rgba.size(); i += 4) { rgba[i] = p[i]; }
    }
    OH_Drawing_CanvasDetachBrush(canvas);
    OH_Drawing_BrushDestroy(brush);
    OH_Drawing_CanvasDestroy(canvas);
    OH_Drawing_BitmapDestroy(bitmap);
    for (OH_Drawing_Font* f : extra) { OH_Drawing_FontDestroy(f); }
    for (OH_Drawing_Typeface* t : faces) { OH_Drawing_TypefaceDestroy(t); }
    OH_Drawing_FontMgrDestroy(manager);
    OH_Drawing_FontDestroy(font);
    OH_Drawing_TypefaceDestroy(face);
    return ok;
}
}  // namespace

Platform OhosPlatform() {
    Platform p;
    p.epoch = static_cast<double>(std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count());
    p.script = []() -> std::unique_ptr<ScriptEngine> { return std::make_unique<Script>(); };
    p.text = Letters;
    p.video = [](const Bytes& file) -> std::unique_ptr<VideoFrames> {
        auto film = std::make_unique<Film>(file);
        if (!film->Ready()) { return nullptr; }
        return film;
    };
    return p;
}
}  // namespace wps
