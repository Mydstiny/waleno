#include "scene.h"

#include <GLES3/gl3.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <map>
#include <random>
#include <set>

#include "json.h"
#include "script_runtime.h"
#include "shader.h"

#ifndef GL_RGBA16F
#define GL_RGBA16F 0x881A
#endif

namespace wps {
namespace {
/** 开发机上设置 WPS_DEBUG 时输出细节；设备上不输出。 */
void Debug(const std::string& what) {
#ifndef __OHOS__
    static const bool on = std::getenv("WPS_DEBUG") != nullptr;
    if (on) { std::fprintf(stderr, "%s\n", what.c_str()); }
#else
    (void)what;
#endif
}

constexpr int kMaxLayers = 2000;
constexpr int kMaxTarget = 2560;
constexpr int kSlots = 8;
using Matrix = std::array<float, 16>;

Matrix Identity() { return { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 }; }

Matrix Multiply(const Matrix& a, const Matrix& b) {
    Matrix o{};
    for (int c = 0; c < 4; c++) {
        for (int r = 0; r < 4; r++) {
            for (int k = 0; k < 4; k++) { o[static_cast<size_t>(c * 4 + r)] += a[static_cast<size_t>(k * 4 + r)] * b[static_cast<size_t>(c * 4 + k)]; }
        }
    }
    return o;
}

Matrix Place(const float* origin, const float* angles, const float* scale) {
    const float cx = std::cos(angles[0]), sx = std::sin(angles[0]), cy = std::cos(angles[1]), sy = std::sin(angles[1]);
    const float cz = std::cos(angles[2]), sz = std::sin(angles[2]);
    return { cy * cz * scale[0], cy * sz * scale[0], -sy * scale[0], 0,
        (sx * sy * cz - cx * sz) * scale[1], (sx * sy * sz + cx * cz) * scale[1], sx * cy * scale[1], 0,
        (cx * sy * cz + sx * sz) * scale[2], (cx * sy * sz - sx * cz) * scale[2], cx * cy * scale[2], 0,
        origin[0], origin[1], origin[2], 1 };
}

/**
 * 模拟节奏的频谱。应用听不到其他应用的声音，音频条如果一直为 0，作品会缺掉主要动态；这里按时间给出固定结果，
 * 预览与导出一致。算法与网页运行时（WebWallpaperRuntime.ets 的 beat）相同。
 */
std::vector<float> Beat(double t, int bands, bool right) {
    std::vector<float> out(static_cast<size_t>(bands));
    const double kick = std::exp(-7 * std::fmod(t, 0.5)), snare = std::exp(-9 * std::fmod(t + 0.5, 1.0)), swell = 0.55 + 0.45 * std::sin(t * 0.7);
    for (int b = 0; b < bands; b++) {
        const double i = b * 63.0 / (bands - 1), f = i / 63;
        const double ripple = 0.5 + 0.5 * std::sin(i * 0.9 + t * (3 + f * 5)) * std::sin(i * 0.37 - t * 2.1);
        double level = kick * std::exp(-f * 9) * 0.8 + snare * std::exp(-std::pow((f - 0.35) * 5, 2)) * 0.35 + ripple * swell * (1 - f) * 0.28 +
            (std::fmod(t, 2.0) > 1.5 ? 0.06 * (1 - f) : 0);
        if (right) { level *= 0.88 + 0.12 * std::sin(i + t * 4); }
        out[static_cast<size_t>(b)] = static_cast<float>(std::clamp(level, 0.0, 1.0));
    }
    return out;
}

struct Texture {
    std::vector<GLuint> ids;
    int width = 1, height = 1, imageWidth = 1, imageHeight = 1;
    bool red = false;
    std::vector<SpriteFrame> frames;
    float duration = 0;
    /** 视频贴图：取帧器与当前已上传的帧号。 */
    std::unique_ptr<VideoFrames> film;
    long long filmFrame = -1;
};
using TexturePtr = std::shared_ptr<Texture>;

struct Target {
    GLuint texture = 0, framebuffer = 0;
    int width = 0, height = 0;
};

/** 可带关键帧的数值。 */
struct Track {
    struct Key { float frame, value; };
    std::vector<float> base;
    std::vector<std::vector<Key>> keys;
    float fps = 30, length = 0;
    int mode = 0;
    bool relative = false;

    std::vector<float> At(double seconds) const {
        std::vector<float> out = base;
        if (keys.empty() || length <= 0) { return out; }
        double frame = seconds * fps;
        if (mode == 0) { frame = std::fmod(frame, length); }
        else if (mode == 1) { frame = std::fmod(frame, length * 2.0); if (frame > length) { frame = length * 2.0 - frame; } }
        else { frame = std::min(frame, static_cast<double>(length)); }
        for (size_t c = 0; c < keys.size() && c < out.size(); c++) {
            const auto& k = keys[c];
            if (k.empty()) { continue; }
            float v = k.back().value;
            if (frame <= k.front().frame) { v = k.front().value; }
            else {
                for (size_t i = 1; i < k.size(); i++) {
                    if (frame > k[i].frame) { continue; }
                    float t = static_cast<float>((frame - k[i - 1].frame) / std::max(1e-4F, k[i].frame - k[i - 1].frame));
                    t = t * t * (3 - 2 * t);
                    v = k[i - 1].value + (k[i].value - k[i - 1].value) * t;
                    break;
                }
            }
            out[c] = relative ? out[c] + v : v;
        }
        return out;
    }
};

struct Program {
    GLuint id = 0;
    std::vector<ShaderUniform> uniforms;
    std::map<std::string, GLint> at;
    GLint At(const std::string& name) {
        const auto found = at.find(name);
        return found != at.end() ? found->second : (at[name] = glGetUniformLocation(id, name.c_str()));
    }
};
using ProgramPtr = std::shared_ptr<Program>;

struct Binding {
    enum class From { None, Texture, Previous, Scene, Named, Layer };
    From from = From::None;
    TexturePtr texture;
    std::string name;
};

struct Pass {
    ProgramPtr program;
    std::string blending = "normal";
    std::array<Binding, kSlots> bind;
    std::map<std::string, Track> values;
    std::string target;
    /** "copy" 命令：把 source 复制到 target。 */
    std::string copyFrom;
    /** 在特效里的材质序号（不含 copy 命令），与作者覆盖和脚本的 getMaterial 一致。 */
    int slot = -1;
};

struct Effect {
    std::vector<Pass> passes;
    struct Buffer { std::string name; float scale; };
    std::vector<Buffer> buffers;
    /** 作者列表里的序号；加载失败的特效会跳过，所以与数组下标不一定相同。 */
    int index = 0;
    std::string name;
    bool visible = true;
};

struct ParticleSystem;

struct Mesh {
    Pass pass;
    GLuint vertices = 0, indices = 0;
    GLsizei count = 0;
    GLsizei stride = 0;
    /** 顶点里各属性的偏移，没有时为 -1。 */
    int normal = -1, tangent = -1, uv = -1;
    bool depthTest = true, depthWrite = true, cull = true;
};

/**
 * 骨骼图。MDLV 网格里每个顶点带 4 个骨骼编号与权重；MDLS 为骨骼的父级与绑定矩阵；
 * MDLA 为逐帧的位移、弧度与缩放；MDAT 为挂点。
 */
struct Puppet {
    struct Bone { int parent; Matrix bind; };
    struct Clip { int id; float fps; int frames; bool mirror, once; std::vector<std::vector<float>> bones; };
    struct Play { size_t clip; Track rate, blend; bool additive, visible; };
    struct Hook { int bone; Matrix local; };
    std::vector<float> rest;       // 位置 xyz、贴图 uv、骨骼 4、权重 4
    std::vector<uint16_t> indices;
    std::vector<Bone> bones;
    std::vector<Matrix> unbind, world, skin;
    std::vector<Clip> clips;
    std::vector<Play> plays;
    std::map<std::string, Hook> hooks;
    std::vector<float> posed;      // 位置 xyz、贴图 uv
    double at = -1;

    /** 仿射矩阵求逆。 */
    static Matrix Invert(const Matrix& m) {
        const float a = m[0], b = m[4], c = m[8], d = m[1], e = m[5], f = m[9], g = m[2], h = m[6], i = m[10];
        const float det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
        if (std::fabs(det) < 1e-12F) { return Identity(); }
        const float k = 1 / det;
        Matrix o = Identity();
        o[0] = (e * i - f * h) * k; o[4] = (c * h - b * i) * k; o[8] = (b * f - c * e) * k;
        o[1] = (f * g - d * i) * k; o[5] = (a * i - c * g) * k; o[9] = (c * d - a * f) * k;
        o[2] = (d * h - e * g) * k; o[6] = (b * g - a * h) * k; o[10] = (a * e - b * d) * k;
        for (size_t r = 0; r < 3; r++) { o[12 + r] = -(o[r] * m[12] + o[4 + r] * m[13] + o[8 + r] * m[14]); }
        return o;
    }

    void Pose(double now) {
        if (at == now) { return; }
        at = now;
        const size_t n = bones.size();
        std::vector<std::array<float, 9>> value(n);
        std::vector<float> weight(n, 0);
        for (const bool additive : { false, true }) {
            for (const Play& p : plays) {
                if (!p.visible || p.additive != additive) { continue; }
                const Clip& c = clips[p.clip];
                const float amount = std::clamp(p.blend.At(now)[0], 0.0F, 1.0F);
                double t = std::max(0.0, now * static_cast<double>(p.rate.At(now)[0]) * static_cast<double>(c.fps));
                const double span = std::max(1, c.frames);
                if (c.mirror) { t = std::fmod(t, span * 2); if (t > span) { t = span * 2 - t; } } else { t = c.once ? std::min(t, span) : std::fmod(t, span); }
                const auto low = static_cast<size_t>(t);
                const float part = static_cast<float>(t - static_cast<double>(low));
                for (size_t b = 0; b < n && b < c.bones.size(); b++) {
                    const auto& k = c.bones[b];
                    const size_t last = k.size() / 9 - 1, i = std::min(low, last) * 9, j = std::min(low + 1, last) * 9;
                    std::array<float, 9> v;
                    for (size_t q = 0; q < 9; q++) {
                        float to = k[j + q];
                        // 角度走近路，避免跨过 ±180° 时转一整圈。
                        if (q >= 3 && q < 6) { while (to - k[i + q] > 3.14159265F) { to -= 6.2831853F; } while (to - k[i + q] < -3.14159265F) { to += 6.2831853F; } }
                        v[q] = k[i + q] + (to - k[i + q]) * part;
                    }
                    if (additive) {
                        // 叠加动画相对自己的第一帧。
                        for (size_t q = 0; q < 6; q++) { value[b][q] += (v[q] - k[q]) * amount; }
                        for (size_t q = 6; q < 9; q++) { value[b][q] *= 1 + ((k[q] != 0 ? v[q] / k[q] : 1) - 1) * amount; }
                    } else if (weight[b] <= 0) { value[b] = v; weight[b] = 1; }
                    else { for (size_t q = 0; q < 9; q++) { value[b][q] += (v[q] - value[b][q]) * amount; } }
                }
            }
        }
        world.resize(n);
        skin.resize(n);
        for (size_t b = 0; b < n; b++) {
            const Matrix local = weight[b] > 0 ? Place(value[b].data(), value[b].data() + 3, value[b].data() + 6) : bones[b].bind;
            world[b] = bones[b].parent >= 0 ? Multiply(world[static_cast<size_t>(bones[b].parent)], local) : local;
            skin[b] = Multiply(world[b], unbind[b]);
        }
        const size_t count = rest.size() / 13;
        posed.resize(count * 5);
        for (size_t i = 0; i < count; i++) {
            const float* v = &rest[i * 13];
            float* o = &posed[i * 5];
            float x = 0, y = 0, sum = 0;
            for (int k = 0; k < 4; k++) {
                const float w = v[9 + k];
                const auto b = static_cast<size_t>(v[5 + k]);
                if (w <= 0 || b >= n) { continue; }
                const Matrix& m = skin[b];
                x += w * (m[0] * v[0] + m[4] * v[1] + m[8] * v[2] + m[12]);
                y += w * (m[1] * v[0] + m[5] * v[1] + m[9] * v[2] + m[13]);
                sum += w;
            }
            o[0] = sum > 0 ? x / sum : v[0];
            o[1] = sum > 0 ? y / sum : v[1];
            o[2] = 0;
            o[3] = v[3];
            o[4] = v[4];
        }
    }
};

struct Layer {
    enum class Kind { Image, Compose, Fullscreen, Particles, Model, Group };
    Kind kind = Kind::Group;
    int id = 0;
    int parent = -1;
    bool visible = true;
    float depth[2] = { 1, 1 };
    Track origin, scale, angles, alpha, color, brightness;
    float width = 0, height = 0, alignX = 0, alignY = 0;
    int blendMode = 0;
    std::vector<Pass> base;
    std::vector<Effect> effects;
    bool ownShader = false;
    /** 忽略变换，直接铺满画面。 */
    bool stretched = false;
    std::string name;
    /** 脚本指定的精灵帧；-1 为按时间播放。 */
    int frame = -1;
    /** 文字图层。 */
    /** 文字锚定的画面边缘：-1 左/下，0 居中，1 右/上；裁切后随可见边缘移动。 */
    int anchorX = 0, anchorY = 0;
    struct Text { bool on = false; std::string value; Bytes font; float points = 32, padding = 0, wrap = 0; int align = 0, vertical = 0, rows = 0; } text;
    std::map<std::string, Target> targets;
    int result = 0;
    double drawnAt = -1;
    bool drawing = false;
    std::vector<std::unique_ptr<ParticleSystem>> particles;
    std::vector<Mesh> meshes;
    std::unique_ptr<Puppet> puppet;
    /** 挂在父图层骨骼上的挂点名。 */
    std::string hook;
};

struct ParticleSystem {
    struct One {
        float p[3], v[3], c[3], size, alpha, life, age, spin, turn, seed[4];
    };
    struct Emitter { float origin[3], direction[3], low, high, slow, fast, rate; float boxLow[3], boxHigh[3]; int burst; bool box; double owed = 0; bool burstDone = false; };
    struct Oscillate { bool on = false; float f0, f1, s0, s1; float mask[3]; };
    TexturePtr texture;
    ProgramPtr program;
    /** 包内自带的粒子着色器；没有时用通用精灵。 */
    std::unique_ptr<Pass> custom;
    std::string blending = "translucent";
    std::map<std::string, Track> values;
    std::vector<Emitter> emitters;
    std::vector<One> alive;
    int most = 100;
    float life0 = 1, life1 = 1, size0 = 20, size1 = 20, sizeExponent = 1, alpha0 = 1, alpha1 = 1;
    float vel0[3] = { 0 }, vel1[3] = { 0 }, color0[3] = { 1, 1, 1 }, color1[3] = { 1, 1, 1 };
    float spin0 = 0, spin1 = 0, turn0 = 0, turn1 = 0, turb0 = 0, turb1 = 0;
    float gravity[3] = { 0 }, drag = 0, fadeIn = 0, fadeOut = 1, turbulence = 0, turbulenceScale = 0.005F;
    bool fades = false, moves = false;
    struct Ramp { bool on = false; float t0 = 0, t1 = 1; float a[3] = { 1, 1, 1 }, b[3] = { 1, 1, 1 }; } sizeRamp, alphaRamp, colorRamp;
    Oscillate wobble, blink, pulse;
    bool trail = false;
    float trailLength = 0.05F, trailMax = 10;
    float start = 0;
    float scaleSize = 1, scaleSpeed = 1, scaleAlpha = 1, scaleRate = 1, scaleLife = 1;
    double time = 0;
    std::mt19937 random{ 20261224 };
    /** 由父粒子的事件驱动的子系统；自身时间跟随父系统。 */
    enum class Event { None, Follow, Death, Spawn };
    Event event = Event::None;
    std::vector<ParticleSystem*> followers;
    float chance = 1;
    struct Force { bool vortex; float origin[3]; float strength, inner, outer, fast; };
    std::vector<Force> forces;

    float Rand(float a, float b) { return a + (b - a) * static_cast<float>(random() % 1000001) / 1000000.0F; }

    void Reset() {
        alive.clear();
        random.seed(20261224);
        time = 0;
        for (Emitter& e : emitters) { e.owed = 0; e.burstDone = false; }
        for (ParticleSystem* f : followers) { f->Reset(); }
        if (event != Event::None) { return; }
        for (float t = 0; t < std::min(start, 20.0F); t += 1.0F / 30) { Step(1.0F / 30); }
        time = 0;
    }

    /** 在父粒子的位置触发一次：有瞬发数量时一次放出，否则按速率折算成一小簇。 */
    void Burst(const One& at) {
        if (Rand(0, 1) > chance) { return; }
        for (Emitter e : emitters) {
            for (int k = 0; k < 3; k++) { e.origin[k] += at.p[k]; }
            const int count = e.burst > 0 ? e.burst : std::clamp(static_cast<int>(e.rate * scaleRate * 0.1F), 1, 60);
            for (int i = 0; i < count && static_cast<int>(alive.size()) < most; i++) { Emit(e); }
        }
    }

