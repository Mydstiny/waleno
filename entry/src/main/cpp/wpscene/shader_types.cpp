#include "shader_types.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <set>
#include <stdexcept>
#include <vector>

namespace wps {
namespace {
struct Token { std::string text; bool word = false, number = false; };
using Tokens = std::vector<Token>;

bool Start(char c) { return std::isalpha(static_cast<unsigned char>(c)) != 0 || c == '_'; }
bool Part(char c) { return Start(c) || std::isdigit(static_cast<unsigned char>(c)) != 0; }

[[noreturn]] void Fail(const std::string& why) { throw std::runtime_error(why); }

Tokens Scan(const std::string& s) {
    Tokens out;
    for (size_t i = 0; i < s.size();) {
        const char c = s[i];
        if (std::isspace(static_cast<unsigned char>(c)) != 0) { i++; continue; }
        size_t j = i + 1;
        Token t;
        if (Start(c)) {
            while (j < s.size() && Part(s[j])) { j++; }
            t.word = true;
        } else if (std::isdigit(static_cast<unsigned char>(c)) != 0 || (c == '.' && j < s.size() && std::isdigit(static_cast<unsigned char>(s[j])) != 0)) {
            while (j < s.size() && (Part(s[j]) || s[j] == '.' || ((s[j] == '-' || s[j] == '+') && (s[j - 1] == 'e' || s[j - 1] == 'E') && s.compare(i, 2, "0x") != 0))) { j++; }
            t.number = true;
        } else {
            static const char* const twos[] = { "<<=", ">>=", "==", "!=", "<=", ">=", "&&", "||", "^^", "++", "--", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<", ">>", "##" };
            for (const char* two : twos) { const size_t n = std::char_traits<char>::length(two); if (s.compare(i, n, two) == 0) { j = i + n; break; } }
        }
        t.text = s.substr(i, j - i);
        out.push_back(std::move(t));
        i = j;
    }
    return out;
}

// ---- 预处理 ----

struct Macro { bool call = false; std::vector<std::string> names; Tokens body; };

class Preprocessor {
public:
    Tokens Run(const std::string& source) {
        Tokens out;
        std::vector<std::array<bool, 2>> stack;
        const auto live = [&]() { return std::all_of(stack.begin(), stack.end(), [](const auto& s) { return s[0]; }); };
        std::string pending;
        for (size_t at = 0; at <= source.size();) {
            size_t end = source.find('\n', at);
            if (end == std::string::npos) { end = source.size(); }
            std::string line = source.substr(at, end - at);
            at = end + 1;
            while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) { line.pop_back(); }
            if (!line.empty() && line.back() == '\\') { pending += line.substr(0, line.size() - 1) + " "; continue; }
            line = pending + line;
            pending.clear();
            const size_t first = line.find_first_not_of(" \t");
            if (first == std::string::npos) { continue; }
            if (line[first] != '#') {
                if (live()) { const Tokens t = Scan(line); text_.insert(text_.end(), t.begin(), t.end()); }
                continue;
            }
            Tokens t = Scan(line.substr(first + 1));
            if (t.empty()) { continue; }
            const std::string name = t[0].text;
            t.erase(t.begin());
            if (name == "if" || name == "ifdef" || name == "ifndef") {
                const bool on = live() && (name == "if" ? Test(t) : (!t.empty() && macros_.count(t[0].text) != 0) == (name == "ifdef"));
                Flush(out);
                stack.push_back({ on, on });
            } else if (name == "elif" || name == "else") {
                if (stack.empty()) { Fail("else"); }
                Flush(out);
                auto& top = stack.back();
                top[0] = false;
                const bool on = !top[1] && live_below(stack) && (name == "else" || Test(t));
                top[0] = on;
                top[1] = top[1] || on;
            } else if (name == "endif") {
                if (stack.empty()) { Fail("endif"); }
                Flush(out);
                stack.pop_back();
            } else if (live() && name == "define" && !t.empty()) {
                Flush(out);
                Macro m;
                const std::string key = t[0].text;
                const size_t where = line.find(key, line.find("define") + 6) + key.size();
                size_t i = 1;
                if (where < line.size() && line[where] == '(' && t.size() > 1) {
                    m.call = true;
                    for (i = 2; i < t.size() && t[i].text != ")"; i++) { if (t[i].word) { m.names.push_back(t[i].text); } }
                    i++;
                }
                if (i < t.size()) { m.body.assign(t.begin() + static_cast<long>(i), t.end()); }
                macros_[key] = std::move(m);
            } else if (live() && name == "undef" && !t.empty()) { Flush(out); macros_.erase(t[0].text); }
        }
        Flush(out);
        return out;
    }

private:
    static bool live_below(const std::vector<std::array<bool, 2>>& s) {
        return std::all_of(s.begin(), s.end() - 1, [](const auto& i) { return i[0]; });
    }

    void Flush(Tokens& out) {
        const Tokens t = Expand(text_, {}, 0);
        out.insert(out.end(), t.begin(), t.end());
        if (out.size() > 400000) { Fail("size"); }
        text_.clear();
    }

    Tokens Expand(const Tokens& in, const std::set<std::string>& busy, int depth) {
        if (depth > 40) { Fail("macro"); }
        Tokens out;
        for (size_t i = 0; i < in.size(); i++) {
            const auto m = in[i].word && busy.count(in[i].text) == 0 ? macros_.find(in[i].text) : macros_.end();
            if (m == macros_.end() || (m->second.call && (i + 1 >= in.size() || in[i + 1].text != "("))) { out.push_back(in[i]); continue; }
            std::set<std::string> inner = busy;
            inner.insert(in[i].text);
            Tokens body = m->second.body;
            if (m->second.call) {
                std::vector<Tokens> values(1);
                int nest = 0;
                for (i++; i < in.size(); i++) {
                    const std::string& x = in[i].text;
                    if (x == "(" && nest++ == 0) { continue; }
                    if (x == ")" && --nest == 0) { break; }
                    if (x == "," && nest == 1) { values.emplace_back(); continue; }
                    values.back().push_back(in[i]);
                }
                Tokens put;
                for (const Token& b : body) {
                    const auto n = std::find(m->second.names.begin(), m->second.names.end(), b.text);
                    const auto k = static_cast<size_t>(n - m->second.names.begin());
                    if (n == m->second.names.end() || k >= values.size()) { if (b.text != "##") { put.push_back(b); } continue; }
                    const Tokens v = Expand(values[k], busy, depth + 1);
                    put.insert(put.end(), v.begin(), v.end());
                }
                body = std::move(put);
            }
            const Tokens done = Expand(body, inner, depth + 1);
            out.insert(out.end(), done.begin(), done.end());
        }
        return out;
    }

    /** #if 的条件；未定义的名字按 0 计。 */
    bool Test(const Tokens& raw) {
        Tokens t;
        for (size_t i = 0; i < raw.size(); i++) {
            if (raw[i].text != "defined") { t.push_back(raw[i]); continue; }
            const bool wrapped = i + 1 < raw.size() && raw[i + 1].text == "(";
            const size_t n = i + (wrapped ? 2 : 1);
            if (n >= raw.size()) { Fail("defined"); }
            t.push_back({ macros_.count(raw[n].text) != 0 ? "1" : "0", false, true });
            i = n + (wrapped ? 1 : 0);
        }
        cond_ = Expand(t, {}, 0);
        c_ = 0;
        return Value(0) != 0;
    }

    double Value(int level) {
        static const std::vector<std::vector<std::string>> ops = { { "||" }, { "&&" }, { "==", "!=" }, { "<", ">", "<=", ">=" }, { "+", "-" }, { "*", "/", "%" } };
        if (level == static_cast<int>(ops.size())) {
            if (c_ >= cond_.size()) { return 0; }
            const Token t = cond_[c_++];
            if (t.text == "!") { return Value(level) == 0 ? 1 : 0; }
            if (t.text == "-") { return -Value(level); }
            if (t.text == "+") { return Value(level); }
            if (t.text == "(") { const double v = Value(0); if (c_ < cond_.size()) { c_++; } return v; }
            return t.number ? std::atof(t.text.c_str()) : 0;
        }
        double a = Value(level + 1);
        while (c_ < cond_.size()) {
            const std::string o = cond_[c_].text;
            const auto& set = ops[static_cast<size_t>(level)];
            if (std::find(set.begin(), set.end(), o) == set.end()) { break; }
            c_++;
            const double b = Value(level + 1);
            a = o == "||" ? (a != 0 || b != 0) : o == "&&" ? (a != 0 && b != 0) : o == "==" ? a == b : o == "!=" ? a != b : o == "<" ? a < b : o == ">" ? a > b :
                o == "<=" ? a <= b : o == ">=" ? a >= b : o == "+" ? a + b : o == "-" ? a - b : o == "*" ? a * b : b == 0 ? 0 : o == "/" ? a / b :
                static_cast<double>(static_cast<long>(a) % std::max(1L, static_cast<long>(b)));
        }
        return a;
    }

    std::map<std::string, Macro> macros_;
    Tokens text_, cond_;
    size_t c_ = 0;
};

// ---- 类型 ----

/** base：v 无、b 布尔、i 整数、u 无符号、f 浮点、s 采样器、t 结构体、? 未知。rows 为向量长度，cols 大于 1 表示矩阵。 */
struct Type {
    char base = '?';
    int rows = 1, cols = 1;
    bool array = false;
    std::string name;
    bool Known() const { return base != '?' && base != 't' && base != 's' && base != 'v' && !array; }
    bool Scalar() const { return Known() && rows == 1 && cols == 1; }
    bool Vector() const { return Known() && rows > 1 && cols == 1; }
    bool Matrix() const { return Known() && cols > 1; }
    bool operator==(const Type& o) const { return base == o.base && rows == o.rows && cols == o.cols && array == o.array && name == o.name; }
};

Type Make(char base, int rows = 1, int cols = 1) { Type t; t.base = base; t.rows = rows; t.cols = cols; return t; }

std::string Name(const Type& t) {
    if (t.base == 't' || t.base == 's') { return t.name; }
    if (t.cols > 1) { return "mat" + std::to_string(t.cols) + (t.cols != t.rows ? "x" + std::to_string(t.rows) : ""); }
    if (t.rows > 1) { return std::string(t.base == 'f' ? "" : std::string(1, t.base)) + "vec" + std::to_string(t.rows); }
    return t.base == 'f' ? "float" : t.base == 'i' ? "int" : t.base == 'u' ? "uint" : t.base == 'b' ? "bool" : "void";
}

struct Value { std::string text; Type type; bool constant = false, integer = false, place = false; };
struct Signature { Type result; std::vector<Type> in; std::vector<bool> out; };

class Rewriter {
public:
    Rewriter(Tokens tokens, bool fragment, Varyings& varyings) : t_(std::move(tokens)), fragment_(fragment), varyings_(varyings) { t_.push_back({ "", false, false }); }

