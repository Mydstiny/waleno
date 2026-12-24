#include "json.h"

#include <cstdio>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace wps {
namespace {
constexpr int kMaxDepth = 96;

class Reader {
public:
    explicit Reader(const std::string& s) : p_(s.c_str()), end_(s.c_str() + s.size()) {
        if (s.size() >= 3 && std::memcmp(p_, "\xEF\xBB\xBF", 3) == 0) { p_ += 3; }
    }
    bool Value(Json& out, int depth) {
        Space();
        if (p_ >= end_ || depth > kMaxDepth) { return false; }
        switch (*p_) {
            case '{': return Object(out, depth);
            case '[': return Array(out, depth);
            case '"': out.type = Json::Type::String; return String(out.text);
            case 't': out.type = Json::Type::Bool; out.flag = true; return Word("true");
            case 'f': out.type = Json::Type::Bool; return Word("false");
            case 'n': return Word("null");
            default: return Number(out);
        }
    }

private:
    void Space() {
        while (p_ < end_) {
            if (*p_ == ' ' || *p_ == '\t' || *p_ == '\n' || *p_ == '\r') { p_++; continue; }
            if (end_ - p_ >= 2 && p_[0] == '/' && p_[1] == '/') {
                while (p_ < end_ && *p_ != '\n') { p_++; }
                continue;
            }
            if (end_ - p_ >= 2 && p_[0] == '/' && p_[1] == '*') {
                p_ += 2;
                while (end_ - p_ >= 2 && !(p_[0] == '*' && p_[1] == '/')) { p_++; }
                p_ = end_ - p_ >= 2 ? p_ + 2 : end_;
                continue;
            }
            break;
        }
    }
    bool Word(const char* w) {
        const size_t n = std::strlen(w);
        if (static_cast<size_t>(end_ - p_) < n || std::memcmp(p_, w, n) != 0) { return false; }
        p_ += n;
        return true;
    }
    bool Number(Json& out) {
        char* stop = nullptr;
        out.number = std::strtod(p_, &stop);
        if (stop == p_ || stop > end_) { return false; }
        out.type = Json::Type::Number;
        p_ = stop;
        return true;
    }
    static void Utf8(std::string& s, uint32_t c) {
        if (c < 0x80) { s += static_cast<char>(c); return; }
        if (c < 0x800) { s += static_cast<char>(0xC0 | (c >> 6)); }
        else {
            if (c < 0x10000) { s += static_cast<char>(0xE0 | (c >> 12)); }
            else { s += static_cast<char>(0xF0 | (c >> 18)); s += static_cast<char>(0x80 | ((c >> 12) & 63)); }
            s += static_cast<char>(0x80 | ((c >> 6) & 63));
        }
        s += static_cast<char>(0x80 | (c & 63));
    }
    bool Hex(uint32_t& c) {
        if (end_ - p_ < 4) { return false; }
        c = static_cast<uint32_t>(std::strtoul(std::string(p_, 4).c_str(), nullptr, 16));
        p_ += 4;
        return true;
    }
    bool String(std::string& s) {
        p_++;
        s.clear();
        while (p_ < end_ && *p_ != '"') {
            if (*p_ != '\\') { s += *p_++; continue; }
            if (++p_ >= end_) { return false; }
            const char c = *p_++;
            uint32_t u = 0;
            switch (c) {
                case 'n': s += '\n'; break;
                case 't': s += '\t'; break;
                case 'r': s += '\r'; break;
                case 'b': s += '\b'; break;
                case 'f': s += '\f'; break;
                case 'u': {
                    if (!Hex(u)) { return false; }
                    uint32_t low = 0;
                    if (u >= 0xD800 && u < 0xDC00 && end_ - p_ >= 6 && p_[0] == '\\' && p_[1] == 'u') {
                        p_ += 2;
                        if (!Hex(low)) { return false; }
                        u = 0x10000 + ((u - 0xD800) << 10) + ((low - 0xDC00) & 0x3FF);
                    }
                    Utf8(s, u);
                    break;
                }
                default: s += c;
            }
        }
        if (p_ >= end_) { return false; }
        p_++;
        return true;
    }
    bool Array(Json& out, int depth) {
        out.type = Json::Type::Array;
        p_++;
        for (;;) {
            Space();
            if (p_ >= end_) { return false; }
            if (*p_ == ']') { p_++; return true; }
            if (*p_ == ',') { p_++; continue; }
            out.items.emplace_back();
            if (!Value(out.items.back(), depth + 1)) { return false; }
        }
    }
    bool Object(Json& out, int depth) {
        out.type = Json::Type::Object;
        p_++;
        for (;;) {
            Space();
            if (p_ >= end_) { return false; }
            if (*p_ == '}') { p_++; return true; }
            if (*p_ == ',') { p_++; continue; }
            std::string key;
            if (*p_ != '"' || !String(key)) { return false; }
            Space();
            if (p_ >= end_ || *p_ != ':') { return false; }
            p_++;
            Json value;
            if (!Value(value, depth + 1)) { return false; }
            out.fields[key] = std::move(value);
        }
    }
    const char* p_;
    const char* end_;
};
}  // namespace