    void Trail(const std::vector<One>& parents, float dt) {
        for (Emitter& e : emitters) {
            e.owed += static_cast<double>(e.rate * scaleRate * dt) * static_cast<double>(parents.size());
            while (e.owed >= 1) {
                e.owed -= 1;
                if (parents.empty() || static_cast<int>(alive.size()) >= most) { continue; }
                Emitter moved = e;
                const One& at = parents[random() % parents.size()];
                for (int k = 0; k < 3; k++) { moved.origin[k] += at.p[k]; }
                Emit(moved);
            }
        }
    }

    void Emit(const Emitter& e) {
        One o{};
        float d[3];
        float length = 0;
        for (int k = 0; k < 3; k++) { d[k] = Rand(-1, 1) * e.direction[k]; length += d[k] * d[k]; }
        length = std::sqrt(std::max(length, 1e-6F));
        const float far = Rand(e.low, e.high);
        const float speed = Rand(e.slow, e.fast);
        for (int k = 0; k < 3; k++) {
            const float side = Rand(0, 1) < 0.5F ? -1.0F : 1.0F;
            o.p[k] = e.origin[k] + (e.box ? Rand(e.boxLow[k], e.boxHigh[k]) * side * e.direction[k] : d[k] / length * far);
            o.v[k] = (d[k] / length * speed + Rand(vel0[k], vel1[k])) * scaleSpeed;
        }
        if (turb1 > 0) {
            const float a = Rand(0, 6.2831853F);
            const float s = Rand(turb0, turb1) * scaleSpeed;
            o.v[0] += std::cos(a) * s;
            o.v[1] += std::sin(a) * s;
        }
        const float mixColor = Rand(0, 1);
        for (int k = 0; k < 3; k++) { o.c[k] = color0[k] + (color1[k] - color0[k]) * mixColor; }
        o.size = (size0 + (size1 - size0) * std::pow(Rand(0, 1), sizeExponent)) * scaleSize * 0.5F;
        o.alpha = Rand(alpha0, alpha1) * scaleAlpha;
        o.life = std::max(0.01F, Rand(life0, life1) * scaleLife);
        o.spin = Rand(spin0, spin1);
        o.turn = Rand(turn0, turn1);
        for (float& s : o.seed) { s = Rand(0, 1); }
        alive.push_back(o);
        for (ParticleSystem* f : followers) { if (f->event == Event::Spawn) { f->Burst(o); } }
    }

    void Step(float dt) {
        time += dt;
        for (One& o : alive) {
            o.age += dt;
            for (const Force& f : forces) {
                const float dx = f.origin[0] - o.p[0], dy = f.origin[1] - o.p[1], far = std::max(1e-3F, std::hypot(dx, dy));
                if (!f.vortex) { if (far < f.outer) { o.v[0] += dx / far * f.strength * dt; o.v[1] += dy / far * f.strength * dt; } continue; }
                const float speed = far <= f.inner ? f.strength : far >= f.outer ? f.fast : f.strength + (f.fast - f.strength) * (far - f.inner) / std::max(1e-3F, f.outer - f.inner);
                o.v[0] += dy / far * speed * dt;
                o.v[1] -= dx / far * speed * dt;
            }
            if (!moves) { continue; }
            for (int k = 0; k < 3; k++) {
                o.v[k] += gravity[k] * scaleSpeed * dt;
                o.v[k] *= std::max(0.0F, 1 - drag * dt);
                o.p[k] += o.v[k] * dt;
            }
            if (turbulence > 0) {
                const float a = std::sin(o.p[0] * turbulenceScale + static_cast<float>(time) + o.seed[0] * 6) +
                    std::cos(o.p[1] * turbulenceScale * 1.3F - static_cast<float>(time) * 0.7F + o.seed[1] * 6);
                o.v[0] += std::cos(a * 3.14F) * turbulence * dt;
                o.v[1] += std::sin(a * 3.14F) * turbulence * dt;
            }
            o.spin += o.turn * dt;
        }
        for (ParticleSystem* f : followers) {
            if (f->event == Event::Death) { for (const One& o : alive) { if (o.age >= o.life) { f->Burst(o); } } }
            if (f->event == Event::Follow) { f->Trail(alive, dt); }
            f->Step(dt);
        }
        alive.erase(std::remove_if(alive.begin(), alive.end(), [](const One& o) { return o.age >= o.life; }), alive.end());
        if (event != Event::None) { return; }
        for (Emitter& e : emitters) {
            if (!e.burstDone) {
                e.burstDone = true;
                for (int i = 0; i < e.burst && static_cast<int>(alive.size()) < most; i++) { Emit(e); }
            }
            e.owed += static_cast<double>(e.rate * scaleRate * dt);
            while (e.owed >= 1) {
                e.owed -= 1;
                if (static_cast<int>(alive.size()) < most) { Emit(e); }
            }
        }
    }

    void Advance(double to) {
        if (event != Event::None) { return; }
        if (to < time - 1e-6) { Reset(); }
        while (to - time > 1e-6) { Step(static_cast<float>(std::min(to - time, 1.0 / 30))); }
    }
};

void Copy3(const std::vector<float>& from, float* to) {
    for (size_t k = 0; k < 3; k++) { if (from.size() == 1) { to[k] = from[0]; } else if (k < from.size()) { to[k] = from[k]; } }
}
}  // namespace

struct Scene::Impl {
    std::unique_ptr<Package> package;
    Platform platform;
    Json properties;
    int width = 1920, height = 1080;
    float clear[3] = { 0, 0, 0 };
    bool bloom = false, hdr = false;
    float bloomStrength = 1, bloomThreshold = 0.65F;
    std::vector<Layer> layers;
    std::map<int, size_t> byId;
    std::map<std::string, TexturePtr> textures;
    std::map<std::string, ProgramPtr> programs;
    std::set<std::string> issues;
    int total = 0, drawable = 0;
    GLuint quad = 0, sprites = 0, vao = 0;
    Target world, copy, half, blur;
    Matrix view = Identity();
    bool perspective = false;
    float eye[3] = { 0, 0, 0 }, center[3] = { 0, 0, -1 }, up[3] = { 0, 1, 0 }, fov = 50, nearZ = 0.01F, farZ = 10000;
    GLuint depth = 0;
    std::string title;

    ~Impl() {
        for (auto& [_, t] : textures) { if (t) { glDeleteTextures(static_cast<GLsizei>(t->ids.size()), t->ids.data()); } }
        for (auto& [_, p] : programs) { if (p) { glDeleteProgram(p->id); } }
        for (Layer& l : layers) {
            for (auto& [_, t] : l.targets) { Free(t); }
            for (Mesh& m : l.meshes) { glDeleteBuffers(1, &m.vertices); glDeleteBuffers(1, &m.indices); }
        }
        if (depth != 0) { glDeleteRenderbuffers(1, &depth); }
        for (Target* t : { &world, &copy, &half, &blur }) { Free(*t); }
        if (quad != 0) { glDeleteBuffers(1, &quad); glDeleteBuffers(1, &sprites); glDeleteVertexArrays(1, &vao); }
    }

    static void Free(Target& t) {
        if (t.texture != 0) { glDeleteTextures(1, &t.texture); glDeleteFramebuffers(1, &t.framebuffer); }
        t = Target();
    }

    void Size(Target& t, int w, int h) {
        w = std::max(1, w);
        h = std::max(1, h);
        if (t.width == w && t.height == h) { return; }
        Free(t);
        glGenTextures(1, &t.texture);
        glBindTexture(GL_TEXTURE_2D, t.texture);
        glTexStorage2D(GL_TEXTURE_2D, 1, hdr ? GL_RGBA16F : GL_RGBA8, w, h);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glGenFramebuffers(1, &t.framebuffer);
        glBindFramebuffer(GL_FRAMEBUFFER, t.framebuffer);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t.texture, 0);
        if (hdr && glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) { hdr = false; Free(t); Size(t, w, h); return; }
        t.width = w;
        t.height = h;
        glClearColor(0, 0, 0, 0);
        glClear(GL_COLOR_BUFFER_BIT);
    }

    // ---- 装载 ----

    /** 用户属性、动画和脚本都包在对象里；返回当前应使用的值。 */
    const Json& Resolve(const Json& v) {
        if (!v.IsObject()) { return v; }
        const std::string user = v["user"].IsObject() ? v["user"]["name"].Str() : v["user"].Str();
        if (!user.empty() && !v["user"].Has("condition") && properties.Has(user) && !properties[user]["value"].IsNull()) { return properties[user]["value"]; }
        return v["value"];
    }

    bool Shown(const Json& v) {
        if (v.IsNull()) { return true; }
        if (v.IsObject() && v["user"].Has("condition")) {
            const Json& p = properties[v["user"]["name"].Str()]["value"];
            if (!p.IsNull()) {
                const std::string want = v["user"]["condition"].Str();
                return p.IsString() ? p.text == want : std::fabs(p.Num() - std::atof(want.c_str())) < 1e-6;
            }
        }
        return Resolve(v).Bool(true);
    }

    Track Read(const Json& v, std::vector<float> fallback) {
        Track t;
        t.base = Resolve(v).Floats();
        if (t.base.empty()) { t.base = fallback; }
        if (t.base.size() == 1 && fallback.size() > 1) { t.base.assign(fallback.size(), t.base[0]); }
        while (t.base.size() < fallback.size()) { t.base.push_back(fallback[t.base.size()]); }
        const Json& a = v["animation"];
        if (a.IsObject()) {
            t.fps = static_cast<float>(a["options"]["fps"].Num(30));
            t.length = static_cast<float>(a["options"]["length"].Num());
            const std::string mode = a["options"]["mode"].Str("loop");
            t.mode = mode == "mirror" ? 1 : mode == "single" ? 2 : 0;
            t.relative = a["relative"].Bool();
            for (int c = 0; c < 4 && a.Has("c" + std::to_string(c)); c++) {
                std::vector<Track::Key> keys;
                for (const Json& k : a["c" + std::to_string(c)].items) {
                    keys.push_back({ static_cast<float>(k["frame"].Num()), static_cast<float>(k["value"].Num()) });
                }
                t.keys.push_back(std::move(keys));
            }
        }
        return t;
    }