    std::string Run() {
        scopes_.emplace_back();
        // 先找出被写入的传入量：GLSL ES 不允许修改，改用同名副本。
        FindWrites();
        while (!Is("")) { Global(); }
        std::string start;
        for (const std::string& s : setup_) { start += s; }
        const size_t main = out_.find("void main() {");
        if (main == std::string::npos) { Fail("main"); }
        out_.insert(main + 13, start);
        return out_;
    }

private:
    const Token& Now() const { return t_[at_]; }
    const Token& Peek(size_t n) const { return t_[std::min(at_ + n, t_.size() - 1)]; }
    bool Is(const char* s) const { return t_[at_].text == s; }
    bool Take(const char* s) { if (!Is(s)) { return false; } at_++; return true; }
    void Need(const char* s) { if (!Take(s)) { Fail(std::string("need ") + s + " at " + Now().text + " " + Peek(1).text + " " + Peek(2).text); } }
    std::string Word() { if (!Now().word) { Fail("name at " + Now().text); } return t_[at_++].text; }

    bool TypeOf(const std::string& w, Type& t) const {
        static const std::map<std::string, Type> known = [] {
            std::map<std::string, Type> m = { { "void", Make('v') }, { "float", Make('f') }, { "int", Make('i') }, { "uint", Make('u') }, { "bool", Make('b') }, { "wps_half", Make('f') }, { "wps_fixed", Make('f') }, { "double", Make('f') } };
            for (int r = 2; r <= 4; r++) {
                const std::string n = std::to_string(r);
                m["vec" + n] = Make('f', r); m["ivec" + n] = Make('i', r); m["uvec" + n] = Make('u', r); m["bvec" + n] = Make('b', r); m["mat" + n] = Make('f', r, r);
                for (int c = 2; c <= 4; c++) { m["mat" + std::to_string(c) + "x" + n] = Make('f', r, c); }
            }
            return m;
        }();
        const auto k = known.find(w);
        if (k != known.end()) { t = k->second; return true; }
        if (w.compare(0, 7, "sampler") == 0) { t = Make('s'); t.name = w; return true; }
        if (structs_.count(w) != 0) { t = Make('t'); t.name = w; return true; }
        return false;
    }

