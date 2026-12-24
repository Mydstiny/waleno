#include "shader.h"

#include <algorithm>
#include <cctype>
#include <cstring>
#include <set>
#include <sstream>

#include "shader_library.h"
#include "shader_types.h"

namespace wps {
namespace {
bool Word(char c) { return std::isalnum(static_cast<unsigned char>(c)) || c == '_'; }

std::string Trim(const std::string& s) {
    const size_t a = s.find_first_not_of(" \t\r");
    return a == std::string::npos ? "" : s.substr(a, s.find_last_not_of(" \t\r") - a + 1);
}

std::vector<std::string> Lines(const std::string& s) {
    std::vector<std::string> out;
    std::istringstream in(s);
    std::string line;
    while (std::getline(in, line)) { out.push_back(line); }
    return out;
}

const char* BuiltinHeader(const std::string& name) {
    static const std::map<std::string, const char*> headers = {
        { "common.h", kCommon }, { "common_fragment.h", kCommonFragment }, { "common_vertex.h", kCommonVertex },
        { "common_blending.h", kCommonBlending }, { "common_blur.h", kCommonBlur },
        { "common_perspective.h", kCommonPerspective }, { "common_composite.h", kCommonComposite },
        { "common_particles.h", kCommonParticles },
    };
    const auto found = headers.find(name);
    return found == headers.end() ? nullptr : found->second;
}

/** 公共头里的函数多处引用 g_Texture0 等，展开位置放在首个函数之前即可，不能放在全部声明之前。 */
std::string Expand(const Package& package, const std::string& source, std::set<std::string>& seen, int depth) {
    std::string out;
    for (const std::string& line : Lines(source)) {
        const std::string t = Trim(line);
        if (t.compare(0, 8, "#include") == 0) {
            const size_t a = t.find('"');
            const size_t b = a == std::string::npos ? a : t.find('"', a + 1);
            const std::string name = b == std::string::npos ? "" : t.substr(a + 1, b - a - 1);
            std::string text;
            if (depth < 8 && !name.empty() && seen.insert(name).second) {
                if (package.ReadText("shaders/" + name, text)) { out += Expand(package, text, seen, depth + 1); }
                else if (const char* own = BuiltinHeader(name)) {
                    // 合成函数用到混合函数。
                    if (name == "common_composite.h" && seen.insert("common_blending.h").second) { out += std::string("//@header\n") + kCommonBlending + "\n//@end\n"; }
                    out += std::string("//@header\n") + own + "\n//@end\n";
                }
            }
            out += "\n";
            continue;
        }
        if (t.compare(0, 8, "#require") == 0 || t.compare(0, 8, "#version") == 0 || t.compare(0, 10, "precision ") == 0) { continue; }
        out += line + "\n";
    }
    return out;
}

/** 把自带公共头移到最后一个 uniform 声明之后：模糊函数需要先看到 g_Texture0。 */
std::string PlaceHeaders(const std::string& source) {
    std::string headers;
    std::string body;
    bool inside = false;
    int depth = 0;
    size_t after = 0;
    for (const std::string& line : Lines(source)) {
        if (line == "//@header") { inside = true; continue; }
        if (line == "//@end") { inside = false; continue; }
        if (inside) { headers += line + "\n"; continue; }
        body += line + "\n";
        const std::string t = Trim(line);
        if (t.compare(0, 3, "#if") == 0) { depth++; }
        if (t.compare(0, 6, "#endif") == 0) { depth--; }
        const bool declares = t.compare(0, 8, "uniform ") == 0 || t.compare(0, 8, "varying ") == 0 || t.compare(0, 10, "attribute ") == 0;
        // 遇到第一个函数体后不再后移，否则函数会用到尚未定义的公共函数。
        if (depth == 0 && (declares || t.compare(0, 6, "#endif") == 0) && body.find('{', after) == std::string::npos) { after = body.size(); }
        else if (depth == 0 && declares && t.find("//") != std::string::npos && body.find('(', after) == std::string::npos) { after = body.size(); }
    }
    // 自带公共头已符合 GLSL ES，标出范围，字面量改写时跳过。
    if (!headers.empty()) { headers = "#pragma wps_own\n" + headers + "#pragma wps_end\n"; }
    return body.substr(0, after) + headers + body.substr(after);
}

/** 去掉注释，避免注释里的文字参与替换；调用前已取走参数注释。 */
std::string Strip(const std::string& s) {
    std::string out;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '/' && i + 1 < s.size() && s[i + 1] == '/') {
            while (i < s.size() && s[i] != '\n') { i++; }
            out += '\n';
        } else if (s[i] == '/' && i + 1 < s.size() && s[i + 1] == '*') {
            i += 2;
            while (i + 1 < s.size() && !(s[i] == '*' && s[i + 1] == '/')) { if (s[i] == '\n') { out += '\n'; } i++; }
            i++;
        } else { out += s[i]; }
    }
    return out;
}

