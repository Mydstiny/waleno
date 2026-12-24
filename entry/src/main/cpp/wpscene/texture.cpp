#include "texture.h"

#include <algorithm>
#include <cstring>

namespace wps {
namespace {
constexpr int kMaxSide = 16384;
constexpr size_t kMaxPixels = 64ULL * 1024 * 1024;

struct Cursor {
    const Bytes& d;
    size_t at = 0;
    bool ok = true;
    bool Need(size_t n) { ok = ok && d.size() - at >= n; return ok; }
    int32_t I32() {
        int32_t v = 0;
        if (Need(4)) { std::memcpy(&v, d.data() + at, 4); at += 4; }
        return v;
    }
    float F32() {
        float v = 0;
        if (Need(4)) { std::memcpy(&v, d.data() + at, 4); at += 4; }
        return v;
    }
    /** 9 字节段头，返回末位版本号；不符时为 0。 */
    int Section(const char* name) {
        if (!Need(9) || std::memcmp(d.data() + at, name, 4) != 0) { ok = false; return 0; }
        const int version = std::atoi(std::string(d.begin() + static_cast<long>(at) + 4, d.begin() + static_cast<long>(at) + 8).c_str());
        at += 9;
        return version;
    }
};

bool Lz4(const uint8_t* in, size_t size, Bytes& out) {
    size_t i = 0;
    size_t o = 0;
    while (i < size) {
        const uint8_t token = in[i++];
        size_t n = token >> 4;
        if (n == 15) { uint8_t b; do { if (i >= size) { return false; } b = in[i++]; n += b; } while (b == 255); }
        if (n > size - i || n > out.size() - o) { return false; }
        std::memcpy(out.data() + o, in + i, n);
        i += n;
        o += n;
        if (i >= size) { break; }
        if (size - i < 2) { return false; }
        const size_t back = in[i] | (in[i + 1] << 8);
        i += 2;
        n = (token & 15) + 4;
        if ((token & 15) == 15) { uint8_t b; do { if (i >= size) { return false; } b = in[i++]; n += b; } while (b == 255); }
        if (back == 0 || back > o || n > out.size() - o) { return false; }
        for (size_t k = 0; k < n; k++, o++) { out[o] = out[o - back]; }
    }
    return o == out.size();
}

/** BC1/BC2/BC3 解成 RGBA：移动 GPU 普遍没有 S3TC。 */
Bytes Bc(const Bytes& in, int w, int h, int kind) {
    Bytes out(static_cast<size_t>(w) * static_cast<size_t>(h) * 4);
    const size_t block = kind == 1 ? 8 : 16;
    const uint8_t* p = in.data();
    for (int by = 0; by < h; by += 4) {
        for (int bx = 0; bx < w; bx += 4, p += block) {
            const uint8_t* c = kind == 1 ? p : p + 8;
            const int c0 = c[0] | (c[1] << 8);
            const int c1 = c[2] | (c[3] << 8);
            int rgb[4][4];
            const auto expand = [](int v, int* o) {
                const int r = v >> 11, g = (v >> 5) & 63, b = v & 31;
                o[0] = (r << 3) | (r >> 2); o[1] = (g << 2) | (g >> 4); o[2] = (b << 3) | (b >> 2); o[3] = 255;
            };
            expand(c0, rgb[0]);
            expand(c1, rgb[1]);
            for (int k = 0; k < 3; k++) {
                if (kind != 1 || c0 > c1) {
                    rgb[2][k] = (2 * rgb[0][k] + rgb[1][k]) / 3;
                    rgb[3][k] = (rgb[0][k] + 2 * rgb[1][k]) / 3;
                } else {
                    rgb[2][k] = (rgb[0][k] + rgb[1][k]) / 2;
                    rgb[3][k] = 0;
                }
            }
            rgb[2][3] = 255;
            rgb[3][3] = kind == 1 && c0 <= c1 ? 0 : 255;
            int alpha[8] = { 0 };
            uint64_t bits = 0;
            if (kind == 3) {
                alpha[0] = p[0];
                alpha[1] = p[1];
                for (int k = 1; k < 7; k++) {
                    alpha[k + 1] = alpha[0] > alpha[1] ? ((7 - k) * alpha[0] + k * alpha[1]) / 7
                        : k < 5 ? ((5 - k) * alpha[0] + k * alpha[1]) / 5 : k == 5 ? 0 : 255;
                }
                for (int k = 0; k < 6; k++) { bits |= static_cast<uint64_t>(p[2 + k]) << (8 * k); }
            }
            for (int y = 0; y < 4; y++) {
                for (int x = 0; x < 4; x++) {
                    if (bx + x >= w || by + y >= h) { continue; }
                    const int i = y * 4 + x;
                    const int* s = rgb[(c[4 + y] >> (2 * x)) & 3];
                    uint8_t* o = out.data() + (static_cast<size_t>(by + y) * static_cast<size_t>(w) + static_cast<size_t>(bx + x)) * 4;
                    o[0] = static_cast<uint8_t>(s[0]); o[1] = static_cast<uint8_t>(s[1]); o[2] = static_cast<uint8_t>(s[2]);
                    o[3] = static_cast<uint8_t>(kind == 3 ? alpha[(bits >> (3 * i)) & 7]
                        : kind == 2 ? ((p[i / 2] >> (4 * (i & 1))) & 15) * 17 : s[3]);
                }
            }
        }
    }
    return out;
}
}  // namespace

bool LoadImageFile(const Bytes& data, const ImageDecoder& decode, TextureData& out) {
    Bytes rgba;
    int w = 0;
    int h = 0;
    if (!decode || !decode(data, rgba, w, h) || w < 1 || h < 1 || rgba.size() != static_cast<size_t>(w) * static_cast<size_t>(h) * 4) { return false; }
    out.format = TextureData::Format::RGBA8;
    out.width = out.imageWidth = w;
    out.height = out.imageHeight = h;
    out.images.assign(1, std::move(rgba));
    return true;
}

bool LoadTex(const Bytes& data, const ImageDecoder& decode, TextureData& out, std::string& error) {
    Cursor c{ data };
    error = "damaged";
    if (c.Section("TEXV") == 0 || c.Section("TEXI") == 0) { return false; }
    const int format = c.I32();
    const int flags = c.I32();
    out.width = c.I32();
    out.height = c.I32();
    out.imageWidth = c.I32();
    out.imageHeight = c.I32();
    c.I32();
    const int version = c.Section("TEXB");
    if (!c.ok || version < 1 || version > 4) { error = version > 4 ? "container" : error; return false; }
    const int images = c.I32();
    const int file = version >= 3 ? c.I32() : -1;
    const bool video = version == 4 && c.I32() != 0;
    const bool film = video || file == 35;
    if (!c.ok || images < 1 || images > 256) { return false; }
    out.nearest = (flags & 1) != 0;
    out.clamp = (flags & 2) != 0;
    for (int i = 0; i < images; i++) {
        const int mips = c.I32();
        if (!c.ok || mips < 1 || mips > 20) { return false; }
        for (int m = 0; m < mips; m++) {
            const int w = c.I32();
            const int h = c.I32();
            const bool packed = version >= 2 && c.I32() == 1;
            const int unpacked = version >= 2 ? c.I32() : 0;
            const int size = c.I32();
            if (size < 0 || !c.Need(static_cast<size_t>(size)) || w < 1 || h < 1 || w > kMaxSide || h > kMaxSide) { return false; }
            const uint8_t* p = data.data() + c.at;
            c.at += static_cast<size_t>(size);
            // 只用最大一级，其余由 GPU 生成。
            if (m > 0) { continue; }
            const size_t pixels = static_cast<size_t>(w) * static_cast<size_t>(h);
            if (pixels > kMaxPixels || (packed && (unpacked < 1 || static_cast<size_t>(unpacked) > kMaxPixels * 4))) { return false; }
            Bytes raw(p, p + size);
            if (packed) {
                Bytes plain(static_cast<size_t>(unpacked));
                if (!Lz4(raw.data(), raw.size(), plain)) { return false; }
                raw = std::move(plain);
            }
            if (film || (raw.size() > 12 && std::memcmp(raw.data() + 4, "ftyp", 4) == 0)) {
                if (raw.size() < 12 || std::memcmp(raw.data() + 4, "ftyp", 4) != 0) { error = "video"; return false; }
                out.width = w;
                out.height = h;
                out.imageWidth = out.imageWidth > 0 ? std::min(out.imageWidth, w) : w;
                out.imageHeight = out.imageHeight > 0 ? std::min(out.imageHeight, h) : h;
                out.video = std::move(raw);
                error.clear();
                return true;
            }
            if (file >= 0) {
                TextureData one;
                if (!LoadImageFile(raw, decode, one)) { error = "image"; return false; }
                if (i == 0) { out.width = one.width; out.height = one.height; }
                out.format = TextureData::Format::RGBA8;
                out.images.push_back(std::move(one.images[0]));
                continue;
            }
            if (i == 0) { out.width = w; out.height = h; }
            const size_t blocks = static_cast<size_t>((w + 3) / 4) * static_cast<size_t>((h + 3) / 4);
            size_t need = 0;
            switch (format) {
                case 0: out.format = TextureData::Format::RGBA8; need = pixels * 4; break;
                case 5: out.format = TextureData::Format::ETC2_RGBA; need = blocks * 16; break;
                case 8: out.format = TextureData::Format::RG8; need = pixels * 2; break;
                case 9: out.format = TextureData::Format::R8; need = pixels; break;
                case 4: case 6: need = blocks * 16; break;
                case 7: need = blocks * 8; break;
                default: error = "format" + std::to_string(format); return false;
            }
            if (raw.size() < need) { return false; }
            raw.resize(need);
            if (format == 4 || format == 6 || format == 7) {
                raw = Bc(raw, w, h, format == 7 ? 1 : format == 6 ? 2 : 3);
                out.format = TextureData::Format::RGBA8;
            }
            out.images.push_back(std::move(raw));
        }
    }
    out.imageWidth = out.imageWidth > 0 ? std::min(out.imageWidth, out.width) : out.width;
    out.imageHeight = out.imageHeight > 0 ? std::min(out.imageHeight, out.height) : out.height;
    if (data.size() - c.at >= 13 && std::memcmp(data.data() + c.at, "TEXS", 4) == 0) {
        const int sprites = c.Section("TEXS");
        const int count = c.I32();
        if (sprites >= 3) { c.I32(); c.I32(); }
        const auto value = [&]() { return sprites == 1 ? static_cast<float>(c.I32()) : c.F32(); };
        for (int i = 0; i < count && i < 4096 && c.ok; i++) {
            SpriteFrame f;
            f.image = c.I32();
            f.seconds = c.F32();
            f.x = value(); f.y = value(); f.ux = value(); f.uy = value(); f.vx = value(); f.vy = value();
            if (c.ok && f.image >= 0 && f.image < static_cast<int>(out.images.size())) { out.frames.push_back(f); }
        }
    }
    error.clear();
    return true;
}
}  // namespace wps