    static bool Qualifier(const std::string& w) {
        static const std::set<std::string> q = { "const", "static", "highp", "mediump", "lowp", "in", "out", "inout", "uniform", "wps_flat", "wps_smooth", "flat", "smooth", "centroid", "inline" };
        return q.count(w) != 0;
    }

    void FindWrites() {
        static const std::set<std::string> assigns = { "=", "+=", "-=", "*=", "/=", "%=", "++", "--" };
        std::set<std::string> inputs;
        for (size_t i = 0; i + 2 < t_.size(); i++) {
            if (t_[i].text != "uniform" && t_[i].text != "in") { continue; }
            size_t j = i + 1;
            Type t;
            while (j < t_.size() && Qualifier(t_[j].text)) { j++; }
            // 函数参数里的 in 后面跟着逗号或右括号，不是全局量。
            if (j + 2 < t_.size() && TypeOf(t_[j].text, t) && (t_[j + 2].text == ";" || t_[j + 2].text == ",") && (i == 0 || t_[i - 1].text == ";" || t_[i - 1].text == "}" || t_[i - 1].text == ")")) { inputs.insert(t_[j + 1].text); }
        }
        for (size_t i = 0; i + 1 < t_.size(); i++) {
            if (!t_[i].word || inputs.count(t_[i].text) == 0 || (i > 0 && t_[i - 1].text == ".")) { continue; }
            size_t j = i + 1;
            while (j + 1 < t_.size() && (t_[j].text == "." || t_[j].text == "[")) {
                if (t_[j].text == ".") { j += 2; continue; }
                int nest = 0;
                do { nest += t_[j].text == "[" ? 1 : t_[j].text == "]" ? -1 : 0; j++; } while (nest > 0 && j < t_.size());
            }
            if (assigns.count(t_[j].text) != 0) { shadow_.insert(t_[i].text); }
        }
    }

    // ---- 全局 ----

    void Global() {
        if (Take(";")) { return; }
        if (Is("struct")) { Struct(); return; }
        std::string layout;
        if (Is("layout")) {
            int nest = 0;
            do { nest += Is("(") ? 1 : Is(")") ? -1 : 0; layout += Now().text + " "; at_++; } while (!Is("") && (nest > 0 || Is("(")));
        }
        std::string storage;
        bool constant = false;
        while (Now().word && Qualifier(Now().text)) {
            const std::string q = Word();
            if (q == "uniform" || q == "in" || q == "out") { storage = q; }
            if (q == "const") { constant = true; }
            if (q == "wps_flat" || q == "flat") { layout += "flat "; }
        }
        Type type;
        const std::string typeName = Word();
        if (!TypeOf(typeName, type)) { Fail("type " + typeName); }
        std::string name = Word();
        if (Is("(") && storage.empty()) { Function(type, name); return; }
        for (;;) {
            Type t = type;
            const std::string size = Array(t);
            if (!storage.empty()) { Interface(layout, storage, t, name, size); }
            else {
                std::string init;
                bool fixed = false;
                if (Take("=")) { const Value v = Is("{") ? Braces(t) : Convert(Assignment(), t); init = v.text; fixed = v.constant; }
                scopes_[0][name] = { t, constant && fixed };
                if (init.empty() || fixed) { out_ += (constant && fixed ? "const " : "") + Name(t) + " " + name + size + (init.empty() ? "" : " = " + init) + ";\n"; }
                // GLSL ES 的全局量只能用常量初始化，其余挪到 main 开头。
                else { out_ += Name(t) + " " + name + size + ";\n"; setup_.push_back(name + " = " + init + ";\n"); }
            }
            if (!Take(",")) { break; }
            name = Word();
        }
        Need(";");
    }