std::string ReplaceWord(const std::string& s, const std::string& from, const std::string& to) {
    std::string out;
    size_t at = 0;
    for (;;) {
        const size_t hit = s.find(from, at);
        if (hit == std::string::npos) { return out + s.substr(at); }
        const bool whole = (hit == 0 || !Word(s[hit - 1])) && (hit + from.size() >= s.size() || !Word(s[hit + from.size()]));
        out += s.substr(at, hit - at) + (whole ? to : from);
        at = hit + from.size();
    }
}

void ReadAnnotations(const std::string& source, std::vector<ShaderUniform>& uniforms, Combos& combos) {
    for (const std::string& line : Lines(source)) {
        const size_t tag = line.find("[COMBO]");
        if (tag != std::string::npos) {
            Json note;
            const size_t brace = line.find('{', tag);
            if (brace != std::string::npos && Json::Parse(line.substr(brace), note) && note["combo"].IsString()) {
                combos.emplace(note["combo"].text, static_cast<int>(note["default"].Num()));
            }
            continue;
        }
        const std::string t = Trim(line);
        if (t.compare(0, 8, "uniform ") != 0) { continue; }
        std::istringstream in(t.substr(8));
        ShaderUniform u;
        in >> u.type;
        if (u.type == "highp" || u.type == "mediump" || u.type == "lowp") { in >> u.type; }
        in >> u.name;
        u.name = u.name.substr(0, u.name.find_first_of(";[ "));
        if (u.type == "sampler2D" && u.name.compare(0, 9, "g_Texture") == 0) { u.slot = std::atoi(u.name.c_str() + 9); }
        const size_t slashes = t.find("//");
        const size_t brace = slashes == std::string::npos ? slashes : t.find('{', slashes);
        Json note;
        if (brace != std::string::npos && Json::Parse(t.substr(brace), note)) {
            u.material = note["material"].Str();
            u.fallback = note["default"];
            u.combo = note["combo"].Str();
        }
        const auto same = std::find_if(uniforms.begin(), uniforms.end(), [&](const ShaderUniform& o) { return o.name == u.name; });
        if (same == uniforms.end()) { uniforms.push_back(u); }
        else if (same->material.empty() && !u.material.empty()) { *same = u; }
    }
}

/** GLSL ES 遇到未定义的宏会报错，桌面编译器当作 0。 */
std::string DefineMissing(const std::string& source, const Combos& combos) {
    std::set<std::string> defined;
    std::set<std::string> used;
    for (const std::string& line : Lines(source)) {
        const std::string t = Trim(line);
        if (t.compare(0, 8, "#define ") == 0) {
            size_t i = 8;
            while (i < t.size() && t[i] == ' ') { i++; }
            size_t j = i;
            while (j < t.size() && Word(t[j])) { j++; }
            defined.insert(t.substr(i, j - i));
        } else if (t.compare(0, 4, "#if ") == 0 || t.compare(0, 4, "#if(") == 0 || t.compare(0, 5, "#elif") == 0) {
            for (size_t i = t.find_first_of(" ("); i < t.size();) {
                if (!std::isalpha(static_cast<unsigned char>(t[i])) && t[i] != '_') { i++; continue; }
                size_t j = i;
                while (j < t.size() && Word(t[j])) { j++; }
                used.insert(t.substr(i, j - i));
                i = j;
            }
        }
    }
    std::string out;
    for (const std::string& name : used) {
        if (name != "defined" && name != "GLSL" && name != "HLSL" && defined.count(name) == 0 && combos.count(name) == 0) {
            out += "#ifndef " + name + "\n#define " + name + " 0\n#endif\n";
        }
    }
    return out;
}

/** 整数字面量改成浮点；跳过预处理行、下标、整数声明与 for 头。 */
std::string FloatLiterals(const std::string& source) {
    std::string out;
    bool own = false;
    for (const std::string& line : Lines(source)) {
        const std::string t = Trim(line);
        if (t == "#pragma wps_own") { own = true; }
        if (t == "#pragma wps_end") { own = false; }
        if (own || t.empty() || t[0] == '#' || t.compare(0, 4, "int ") == 0 || t.compare(0, 10, "const int ") == 0 || t.compare(0, 3, "for") == 0 ||
            t.compare(0, 6, "layout") == 0) { out += line + "\n"; continue; }
        int bracket = 0;
        for (size_t i = 0; i < line.size();) {
            const char c = line[i];
            if (c == '[') { bracket++; }
            if (c == ']') { bracket--; }
            if (!std::isdigit(static_cast<unsigned char>(c)) || (i > 0 && (Word(line[i - 1]) || line[i - 1] == '.'))) { out += c; i++; continue; }
            size_t j = i;
            while (j < line.size() && std::isdigit(static_cast<unsigned char>(line[j]))) { j++; }
            const bool integer = j >= line.size() || (line[j] != '.' && !Word(line[j]));
            out += line.substr(i, j - i);
            if (integer && bracket == 0) { out += ".0"; }
            i = j;
            // 小数部分和指数（含 1e-6 的符号）原样保留。
            while (!integer && i < line.size() && (Word(line[i]) || line[i] == '.' ||
                ((line[i] == '-' || line[i] == '+') && (line[i - 1] == 'e' || line[i - 1] == 'E')))) { out += line[i++]; }
        }
        out += "\n";
    }
    return out;
}