    TexturePtr Upload(const TextureData& d) {
        auto t = std::make_shared<Texture>();
        t->width = d.width;
        t->height = d.height;
        t->imageWidth = d.imageWidth;
        t->imageHeight = d.imageHeight;
        t->red = d.format == TextureData::Format::R8;
        t->frames = d.frames;
        for (const SpriteFrame& f : d.frames) { t->duration += std::max(0.001F, f.seconds); }
        t->ids.resize(d.images.size());
        glGenTextures(static_cast<GLsizei>(t->ids.size()), t->ids.data());
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        for (size_t i = 0; i < d.images.size(); i++) {
            glBindTexture(GL_TEXTURE_2D, t->ids[i]);
            const Bytes& b = d.images[i];
            const bool etc = d.format == TextureData::Format::ETC2_RGBA;
            if (etc) { glCompressedTexImage2D(GL_TEXTURE_2D, 0, GL_COMPRESSED_RGBA8_ETC2_EAC, d.width, d.height, 0, static_cast<GLsizei>(b.size()), b.data()); }
            else if (d.format == TextureData::Format::RG8) { glTexImage2D(GL_TEXTURE_2D, 0, GL_RG8, d.width, d.height, 0, GL_RG, GL_UNSIGNED_BYTE, b.data()); }
            else if (d.format == TextureData::Format::R8) { glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, d.width, d.height, 0, GL_RED, GL_UNSIGNED_BYTE, b.data()); }
            else { glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, d.width, d.height, 0, GL_RGBA, GL_UNSIGNED_BYTE, b.data()); }
            // 引擎里 RG 贴图的绿通道当作不透明度，红通道当作灰度。
            if (d.format == TextureData::Format::RG8) {
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_G, GL_RED);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_RED);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_A, GL_GREEN);
            }
            if (!etc) { glGenerateMipmap(GL_TEXTURE_2D); }
            const GLint wrap = d.clamp ? GL_CLAMP_TO_EDGE : GL_REPEAT;
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, wrap);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, wrap);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, d.nearest ? GL_NEAREST : GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, d.nearest ? GL_NEAREST : etc ? GL_LINEAR : GL_LINEAR_MIPMAP_LINEAR);
        }
        return t;
    }

    /** 引擎自带的工具贴图不在包里，用等价的程序生成图代替。 */
    /**
     * 作品常引用 Wallpaper Engine 安装目录里的粒子图，包里没有。这里按名称表示的形状生成近似图，
     * 不含引擎素材；调用方把它记为近似内容。
     */
    static bool Lookalike(const std::string& name, TextureData& d) {
        const auto has = [&](const char* part) { return name.find(part) != std::string::npos; };
        if (name.compare(0, 9, "particle/") != 0 && name.compare(0, 9, "gradient/") != 0 && name != "util/noflow") { return false; }
        const int n = 128;
        TextureData noise;
        const bool cloudy = has("fog") || has("smoke") || has("debris");
        if (cloudy) { Utility("util/noise", noise); }
        d = TextureData();
        d.width = d.height = d.imageWidth = d.imageHeight = n;
        d.images.assign(1, Bytes(static_cast<size_t>(n * n * 4), 255));
        const auto bell = [](float v, float w) { return std::exp(-v * v / (w * w)); };
        for (int y = 0; y < n; y++) {
            for (int x = 0; x < n; x++) {
                uint8_t* p = d.images[0].data() + (y * n + x) * 4;
                const float u = (static_cast<float>(x) + 0.5F) / n * 2 - 1, v = (static_cast<float>(y) + 0.5F) / n * 2 - 1, r2 = std::hypot(u, v);
                const float edge = std::clamp((1 - r2) * 4, 0.0F, 1.0F);
                float a;
                if (name == "util/noflow") { p[0] = p[1] = 127; p[2] = 0; continue; }
                if (name.compare(0, 9, "gradient/") == 0) { const float g = (u + 1) / 2; p[0] = p[1] = p[2] = static_cast<uint8_t>(255 * (has("reverse") ? 1 - g : g)); continue; }
                if (has("normal")) { p[0] = static_cast<uint8_t>(127 + 60 * u * edge); p[1] = static_cast<uint8_t>(127 + 60 * v * edge); p[3] = static_cast<uint8_t>(255 * bell(r2 - 0.7F, 0.2F) * edge); continue; }
                if (cloudy) { const uint8_t* q = noise.images[0].data() + ((y * 2) * 256 + x * 2) * 4; const float t = static_cast<float>(q[0]) / 255; a = has("debris") ? (t > 0.5F && r2 < 0.8F ? 1.0F : 0.0F) : std::clamp(t * 1.6F - 0.35F, 0.0F, 1.0F) * std::max(0.0F, 1 - r2 * r2); }
                else if (has("drop") || has("rain")) { a = (has("rain") ? 0.35F * bell(u, 0.035F) : bell(u, 0.12F)) * std::clamp((1 - std::fabs(v)) * 2, 0.0F, 1.0F); }
                else if (has("shaft")) { a = (0.5F + 0.5F * std::sin(u * 9 + 1) * std::sin(u * 23)) * bell(u, 0.7F) * std::clamp((1 - std::fabs(v)) * 1.5F, 0.0F, 1.0F); }
                else if (has("beam")) { a = bell(v, 0.18F) * (has("fade") ? (1 - u) / 2 : std::clamp((1 - std::fabs(u)) * 5, 0.0F, 1.0F)); }
                else if (has("bubble") || has("ring") || has("wave")) { a = 0.5F * bell(r2 - 0.82F, 0.07F) + 0.06F * edge; }
                else if (has("petal") || has("leaf") || has("leaves")) { a = std::clamp((1 - std::hypot(u * 1.9F + v * v * 0.5F, v)) * 12, 0.0F, 1.0F); }
                else if (has("flare")) { a = std::max(bell(r2, 0.22F), 0.8F * (bell(v, 0.02F) * (1 - std::fabs(u)) + bell(u, 0.02F) * (1 - std::fabs(v)))); }
                else { a = std::pow(std::max(0.0F, 1 - r2), has("dot") ? 1.2F : 2.0F); }
                p[3] = static_cast<uint8_t>(255 * std::clamp(a, 0.0F, 1.0F));
            }
        }
        return true;
    }

    static bool Utility(const std::string& name, TextureData& d) {
        const bool noise = name.find("noise") != std::string::npos || name.find("clouds") != std::string::npos || name.find("perlin") != std::string::npos;
        const bool white = name == "util/white";
        if (!noise && !white && name != "util/black" && name != "util/flat_normal" && name != "util/normal" && name != "particle/halo") { return false; }
        const int n = noise ? 256 : name == "particle/halo" ? 128 : 4;
        d.width = d.height = d.imageWidth = d.imageHeight = n;
        d.images.assign(1, Bytes(static_cast<size_t>(n * n * 4), white ? 255 : 0));
        Bytes& b = d.images[0];
        std::mt19937 random(7);
        std::vector<float> lattice(64 * 64);
        for (float& v : lattice) { v = static_cast<float>(random() % 1000) / 999.0F; }
        const auto smooth = [&](float x, float y, int cells) {
            const int ix = static_cast<int>(x), iy = static_cast<int>(y);
            float fx = x - static_cast<float>(ix), fy = y - static_cast<float>(iy);
            fx = fx * fx * (3 - 2 * fx);
            fy = fy * fy * (3 - 2 * fy);
            const auto at = [&](int i, int j) { return lattice[static_cast<size_t>((j % cells) * 64 + (i % cells))]; };
            return (at(ix, iy) * (1 - fx) + at(ix + 1, iy) * fx) * (1 - fy) + (at(ix, iy + 1) * (1 - fx) + at(ix + 1, iy + 1) * fx) * fy;
        };
        for (int y = 0; y < n; y++) {
            for (int x = 0; x < n; x++) {
                uint8_t* p = b.data() + (y * n + x) * 4;
                if (name == "util/black") { p[3] = 255; }
                if (name.find("normal") != std::string::npos) { p[0] = p[1] = 128; p[2] = 255; p[3] = 128; }
                if (name == "particle/halo") {
                    const float r = std::hypot(static_cast<float>(x) - 63.5F, static_cast<float>(y) - 63.5F) / 63.5F;
                    p[0] = p[1] = p[2] = 255;
                    p[3] = static_cast<uint8_t>(255 * std::pow(std::max(0.0F, 1 - r), 2.0F));
                }
                if (noise) {
                    for (int c = 0; c < 4; c++) {
                        float v = 0;
                        float w = 0.5F;
                        for (int cells = 4; cells <= 64; cells *= 2, w *= 0.5F) {
                            const float s = static_cast<float>(cells) / static_cast<float>(n);
                            v += w * smooth(static_cast<float>((x + c * 61) % n) * s, static_cast<float>((y + c * 37) % n) * s, cells);
                        }
                        p[c] = static_cast<uint8_t>(std::min(255.0F, v * 263));
                    }
                }
            }
        }
        return true;
    }

    /** 把视频贴图更新到当前时刻；按 30 帧取，同一帧不重复上传。 */
    void Film(Texture& t) {
        const double length = std::max(0.04, t.film->Seconds());
        const double at = std::fmod(now, length);
        const auto frame = static_cast<long long>(at * 30);
        if (frame == t.filmFrame) { return; }
        Bytes rgba;
        int w = 0, h = 0;
        // 第一帧和导出都要等到画面；实时预览沿用上一帧。
        if (!t.film->At(static_cast<double>(frame) / 30, !live || t.filmFrame < 0, rgba, w, h) || w < 1 || h < 1 || rgba.size() < static_cast<size_t>(w) * static_cast<size_t>(h) * 4) {
            if (t.filmFrame < 0) { issues.insert("videoTexture"); }
            return;
        }
        const bool fresh = t.filmFrame < 0;
        t.filmFrame = frame;
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, t.ids[0]);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba.data());
        if (fresh) {
            for (const auto& [name, value] : { std::pair<GLenum, GLint>{ GL_TEXTURE_MIN_FILTER, GL_LINEAR }, { GL_TEXTURE_MAG_FILTER, GL_LINEAR },
                { GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE }, { GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE } }) { glTexParameteri(GL_TEXTURE_2D, name, value); }
        }
        t.width = t.imageWidth = w;
        t.height = t.imageHeight = h;
    }

    TexturePtr Load(const std::string& name) {
        const auto found = textures.find(name);
        if (found != textures.end()) { return found->second; }
        TextureData d;
        Bytes file;
        std::string error = "missing";
        bool ok = package->Read("materials/" + name + ".tex", file) && LoadTex(file, platform.image, d, error);
        if (!ok) {
            for (const char* ext : { ".png", ".jpg", ".jpeg", ".tga", ".bmp", "" }) {
                if (package->Read("materials/" + name + ext, file) && LoadImageFile(file, platform.image, d)) { ok = true; break; }
            }
        }
        if (!ok) { ok = Utility(name, d); }
        if (!ok && Lookalike(name, d)) { ok = true; issues.insert("approximate"); }
        if (ok && !d.video.empty()) {
            auto t = std::make_shared<Texture>();
            t->film = platform.video ? platform.video(d.video) : nullptr;
            if (!t->film) { issues.insert("videoTexture"); textures[name] = nullptr; return nullptr; }
            t->width = t->imageWidth = std::max(1, d.imageWidth);
            t->height = t->imageHeight = std::max(1, d.imageHeight);
            t->ids.resize(1);
            glGenTextures(1, t->ids.data());
            textures[name] = t;
            Film(*t);
            return t;
        }
        if (!ok) { issues.insert(error == "video" ? "videoTexture" : error == "missing" ? "missingTexture:" + name : "texture:" + error); }
        TexturePtr t = ok ? Upload(d) : nullptr;
        textures[name] = t;
        return t;
    }

    static GLuint Compile(GLenum type, const std::string& source, std::string& log) {
        const GLuint s = glCreateShader(type);
        const char* text = source.c_str();
        glShaderSource(s, 1, &text, nullptr);
        glCompileShader(s);
        GLint ok = 0;
        glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
        if (ok != 0) { return s; }
        char buffer[600] = { 0 };
        glGetShaderInfoLog(s, sizeof(buffer) - 1, nullptr, buffer);
        log = buffer;
        glDeleteShader(s);
        return 0;
    }

    static GLuint Link(const std::string& vertex, const std::string& fragment, std::string& log) {
        const GLuint v = Compile(GL_VERTEX_SHADER, vertex, log);
        const GLuint f = v == 0 ? 0 : Compile(GL_FRAGMENT_SHADER, fragment, log);
        GLuint p = 0;
        if (v != 0 && f != 0) {
            p = glCreateProgram();
            glAttachShader(p, v);
            glAttachShader(p, f);
            glBindAttribLocation(p, 0, "a_Position");
            glBindAttribLocation(p, 1, "a_TexCoord");
            glBindAttribLocation(p, 2, "a_Color");
            glBindAttribLocation(p, 3, "a_Normal");
            glBindAttribLocation(p, 4, "a_Tangent4");
            glBindAttribLocation(p, 5, "a_TexCoordVec4");
            glBindAttribLocation(p, 6, "a_TexCoordVec4C1");
            glBindAttribLocation(p, 7, "a_TexCoordC2");
            glLinkProgram(p);
            GLint ok = 0;
            glGetProgramiv(p, GL_LINK_STATUS, &ok);
            if (ok == 0) {
                char buffer[600] = { 0 };
                glGetProgramInfoLog(p, sizeof(buffer) - 1, nullptr, buffer);
                log = buffer;
                glDeleteProgram(p);
                p = 0;
            }
        }
        if (v != 0) { glDeleteShader(v); }
        if (f != 0) { glDeleteShader(f); }
        return p;
    }

    std::string lastLog;

    ProgramPtr Shader(const std::string& name, const Combos& combos, const std::vector<bool>& bound) {
        std::string key = name;
        for (const auto& [k, v] : combos) { key += "|" + k + std::to_string(v); }
        for (const bool b : bound) { key += b ? '1' : '0'; }
        const auto found = programs.find(key);
        if (found != programs.end()) { return found->second; }
        ShaderSource s;
        ProgramPtr p;
        if (!BuildShader(*package, name, combos, bound, s)) { issues.insert("missingShader:" + name); }
        else {
            GLuint id = Link(s.vertex, s.fragment, lastLog);
            if (id == 0) { Debug("strict " + name + ": " + lastLog); if (!s.typedVertex.empty()) { id = Link(s.typedVertex, s.typedFragment, lastLog); if (id == 0) { Debug("typed " + name + ": " + lastLog); } } }
            if (id == 0) { id = Link(s.looseVertex, s.looseFragment, lastLog); }
            if (id == 0) { issues.insert("shader:" + name); Debug("shader " + name + ": " + lastLog); }
            else {
                p = std::make_shared<Program>();
                p->id = id;
                p->uniforms = s.uniforms;
            }
        }
        programs[key] = p;
        return p;
    }

    Binding Name(const std::string& name) {
        Binding b;
        if (name.empty()) { return b; }
        if (name == "_rt_FullFrameBuffer" || name == "_rt_MipMappedFrameBuffer") { b.from = Binding::From::Scene; return b; }
        if (name.compare(0, 23, "_rt_imageLayerComposite") == 0) { b.from = Binding::From::Layer; b.name = std::to_string(std::atoi(name.c_str() + 24)); return b; }
        if (name.compare(0, 4, "_rt_") == 0) { b.from = Binding::From::Named; b.name = name; return b; }
        b.texture = Load(name);
        b.from = b.texture ? Binding::From::Texture : Binding::From::None;
        return b;
    }

    /** 用户属性直接绑定到着色器参数：材质的 usershadervalues（属性 → 参数）或属性自带的 shadername。 */
    const Json* UserValue(const Json& material, const std::string& parameter) {
        for (const auto& [property, target] : material["usershadervalues"].fields) {
            if (target.Str() == parameter && !properties[property]["value"].IsNull()) { return &properties[property]["value"]; }
        }
        for (const auto& [name, property] : properties.fields) {
            if (property["shadername"].Str() == parameter && !property["value"].IsNull()) { return &property["value"]; }
        }
        return nullptr;
    }

    /** 材质定义叠加对象上的覆盖，组成一遍绘制。 */
    bool Build(const Json& material, const Json& over, bool effect, Pass& out) {
        const std::string shader = material["shader"].Str();
        Combos combos;
        for (const Json* source : { &material, &over }) {
            for (const auto& [k, v] : (*source)["combos"].fields) { combos[k] = static_cast<int>(Resolve(v).Num()); }
        }
        std::vector<bool> bound(kSlots, false);
        for (const Json* source : { &material, &over }) {
            const auto& list = (*source)["textures"].items;
            for (size_t i = 0; i < list.size() && i < kSlots; i++) {
                if (!list[i].IsString() || list[i].text.empty()) { continue; }
                out.bind[i] = Name(list[i].text);
                bound[i] = out.bind[i].from != Binding::From::None;
            }
        }
        if (effect && out.bind[0].from == Binding::From::None) { out.bind[0].from = Binding::From::Previous; bound[0] = true; }
        out.program = Shader(shader, combos, bound);
        if (!out.program) { return false; }
        out.blending = material["blending"].Str("normal");
        for (const ShaderUniform& u : out.program->uniforms) {
            if (u.slot >= 0 && u.slot < kSlots && out.bind[static_cast<size_t>(u.slot)].from == Binding::From::None && u.fallback.IsString()) {
                out.bind[static_cast<size_t>(u.slot)] = Name(u.fallback.text);
            }
            if (u.material.empty() || u.slot >= 0) { continue; }
            const Json* value = nullptr;
            for (const Json* source : { &material, &over }) {
                for (const auto& [k, v] : (*source)["constantshadervalues"].fields) {
                    if (k.size() == u.material.size() && std::equal(k.begin(), k.end(), u.material.begin(),
                        [](unsigned char a, unsigned char b) { return std::tolower(a) == std::tolower(b); })) { value = &v; }
                }
            }
            if (const Json* user = UserValue(material, u.material)) { value = user; }
            Track t = Read(value != nullptr ? *value : u.fallback, {});
            if (t.base.empty()) { t = Read(u.fallback, {}); }
            if (!t.base.empty()) { out.values[u.name] = std::move(t); }
        }
        return true;
    }

    bool ReadJson(const std::string& name, Json& out) {
        std::string text;
        return package->ReadText(name, text) && Json::Parse(text, out);
    }

    void LoadEffects(const Json& object, Layer& layer) {
        int index = -1;
        for (const Json& e : object["effects"].items) {
            Json file;
            index++;
            const bool shown = Shown(e["visible"]);
            // 有脚本的场景可能随时打开隐藏的特效，仍需装载。
            if (!shown && !scripted) { continue; }
            if (!ReadJson(e["file"].Str(), file)) { issues.insert("missingEffect"); continue; }
            Effect effect;
            effect.index = index;
            effect.visible = shown;
            effect.name = e["name"].Str();
            bool ok = true;
            for (const Json& f : file["fbos"].items) { effect.buffers.push_back({ f["name"].Str(), static_cast<float>(std::max(1.0, f["scale"].Num(1))) }); }
            const auto& passes = file["passes"].items;
            const auto& over = e["passes"].items;
            size_t used = 0;
            for (size_t i = 0; i < passes.size() && ok; i++) {
                Pass pass;
                pass.target = passes[i]["target"].Str();
                if (passes[i]["command"].Str() == "copy") {
                    pass.copyFrom = passes[i]["source"].Str();
                    ok = !pass.copyFrom.empty();
                    pass.program = Shader("wps/image", {}, {});
                    effect.passes.push_back(std::move(pass));
                    continue;
                }
                Json material;
                static const Json none;
                ok = ReadJson(passes[i]["material"].Str(), material) && !material["passes"].items.empty() &&
                    Build(material["passes"].items[0], used < over.size() ? over[used] : none, true, pass);
                pass.slot = static_cast<int>(used);
                used++;
                for (const Json& b : passes[i]["bind"].items) {
                    const auto slot = static_cast<size_t>(b["index"].Num());
                    if (slot >= kSlots) { continue; }
                    pass.bind[slot] = b["name"].Str() == "previous" ? Binding{ Binding::From::Previous, nullptr, "" } : Name(b["name"].Str());
                }
                if (ok) { effect.passes.push_back(std::move(pass)); }
            }
            // 一个特效的任意一遍失败就整体跳过，避免留下半成品画面。
            if (ok && !effect.passes.empty()) { layer.effects.push_back(std::move(effect)); }
        }
    }

    bool LoadPuppet(const std::string& name, const Json& object, Layer& layer) {
        Bytes d;
        if (!package->Read(name, d) || d.size() < 60 || std::memcmp(d.data(), "MDLV", 4) != 0) { return false; }
        size_t at = 0;
        bool ok = true;
        const auto need = [&](size_t n) { ok = ok && n <= d.size() && at <= d.size() - n; return ok; };
        const auto u32 = [&]() { uint32_t v = 0; if (need(4)) { std::memcpy(&v, d.data() + at, 4); at += 4; } return v; };
        const auto f32 = [&]() { float v = 0; if (need(4)) { std::memcpy(&v, d.data() + at, 4); at += 4; } return std::isfinite(v) ? v : 0.0F; };
        const auto text = [&]() { std::string s; while (need(1) && d[at] != 0) { s += static_cast<char>(d[at++]); } at++; return s; };
        const auto matrix = [&]() { Matrix m; for (float& v : m) { v = f32(); } return m; };
        const auto section = [&](const char* tag, size_t from) {
            for (size_t i = from; i + 13 < d.size(); i++) { if (std::memcmp(d.data() + i, tag, 4) == 0 && std::isdigit(d[i + 4]) != 0 && std::isdigit(d[i + 7]) != 0 && d[i + 8] == 0) { return i; } }
            return d.size();
        };
        const int version = std::atoi(reinterpret_cast<const char*>(d.data()) + 4);
        at = 9;
        u32(); u32(); u32();
        text();
        // 17 版起多了包围盒。
        at += version >= 17 ? 28 : 4;
        const uint32_t layout = u32();
        const uint32_t bytes = u32();
        const size_t normal = (layout & 2) != 0 ? 12 : 0, tangent = (layout & 4) != 0 ? 16 : 0;
        const size_t stride = 12 + normal + tangent + 32 + 8;
        if (!ok || (layout & 1) == 0 || (layout & 8) == 0 || (layout & 0x00800000) == 0 || bytes == 0 || bytes % stride != 0 || !need(bytes) || bytes / stride > 65536) { return false; }
        auto p = std::make_unique<Puppet>();
        const size_t count = bytes / stride;
        p->rest.resize(count * 13);
        for (size_t i = 0; i < count; i++) {
            const uint8_t* v = d.data() + at + i * stride;
            float* o = &p->rest[i * 13];
            std::memcpy(o, v, 12);
            const uint8_t* skin = v + 12 + normal + tangent;
            uint32_t bone[4];
            std::memcpy(bone, skin, 16);
            for (int k = 0; k < 4; k++) { o[5 + k] = static_cast<float>(std::min(bone[k], 65535U)); }
            std::memcpy(o + 9, skin + 16, 16);
            std::memcpy(o + 3, skin + 32, 8);
            for (int k = 0; k < 13; k++) { if (!std::isfinite(o[k])) { o[k] = 0; } }
        }
        at += bytes;
        const uint32_t ib = u32();
        if (!need(ib) || ib == 0 || ib % 6 != 0) { return false; }
        p->indices.resize(ib / 2);
        std::memcpy(p->indices.data(), d.data() + at, ib);
        for (const uint16_t i : p->indices) { if (i >= count) { return false; } }
        at += ib;
        const size_t skeleton = section("MDLS", at);
        at = skeleton + 9;
        u32();
        const uint32_t bones = u32();
        if (!ok || bones == 0 || bones > 1024) { return false; }
        std::vector<Matrix> rest;
        for (uint32_t b = 0; b < bones; b++) {
            text();
            u32();
            const int parent = static_cast<int>(u32());
            if (u32() != 64) { return false; }
            const Matrix bind = matrix();
            text();
            if (!ok || parent >= static_cast<int>(b)) { return false; }
            p->bones.push_back({ parent, bind });
            rest.push_back(parent >= 0 ? Multiply(rest[static_cast<size_t>(parent)], bind) : bind);
            p->unbind.push_back(Puppet::Invert(rest.back()));
        }
        const size_t hooks = section("MDAT", at);
        if (hooks < d.size()) {
            const size_t keep = at;
            at = hooks + 13;
            const auto u16 = [&]() { uint16_t v = 0; if (need(2)) { std::memcpy(&v, d.data() + at, 2); at += 2; } return v; };
            const int n = u16();
            for (int i = 0; i < n && ok; i++) { const int bone = u16(); const std::string label = text(); const Matrix m = matrix(); if (ok && bone < static_cast<int>(bones)) { p->hooks[label] = { bone, m }; } }
            ok = true;
            at = keep;
        }
        const size_t clips = section("MDLA", at);
        if (clips < d.size()) {
            at = clips + 9;
            const uint32_t end = u32();
            const uint32_t n = u32();
            for (uint32_t c = 0; c < n && c < 256; c++) {
                // 各版本在两段动画之间留有长短不一的附加数据，逐字节找下一段合法的动画头。
                Puppet::Clip clip;
                bool found = false;
                for (const size_t from = at; at < from + 4096 && at + 40 < std::min<size_t>(end, d.size()); at++) {
                    const size_t here = at;
                    ok = true;
                    clip.id = static_cast<int>(u32());
                    const uint32_t zero = u32();
                    const std::string label = zero == 0 && at < d.size() && d[at] >= 0x20 ? text() : "";
                    const std::string mode = !label.empty() && label.size() < 256 ? text() : "";
                    clip.fps = f32();
                    clip.frames = static_cast<int>(u32());
                    u32();
                    const uint32_t tracks = u32();
                    if (ok && (mode == "loop" || mode == "mirror" || mode == "single") && clip.fps > 0 && clip.fps < 1000 && clip.frames > 0 && clip.frames < 100000 && tracks == bones) {
                        clip.mirror = mode == "mirror";
                        clip.once = mode == "single";
                        found = true;
                        break;
                    }
                    at = here;
                }
                if (!found) { break; }
                for (uint32_t b = 0; b < bones && ok; b++) {
                    u32();
                    const uint32_t size = u32();
                    if (size < 36 || size % 36 != 0 || !need(size)) { ok = false; break; }
                    std::vector<float> keys(size / 4);
                    std::memcpy(keys.data(), d.data() + at, size);
                    for (float& k : keys) { if (!std::isfinite(k)) { k = 0; } }
                    at += size;
                    clip.bones.push_back(std::move(keys));
                }
                if (!ok) { break; }
                p->clips.push_back(std::move(clip));
            }
        }
        for (const Json& a : object["animationlayers"].items) {
            const int id = static_cast<int>(Resolve(a["animation"]).Num(-1));
            const auto clip = std::find_if(p->clips.begin(), p->clips.end(), [&](const Puppet::Clip& c) { return c.id == id; });
            if (clip == p->clips.end()) { continue; }
            p->plays.push_back({ static_cast<size_t>(clip - p->clips.begin()), Read(a["rate"], { 1 }), Read(a["blend"], { 1 }), a["additive"].Bool(), Shown(a["visible"]) });
        }
        layer.puppet = std::move(p);
        return true;
    }

    bool LoadImage(const Json& object, Layer& layer) {
        const std::string name = object["image"].Str();
        Json model;
        const bool compose = name.find("util/composelayer") != std::string::npos || name.find("util/projectlayer") != std::string::npos;
        const bool full = name.find("util/fullscreenlayer") != std::string::npos;
        const bool solid = name.find("util/solidlayer") != std::string::npos;
        const std::vector<float> size = Resolve(object["size"]).Floats();
        if (size.size() >= 2) { layer.width = size[0]; layer.height = size[1]; }
        const std::vector<float> depth = { 0, 0, 0 };
        layer.kind = compose ? Layer::Kind::Compose : full ? Layer::Kind::Fullscreen : Layer::Kind::Image;
        if (compose || full) {
            if (full || layer.width <= 0) { layer.width = static_cast<float>(width); layer.height = static_cast<float>(height); }
        } else if (solid) {
            Pass pass;
            pass.program = Shader("wps/color", {}, {});
            pass.blending = "translucent";
            layer.base.push_back(std::move(pass));
        } else {
            Json material;
            const bool known = ReadJson(name, model);
            if (known && model["material"].Str().find("util/solidlayer") != std::string::npos) {
                // 引擎自带的纯色材质不在作品包里。
                Pass pass;
                pass.program = Shader("wps/color", {}, {});
                pass.blending = "translucent";
                layer.base.push_back(std::move(pass));
                if (layer.width <= 0) { layer.width = static_cast<float>(model["width"].Num()); layer.height = static_cast<float>(model["height"].Num()); }
                LoadEffects(object, layer);
                return layer.width > 0 && layer.height > 0;
            }
            if (!known || !ReadJson(model["material"].Str(), material)) { issues.insert("missingModel"); Debug("model " + name + " / " + model["material"].Str()); return false; }
            if (model["puppet"].IsString() && !LoadPuppet(model["puppet"].text, object, layer)) { issues.insert("puppet"); }
            if (model["passthrough"].Bool()) { layer.kind = Layer::Kind::Compose; }
            layer.stretched = model["fullscreen"].Bool();
            for (const Json& m : material["passes"].items) {
                Pass pass;
                static const Json none;
                if (!Build(m, none, false, pass)) { return false; }
                const std::string shader = m["shader"].Str();
                layer.ownShader = layer.ownShader || package->Has("shaders/" + shader + ".frag");
                if (shader.compare(0, 12, "genericimage") == 0 && pass.bind[0].from == Binding::From::None) { return false; }
                layer.base.push_back(std::move(pass));
            }
            if (layer.base.empty()) { return false; }
            if (layer.width <= 0) {
                layer.width = static_cast<float>(model["width"].Num());
                layer.height = static_cast<float>(model["height"].Num());
            }
            const TexturePtr& t = layer.base[0].bind[0].texture;
            if ((layer.width <= 0 || layer.height <= 0) && t) {
                layer.width = t->frames.empty() ? static_cast<float>(t->imageWidth) : std::hypot(t->frames[0].ux, t->frames[0].uy);
                layer.height = t->frames.empty() ? static_cast<float>(t->imageHeight) : std::hypot(t->frames[0].vx, t->frames[0].vy);
            }
        }
        LoadEffects(object, layer);
        // 合成层没有特效时等于把背景原样画回去。
        return layer.width > 0 && layer.height > 0 && (layer.kind == Layer::Kind::Image || !layer.effects.empty());
    }

    /**
     * MDLV：9 字节魔数，u32 顶点布局（1 位置 2 法线 4 切线 8 贴图坐标），u32 固定 1，u32 网格数；
     * 每个网格为材质名（零结尾）、u32 0、u32 顶点字节数、顶点、u32 索引字节数、u16 索引。
     */
    bool LoadModel(const std::string& name, Layer& layer) {
        Bytes d;
        if (!package->Read(name, d) || d.size() < 21 || std::memcmp(d.data(), "MDLV", 4) != 0) { issues.insert("missingModel"); return false; }
        size_t at = 9;
        bool ok = true;
        const auto u32 = [&]() {
            uint32_t v = 0;
            ok = ok && d.size() - at >= 4;
            if (ok) { std::memcpy(&v, d.data() + at, 4); at += 4; }
            return v;
        };
        const uint32_t layout = u32();
        u32();
        const uint32_t meshes = u32();
        if ((layout & 1) == 0 || (layout & ~15U) != 0 || meshes == 0 || meshes > 256) { issues.insert("modelLayout"); return false; }
        for (uint32_t i = 0; i < meshes && ok; i++) {
            Mesh m;
            m.stride = 12;
            if ((layout & 2) != 0) { m.normal = m.stride; m.stride += 12; }
            if ((layout & 4) != 0) { m.tangent = m.stride; m.stride += 16; }
            if ((layout & 8) != 0) { m.uv = m.stride; m.stride += 8; }
            const auto end = std::find(d.begin() + static_cast<long>(at), d.end(), 0);
            if (end == d.end()) { ok = false; break; }
            const std::string material(d.begin() + static_cast<long>(at), end);
            at += material.size() + 1;
            u32();
            const uint32_t vertexBytes = u32();
            ok = ok && vertexBytes % static_cast<uint32_t>(m.stride) == 0 && d.size() - at >= vertexBytes;
            if (!ok) { break; }
            const size_t vertexAt = at;
            at += vertexBytes;
            const uint32_t indexBytes = u32();
            ok = ok && indexBytes % 2 == 0 && d.size() - at >= indexBytes;
            if (!ok) { break; }
            // 越界索引会让驱动读到缓冲外，整个网格都不接受。
            const uint32_t vertexCount = vertexBytes / static_cast<uint32_t>(m.stride);
            for (uint32_t k = 0; k < indexBytes && ok; k += 2) { ok = static_cast<uint32_t>(d[at + k] | (d[at + k + 1] << 8)) < vertexCount; }
            if (!ok) { break; }
            m.count = static_cast<GLsizei>(indexBytes / 2);
            Json j;
            Json over;
            if (ReadJson(material, j) && !j["passes"].items.empty() && j["passes"].items[0]["blending"].Str() == "translucent") {
                Json on;
                on.type = Json::Type::Number;
                on.number = 1;
                over.type = Json::Type::Object;
                over.fields["combos"].type = Json::Type::Object;
                over.fields["combos"].fields["WPS_DISCARD"] = on;
            }
            if (!j["passes"].items.empty() && Build(j["passes"].items[0], over, false, m.pass)) {
                const Json& p = j["passes"].items[0];
                m.depthTest = p["depthtest"].Str("enabled") != "disabled";
                m.depthWrite = p["depthwrite"].Str("enabled") != "disabled";
                m.cull = p["cullmode"].Str("normal") != "nocull";
                glBindVertexArray(0);
                glGenBuffers(1, &m.vertices);
                glBindBuffer(GL_ARRAY_BUFFER, m.vertices);
                glBufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(vertexBytes), d.data() + vertexAt, GL_STATIC_DRAW);
                glGenBuffers(1, &m.indices);
                glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, m.indices);
                glBufferData(GL_ELEMENT_ARRAY_BUFFER, static_cast<GLsizeiptr>(indexBytes), d.data() + at, GL_STATIC_DRAW);
                layer.meshes.push_back(std::move(m));
            }
            at += indexBytes;
        }
        if (!ok) { issues.insert("modelLayout"); }
        return !layer.meshes.empty();
    }

    static ParticleSystem::Ramp ReadRamp(const Json& o, bool color) {
        ParticleSystem::Ramp r;
        r.on = true;
        r.t0 = static_cast<float>(o["starttime"].Num());
        r.t1 = static_cast<float>(o["endtime"].Num(1));
        r.a[0] = r.a[1] = r.a[2] = 1;
        r.b[0] = r.b[1] = r.b[2] = color ? 1.0F : 0.0F;
        Copy3(o["startvalue"].Floats(), r.a);
        Copy3(o["endvalue"].Floats(), r.b);
        return r;
    }

    void LoadParticles(const std::string& file, const Json& over, Layer& layer, int depth, ParticleSystem* parent = nullptr, const Json* link = nullptr) {
        Json j;
        if (depth > 3 || !ReadJson(file, j)) { issues.insert("missingParticle"); return; }
        auto s = std::make_unique<ParticleSystem>();
        const auto n = [](const Json& v, double fallback) { return static_cast<float>(v.Num(fallback)); };
        s->most = std::clamp(static_cast<int>(j["maxcount"].Num(100) * Resolve(over["count"]).Num(1)), 1, 5000);
        s->start = n(j["starttime"], 0);
        for (const Json& e : j["emitter"].items) {
            ParticleSystem::Emitter m{};
            m.box = e["name"].Str() == "boxrandom";
            m.direction[0] = m.direction[1] = 1;
            Copy3(e["origin"].Floats(), m.origin);
            Copy3(e["directions"].Floats(), m.direction);
            if (m.box) { Copy3(e["distancemin"].Floats(), m.boxLow); Copy3(e["distancemax"].Floats(), m.boxHigh); }
            else { m.low = n(e["distancemin"], 0); m.high = n(e["distancemax"], 256); }
            m.slow = n(e["speedmin"], 0);
            m.fast = n(e["speedmax"], 0);
            m.rate = n(e["rate"], 5);
            m.burst = static_cast<int>(e["instantaneous"].Num());
            s->emitters.push_back(m);
        }
        for (const Json& i : j["initializer"].items) {
            const std::string name = i["name"].Str();
            const Json& low = i["min"];
            const Json& high = i["max"];
            if (name == "lifetimerandom") { s->life0 = n(low, 0); s->life1 = n(high, 1); }
            else if (name == "sizerandom") { s->size0 = n(low, 0); s->size1 = n(high, 20); s->sizeExponent = n(i["exponent"], 1); }
            else if (name == "alpharandom") { s->alpha0 = n(low, 0.05); s->alpha1 = n(high, 1); }
            else if (name == "velocityrandom") {
                for (int k = 0; k < 2; k++) { s->vel0[k] = -32; s->vel1[k] = 32; }
                Copy3(low.Floats(), s->vel0);
                Copy3(high.Floats(), s->vel1);
            } else if (name == "colorrandom") {
                float a[3] = { 0, 0, 0 };
                float b[3] = { 255, 255, 255 };
                Copy3(low.Floats(), a);
                Copy3(high.Floats(), b);
                for (int k = 0; k < 3; k++) { s->color0[k] = a[k] / 255; s->color1[k] = b[k] / 255; }
            } else if (name == "rotationrandom") {
                float a[3] = { 0, 0, 0 };
                float b[3] = { 0, 0, 6.2831853F };
                Copy3(low.Floats(), a);
                Copy3(high.Floats(), b);
                s->spin0 = a[2]; s->spin1 = b[2];
            } else if (name == "angularvelocityrandom") {
                float a[3] = { 0, 0, -5 };
                float b[3] = { 0, 0, 5 };
                Copy3(low.Floats(), a);
                Copy3(high.Floats(), b);
                s->turn0 = a[2]; s->turn1 = b[2];
            } else if (name == "turbulentvelocityrandom") { s->turb0 = n(i["speedmin"], 100); s->turb1 = n(i["speedmax"], 250); }
            else { issues.insert("particle:" + name); }
        }
        for (const Json& o : j["operator"].items) {
            const std::string name = o["name"].Str();
            const auto wave = [&](ParticleSystem::Oscillate& w, double f1, double s0, double s1) {
                w = { true, n(o["frequencymin"], 0), n(o["frequencymax"], f1), n(o["scalemin"], s0), n(o["scalemax"], s1), { 1, 1, 0 } };
                Copy3(o["mask"].Floats(), w.mask);
            };
            if (name == "movement") { s->moves = true; Copy3(o["gravity"].Floats(), s->gravity); s->drag = n(o["drag"], 0); }
            else if (name == "alphafade") { s->fades = true; s->fadeIn = n(o["fadeintime"], 0.5); s->fadeOut = n(o["fadeouttime"], 0.5); }
            else if (name == "sizechange") { s->sizeRamp = ReadRamp(o, false); }
            else if (name == "alphachange") { s->alphaRamp = ReadRamp(o, false); }
            else if (name == "colorchange") { s->colorRamp = ReadRamp(o, true); }
            else if (name == "oscillateposition") { wave(s->wobble, 5, 0, 10); }
            else if (name == "oscillatealpha") { wave(s->blink, 10, 0, 1); }
            else if (name == "oscillatesize") { wave(s->pulse, 10, 0.8, 1.2); }
            else if (name == "turbulence") { s->turbulence = (n(o["speedmin"], 500) + n(o["speedmax"], 1000)) / 2; s->turbulenceScale = n(o["scale"], 0.01); }
            else if (name == "controlpointattract" || name == "vortex" || name == "vortex_v2") {
                ParticleSystem::Force f{};
                f.vortex = name != "controlpointattract";
                Copy3(o[f.vortex ? "offset" : "origin"].Floats(), f.origin);
                const auto point = static_cast<int>(o["controlpoint"].Num());
                for (const Json& c : j["controlpoint"].items) {
                    if (static_cast<int>(c["id"].Num(-1)) != point) { continue; }
                    float shift[3] = { 0, 0, 0 };
                    Copy3(c["offset"].Floats(), shift);
                    for (int k = 0; k < 3; k++) { f.origin[k] += shift[k]; }
                }
                f.strength = f.vortex ? n(o["speedinner"], 2500) : n(o["scale"], 512);
                f.inner = n(o["distanceinner"], 500);
                f.outer = f.vortex ? n(o["distanceouter"], 650) : n(o["threshold"], 512);
                f.fast = n(o["speedouter"], 0);
                s->moves = true;
                s->forces.push_back(f);
            }
            else if (name != "angularmovement") { issues.insert("particle:" + name); }
        }
        for (const Json& r : j["renderer"].items) {
            const std::string name = r["name"].Str();
            if (name == "spritetrail") { s->trail = true; s->trailLength = n(r["length"], 0.05); s->trailMax = n(r["maxlength"], 10); }
            else if (name == "ropetrail") { s->trail = true; s->trailLength = n(r["length"], 0.2); s->trailMax = n(r["maxlength"], 1000); }
            else if (name != "sprite") { issues.insert("particle:" + name); }
        }
        const auto scaled = [&](const char* key) { return static_cast<float>(Resolve(over[key]).Num(1)); };
        s->scaleSize = scaled("size");
        s->scaleSpeed = scaled("speed");
        s->scaleAlpha = scaled("alpha");
        s->scaleRate = scaled("rate");
        s->scaleLife = scaled("lifetime");
        const std::vector<float> tint = Resolve(over["colorn"]).Floats();
        if (tint.size() >= 3) { for (size_t k = 0; k < 3; k++) { s->color0[k] = s->color1[k] = tint[k]; } }
        Json material;
        if (ReadJson(j["material"].Str(), material) && !material["passes"].items.empty()) {
            const Json& m = material["passes"].items[0];
            s->blending = m["blending"].Str("translucent");
            if (!m["textures"].items.empty()) { s->texture = Load(m["textures"].items[0].Str()); }
            Pass pass;
            if (s->texture) {
                // 自定义粒子着色器普遍把红通道当作形状遮罩，通用着色器才使用贴图自带的透明度。
                const bool mask = s->texture->red || package->Has("shaders/" + m["shader"].Str() + ".frag");
                s->program = Shader("wps/sprite", { { "WPS_R8", mask ? 1 : 0 } }, {});
                for (const auto& [k, v] : m["constantshadervalues"].fields) { if (k.find("overbright") != std::string::npos) { s->values["wpsBright"] = Read(v, { 1 }); } }
                if (s->values.empty()) { s->values["wpsBright"].base = { 1 }; }
                if (package->Has("shaders/" + m["shader"].Str() + ".frag")) {
                    static const Json none;
                    Pass own;
                    if (Build(m, none, false, own) && glGetAttribLocation(own.program->id, "a_TexCoordVec4") >= 0) {
                        s->custom = std::make_unique<Pass>(std::move(own));
                    }
                }
                // 双色粒子：每个粒子在两种用户颜色之间取值。
                const Json* first = UserValue(m, "color1");
                const Json* second = UserValue(m, "color2");
                if (first != nullptr && !s->custom) {
                    float a[3] = { 1, 1, 1 };
                    Copy3(first->Floats(), a);
                    float b[3] = { a[0], a[1], a[2] };
                    if (second != nullptr) { Copy3(second->Floats(), b); }
                    for (int k = 0; k < 3; k++) { s->color0[k] = a[k]; s->color1[k] = b[k]; }
                }
            }
        }
        ParticleSystem* self = s.get();
        const std::string kind = link != nullptr ? (*link)["type"].Str("static") : "static";
        if (kind != "static" && parent == nullptr) { return; }
        if (kind != "static") {
            s->event = kind == "eventfollow" ? ParticleSystem::Event::Follow : kind == "eventdeath" ? ParticleSystem::Event::Death : ParticleSystem::Event::Spawn;
            s->chance = n((*link)["probability"], 1);
        }
        const bool usable = s->program && !s->emitters.empty();
        if (usable) {
            if (kind != "static") { parent->followers.push_back(self); }
            layer.particles.push_back(std::move(s));
        }
        for (const Json& c : j["children"].items) { LoadParticles(c["name"].Str(), over, layer, depth + 1, usable ? self : nullptr, &c); }
        if (usable && kind == "static") { self->Reset(); }
    }

    /** 由作者对象或脚本创建一个图层，追加在末尾。 */
    void AddLayer(const Json& o) {
        Layer l;
        l.id = static_cast<int>(o["id"].Num(-1));
        l.name = o["name"].Str();
        l.visible = Shown(o["visible"]);
        l.origin = Read(o["origin"], { 0, 0, 0 });
        const std::vector<float> depth = Resolve(o["parallaxDepth"]).Floats();
        for (size_t i = 0; i < 2 && !depth.empty(); i++) { l.depth[i] = depth[std::min(i, depth.size() - 1)]; }
        l.hook = o["attachment"].Str();
        l.scale = Read(o["scale"], { 1, 1, 1 });
        l.angles = Read(o["angles"], { 0, 0, 0 });
        l.alpha = Read(o["alpha"], { 1 });
        l.color = Read(o["color"], { 1, 1, 1 });
        l.brightness = Read(o["brightness"], { 1 });
        l.blendMode = static_cast<int>(Resolve(o["colorBlendMode"]).Num());
        const std::string align = o["alignment"].Str("center");
        l.alignX = align.find("left") != std::string::npos ? 0.5F : align.find("right") != std::string::npos ? -0.5F : 0;
        l.alignY = align.find("top") != std::string::npos ? -0.5F : align.find("bottom") != std::string::npos ? 0.5F : 0;
        const bool image = o["image"].IsString();
        const bool particle = o["particle"].IsString();
        if (l.visible && (image || particle || o.Has("text") || o.Has("model"))) { total++; }
        if (image) {
            if (!LoadImage(o, l)) { l.kind = Layer::Kind::Group; }
            else if (l.visible) { drawable++; }
        } else if (particle) {
            l.kind = Layer::Kind::Particles;
            LoadParticles(o["particle"].text, o["instanceoverride"], l, 0);
            if (l.visible && !l.particles.empty()) { drawable++; }
        } else if (o["model"].IsString()) {
            if (LoadModel(o["model"].text, l)) { l.kind = Layer::Kind::Model; if (l.visible) { drawable++; } }
        } else if (o.Has("text")) {
            if (LoadText(o, l)) { if (l.visible) { drawable++; } }
            else if (l.visible) { issues.insert("text"); }
        } else if (o["sound"].IsArray()) { AddSound(o, static_cast<int>(layers.size())); }
        if (l.id >= 0) { byId[l.id] = layers.size(); }
        layers.push_back(std::move(l));
        drawOrder.push_back(layers.size() - 1);
    }

    struct Sound { int layer; std::vector<std::string> files; bool loop, silent; float volume; std::string name; };
    std::vector<Sound> sounds;

    void AddSound(const Json& o, int layer) {
        Sound sound{ layer, {}, o["playbackmode"].Str("loop") != "single", o["startsilent"].Bool() || !Shown(o["visible"]),
            static_cast<float>(std::clamp(Resolve(o["volume"]).Num(1), 0.0, 1.0)), o["name"].Str() };
        for (const Json& f : o["sound"].items) { if (package->Has(f.Str())) { sound.files.push_back(f.Str()); } }
        if (sound.files.empty()) { issues.insert("sound"); return; }
        sounds.push_back(std::move(sound));
    }

    // ---- 文字 ----

    bool LoadText(const Json& o, Layer& l) {
        if (!platform.text) { return false; }
        l.text.on = true;
        l.kind = Layer::Kind::Image;
        const Json& value = Resolve(o["text"]);
        l.text.value = value.IsNumber() ? value.Dump() : value.Str();
        l.text.points = static_cast<float>(std::clamp(Resolve(o["pointsize"]).Num(32), 1.0, 1000.0));
        l.text.padding = static_cast<float>(std::clamp(Resolve(o["padding"]).Num(), 0.0, 1000.0));
        l.text.wrap = Resolve(o["limitwidth"]).Bool() ? static_cast<float>(Resolve(o["maxwidth"]).Num()) : 0;
        l.text.rows = Resolve(o["limitrows"]).Bool() ? static_cast<int>(Resolve(o["maxrows"]).Num()) : 0;
        const std::string h = o["horizontalalign"].Str("center"), v = o["verticalalign"].Str("center");
        l.text.align = h == "left" ? -1 : h == "right" ? 1 : 0;
        l.alignX = h == "left" ? 0.5F : h == "right" ? -0.5F : 0;
        l.alignY = v == "top" ? -0.5F : v == "bottom" ? 0.5F : 0;
        const std::string anchor = o["anchor"].Str();
        l.anchorX = anchor.find("left") != std::string::npos ? -1 : anchor.find("right") != std::string::npos ? 1 : 0;
        l.anchorY = anchor.find("bottom") != std::string::npos ? -1 : anchor.find("top") != std::string::npos ? 1 : 0;
        const std::string font = o["font"].Str();
        // systemfont_ 开头的是系统字体，其余在包内。
        if (!font.empty() && font.compare(0, 11, "systemfont_") != 0) { package->Read(font, l.text.font); }
        const bool ok = Letters(l);
        LoadEffects(o, l);
        return ok;
    }

    /** 重新排字并上传；空文字没有画面，但图层仍然有效。 */
    bool Letters(Layer& l) {
        // 作者以磅为单位、按 300 DPI 排版；过大的字形降低采样再放大，尺寸不变。
        const float pixels = l.text.points * 300 / 72;
        const float drawn = std::min(pixels, 320.0F);
        TextRequest request;
        request.font = l.text.font.empty() ? nullptr : &l.text.font;
        request.pixels = drawn;
        request.align = l.text.align;
        std::string line;
        const auto flush = [&]() { request.lines.push_back(line); line.clear(); };
        // 按平均字宽折行：中文按整字，西文按半字估算。
        const float room = l.text.wrap > 0 ? l.text.wrap / pixels : 1e9F;
        float used = 0;
        for (size_t i = 0; i < l.text.value.size() && request.lines.size() < 200;) {
            const auto c = static_cast<unsigned char>(l.text.value[i]);
            const size_t n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
            const std::string one = l.text.value.substr(i, n);
            i += n;
            if (one == "\r") { continue; }
            if (one == "\n") { flush(); used = 0; continue; }
            const float w = n > 1 ? 1.0F : 0.55F;
            if (used + w > room && !line.empty()) {
                const size_t space = line.rfind(' ');
                std::string rest;
                if (n == 1 && one != " " && space != std::string::npos && space > 0) { rest = line.substr(space + 1); line.resize(space); }
                flush();
                line = rest;
                used = static_cast<float>(rest.size()) * 0.55F;
            }
            line += one;
            used += w;
        }
        flush();
        if (l.text.rows > 0 && static_cast<int>(request.lines.size()) > l.text.rows) { request.lines.resize(static_cast<size_t>(l.text.rows)); }
        TextureData d;
        Bytes rgba;
        int w = 0, h = 0;
        l.drawnAt = -1;
        if (l.text.value.find_first_not_of(" \r\n\t") == std::string::npos) { DropText(l); l.base.clear(); return true; }
        if (!platform.text(request, rgba, w, h) || w < 1 || h < 1) { return false; }
        // 边距是给效果留的透明空白，必须真的画进贴图；只放大图层会把字一起拉大。
        const int pad = std::clamp(static_cast<int>(std::lround(l.text.padding * drawn / pixels)), 0, 1024);
        if (pad > 0) {
            const size_t wide = static_cast<size_t>(w + pad * 2), row = static_cast<size_t>(w) * 4;
            Bytes padded(wide * static_cast<size_t>(h + pad * 2) * 4, 0);
            for (size_t i = 0; i < padded.size(); i += 4) { padded[i] = padded[i + 1] = padded[i + 2] = 255; }
            for (int y = 0; y < h; y++) {
                std::copy_n(rgba.data() + static_cast<size_t>(y) * row, row, padded.data() + (static_cast<size_t>(y + pad) * wide + static_cast<size_t>(pad)) * 4);
            }
            rgba = std::move(padded);
            w += pad * 2;
            h += pad * 2;
        }
        d.width = d.imageWidth = w;
        d.height = d.imageHeight = h;
        d.images.push_back(std::move(rgba));
        DropText(l);
        if (l.base.empty()) {
            Pass pass;
            pass.program = Shader("wps/image", {}, {});
            pass.blending = "translucent";
            pass.values["wpsAlpha"].base = { 1 };
            pass.values["wpsBright"].base = { 1 };
            l.base.push_back(std::move(pass));
        }
        l.base[0].bind[0].from = Binding::From::Texture;
        l.base[0].bind[0].texture = Upload(d);
        l.width = static_cast<float>(w) * pixels / drawn;
        l.height = static_cast<float>(h) * pixels / drawn;
        return true;
    }

    static void DropText(Layer& l) {
        if (l.base.empty()) { return; }
        TexturePtr& t = l.base[0].bind[0].texture;
        if (t) { glDeleteTextures(static_cast<GLsizei>(t->ids.size()), t->ids.data()); t = nullptr; }
    }

    bool LoadScene(const std::string& path) {
        package = Package::Open(path);
        if (!package) { issues.insert("package"); return false; }
        Json project;
        ReadJson("project.json", project);
        title = project["title"].Str();
        properties = project["general"]["properties"];
        Json scene;
        const std::string file = project["file"].Str("scene.json");
        if (!(ReadJson(file, scene) && scene.Has("objects")) && !ReadJson("scene.json", scene) && !ReadJson("gifscene.json", scene)) { issues.insert("scene"); return false; }
        const Json& general = scene["general"];
        const Json& ortho = general["orthogonalprojection"];
        const bool automatic = ortho["auto"].Bool();
        perspective = !ortho.IsObject();
        const Json& camera = scene["camera"];
        Copy3(camera["eye"].Floats(), eye);
        Copy3(camera["center"].Floats(), center);
        Copy3(camera["up"].Floats(), up);
        fov = static_cast<float>(std::clamp(Resolve(general["fov"]).Num(50), 5.0, 150.0));
        nearZ = static_cast<float>(std::max(1e-3, general["nearz"].Num(0.01)));
        farZ = static_cast<float>(std::max(1.0, general["farz"].Num(10000)));
        width = std::clamp(static_cast<int>(ortho["width"].Num(1920)), 16, 16384);
        height = std::clamp(static_cast<int>(ortho["height"].Num(1080)), 16, 16384);
        Copy3(Resolve(general["clearcolor"]).Floats(), clear);
        const char* extensions = reinterpret_cast<const char*>(glGetString(GL_EXTENSIONS));
        hdr = general["hdr"].Bool() && extensions != nullptr && std::strstr(extensions, "color_buffer_") != nullptr;
        bloom = Resolve(general["bloom"]).Bool();
        if (Resolve(general["cameraparallax"]).Bool()) {
            parallax = static_cast<float>(std::clamp(Resolve(general["cameraparallaxamount"]).Num(0.5) *
                Resolve(general["cameraparallaxmouseinfluence"]).Num(0.5), -2.0, 2.0)) * 0.25F;
        }
        bloomStrength = static_cast<float>(Resolve(general["bloomstrength"]).Num(2));
        bloomThreshold = static_cast<float>(Resolve(general["bloomthreshold"]).Num(0.65));
        glGenVertexArrays(1, &vao);
        glGenBuffers(1, &quad);
        glGenBuffers(1, &sprites);
        scripted = platform.script != nullptr && scene.Dump().find("\"script\"") != std::string::npos;
        std::map<int, int> parents;
        for (const Json& o : scene["objects"].items) {
            if (static_cast<int>(layers.size()) >= kMaxLayers) { issues.insert("limit"); break; }
            if (o.Has("parent")) { parents[static_cast<int>(layers.size())] = static_cast<int>(o["parent"].Num()); }
            AddLayer(o);
            if (automatic && layers.size() == 1 && layers[0].width > 0) { width = static_cast<int>(layers[0].width); height = static_cast<int>(layers[0].height); }
        }
        for (const auto& [child, id] : parents) {
            const auto found = byId.find(id);
            if (found != byId.end() && static_cast<int>(found->second) != child) { layers[static_cast<size_t>(child)].parent = static_cast<int>(found->second); }
        }
        if (scripted) {
            Describe(scene);
            StartScripts();
        } else if (scene.Dump().find("\"script\"") != std::string::npos) { issues.insert("script"); }
        return drawable > 0;
    }

    // ---- 脚本 ----

    bool scripted = false;
    std::unique_ptr<ScriptEngine> engine;
    /** 交给脚本的初始状态；时间倒退时用它重新开始。 */
    std::string initial;
    double scriptTime = 0;
    size_t authored = 0;
    std::vector<size_t> drawOrder, authoredOrder;
    /** 首次改动时记录的还原动作。 */
    std::map<std::string, std::function<void()>> undo;
    bool pressed = false;

    static Json Of(double v) { Json j; j.type = Json::Type::Number; j.number = v; return j; }
    static Json Of(const std::string& v) { Json j; j.type = Json::Type::String; j.text = v; return j; }
    static Json Of(bool v) { Json j; j.type = Json::Type::Bool; j.flag = v; return j; }
    static Json Of(const std::vector<float>& v) { Json j; j.type = Json::Type::Array; for (const float f : v) { j.items.push_back(Of(static_cast<double>(f))); } return j; }
    static Json List() { Json j; j.type = Json::Type::Array; return j; }
    static Json Record() { Json j; j.type = Json::Type::Object; return j; }
    static std::string Lower(std::string s) { for (char& c : s) { c = static_cast<char>(std::tolower(static_cast<unsigned char>(c))); } return s; }

    void Describe(const Json& scene) {
        authored = layers.size();
        authoredOrder = drawOrder;
        Json state = Record();
        state.fields["width"] = Of(static_cast<double>(width));
        state.fields["height"] = Of(static_cast<double>(height));
        state.fields["limit"] = Of(static_cast<double>(std::min<size_t>(kMaxLayers, authored + 300)));
        Json list = List();
        for (size_t i = 0; i < layers.size(); i++) {
            const Layer& l = layers[i];
            Json d = Record();
            d.fields["i"] = Of(static_cast<double>(i));
            d.fields["id"] = Of(static_cast<double>(l.id));
            d.fields["name"] = Of(l.name);
            d.fields["parent"] = Of(static_cast<double>(l.parent));
            d.fields["visible"] = Of(l.visible);
            d.fields["origin"] = Of(l.origin.base);
            d.fields["scale"] = Of(l.scale.base);
            d.fields["angles"] = Of(l.angles.base);
            d.fields["color"] = Of(l.color.base);
            d.fields["size"] = Of(std::vector<float>{ l.width, l.height });
            d.fields["depth"] = Of(std::vector<float>{ l.depth[0], l.depth[1] });
            d.fields["alpha"] = Of(static_cast<double>(l.alpha.base[0]));
            d.fields["brightness"] = Of(static_cast<double>(l.brightness.base[0]));
            d.fields["volume"] = Of(1.0);
            d.fields["text"] = Of(l.text.value);
            d.fields["pointsize"] = Of(static_cast<double>(l.text.points));
            const TexturePtr t = l.base.empty() ? nullptr : l.base[0].bind[0].texture;
            d.fields["frames"] = Of(static_cast<double>(t ? std::max<size_t>(1, t->frames.size()) : 1));
            for (const Sound& s : sounds) { if (s.layer == static_cast<int>(i)) { d.fields["sound"] = Of(true); d.fields["silent"] = Of(s.silent); } }
            Json effects = List();
            for (const Effect& e : l.effects) {
                Json x = Record();
                x.fields["i"] = Of(static_cast<double>(e.index));
                x.fields["name"] = Of(e.name);
                x.fields["visible"] = Of(e.visible);
                Json mats = List();
                for (const Pass& p : e.passes) {
                    if (p.slot < 0) { continue; }
                    Json m = Record();
                    for (const ShaderUniform& u : p.program->uniforms) {
                        const auto v = p.values.find(u.name);
                        if (!u.material.empty() && v != p.values.end()) { m.fields[Lower(u.material)] = Of(v->second.base); }
                    }
                    mats.items.push_back(std::move(m));
                }
                x.fields["mats"] = std::move(mats);
                effects.items.push_back(std::move(x));
            }
            d.fields["effects"] = std::move(effects);
            list.items.push_back(std::move(d));
        }
        state.fields["layers"] = std::move(list);
        Json user = List();
        for (const auto& [name, p] : properties.fields) {
            if (p["value"].IsNull()) { continue; }
            Json one = List();
            one.items = { Of(name), p["value"], Of(p["type"].Str()) };
            user.items.push_back(std::move(one));
        }
        state.fields["user"] = std::move(user);
        Json scripts = List();
        const auto add = [&](const Json& v, int layer, int effect, int pass, const std::string& key) {
            if (!v["script"].IsString()) { return; }
            Json one = Record();
            one.fields["source"] = v["script"];
            one.fields["layer"] = Of(static_cast<double>(layer));
            one.fields["effect"] = Of(static_cast<double>(effect));
            one.fields["pass"] = Of(static_cast<double>(pass));
            one.fields["key"] = Of(key);
            one.fields["properties"] = v["scriptproperties"];
            scripts.items.push_back(std::move(one));
        };
        Json general = List();
        for (const auto& [k, v] : scene["general"].fields) {
            add(v, -1, -1, -1, k);
            const std::vector<float> value = Resolve(v).Floats();
            if (value.empty() || value.size() > 4) { continue; }
            Json one = List();
            one.items = { Of(k), Of(value) };
            general.items.push_back(std::move(one));
        }
        state.fields["general"] = std::move(general);
        const auto& objects = scene["objects"].items;
        for (size_t i = 0; i < objects.size() && i < authored; i++) {
            for (const auto& [k, v] : objects[i].fields) { add(v, static_cast<int>(i), -1, -1, k); }
            const auto& effects = objects[i]["effects"].items;
            for (size_t e = 0; e < effects.size(); e++) {
                add(effects[e]["visible"], static_cast<int>(i), static_cast<int>(e), -1, "visible");
                const auto& passes = effects[e]["passes"].items;
                for (size_t p = 0; p < passes.size(); p++) {
                    for (const auto& [k, v] : passes[p]["constantshadervalues"].fields) { add(v, static_cast<int>(i), static_cast<int>(e), static_cast<int>(p), Lower(k)); }
                }
            }
        }
        state.fields["scripts"] = std::move(scripts);
        initial = state.Dump();
    }

    void StartScripts() {
        // 必须先退出并销毁旧虚拟机：JSVM 要求作用域后进先出，新旧交叠会让进程崩溃。
        engine.reset();
        engine = platform.script();
        std::string out;
        if (!engine || !engine->Run(kScriptRuntimeA + std::string(kScriptRuntimeB) + kScriptRuntimeC, out)) { engine.reset(); issues.insert("script"); return; }
        char epoch[48];
        std::snprintf(epoch, sizeof(epoch), "%.0f", platform.epoch);
        scriptTime = 0;
        Accept(engine->Run("(function () { var s = " + initial + "; s.epoch = " + epoch + "; return __wps.start(s); })()", out), out);
    }

    void Accept(bool ok, const std::string& text) {
        Json j;
        if (!ok || !Json::Parse(text, j)) { issues.insert("script"); engine.reset(); return; }
        if (j["failed"].Num() > 0) { issues.insert("script"); }
        for (const Json& why : j["reasons"].items) { Debug("script " + why.Str()); }
        for (const Json& d : j["d"].items) { Change(d.items); }
    }

    /** 时间倒退（重新转换、截图）时，脚本和它改过的内容都从头开始。 */
    void RestartScripts() {
        for (auto& [_, back] : undo) { back(); }
        undo.clear();
        for (size_t i = authored; i < layers.size(); i++) {
            for (auto& [_, t] : layers[i].targets) { Free(t); }
            DropText(layers[i]);
        }
        layers.resize(authored);
        drawOrder = authoredOrder;
        StartScripts();
    }

    void RunScripts() {
        if (!scripted) { return; }
        if (now < scriptTime) { RestartScripts(); }
        // 预热：首帧不在 0 秒时，按固定步长补跑，使同一时刻的结果一致。
        while (engine && now - scriptTime > 0.1 && scriptTime < 60) { Frame(std::min(now, scriptTime + 1.0 / 30)); }
        if (engine) { Frame(now); }
    }

    void Frame(double at) {
        scriptTime = at;
        char call[220];
        std::snprintf(call, sizeof(call), "__wps.frame(%.6f,%.4f,%.4f,%.5f,%.5f,%s)", at, static_cast<double>(pointer[0]) * width,
            (1 - static_cast<double>(pointer[1])) * height, static_cast<double>(pointer[0]), static_cast<double>(pointer[1]), pressed ? "true" : "false");
        std::string out;
        const bool ok = engine->Run(call, out);
        Accept(ok, out);
    }

    template <typename F> void Remember(const std::string& key, F&& back) { undo.emplace(key, std::forward<F>(back)); }

    static void Put(Track& t, const Json& v) {
        const std::vector<float> value = v.IsArray() ? [&]() { std::vector<float> o; for (const Json& i : v.items) { o.push_back(static_cast<float>(i.Num())); } return o; }() : v.Floats();
        for (size_t i = 0; i < value.size() && i < t.base.size(); i++) { t.base[i] = value[i]; }
        t.keys.clear();
    }

    void Change(const std::vector<Json>& d) {
        if (d.size() < 3) { return; }
        const std::string kind = d[0].Str();
        if (kind == "g") {
            const std::string name = d[1].Str();
            float* at = name == "bloomstrength" ? &bloomStrength : name == "bloomthreshold" ? &bloomThreshold : name == "fov" ? &fov : nullptr;
            if (name == "clearcolor") {
                const std::array<float, 3> old = { clear[0], clear[1], clear[2] };
                Remember("g/clear", [this, old]() { for (size_t i = 0; i < 3; i++) { clear[i] = old[i]; } });
                for (size_t i = 0; i < 3 && i < d[2].items.size(); i++) { clear[i] = static_cast<float>(d[2].items[i].Num()); }
            }
            if (at != nullptr && !d[2].items.empty()) {
                const float old = *at;
                Remember("g/" + name, [at, old]() { *at = old; });
                *at = static_cast<float>(d[2].items[0].Num());
            }
            return;
        }
        const auto i = static_cast<size_t>(std::max(0.0, d[1].Num(-1)));
        if (kind == "c") {
            // 脚本按编号引用新图层，编号必须与数组下标一致。
            if (i != layers.size() || layers.size() >= authored + 300) { return; }
            Json o = Record();
            if (d.size() > 3 && !d[3].Str().empty()) { Json::Parse(d[3].Str(), o); }
            if (!o.IsObject()) { o = Record(); }
            const std::string path = package->Locate(d[2].Str());
            if (!path.empty()) { o.fields[path.find("particles/") == 0 ? "particle" : "image"] = Of(path); }
            const int before = drawable, all = total;
            AddLayer(o);
            drawable = before;
            total = all;
            layers.back().visible = true;
            return;
        }
        if (d[1].Num(-1) < 0 || i >= layers.size()) { return; }
        Layer& l = layers[i];
        const std::string at = std::to_string(i);
        const bool keep = i < authored;
        if (kind == "l") {
            const std::string name = d[2].Str();
            if (d.size() < 4) { return; }
            l.drawnAt = -1;
            if (name == "parallaxDepth") {
                const float a = l.depth[0], b = l.depth[1];
                if (keep) { Remember(at + "/depth", [this, i, a, b]() { layers[i].depth[0] = a; layers[i].depth[1] = b; }); }
                for (size_t k = 0; k < 2 && k < d[3].items.size(); k++) { l.depth[k] = static_cast<float>(d[3].items[k].Num()); }
                return;
            }
            if (name == "pointsize" && l.text.on && !d[3].items.empty()) {
                const float old = l.text.points;
                if (keep) { Remember(at + "/points", [this, i, old]() { layers[i].text.points = old; Letters(layers[i]); }); }
                l.text.points = static_cast<float>(std::clamp(d[3].items[0].Num(32), 1.0, 1000.0));
                Letters(l);
                return;
            }
            static const std::map<std::string, Track Layer::*> tracks = { { "origin", &Layer::origin }, { "scale", &Layer::scale }, { "angles", &Layer::angles },
                { "color", &Layer::color }, { "alpha", &Layer::alpha }, { "brightness", &Layer::brightness } };
            const auto found = tracks.find(name);
            if (found == tracks.end()) { return; }
            const auto member = found->second;
            if (keep) { Remember(at + "/" + name, [this, i, member, old = l.*member]() { layers[i].*member = old; }); }
            Put(l.*member, d[3]);
        } else if (kind == "v") {
            if (keep) { Remember(at + "/visible", [this, i, old = l.visible]() { layers[i].visible = old; }); }
            l.visible = d[2].Bool();
        } else if (kind == "t") {
            if (!l.text.on) { return; }
            if (keep) { Remember(at + "/text", [this, i, old = l.text.value]() { layers[i].text.value = old; Letters(layers[i]); }); }
            l.text.value = d[2].Str();
            Letters(l);
        } else if (kind == "f") {
            if (keep) { Remember(at + "/frame", [this, i]() { layers[i].frame = -1; }); }
            l.frame = static_cast<int>(d[2].Num(-1));
            l.drawnAt = -1;
        } else if (kind == "p") {
            if (keep) { Remember(at + "/parent", [this, i, old = l.parent]() { layers[i].parent = old; }); }
            const int parent = static_cast<int>(d[2].Num(-1));
            l.parent = parent < static_cast<int>(layers.size()) && parent != static_cast<int>(i) ? parent : -1;
        } else if (kind == "o") {
            const auto from = std::find(drawOrder.begin(), drawOrder.end(), i);
            if (from == drawOrder.end()) { return; }
            drawOrder.erase(from);
            drawOrder.insert(drawOrder.begin() + static_cast<long>(std::clamp(d[2].Num(), 0.0, static_cast<double>(drawOrder.size()))), i);
        } else if (kind == "e" || kind == "m") {
            for (Effect& e : l.effects) {
                if (e.index != static_cast<int>(d[2].Num(-1)) || d.size() < 4) { continue; }
                const size_t n = static_cast<size_t>(&e - l.effects.data());
                const std::string where = at + "/e" + std::to_string(n);
                l.drawnAt = -1;
                if (kind == "e") {
                    if (keep) { Remember(where, [this, i, n, old = e.visible]() { layers[i].effects[n].visible = old; }); }
                    e.visible = d[3].Bool();
                    continue;
                }
                if (d.size() < 6) { continue; }
                for (size_t q = 0; q < e.passes.size(); q++) {
                    Pass& p = e.passes[q];
                    if (p.slot != static_cast<int>(d[3].Num(-1))) { continue; }
                    for (const ShaderUniform& u : p.program->uniforms) {
                        if (Lower(u.material) != d[4].Str()) { continue; }
                        const auto v = p.values.find(u.name);
                        if (v == p.values.end()) { continue; }
                        const std::string uniform = u.name;
                        if (keep) { Remember(where + "/" + std::to_string(q) + uniform, [this, i, n, q, uniform, old = v->second]() { layers[i].effects[n].passes[q].values[uniform] = old; }); }
                        Put(v->second, d[5]);
                    }
                }
            }
        }
    }

    // ---- 绘制 ----

    double now = 0;
    /** 正在画到窗口（实时预览）；离屏绘制用于导出，必须逐帧准确。 */
    bool live = false;
    /** 触点位置，左上为 0；默认在画面中心，等于没有视差。 */
    float pointer[2] = { 0.5F, 0.5F };
    float parallax = 0;
    /** 铺满显示时每侧被裁掉的宽、高（场景单位）。 */
    float hidden[2] = { 0, 0 };

    /** 透视相机，y 取负以配合首行在上的缓冲。 */
    Matrix Camera(float aspect) const {
        const auto unit = [](std::array<float, 3> v) {
            const float n = std::max(1e-6F, std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]));
            return std::array<float, 3>{ v[0] / n, v[1] / n, v[2] / n };
        };
        const auto cross = [](const std::array<float, 3>& a, const std::array<float, 3>& b) {
            return std::array<float, 3>{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
        };
        const auto f = unit({ center[0] - eye[0], center[1] - eye[1], center[2] - eye[2] });
        const auto s = unit(cross(f, { up[0], up[1], up[2] }));
        const auto u = cross(s, f);
        const auto dot = [&](const std::array<float, 3>& a) { return a[0] * eye[0] + a[1] * eye[1] + a[2] * eye[2]; };
        const Matrix look = { s[0], u[0], -f[0], 0, s[1], u[1], -f[1], 0, s[2], u[2], -f[2], 0, -dot(s), -dot(u), dot(f), 1 };
        const float k = 1 / std::tan(fov * 3.14159265F / 360);
        const Matrix project = { k / aspect, 0, 0, 0, 0, -k, 0, 0, 0, 0, (farZ + nearZ) / (nearZ - farZ), -1, 0, 0, 2 * farZ * nearZ / (nearZ - farZ), 0 };
        return Multiply(project, look);
    }

    Matrix Model(const Layer& l, int depth = 0) const {
        const std::vector<float> o = l.origin.At(now), a = l.angles.At(now), s = l.scale.At(now);
        Matrix own = Place(o.data(), a.data(), s.data());
        if (l.parent < 0 && parallax != 0 && !perspective) {
            // 视差按图层深度平移，子图层随父图层一起移动。
            own[12] += (0.5F - pointer[0]) * static_cast<float>(width) * l.depth[0] * parallax;
            own[13] += (pointer[1] - 0.5F) * static_cast<float>(height) * l.depth[1] * parallax;
        }
        if (l.parent < 0 && !perspective) { own[12] -= static_cast<float>(l.anchorX) * hidden[0]; own[13] -= static_cast<float>(l.anchorY) * hidden[1]; }
        if (l.parent < 0 || depth >= 32) { return own; }
        const Layer& parent = layers[static_cast<size_t>(l.parent)];
        if (parent.puppet && !l.hook.empty()) {
            const auto hook = parent.puppet->hooks.find(l.hook);
            if (hook != parent.puppet->hooks.end()) {
                parent.puppet->Pose(now);
                own = Multiply(Multiply(parent.puppet->world[static_cast<size_t>(hook->second.bone)], hook->second.local), own);
            }
        }
        return Multiply(Model(parent, depth + 1), own);
    }

    bool Visible(const Layer& l, int depth = 0) const {
        return l.visible && (l.parent < 0 || depth > 32 || Visible(layers[static_cast<size_t>(l.parent)], depth + 1));
    }

    static void Blend(const std::string& mode) {
        if (mode == "normal" || mode == "disabled") { glDisable(GL_BLEND); return; }
        glEnable(GL_BLEND);
        glBlendFuncSeparate(GL_SRC_ALPHA, mode == "additive" ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA, GL_ONE, mode == "additive" ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA);
    }

    /** 当前目标的内容复制一份，供需要读取背景的图层使用。 */
    void CopyWorld() {
        Size(copy, world.width, world.height);
        glBindFramebuffer(GL_READ_FRAMEBUFFER, world.framebuffer);
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, copy.framebuffer);
        glBlitFramebuffer(0, 0, world.width, world.height, 0, 0, world.width, world.height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    }

    struct Corner { float x, y, u, v; };

    /** 骨骼图用变形后的网格代替矩形；贴图坐标以有效画面为单位，u、v 为它占整张贴图的比例。 */
    void Figure(Layer& l, float u, float v) {
        Puppet& p = *l.puppet;
        p.Pose(now);
        std::vector<float> data = p.posed;
        if (u != 1 || v != 1) { for (size_t i = 0; i < data.size(); i += 5) { data[i + 3] *= u; data[i + 4] *= v; } }
        glBindVertexArray(vao);
        glBindBuffer(GL_ARRAY_BUFFER, sprites);
        glBufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(data.size() * 4), data.data(), GL_STREAM_DRAW);
        glEnableVertexAttribArray(0);
        glEnableVertexAttribArray(1);
        glDisableVertexAttribArray(2);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 20, nullptr);
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 20, reinterpret_cast<const void*>(12));
        glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, 0);
        glDrawElements(GL_TRIANGLES, static_cast<GLsizei>(p.indices.size()), GL_UNSIGNED_SHORT, p.indices.data());
    }

    void Quad(const std::array<Corner, 4>& c) {
        float data[4 * 5];
        for (size_t i = 0; i < 4; i++) {
            const float one[5] = { c[i].x, c[i].y, 0, c[i].u, c[i].v };
            std::memcpy(data + i * 5, one, sizeof(one));
        }
        glBindVertexArray(vao);
        glBindBuffer(GL_ARRAY_BUFFER, quad);
        glBufferData(GL_ARRAY_BUFFER, sizeof(data), data, GL_STREAM_DRAW);
        glEnableVertexAttribArray(0);
        glEnableVertexAttribArray(1);
        glDisableVertexAttribArray(2);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 20, nullptr);
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 20, reinterpret_cast<const void*>(12));
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    }

    /** 覆盖整个目标，v=0 对应首行，与贴图方向一致。 */
    void Full() { Quad({ { { -1, -1, 0, 0 }, { 1, -1, 1, 0 }, { -1, 1, 0, 1 }, { 1, 1, 1, 1 } } }); }

    static void Set(Program& p, const char* name, float a, float b, float c, float d) {
        const GLint at = p.At(name);
        if (at >= 0) { glUniform4f(at, a, b, c, d); }
    }

    static void SetValue(Program& p, const ShaderUniform& u, const std::vector<float>& v) {
        const GLint at = p.At(u.name);
        if (at < 0 || v.empty()) { return; }
        const auto get = [&](size_t i) { return i < v.size() ? v[i] : v.size() == 1 ? v[0] : i == 3 ? 1.0F : 0.0F; };
        if (u.type == "float") { glUniform1f(at, v[0]); }
        else if (u.type == "vec2") { glUniform2f(at, get(0), get(1)); }
        else if (u.type == "vec3") { glUniform3f(at, get(0), get(1), get(2)); }
        else if (u.type == "vec4") { glUniform4f(at, get(0), get(1), get(2), get(3)); }
        else if (u.type == "int") { glUniform1i(at, static_cast<GLint>(v[0])); }
    }

    void Bind(Program& p, int slot, GLuint texture, float w, float h, float iw, float ih) {
        glActiveTexture(static_cast<GLenum>(GL_TEXTURE0 + slot));
        glBindTexture(GL_TEXTURE_2D, texture);
        const std::string name = "g_Texture" + std::to_string(slot);
        const GLint at = p.At(name);
        if (at >= 0) { glUniform1i(at, slot); }
        Set(p, (name + "Resolution").c_str(), w, h, iw, ih);
    }

    int FrameOf(const Texture& t, int fixed) const {
        if (t.frames.empty()) { return -1; }
        if (fixed >= 0) { return std::min(fixed, static_cast<int>(t.frames.size()) - 1); }
        double at = std::fmod(now, static_cast<double>(t.duration));
        for (size_t i = 0; i < t.frames.size(); i++) {
            at -= static_cast<double>(std::max(0.001F, t.frames[i].seconds));
            if (at < 0) { return static_cast<int>(i); }
        }
        return static_cast<int>(t.frames.size()) - 1;
    }

    void Use(Layer& l, const Pass& pass, const Matrix& mvp, const Matrix& model, const Target* previous, int w, int h) {
        Program& p = *pass.program;
        glUseProgram(p.id);
        for (size_t i = 0; i < kSlots; i++) {
            const Binding& b = pass.bind[i];
            const Target* t = nullptr;
            if (b.from == Binding::From::Texture) {
                if (b.texture->film) { Film(*b.texture); }
                const Texture& x = *b.texture;
                const int frame = FrameOf(x, l.frame);
                Bind(p, static_cast<int>(i), x.ids[frame < 0 ? 0 : static_cast<size_t>(x.frames[static_cast<size_t>(frame)].image)],
                    static_cast<float>(x.width), static_cast<float>(x.height), static_cast<float>(x.imageWidth), static_cast<float>(x.imageHeight));
                continue;
            }
            if (b.from == Binding::From::Previous) { t = previous; }
            if (b.from == Binding::From::Scene) { t = &copy; }
            if (b.from == Binding::From::Named) { const auto f = l.targets.find(b.name); t = f == l.targets.end() ? nullptr : &f->second; }
            if (b.from == Binding::From::Layer) {
                const auto f = byId.find(std::atoi(b.name.c_str()));
                if (f != byId.end()) { Layer& o = layers[f->second]; t = &o.targets[o.result == 0 ? "a" : "b"]; }
            }
            if (t != nullptr && t->texture != 0) {
                Bind(p, static_cast<int>(i), t->texture, static_cast<float>(t->width), static_cast<float>(t->height), static_cast<float>(t->width), static_cast<float>(t->height));
            }
        }
        const std::vector<float> c = l.color.At(now);
        const float alpha = l.alpha.At(now)[0];
        const float bright = l.brightness.At(now)[0];
        const auto f1 = [&](const char* name, float v) { const GLint at = p.At(name); if (at >= 0) { glUniform1f(at, v); } };
        const auto m4 = [&](const char* name, const Matrix& m) { const GLint at = p.At(name); if (at >= 0) { glUniformMatrix4fv(at, 1, GL_FALSE, m.data()); } };
        const auto f2 = [&](const char* name, float a, float b) { const GLint at = p.At(name); if (at >= 0) { glUniform2f(at, a, b); } };
        const auto f3 = [&](const char* name, float a, float b, float d) { const GLint at = p.At(name); if (at >= 0) { glUniform3f(at, a, b, d); } };
        f1("g_Time", static_cast<float>(now));
        f1("g_Daytime", 0.5F);
        for (const int bands : { 16, 32, 64 }) {
            for (const bool right : { false, true }) {
                const GLint at = p.At(("g_AudioSpectrum" + std::to_string(bands) + (right ? "Right" : "Left")).c_str());
                if (at >= 0) { const std::vector<float> level = Beat(now, bands, right); glUniform1fv(at, bands, level.data()); }
            }
        }
        f1("g_Brightness", bright);
        f1("g_UserAlpha", alpha);
        f1("g_Alpha", alpha);
        f3("g_Color", c[0], c[1], c[2]);
        Set(p, "g_Color4", c[0], c[1], c[2], 1);
        m4("g_ModelViewProjectionMatrix", mvp);
        m4("g_ModelMatrix", model);
        m4("g_ViewProjectionMatrix", view);
        m4("g_EffectTextureProjectionMatrix", Identity());
        m4("g_EffectTextureProjectionMatrixInverse", Identity());
        f2("g_TexelSize", 1.0F / static_cast<float>(w), 1.0F / static_cast<float>(h));
        f2("g_TexelSizeHalf", 0.5F / static_cast<float>(w), 0.5F / static_cast<float>(h));
        f2("g_PointerPosition", pointer[0], pointer[1]);
        f2("g_PointerPositionLast", pointer[0], pointer[1]);
        f2("g_ParallaxPosition", pointer[0], pointer[1]);
        f3("g_Screen", static_cast<float>(width), static_cast<float>(height), static_cast<float>(width) / static_cast<float>(height));
        f3("g_EyePosition", eye[0], eye[1], eye[2]);
        for (const ShaderUniform& u : p.uniforms) {
            const auto value = pass.values.find(u.name);
            if (value != pass.values.end()) { SetValue(p, u, value->second.At(now)); }
        }
        glActiveTexture(GL_TEXTURE0);
    }

    std::array<Corner, 4> LayerQuad(const Layer& l, bool images) const {
        // 文字按字形本身对齐，透明边距不参与。
        const float gap = l.text.on ? l.text.padding * 2 : 0;
        const float cx = l.alignX * std::max(0.0F, l.width - gap), cy = l.alignY * std::max(0.0F, l.height - gap), hw = l.width / 2, hh = l.height / 2;
        float u0 = 0, v0 = 0, ux = 1, uy = 0, vx = 0, vy = 1;
        const TexturePtr t = images && !l.base.empty() ? l.base[0].bind[0].texture : nullptr;
        if (t) {
            const auto w = static_cast<float>(t->width), h = static_cast<float>(t->height);
            const int frame = FrameOf(*t, l.frame);
            if (frame >= 0) {
                const SpriteFrame& f = t->frames[static_cast<size_t>(frame)];
                u0 = f.x / w; v0 = f.y / h; ux = f.ux / w; uy = f.uy / h; vx = f.vx / w; vy = f.vy / h;
            } else { ux = static_cast<float>(t->imageWidth) / w; vy = static_cast<float>(t->imageHeight) / h; }
        }
        return { { { cx - hw, cy + hh, u0, v0 }, { cx + hw, cy + hh, u0 + ux, v0 + uy }, { cx - hw, cy - hh, u0 + vx, v0 + vy },
            { cx + hw, cy - hh, u0 + ux + vx, v0 + uy + vy } } };
    }

    /** 把图层及其特效画到自己的缓冲里，返回最终所在的缓冲。 */
    const Target* Offscreen(Layer& l, const Matrix& model, const Matrix& mvp) {
        if (l.drawnAt == now) { return &l.targets[l.result == 0 ? "a" : "b"]; }
        if (l.drawing) { return nullptr; }
        l.drawing = true;
        const float shrink = std::min(1.0F, static_cast<float>(kMaxTarget) / std::max(l.width, l.height));
        // 特效里的位移按像素计算，太小的图层放大后会发糊，但仍以作者尺寸为准。
        const int w = std::max(1, static_cast<int>(std::lround(l.width * shrink)));
        const int h = std::max(1, static_cast<int>(std::lround(l.height * shrink)));
        Size(l.targets["a"], w, h);
        Size(l.targets["b"], w, h);
        l.result = 0;
        for (const Effect& e : l.effects) {
            if (!e.visible) { continue; }
            for (const Pass& p : e.passes) {
                for (const Binding& b : p.bind) {
                    if (b.from == Binding::From::Layer) { Need(std::atoi(b.name.c_str())); }
                }
            }
        }
        const Matrix identity = Identity();
        Target* now0 = &l.targets["a"];
        glBindFramebuffer(GL_FRAMEBUFFER, now0->framebuffer);
        glViewport(0, 0, w, h);
        glClearColor(0, 0, 0, 0);
        glClear(GL_COLOR_BUFFER_BIT);
        if (l.kind != Layer::Kind::Image) {
            // 合成层的底图是它所覆盖的那部分背景。
            Pass backdrop;
            backdrop.program = Shader("wps/image", {}, {});
            backdrop.values["wpsAlpha"].base = { 1 };
            backdrop.values["wpsBright"].base = { 1 };
            backdrop.bind[0].from = Binding::From::Scene;
            Layer plain;
            Defaults(plain);
            Use(plain, backdrop, identity, identity, nullptr, w, h);
            glDisable(GL_BLEND);
            std::array<Corner, 4> c = LayerQuad(l, false);
            const float at[4][2] = { { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } };
            for (size_t i = 0; i < 4; i++) {
                const float x = mvp[0] * c[i].x + mvp[4] * c[i].y + mvp[12], y = mvp[1] * c[i].x + mvp[5] * c[i].y + mvp[13];
                c[i] = l.kind == Layer::Kind::Fullscreen ? Corner{ at[i][0], at[i][1], (at[i][0] + 1) / 2, (at[i][1] + 1) / 2 }
                    : Corner{ at[i][0], at[i][1], (x + 1) / 2, (y + 1) / 2 };
            }
            Quad(c);
        } else {
            std::array<Corner, 4> c = LayerQuad(l, true);
            const float at[4][2] = { { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } };
            for (size_t i = 0; i < 4; i++) { c[i].x = at[i][0]; c[i].y = at[i][1]; }
            Layer plain;
            Defaults(plain);
            for (size_t i = 0; i < l.base.size(); i++) {
                Use(plain, l.base[i], identity, model, now0, w, h);
                if (i == 0) { glDisable(GL_BLEND); } else { Blend(l.base[i].blending); }
                Quad(c);
            }
        }
        for (const Effect& e : l.effects) {
            if (!e.visible) { continue; }
            for (const Effect::Buffer& b : e.buffers) {
                Size(l.targets[b.name], static_cast<int>(static_cast<float>(w) / b.scale), static_cast<int>(static_cast<float>(h) / b.scale));
            }
            Target* entry = now0;
            for (const Pass& p : e.passes) {
                Target* previous = now0;
                Target* to = nullptr;
                if (!p.target.empty()) { const auto f = l.targets.find(p.target); if (f == l.targets.end()) { continue; } to = &f->second; }
                else { to = previous == &l.targets["a"] ? &l.targets["b"] : &l.targets["a"]; }
                Pass copyPass;
                const Pass* used = &p;
                if (!p.copyFrom.empty()) {
                    copyPass.program = p.program;
                    copyPass.values["wpsAlpha"].base = { 1 };
                    copyPass.values["wpsBright"].base = { 1 };
                    copyPass.bind[0].from = p.copyFrom == "previous" ? Binding::From::Previous : Binding::From::Named;
                    copyPass.bind[0].name = p.copyFrom;
                    used = &copyPass;
                    previous = entry;
                }
                glBindFramebuffer(GL_FRAMEBUFFER, to->framebuffer);
                glViewport(0, 0, to->width, to->height);
                Layer plain;
                Defaults(plain);
                plain.targets = l.targets;
                Use(plain, *used, identity, model, previous, to->width, to->height);
                plain.targets.clear();
                glDisable(GL_BLEND);
                Full();
                if (p.target.empty()) { now0 = to; }
            }
        }
        l.result = now0 == &l.targets["a"] ? 0 : 1;
        l.drawnAt = now;
        l.drawing = false;
        return now0;
    }

    static void Defaults(Layer& l) {
        l.color.base = { 1, 1, 1 };
        l.alpha.base = { 1 };
        l.brightness.base = { 1 };
    }

    /** 其它图层引用了这个图层的结果：即使它自己不可见也要先画好。 */
    void Need(int id) {
        const auto found = byId.find(id);
        if (found == byId.end() || layers[found->second].kind != Layer::Kind::Image) { return; }
        Layer& l = layers[found->second];
        const Matrix model = Model(l);
        Offscreen(l, model, Multiply(view, model));
    }

    struct Look { float p[3], c[4], v[3], size, spin, age; };

    /** 按引擎的粒子顶点布局提交，由包内着色器自己展开成四边形。 */
    void DrawCustom(Layer& l, const ParticleSystem& s, const std::vector<Look>& looks, const Matrix& mvp) {
        std::vector<float> data;
        data.reserve(looks.size() * 6 * 17);
        const float uv[6][2] = { { 0, 0 }, { 1, 0 }, { 0, 1 }, { 0, 1 }, { 1, 0 }, { 1, 1 } };
        for (const Look& o : looks) {
            for (const auto& q : uv) {
                data.insert(data.end(), { o.p[0], o.p[1], o.p[2], q[0], q[1], o.spin, o.size, o.c[0], o.c[1], o.c[2], o.c[3],
                    o.v[0], o.v[1], o.v[2], o.age, 0, 0 });
            }
        }
        Use(l, *s.custom, mvp, Model(l), nullptr, world.width, world.height);
        Set(*s.custom->program, "g_RenderVar0", s.trailLength, s.trailMax, 0, 0);
        const Texture& t = *s.texture;
        Set(*s.custom->program, "g_RenderVar1", 1, 1, 1, static_cast<float>(t.height) / static_cast<float>(t.width));
        Blend(s.blending);
        glBindVertexArray(vao);
        glBindBuffer(GL_ARRAY_BUFFER, sprites);
        glBufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(data.size() * 4), data.data(), GL_STREAM_DRAW);
        glDisableVertexAttribArray(1);
        const int layout[5][3] = { { 0, 3, 0 }, { 5, 4, 12 }, { 2, 4, 28 }, { 6, 4, 44 }, { 7, 2, 60 } };
        for (const auto& a : layout) {
            glEnableVertexAttribArray(static_cast<GLuint>(a[0]));
            glVertexAttribPointer(static_cast<GLuint>(a[0]), a[1], GL_FLOAT, GL_FALSE, 68, reinterpret_cast<const void*>(static_cast<intptr_t>(a[2])));
        }
        glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(data.size() / 17));
        for (GLuint i = 5; i < 8; i++) { glDisableVertexAttribArray(i); }
    }

    void DrawParticles(Layer& l, const Matrix& mvp) {
        for (const auto& s : l.particles) {
            s->Advance(now);
            const Texture& t = *s->texture;
            std::vector<float> data;
            data.reserve(s->alive.size() * 54);
            std::vector<Look> looks;
            for (const ParticleSystem::One& o : s->alive) {
                const float k = o.age / o.life;
                float alpha = o.alpha;
                float size = o.size;
                float p[2] = { o.p[0], o.p[1] };
                float c[3] = { o.c[0], o.c[1], o.c[2] };
                if (s->fades) {
                    if (s->fadeIn > 0 && k < s->fadeIn) { alpha *= k / s->fadeIn; }
                    if (s->fadeOut < 1 && k > s->fadeOut) { alpha *= std::max(0.0F, (1 - k) / (1 - s->fadeOut)); }
                }
                const auto ramp = [&](const ParticleSystem::Ramp& r, int i) {
                    const float x = std::clamp((k - r.t0) / std::max(1e-4F, r.t1 - r.t0), 0.0F, 1.0F);
                    return r.a[i] + (r.b[i] - r.a[i]) * x;
                };
                if (s->alphaRamp.on) { alpha *= ramp(s->alphaRamp, 0); }
                if (s->sizeRamp.on) { size *= ramp(s->sizeRamp, 0); }
                if (s->colorRamp.on) { for (int i = 0; i < 3; i++) { c[i] *= ramp(s->colorRamp, i); } }
                const auto wave = [&](const ParticleSystem::Oscillate& w, float seed) {
                    const float f = w.f0 + (w.f1 - w.f0) * seed;
                    return std::sin(o.age * f + seed * 6.2831853F);
                };
                if (s->blink.on) { alpha *= s->blink.s0 + (s->blink.s1 - s->blink.s0) * (wave(s->blink, o.seed[0]) * 0.5F + 0.5F); }
                if (s->pulse.on) { size *= s->pulse.s0 + (s->pulse.s1 - s->pulse.s0) * (wave(s->pulse, o.seed[1]) * 0.5F + 0.5F); }
                if (s->wobble.on) {
                    const float reach = s->wobble.s0 + (s->wobble.s1 - s->wobble.s0) * o.seed[3];
                    for (int i = 0; i < 2; i++) { p[i] += wave(s->wobble, o.seed[1 + i]) * reach * s->wobble.mask[i]; }
                }
                if (s->custom) { looks.push_back({ { p[0], p[1], o.p[2] }, { c[0], c[1], c[2], alpha }, { o.v[0], o.v[1], o.v[2] }, size, o.spin, k }); continue; }
                float ax = std::cos(o.spin) * size / 2, ay = std::sin(o.spin) * size / 2;
                float bx = -ay, by = ax;
                if (s->trail) {
                    const float speed = std::max(1e-3F, std::hypot(o.v[0], o.v[1]));
                    const float reach = std::min(speed * s->trailLength, s->trailMax) + size / 2;
                    ax = o.v[1] / speed * size / 2; ay = -o.v[0] / speed * size / 2;
                    bx = o.v[0] / speed * reach; by = o.v[1] / speed * reach;
                }
                float u0 = 0, v0 = 0, u1 = static_cast<float>(t.imageWidth) / static_cast<float>(t.width), v1 = static_cast<float>(t.imageHeight) / static_cast<float>(t.height);
                if (!t.frames.empty()) {
                    const SpriteFrame& f = t.frames[std::min(t.frames.size() - 1, static_cast<size_t>(k * static_cast<float>(t.frames.size())))];
                    u0 = f.x / static_cast<float>(t.width); v0 = f.y / static_cast<float>(t.height);
                    u1 = u0 + f.ux / static_cast<float>(t.width); v1 = v0 + f.vy / static_cast<float>(t.height);
                }
                const float corner[6][4] = { { -1, 1, u0, v0 }, { 1, 1, u1, v0 }, { -1, -1, u0, v1 }, { -1, -1, u0, v1 }, { 1, 1, u1, v0 }, { 1, -1, u1, v1 } };
                for (const auto& q : corner) {
                    data.insert(data.end(), { p[0] + ax * q[0] + bx * q[1], p[1] + ay * q[0] + by * q[1], 0, q[2], q[3], c[0], c[1], c[2], alpha });
                }
            }
            if (s->custom && !s->alive.empty()) { DrawCustom(l, *s, looks, mvp); continue; }
            if (data.empty()) { continue; }
            Pass pass;
            pass.program = s->program;
            pass.values = s->values;
            pass.bind[0].from = Binding::From::Texture;
            pass.bind[0].texture = s->texture;
            Use(l, pass, mvp, mvp, nullptr, world.width, world.height);
            Blend(s->blending);
            glBindVertexArray(vao);
            glBindBuffer(GL_ARRAY_BUFFER, sprites);
            glBufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(data.size() * 4), data.data(), GL_STREAM_DRAW);
            for (GLuint i = 0; i < 3; i++) { glEnableVertexAttribArray(i); }
            glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 36, nullptr);
            glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 36, reinterpret_cast<const void*>(12));
            glVertexAttribPointer(2, 4, GL_FLOAT, GL_FALSE, 36, reinterpret_cast<const void*>(20));
            glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(data.size() / 9));
        }
    }

    void DrawLayer(Layer& l) {
        if (l.kind == Layer::Kind::Group || !Visible(l)) { return; }
        const Matrix model = Model(l);
        const Matrix mvp = Multiply(view, model);
        const auto back = [&]() { glBindFramebuffer(GL_FRAMEBUFFER, world.framebuffer); glViewport(0, 0, world.width, world.height); };
        if (l.kind == Layer::Kind::Particles) { back(); DrawParticles(l, mvp); return; }
        if (l.kind == Layer::Kind::Model) {
            back();
            for (const Mesh& m : l.meshes) {
                Use(l, m.pass, mvp, model, nullptr, world.width, world.height);
                Blend(m.pass.blending);
                if (m.depthTest) { glEnable(GL_DEPTH_TEST); glDepthFunc(GL_LEQUAL); }
                glDepthMask(m.depthWrite ? GL_TRUE : GL_FALSE);
                if (m.cull) { glEnable(GL_CULL_FACE); }
                glBindVertexArray(vao);
                glBindBuffer(GL_ARRAY_BUFFER, m.vertices);
                glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, m.indices);
                const auto attribute = [&](GLuint index, int size, int offset) {
                    if (offset < 0) { glDisableVertexAttribArray(index); return; }
                    glEnableVertexAttribArray(index);
                    glVertexAttribPointer(index, size, GL_FLOAT, GL_FALSE, m.stride, reinterpret_cast<const void*>(static_cast<intptr_t>(offset)));
                };
                attribute(0, 3, 0);
                attribute(1, 2, m.uv);
                attribute(2, 4, -1);
                attribute(3, 3, m.normal);
                attribute(4, 4, m.tangent);
                glDrawElements(GL_TRIANGLES, m.count, GL_UNSIGNED_SHORT, nullptr);
                glDisableVertexAttribArray(3);
                glDisableVertexAttribArray(4);
            }
            glDisable(GL_DEPTH_TEST);
            glDisable(GL_CULL_FACE);
            glDepthMask(GL_TRUE);
            return;
        }
        const std::vector<float> c = l.color.At(now);
        const bool tinted = l.alpha.At(now)[0] != 1 || l.brightness.At(now)[0] != 1 || c[0] != 1 || c[1] != 1 || c[2] != 1;
        const bool affected = std::any_of(l.effects.begin(), l.effects.end(), [](const Effect& e) { return e.visible; });
        const bool offscreen = affected || l.blendMode != 0 || l.kind != Layer::Kind::Image || l.base.size() > 1 || (l.ownShader && tinted);
        bool reads = l.kind != Layer::Kind::Image || l.blendMode != 0;
        for (const Pass& p : l.base) { for (const Binding& b : p.bind) { reads = reads || b.from == Binding::From::Scene; } }
        for (const Effect& e : l.effects) { if (!e.visible) { continue; } for (const Pass& p : e.passes) { for (const Binding& b : p.bind) { reads = reads || b.from == Binding::From::Scene; } } }
        if (l.kind == Layer::Kind::Image && l.text.on && l.base.empty()) { return; }
        if (l.kind == Layer::Kind::Compose && !affected) { return; }
        if (reads) { CopyWorld(); }
        if (!offscreen) {
            back();
            Use(l, l.base[0], l.stretched ? Identity() : mvp, model, nullptr, world.width, world.height);
            Blend(l.base[0].blending);
            if (l.stretched) { Full(); }
            else if (l.puppet) {
                const TexturePtr& t = l.base[0].bind[0].texture;
                Figure(l, t ? static_cast<float>(t->imageWidth) / static_cast<float>(t->width) : 1, t ? static_cast<float>(t->imageHeight) / static_cast<float>(t->height) : 1);
            } else { Quad(LayerQuad(l, true)); }
            return;
        }
        const Target* done = Offscreen(l, model, mvp);
        if (done == nullptr) { return; }
        back();
        Pass out;
        if (l.blendMode != 0) {
            out.program = Shader("wps/blend", { { "BLENDMODE", l.blendMode } }, {});
            out.bind[1].from = Binding::From::Scene;
        } else {
            out.program = Shader("wps/image", {}, {});
            out.values["wpsAlpha"].base = { 1 };
            out.values["wpsBright"].base = { 1 };
        }
        out.bind[0].from = Binding::From::Previous;
        if (!out.program) { return; }
        Use(l, out, mvp, model, done, world.width, world.height);
        Set(*out.program, "g_TargetSize", 1.0F / static_cast<float>(world.width), 1.0F / static_cast<float>(world.height), 0, 0);
        const std::string mode = l.base.empty() ? "translucent" : l.base[0].blending;
        // 特效会产生透明边缘，原本不混合的底图合成时也要按透明度叠加。
        Blend(l.blendMode != 0 ? "normal" : mode == "normal" && affected ? "translucent" : mode);
        if (l.kind == Layer::Kind::Fullscreen || l.stretched) {
            glUniformMatrix4fv(out.program->At("g_ModelViewProjectionMatrix"), 1, GL_FALSE, Identity().data());
            Full();
        } else if (l.puppet) { Figure(l, 1, 1); }
        else { Quad(LayerQuad(l, false)); }
    }

    void Draw(double seconds, GLuint framebuffer, int w, int h, bool cover, bool bottomUp) {
        now = std::max(0.0, seconds);
        live = framebuffer == 0;
        RunScripts();
        const float sx = static_cast<float>(w) / static_cast<float>(width), sy = static_cast<float>(h) / static_cast<float>(height);
        const float scale = cover ? std::max(sx, sy) : std::min(sx, sy);
        hidden[0] = std::max(0.0F, (static_cast<float>(width) - static_cast<float>(w) / scale) / 2);
        hidden[1] = std::max(0.0F, (static_cast<float>(height) - static_cast<float>(h) / scale) / 2);
        const float kx = 2 * scale / static_cast<float>(w), ky = 2 * scale / static_cast<float>(h);
        // 首行在上：世界坐标的 y 向上，这里取负，让缓冲首行就是画面顶部。
        view = { kx, 0, 0, 0, 0, -ky, 0, 0, 0, 0, 0, 0, -kx * static_cast<float>(width) / 2, ky * static_cast<float>(height) / 2, 0, 1 };
        if (perspective) { view = Camera(static_cast<float>(w) / static_cast<float>(h)); }
        glDisable(GL_DEPTH_TEST);
        glDisable(GL_CULL_FACE);
        glDisable(GL_SCISSOR_TEST);
        // 画面上下翻转后，三角形的正反也随之翻转。
        glFrontFace(GL_CW);
        const bool resized = world.width != w || world.height != h;
        Size(world, w, h);
        if (perspective && (resized || depth == 0)) {
            if (depth != 0) { glDeleteRenderbuffers(1, &depth); }
            glGenRenderbuffers(1, &depth);
            glBindRenderbuffer(GL_RENDERBUFFER, depth);
            glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, w, h);
            glBindFramebuffer(GL_FRAMEBUFFER, world.framebuffer);
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, depth);
        }
        glBindFramebuffer(GL_FRAMEBUFFER, world.framebuffer);
        glViewport(0, 0, w, h);
        glClearColor(clear[0], clear[1], clear[2], 1);
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
        for (size_t i = 0; i < drawOrder.size(); i++) { DrawLayer(layers[drawOrder[i]]); }
        const ProgramPtr final = Shader("wps/final", {}, {});
        Layer plain;
        Defaults(plain);
        const auto run = [&](const char* name, const Target& from, const Target& to, float a, float b) {
            Pass p;
            p.program = Shader(name, {}, {});
            p.bind[0].from = Binding::From::Previous;
            glBindFramebuffer(GL_FRAMEBUFFER, to.framebuffer);
            glViewport(0, 0, to.width, to.height);
            Use(plain, p, Identity(), Identity(), &from, to.width, to.height);
            Set(*p.program, "g_Bloom", a, b, 0, 0);
            glDisable(GL_BLEND);
            Full();
        };
        Size(half, bloom ? w / 4 : 1, bloom ? h / 4 : 1);
        if (bloom) {
            Size(blur, w / 4, h / 4);
            run("wps/bright", world, half, bloomThreshold, 0);
            run("wps/gauss", half, blur, 1.5F / static_cast<float>(blur.width), 0);
            run("wps/gauss", blur, half, 0, 1.5F / static_cast<float>(half.height));
        }
        Pass out;
        out.program = final;
        out.bind[0].from = Binding::From::Previous;
        glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
        glViewport(0, 0, w, h);
        Use(plain, out, Identity(), Identity(), &world, w, h);
        Bind(*final, 1, half.texture, 1, 1, 1, 1);
        Set(*final, "g_Bloom", bloom ? std::min(bloomStrength, 4.0F) * 0.3F : 0, 0, 0, 0);
        glDisable(GL_BLEND);
        if (bottomUp) { Quad({ { { -1, -1, 0, 1 }, { 1, -1, 1, 1 }, { -1, 1, 0, 0 }, { 1, 1, 1, 0 } } }); } else { Full(); }
    }
};