    void Interface(const std::string& layout, const std::string& storage, const Type& t, const std::string& name, const std::string& size) {
        if (scopes_[0].count(name) != 0) { return; }
        scopes_[0][name] = { t, false };
        std::string declared = Name(t);
        Type sent = t;
        if (storage == "out" && !fragment_) { varyings_[name] = declared; }
        if (storage == "in" && fragment_ && size.empty()) {
            const auto v = varyings_.find(name);
            if (v == varyings_.end()) {
                // 顶点阶段没有输出的量在桌面端读到 0。
                out_ += declared + " " + name + ";\n";
                setup_.push_back(name + " = " + Name(t) + "(0);\n");
                return;
            }
            if (v->second != declared) { TypeOf(v->second, sent); declared = v->second; }
        }
        if (shadow_.count(name) == 0 && sent == t) { out_ += layout + storage + " " + declared + " " + name + size + ";\n"; return; }
        // 改名声明原量，副本沿用原名。
        out_ += layout + storage + " " + declared + " " + name + size + ";\n";
        const std::string copy = "wpsw_" + name;
        renamed_[name] = copy;
        out_ += Name(t) + " " + copy + size + ";\n";
        setup_.push_back(copy + " = " + Convert({ name, sent, false, false, false }, t).text + ";\n");
    }

    void Struct() {
        Need("struct");
        const std::string name = Word();
        auto& fields = structs_[name];
        Need("{");
        out_ += "struct " + name + " {\n";
        while (!Take("}")) {
            while (Now().word && Qualifier(Now().text)) { at_++; }
            Type type;
            if (!TypeOf(Word(), type)) { Fail("field"); }
            do {
                const std::string field = Word();
                Type t = type;
                const std::string size = Array(t);
                fields[field] = t;
                out_ += "  " + Name(t) + " " + field + size + ";\n";
            } while (Take(","));
            Need(";");
        }
        Need(";");
        out_ += "};\n";
    }

    std::string Array(Type& t) {
        if (!Take("[")) { return ""; }
        std::string size;
        if (!Is("]")) { size = Expression().text; }
        Need("]");
        t.array = true;
        return "[" + size + "]";
    }

    void Function(const Type& result, const std::string& name) {
        Need("(");
        Signature s;
        s.result = result;
        std::map<std::string, Entry> scope;
        std::string head = Name(result) + " " + name + "(";
        if (Is("void") && Peek(1).text == ")") { at_++; }
        while (!Take(")")) {
            std::string way;
            while (Now().word && Qualifier(Now().text)) { const std::string q = Word(); if (q == "out" || q == "inout") { way = q + " "; } }
            Type t;
            if (!TypeOf(Word(), t)) { Fail("parameter"); }
            std::string size = Array(t), n;
            if (Now().word) { n = Word(); size += Array(t); }
            s.in.push_back(t);
            s.out.push_back(!way.empty());
            if (!n.empty()) { scope[n] = { t, false }; }
            head += (s.in.size() > 1 ? ", " : "") + way + Name(t) + (n.empty() ? "" : " " + n) + size;
            if (!Is(")")) { Need(","); }
        }
        head += ")";
        auto& all = functions_[name];
        if (std::none_of(all.begin(), all.end(), [&](const Signature& o) { return o.in == s.in; })) { all.push_back(s); }
        if (Take(";")) { out_ += head + ";\n"; return; }
        if (name == "main") { head = "void main()"; }
        result_ = result;
        scopes_.push_back(std::move(scope));
        out_ += head + " ";
        Block();
        scopes_.pop_back();
    }

    // ---- 语句 ----

    void Block() {
        Need("{");
        out_ += "{\n";
        scopes_.emplace_back();
        while (!Take("}")) { Statement(); }
        scopes_.pop_back();
        out_ += "}\n";
    }

    void Statement() {
        if (++depth_ > 400) { Fail("depth"); }
        struct Leave { int& d; ~Leave() { d--; } } leave{ depth_ };
        const std::string w = Now().text;
        if (w.empty()) { Fail("end"); }
        if (w == "{") { Block(); return; }
        if (Take(";")) { out_ += ";\n"; return; }
        if (w[0] == '[' ) { while (!Take("]")) { if (Is("")) { Fail("attribute"); } at_++; } return; }
        if (w == "if") {
            at_++;
            Need("(");
            const std::string c = Boolean(Expression());
            Need(")");
            out_ += "if (" + c + ") {\n";
            Inner();
            out_ += "}\n";
            if (Take("else")) { out_ += "else {\n"; Inner(); out_ += "}\n"; }
            return;
        }
        if (w == "while") {
            at_++;
            Need("(");
            const std::string c = Boolean(Expression());
            Need(")");
            out_ += "while (" + c + ") {\n";
            Inner();
            out_ += "}\n";
            return;
        }
        if (w == "do") {
            at_++;
            out_ += "do {\n";
            Inner();
            Need("while");
            Need("(");
            out_ += "} while (" + Boolean(Expression()) + ");\n";
            Need(")");
            Need(";");
            return;
        }
        if (w == "for") {
            at_++;
            Need("(");
            scopes_.emplace_back();
            out_ += "for (";
            if (!Take(";")) { Simple(); Need(";"); }
            out_ += "; ";
            if (!Is(";")) { out_ += Boolean(Expression()); }
            Need(";");
            out_ += "; ";
            if (!Is(")")) { out_ += Expression().text; }
            Need(")");
            out_ += ") {\n";
            Inner();
            out_ += "}\n";
            scopes_.pop_back();
            return;
        }
        if (w == "return") {
            at_++;
            if (Take(";")) { out_ += "return;\n"; return; }
            const Value v = Convert(Expression(), result_);
            Need(";");
            out_ += result_.base == 'v' ? "return;\n" : "return " + v.text + ";\n";
            return;
        }
        if (w == "break" || w == "continue" || w == "discard") { at_++; Need(";"); out_ += w + ";\n"; return; }
        Simple();
        Need(";");
        out_ += ";\n";
    }

    void Inner() { scopes_.emplace_back(); Statement(); scopes_.pop_back(); }