/** 自带的公共函数已经符合 GLSL ES，不参与字面量改写。 */
struct Stage {
    std::string strict;
    std::string loose;
};

Stage Finish(const std::string& expanded, const std::string& defines, const Combos& combos, bool fragment) {
    std::string body = Strip(PlaceHeaders(expanded));
    body = ReplaceWord(body, "varying", fragment ? "in" : "out");
    body = ReplaceWord(body, "attribute", "in");
    // 桌面 GLSL 允许、GLSL ES 保留的名字。
    for (const char* word : { "sample", "input", "output", "filter", "common", "partition", "active", "patch", "resource", "external", "interface", "half", "fixed", "smooth", "flat" }) {
        body = ReplaceWord(body, word, std::string("wps_") + word);
    }
    std::string head = std::string(kPrelude) + defines + DefineMissing(body, combos);
    if (fragment) {
        body = ReplaceWord(body, "gl_FragColor", "wpsColor");
        head += "#define WPS_FRAGMENT_STAGE 1\nlayout(location = 0) out vec4 wpsColor;\n";
        const auto cut = combos.find("WPS_DISCARD");
        if (cut != combos.end() && cut->second != 0) {
            // 半透明网格写深度时，看不见的边缘不应挡住后面的物体。
            body = ReplaceWord(body, "main", "wpsMain") + "\nvoid main() { wpsMain(); if (wpsColor.a < 0.004) { discard; } }\n";
        }
    }
    return { head + body, head + FloatLiterals(body) };
}
}  // namespace

bool BuildShader(const Package& package, const std::string& name, const Combos& chosen, const std::vector<bool>& bound, ShaderSource& out) {
    std::string vertex;
    std::string fragment;
    static const std::map<std::string, std::pair<const char*, const char*>> own = {
        { "wps/image", { kImageVertex, kImageFragment } }, { "wps/color", { kImageVertex, kColorFragment } },
        { "wps/blend", { kImageVertex, kBlendFragment } }, { "wps/sprite", { kSpriteVertex, kSpriteFragment } },
        { "wps/bright", { kImageVertex, kBrightFragment } }, { "wps/gauss", { kImageVertex, kGaussFragment } },
        { "wps/final", { kImageVertex, kFinalFragment } },
    };
    if (!package.ReadText("shaders/" + name + ".frag", fragment) || !package.ReadText("shaders/" + name + ".vert", vertex)) {
        const bool image = name.compare(0, 12, "genericimage") == 0 || name == "generic";
        const bool color = name == "solidlayer" || name == "flat";
        const auto found = own.find(image ? "wps/image" : color ? "wps/color" : name);
        if (found == own.end()) { return false; }
        vertex = found->second.first;
        fragment = found->second.second;
    }
    std::set<std::string> seenVertex;
    std::set<std::string> seenFragment;
    vertex = Expand(package, vertex, seenVertex, 0);
    fragment = Expand(package, fragment, seenFragment, 0);
    Combos combos;
    out = ShaderSource();
    ReadAnnotations(fragment, out.uniforms, combos);
    ReadAnnotations(vertex, out.uniforms, combos);
    for (const ShaderUniform& u : out.uniforms) {
        if (u.combo.empty()) { continue; }
        const bool on = u.slot >= 0 && u.slot < static_cast<int>(bound.size()) && bound[static_cast<size_t>(u.slot)];
        combos[u.combo] = on ? 1 : 0;
    }
    for (const auto& [key, value] : chosen) {
        std::string upper = key;
        std::transform(upper.begin(), upper.end(), upper.begin(), [](unsigned char c) { return std::toupper(c); });
        combos[upper] = value;
    }
    std::string defines;
    for (const auto& [key, value] : combos) { defines += "#define " + key + " " + std::to_string(value) + "\n"; }
    const Stage v = Finish(vertex, defines, combos, false);
    const Stage f = Finish(fragment, defines, combos, true);
    out.vertex = v.strict;
    out.looseVertex = v.loose;
    out.fragment = f.strict;
    out.looseFragment = f.loose;
    // 类型推导版：预处理后重写，去掉 #version 与精度声明再统一加回。
    static const std::string version = "#version 300 es\nprecision highp float;\nprecision highp int;\nprecision highp sampler2D;\n";
    const auto bare = [](const std::string& s) {
        std::string text;
        for (const std::string& line : Lines(s)) { const std::string t = Trim(line); if (t.compare(0, 8, "#version") != 0 && t.compare(0, 10, "precision ") != 0) { text += line + "\n"; } }
        return text;
    };
    Varyings varyings;
    const std::string typedVertex = TypeShader(bare(v.strict), false, varyings);
    const std::string typedFragment = typedVertex.empty() ? "" : TypeShader(bare(f.strict), true, varyings);
    if (!typedFragment.empty()) { out.typedVertex = version + typedVertex; out.typedFragment = version + typedFragment; }
    return true;
}
}  // namespace wps