bool Json::Parse(const std::string& source, Json& out) {
    out = Json();
    return Reader(source).Value(out, 0);
}

const Json& Json::operator[](const std::string& key) const {
    static const Json none;
    if (type != Type::Object) { return none; }
    const auto found = fields.find(key);
    return found == fields.end() ? none : found->second;
}

double Json::Num(double fallback) const {
    if (IsNumber()) { return number; }
    if (type == Type::Bool) { return flag ? 1 : 0; }
    if (IsString()) {
        char* stop = nullptr;
        const double v = std::strtod(text.c_str(), &stop);
        return stop == text.c_str() ? fallback : v;
    }
    return fallback;
}

bool Json::Bool(bool fallback) const {
    if (type == Type::Bool) { return flag; }
    if (IsNumber()) { return number != 0; }
    if (IsString()) { return text == "true" || text == "1"; }
    return fallback;
}

std::vector<float> Json::Floats() const {
    std::vector<float> out;
    if (IsNumber() || type == Type::Bool) { out.push_back(static_cast<float>(Num())); }
    if (IsString()) {
        const char* p = text.c_str();
        for (;;) {
            char* stop = nullptr;
            const float v = std::strtof(p, &stop);
            if (stop == p) { break; }
            out.push_back(v);
            p = stop;
            while (*p == ',' || *p == ' ') { p++; }
        }
    }
    return out;
}

static void Quote(const std::string& s, std::string& out) {
    out += '"';
    for (const char c : s) {
        const auto u = static_cast<unsigned char>(c);
        if (c == '"' || c == '\\') { out += '\\'; out += c; }
        else if (u < 0x20 || c == '<') { char b[8]; std::snprintf(b, sizeof(b), "\\u%04x", u); out += b; }
        else { out += c; }
    }
    out += '"';
}

static void Write(const Json& j, std::string& out) {
    switch (j.type) {
        case Json::Type::Null: out += "null"; break;
        case Json::Type::Bool: out += j.flag ? "true" : "false"; break;
        case Json::Type::Number: {
            if (!std::isfinite(j.number)) { out += "0"; break; }
            char b[40];
            std::snprintf(b, sizeof(b), "%.9g", j.number);
            out += b;
            break;
        }
        case Json::Type::String: Quote(j.text, out); break;
        case Json::Type::Array: {
            out += '[';
            for (size_t i = 0; i < j.items.size(); i++) { if (i > 0) { out += ','; } Write(j.items[i], out); }
            out += ']';
            break;
        }
        case Json::Type::Object: {
            out += '{';
            bool first = true;
            for (const auto& [k, v] : j.fields) { if (!first) { out += ','; } first = false; Quote(k, out); out += ':'; Write(v, out); }
            out += '}';
            break;
        }
    }
}

std::string Json::Dump() const {
    std::string out;
    Write(*this, out);
    return out;
}
}  // namespace wps