    /** 局部声明或表达式，不含分号。 */
    void Simple() {
        size_t i = at_;
        while (t_[i].word && Qualifier(t_[i].text)) { i++; }
        Type type;
        const bool declares = t_[i].word && TypeOf(t_[i].text, type) && (t_[i + 1].word || (t_[i + 1].text == "[" && i > at_));
        if (!declares) { out_ += Expression().text; return; }
        at_ = i + 1;
        std::string text = Name(type) + " ";
        bool first = true;
        do {
            const std::string name = Word();
            Type t = type;
            const std::string size = Array(t);
            std::string init;
            // 变量在自己的初值之后才可见，允许 float x = x * 2 引用外层同名量。
            if (Take("=")) { init = " = " + (Is("{") ? Braces(t) : Convert(Assignment(), t)).text; }
            scopes_.back()[name] = { t, false };
            text += (first ? "" : ", ") + name + size + init;
            first = false;
        } while (Take(","));
        out_ += text;
    }

    Value Braces(const Type& t) {
        Need("{");
        Type one = t;
        one.array = false;
        std::string text = Name(one) + (t.array ? "[]" : "") + "(";
        bool constant = true, first = true;
        while (!Take("}")) {
            const Value v = t.array ? Convert(Is("{") ? Braces(one) : Assignment(), one) : Assignment();
            constant = constant && v.constant;
            text += (first ? "" : ", ") + v.text;
            first = false;
            if (!Is("}")) { Need(","); }
        }
        return { text + ")", t, constant, false, false };
    }

    // ---- 表达式 ----

    static bool Integral(const Type& t) { return t.base == 'i' || t.base == 'u'; }

    static Value Convert(const Value& v, const Type& to) {
        if (v.type == to || !v.type.Known() || !to.Known()) { return v; }
        Value o = v;
        o.type = to;
        o.integer = o.place = false;
        if (v.type.Matrix() || to.Matrix()) {
            if (v.type.Matrix() && to.Matrix()) { o.text = Name(to) + "(" + v.text + ")"; } else { o.type = v.type; }
            return o;
        }
        if (v.type.Vector() && to.Vector() && v.type.rows < to.rows) {
            std::string pad;
            for (int i = v.type.rows; i < to.rows; i++) { pad += ", " + std::string(to.base == 'f' ? "0.0" : "0"); }
            o.text = Name(to) + "(" + v.text + pad + ")";
            return o;
        }
        if (v.type.Vector() && v.type.rows > to.rows) {
            static const char* const cut[] = { "", ".x", ".xy", ".xyz" };
            o.text = "(" + v.text + ")" + cut[to.rows];
            if (v.type.base != to.base) { o.text = Name(to) + "(" + o.text + ")"; }
            return o;
        }
        if (v.integer && to.base == 'f' && to.rows == 1) { o.text = v.text + ".0"; return o; }
        o.text = Name(to) + "(" + v.text + ")";
        return o;
    }

    static std::string Boolean(const Value& v) {
        if (!v.type.Known() || v.type.base == 'b') { return v.text; }
        const Value one = v.type.rows > 1 ? Convert(v, Make(v.type.base)) : v;
        return "((" + one.text + ") != " + (v.type.base == 'f' ? "0.0" : v.type.base == 'u' ? "0u" : "0") + ")";
    }

    /** 让两侧基类型一致、向量等长；返回统一后的基类型。 */
    static void Meet(Value& a, Value& b) {
        if (!a.type.Known() || !b.type.Known()) { return; }
        if (a.type.base == 'b' && b.type.base == 'b') { return; }
        const char base = a.type.base == 'f' || b.type.base == 'f' || a.type.base == 'b' || b.type.base == 'b' ? 'f' : a.type.base == b.type.base ? a.type.base : 'i';
        for (Value* v : { &a, &b }) { if (v->type.base != base) { Type t = v->type; t.base = base; *v = Convert(*v, t); } }
        if (a.type.Vector() && b.type.Vector() && a.type.rows != b.type.rows) {
            const int rows = std::min(a.type.rows, b.type.rows);
            a = Convert(a, Make(base, rows));
            b = Convert(b, Make(base, rows));
        }
    }

    Value Expression() {
        Value v = Assignment();
        while (Take(",")) { const Value n = Assignment(); v = { v.text + ", " + n.text, n.type, false, false, false }; }
        return v;
    }

    Value Assignment() {
        if (++depth_ > 400) { Fail("depth"); }
        struct Leave { int& d; ~Leave() { d--; } } leave{ depth_ };
        Value a = Ternary();
        static const std::set<std::string> ops = { "=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=" };
        if (ops.count(Now().text) == 0) { return a; }
        const std::string op = t_[at_++].text;
        const Value b = Assignment();
        if (op == "=" || !a.type.Known() || !b.type.Known()) { return { a.text + " " + op + " " + Convert(b, a.type).text, a.type, false, false, false }; }
        const Value sum = Binary(a, op.substr(0, op.size() - 1), b);
        // 类型吻合时保留复合赋值，否则展开成普通赋值再转换。
        if (sum.type == a.type && b.type.base == a.type.base && (b.type.Scalar() || b.type == a.type) && op != "%=") { return { a.text + " " + op + " " + b.text, a.type, false, false, false }; }
        return { a.text + " = " + Convert(sum, a.type).text, a.type, false, false, false };
    }

    Value Ternary() {
        Value c = Operators(0);
        if (!Take("?")) { return c; }
        Value a = Assignment();
        Need(":");
        Value b = Assignment();
        Meet(a, b);
        if (a.type.Scalar() && b.type.Vector()) { a = Convert(a, b.type); }
        if (b.type.Scalar() && a.type.Vector()) { b = Convert(b, a.type); }
        return { "(" + Boolean(c) + " ? " + a.text + " : " + b.text + ")", a.type, c.constant && a.constant && b.constant, false, false };
    }