Scene::Scene() : impl_(new Impl()) {}
Scene::~Scene() = default;

bool Scene::Load(const std::string& path, Platform platform) {
    impl_->platform = std::move(platform);
    return impl_->LoadScene(path);
}

std::string Scene::Sounds() const {
    Json all = Impl::List();
    for (const auto& s : impl_->sounds) {
        Json one = Impl::Record();
        one.fields["name"] = Impl::Of(s.name);
        one.fields["loop"] = Impl::Of(s.loop);
        one.fields["silent"] = Impl::Of(s.silent);
        one.fields["volume"] = Impl::Of(static_cast<double>(s.volume));
        one.fields["file"] = Impl::Of(s.files[0]);
        all.items.push_back(std::move(one));
    }
    return all.Dump();
}

bool Scene::SoundFile(size_t index, Bytes& out) const {
    return index < impl_->sounds.size() && impl_->package->Read(impl_->sounds[index].files[0], out);
}

void Scene::Pointer(float x, float y, bool down) {
    impl_->pressed = down;
    impl_->pointer[0] = std::clamp(x, 0.0F, 1.0F);
    impl_->pointer[1] = std::clamp(y, 0.0F, 1.0F);
}

int Scene::Width() const { return impl_->width; }
int Scene::Height() const { return impl_->height; }

void Scene::Draw(double seconds, unsigned framebuffer, int width, int height, bool cover, bool bottomUp) {
    impl_->Draw(seconds, framebuffer, width, height, cover, bottomUp);
}

std::string Scene::Report() const {
    std::string out = "{\"width\":" + std::to_string(impl_->width) + ",\"height\":" + std::to_string(impl_->height) +
        ",\"drawn\":" + std::to_string(impl_->drawable) + ",\"total\":" + std::to_string(impl_->total) + ",\"issues\":[";
    bool first = true;
    for (const std::string& i : impl_->issues) {
        std::string safe;
        for (const char c : i) { if (std::isalnum(static_cast<unsigned char>(c)) || std::strchr("_-./:", c) != nullptr) { safe += c; } }
        out += (first ? "\"" : ",\"") + safe + "\"";
        first = false;
    }
    return out + "]}";
}
}  // namespace wps