    Value Operators(size_t level) {
        static const std::vector<std::vector<std::string>> ops = { { "||" }, { "^^" }, { "&&" }, { "|" }, { "^" }, { "&" }, { "==", "!=" }, { "<", ">", "<=", ">=" }, { "<<", ">>" }, { "+", "-" }, { "*", "/", "%" } };
        if (level == ops.size()) { return Unary(); }
        Value a = Operators(level + 1);
        while (std::find(ops[level].begin(), ops[level].end(), Now().text) != ops[level].end()) {
            const std::string op = t_[at_++].text;
            a = Binary(a, op, Operators(level + 1));
        }
        return a;
    }

    Value Binary(Value a, const std::string& op, Value b) {
        const bool constant = a.constant && b.constant;
        if (op == "||" || op == "&&" || op == "^^") { return { "(" + Boolean(a) + " " + op + " " + Boolean(b) + ")", Make('b'), constant, false, false }; }
        const bool compare = op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=";
        const bool bits = op == "|" || op == "&" || op == "^" || op == "<<" || op == ">>";
        if (bits) {
            for (Value* v : { &a, &b }) { if (v->type.Known() && !Integral(v->type)) { Type t = v->type; t.base = 'i'; *v = Convert(*v, t); } }
            if (a.type.Known() && b.type.Known() && a.type.base != b.type.base) { Type t = b.type; t.base = a.type.base; b = Convert(b, t); }
            return { "(" + a.text + " " + op + " " + b.text + ")", a.type, constant, false, false };
        }
        // 桌面端两个整数相除仍是整数，但混有浮点时先转浮点。
        Meet(a, b);
        if (compare) {
            if (a.type.Vector() && b.type.Scalar()) { b = Convert(b, a.type); }
            if (b.type.Vector() && a.type.Scalar()) { a = Convert(a, b.type); }
            if (a.type.Vector() && op != "==" && op != "!=") {
                static const std::map<std::string, const char*> names = { { "<", "lessThan" }, { ">", "greaterThan" }, { "<=", "lessThanEqual" }, { ">=", "greaterThanEqual" } };
                return { std::string(names.at(op)) + "(" + a.text + ", " + b.text + ")", Make('b', a.type.rows), constant, false, false };
            }
            return { "(" + a.text + " " + op + " " + b.text + ")", Make('b'), constant, false, false };
        }
        if (a.type.base == 'b' && a.type.Known()) { Type t = a.type; t.base = 'f'; a = Convert(a, t); Type u = b.type; u.base = 'f'; b = Convert(b, u); }
        Type result = a.type;
        if (!a.type.Known() || !b.type.Known()) { result = a.type.Known() ? a.type : b.type; if (!a.type.Known() && !b.type.Known()) { result = Type(); } if (a.type.Known() != b.type.Known()) { result = Type(); } }
        else if (op == "*" && (a.type.Matrix() || b.type.Matrix())) {
            if (a.type.Matrix() && b.type.Vector()) { b = Convert(b, Make('f', a.type.cols)); result = Make('f', a.type.rows); }
            else if (a.type.Vector() && b.type.Matrix()) { a = Convert(a, Make('f', b.type.rows)); result = Make('f', b.type.cols); }
            else if (a.type.Matrix() && b.type.Matrix()) { result = Make('f', a.type.rows, b.type.cols); }
            else { result = a.type.Matrix() ? a.type : b.type; }
        } else if (b.type.Vector() || b.type.Matrix()) { result = b.type; }
        if (op == "%" && result.Known() && result.base == 'f') {
            return { "(" + a.text + " - " + b.text + " * trunc(" + a.text + " / " + b.text + "))", result, constant, false, false };
        }
        return { "(" + a.text + " " + op + " " + b.text + ")", result, constant, false, false };
    }

    Value Unary() {
        if (Is("-") || Is("+") || Is("!") || Is("~") || Is("++") || Is("--")) {
            const std::string op = t_[at_++].text;
            Value v = Unary();
            if (op == "!") { return { "(!" + Boolean(v) + ")", Make('b'), v.constant, false, false }; }
            if (op == "+") { return v; }
            if (v.integer && op == "-") { v.text = "-" + v.text; return v; }
            if (v.type.base == 'b' && v.type.Known()) { Type t = v.type; t.base = 'f'; v = Convert(v, t); }
            return { op.size() == 2 ? op + v.text : "(" + op + v.text + ")", v.type, v.constant && op.size() == 1, false, false };
        }
        return Postfix(Primary());
    }

    Value Primary() {
        if (Take("(")) {
            Type cast;
            // C 风格转换 (float3)x。
            if (Now().word && TypeOf(Now().text, cast) && Peek(1).text == ")") { at_ += 2; const Value v = Unary(); return cast.Known() ? Convert(v, cast) : v; }
            Value v = Expression();
            Need(")");
            if (v.integer) { return v; }
            v.text = "(" + v.text + ")";
            return v;
        }
        if (Now().number) {
            std::string n = t_[at_++].text;
            const bool hex = n.compare(0, 2, "0x") == 0 || n.compare(0, 2, "0X") == 0;
            const bool decimal = !hex && n.find_first_of(".eE") != std::string::npos;
            const char last = n.back();
            if (!hex && (last == 'f' || last == 'F' || last == 'h')) { n.pop_back(); if (!decimal) { n += ".0"; } return { n, Make('f'), true, false, false }; }
            if (decimal) { return { n, Make('f'), true, false, false }; }
            if (last == 'u' || last == 'U') { return { n, Make('u'), true, false, false }; }
            return { n, Make('i'), true, !hex, false };
        }
        const std::string w = Word();
        if (w == "true" || w == "false") { return { w, Make('b'), true, false, false }; }
        Type type;
        if (TypeOf(w, type) && (Is("(") || Is("["))) { return Construct(w, type); }
        if (Is("(")) { return Call(w); }
        for (auto s = scopes_.rbegin(); s != scopes_.rend(); ++s) {
            const auto found = s->find(w);
            if (found == s->end()) { continue; }
            const auto other = s + 1 == scopes_.rend() ? renamed_.find(w) : renamed_.end();
            return { other != renamed_.end() ? other->second : w, found->second.type, found->second.constant, false, true };
        }
        if (w == "gl_Position" || w == "gl_FragCoord") { return { w, Make('f', 4), false, false, true }; }
        if (w == "gl_PointCoord") { return { w, Make('f', 2), false, false, false }; }
        if (w == "gl_VertexID" || w == "gl_InstanceID") { return { w, Make('i'), false, false, false }; }
        if (w == "gl_FrontFacing") { return { w, Make('b'), false, false, false }; }
        Fail("unknown " + w);
    }

    Value Postfix(Value v) {
        for (;;) {
            if (Take(".")) {
                const std::string f = Word();
                if (v.type.base == 't') { const auto& s = structs_[v.type.name]; const auto k = s.find(f); if (k == s.end()) { Fail("field " + f); } v = { v.text + "." + f, k->second, false, false, v.place }; continue; }
                if (f == "length" && Is("(")) { at_++; Need(")"); v = { v.text + ".length()", Make('i'), true, false, false }; continue; }
                if (!v.type.Known()) { v.text += "." + f; v.type = Type(); continue; }
                // 桌面端允许对标量取 .xxx。
                if (v.type.Scalar()) { v = f.size() == 1 ? v : Value{ Name(Make(v.type.base, static_cast<int>(f.size()))) + "(" + v.text + ")", Make(v.type.base, static_cast<int>(f.size())), v.constant, false, false }; continue; }
                v = { v.text + "." + f, Make(v.type.base, static_cast<int>(f.size())), v.constant, false, v.place };
            } else if (Take("[")) {
                Value i = Expression();
                Need("]");
                if (i.type.Known() && !Integral(i.type)) { i = Convert(i, Make('i')); }
                Type t = v.type;
                if (t.array) { t.array = false; } else if (t.cols > 1) { t = Make('f', t.rows); } else if (t.rows > 1) { t = Make(t.base); }
                v = { v.text + "[" + i.text + "]", t, v.constant && i.constant, false, v.place };
            } else if (Is("++") || Is("--")) { v = { v.text + t_[at_++].text, v.type, false, false, false }; }
            else { return v; }
        }
    }

    std::vector<Value> Arguments() {
        std::vector<Value> args;
        Need("(");
        while (!Take(")")) { args.push_back(Assignment()); if (!Is(")")) { Need(","); } }
        return args;
    }

    static Value Joined(const std::string& name, const std::vector<Value>& args, const Type& type, bool constant) {
        std::string text = name + "(";
        for (size_t i = 0; i < args.size(); i++) { text += (i > 0 ? ", " : "") + args[i].text; constant = constant && args[i].constant; }
        return { text + ")", type, constant, false, false };
    }

    Value Construct(const std::string& name, Type type) {
        std::string label = type.base == 't' ? name : Name(type);
        if (Is("[")) {
            Type t = type;
            label += Array(t);
            std::vector<Value> args = Arguments();
            for (Value& a : args) { a = Convert(a, type); }
            return Joined(label, args, t, true);
        }
        std::vector<Value> args = Arguments();
        if (type.base == 't') { return Joined(label, args, type, false); }
        // 分量过多时桌面端会丢弃多余部分。
        int need = type.rows * type.cols, have = 0;
        const bool known = std::all_of(args.begin(), args.end(), [](const Value& a) { return a.type.Known(); });
        if (known && args.size() > 1 && type.cols == 1) {
            for (size_t i = 0; i < args.size(); i++) {
                const int left = need - have;
                if (left <= 0) { args.resize(i); break; }
                if (args[i].type.cols == 1 && args[i].type.rows > left) { args[i] = Convert(args[i], Make(args[i].type.base, left)); }
                have += args[i].type.rows * args[i].type.cols;
            }
            if (have < need) { Value zero{ type.base == 'f' ? "0.0" : "0", Make(type.base == 'f' ? 'f' : 'i'), true, false, false }; for (; have < need; have++) { args.push_back(zero); } }
        } else if (known && args.size() == 1 && type.cols == 1 && args[0].type.Vector() && args[0].type.rows < type.rows) { return Convert(args[0], type); }
        return Joined(label, args, type, true);
    }

    Value Call(const std::string& name) {
        std::vector<Value> args = Arguments();
        const auto own = functions_.find(name);
        if (own != functions_.end()) {
            const Signature* best = nullptr;
            int low = 1 << 20;
            for (const Signature& s : own->second) {
                if (s.in.size() != args.size()) { continue; }
                int cost = 0;
                for (size_t i = 0; i < args.size(); i++) {
                    const Type &a = args[i].type, &b = s.in[i];
                    if (a == b) { continue; }
                    cost += !a.Known() || !b.Known() ? 5 : a.rows == b.rows && a.cols == b.cols ? 1 : a.rows > b.rows ? 20 : 60;
                }
                if (cost < low) { low = cost; best = &s; }
            }
            if (best == nullptr) { Fail("call " + name); }
            for (size_t i = 0; i < args.size(); i++) { if (!best->out[i]) { args[i] = Convert(args[i], best->in[i]); } }
            return Joined(name, args, best->result, false);
        }
        return Builtin(name, args);
    }

    Value Builtin(std::string name, std::vector<Value>& a) {
        static const std::set<std::string> plain = { "radians", "degrees", "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "pow", "exp", "log", "exp2", "log2", "sqrt", "inversesqrt", "abs", "sign", "floor", "trunc", "round", "ceil", "fract",
            "mod", "min", "max", "clamp", "mix", "step", "smoothstep", "normalize", "faceforward", "reflect", "refract", "dFdx", "dFdy", "fwidth" };
        const bool known = std::all_of(a.begin(), a.end(), [](const Value& v) { return v.type.Known(); });
        const auto floats = [&](size_t from) { for (size_t i = from; i < a.size(); i++) { if (a[i].type.Known() && a[i].type.base != 'f') { Type t = a[i].type; t.base = 'f'; a[i] = Convert(a[i], t); } } };
        if (name.compare(0, 7, "texture") == 0 || name == "texelFetch") {
            if (name == "texelFetch") { return Joined(name, a, Make('f', 4), false); }
            if (name == "textureSize") { return Joined(name, a, Make('i', 2), false); }
            floats(1);
            // 着色器只使用二维贴图；坐标多出的分量在桌面端被忽略。
            if (a.size() > 1 && a[1].type.Known() && !a[0].type.name.empty() && a[0].type.name == "sampler2D" && name != "textureProj") { a[1] = a[1].type.Scalar() ? Convert(a[1], Make('f', 2)) : Convert(a[1], Make('f', 2)); }
            for (size_t i = 2; i < a.size(); i++) { if (name != "textureGrad" && a[i].type.Vector()) { a[i] = Convert(a[i], Make('f')); } }
            return Joined(name, a, Make('f', 4), false);
        }
        if (!known) { return Joined(name, a, Type(), false); }
        const bool integers = !a.empty() && std::all_of(a.begin(), a.end(), [](const Value& v) { return Integral(v.type); });
        if (integers && (name == "min" || name == "max" || name == "clamp" || name == "abs" || name == "sign")) {
            for (size_t i = 1; i < a.size(); i++) { if (a[i].type.base != a[0].type.base) { Type t = a[i].type; t.base = a[0].type.base; a[i] = Convert(a[i], t); } }
            return Joined(name, a, a[0].type, true);
        }
        if (name == "any" || name == "all" || name == "not") {
            if (a[0].type.base != 'b') { a[0] = a[0].type.Vector() ? Value{ "notEqual(" + a[0].text + ", " + Name(a[0].type) + "(0))", Make('b', a[0].type.rows), false, false, false } : Value{ Boolean(a[0]), Make('b'), false, false, false }; }
            if (a[0].type.Scalar()) { return { name == "not" ? "!" + a[0].text : a[0].text, Make('b'), false, false, false }; }
            return Joined(name, a, name == "not" ? a[0].type : Make('b'), true);
        }
        if (name == "lessThan" || name == "greaterThan" || name == "lessThanEqual" || name == "greaterThanEqual" || name == "equal" || name == "notEqual") { Meet(a[0], a[1]); return Joined(name, a, Make('b', a[0].type.rows), true); }
        if (name == "transpose" || name == "inverse") { return Joined(name, a, name == "inverse" ? a[0].type : Make('f', a[0].type.cols, a[0].type.rows), true); }
        if (name == "determinant") { return Joined(name, a, Make('f'), true); }
        if (name == "floatBitsToInt" || name == "floatBitsToUint") { return Joined(name, a, Make(name.back() == 't' && name[11] == 'I' ? 'i' : 'u', a[0].type.rows), true); }
        if (name == "intBitsToFloat" || name == "uintBitsToFloat") { return Joined(name, a, Make('f', a[0].type.rows), true); }
        floats(0);
        int rows = 1;
        for (const Value& v : a) { if (v.type.Vector()) { rows = rows == 1 ? v.type.rows : std::min(rows, v.type.rows); } }
        const Type wide = Make('f', rows);
        if (name == "dot" || name == "distance" || name == "length") { for (Value& v : a) { v = Convert(v, wide); } return Joined(name, a, Make('f'), true); }
        if (name == "cross") { for (Value& v : a) { v = Convert(v, Make('f', 3)); } return Joined(name, a, Make('f', 3), true); }
        if (plain.count(name) == 0) { Fail("builtin " + name); }
        for (size_t i = 0; i < a.size(); i++) {
            if (a[i].type.rows == rows || a[i].type.Matrix()) { continue; }
            const bool loose = a[i].type.Scalar() && ((name == "mix" && i == 2) || (name == "refract" && i == 2) || (name == "mod" && i == 1));
            if (!loose) { a[i] = Convert(a[i], wide); }
        }
        if ((name == "dFdx" || name == "dFdy" || name == "fwidth") && !fragment_) { return Convert({ "0.0", Make('f'), true, false, false }, wide); }
        return Joined(name, a, a.empty() || !a[0].type.Matrix() ? wide : a[0].type, true);
    }

    struct Entry { Type type; bool constant = false; };
    Tokens t_;
    size_t at_ = 0;
    int depth_ = 0;
    bool fragment_;
    Varyings& varyings_;
    std::string out_;
    std::vector<std::string> setup_;
    std::vector<std::map<std::string, Entry>> scopes_;
    std::map<std::string, std::map<std::string, Type>> structs_;
    std::map<std::string, std::vector<Signature>> functions_;
    std::map<std::string, std::string> renamed_;
    std::set<std::string> shadow_;
    Type result_;
};
}  // namespace

std::string TypeShader(const std::string& source, bool fragment, Varyings& varyings) {
    try {
        return Rewriter(Preprocessor().Run(source), fragment, varyings).Run();
    } catch (const std::exception& e) {
#ifndef __OHOS__
        if (std::getenv("WPS_DEBUG") != nullptr) { std::fprintf(stderr, "types: %s\n", e.what()); }
#endif
        return "";
    }
}
}  // namespace wps
