#include <napi/native_api.h>
#include <cstdint>
#include <limits>
#include <string>
#include "napi_util.h"
#include "clash_rs_bridge.h"

namespace {

void SkipJsonWhitespace(const std::string& json, size_t& pos) {
    while (pos < json.size()) {
        const char ch = json[pos];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            ++pos;
        } else {
            break;
        }
    }
}

bool ParseHex4(const std::string& json, size_t pos, uint32_t& out) {
    if (pos + 4 > json.size()) {
        return false;
    }
    uint32_t value = 0;
    for (size_t i = 0; i < 4; ++i) {
        const char ch = json[pos + i];
        uint32_t digit = 0;
        if (ch >= '0' && ch <= '9') {
            digit = static_cast<uint32_t>(ch - '0');
        } else if (ch >= 'a' && ch <= 'f') {
            digit = static_cast<uint32_t>(10 + (ch - 'a'));
        } else if (ch >= 'A' && ch <= 'F') {
            digit = static_cast<uint32_t>(10 + (ch - 'A'));
        } else {
            return false;
        }
        value = (value << 4) | digit;
    }
    out = value;
    return true;
}

bool AppendUtf8CodePoint(std::string& out, uint32_t cp) {
    // 拒绝 NUL 码点，避免字符串在传入底层 C 接口时被截断。
    if (cp == 0 || cp > 0x10FFFFu) {
        return false;
    }
    if (cp <= 0x7Fu) {
        out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FFu) {
        out.push_back(static_cast<char>(0xC0u | (cp >> 6)));
        out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
    } else if (cp <= 0xFFFFu) {
        out.push_back(static_cast<char>(0xE0u | (cp >> 12)));
        out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
        out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
    } else {
        out.push_back(static_cast<char>(0xF0u | (cp >> 18)));
        out.push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
        out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
        out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
    }
    return true;
}

bool ParseJsonString(const std::string& json, size_t& pos, std::string& out) {
    out.clear();
    if (pos >= json.size() || json[pos] != '"') {
        return false;
    }
    ++pos;
    while (pos < json.size()) {
        const unsigned char uch = static_cast<unsigned char>(json[pos]);
        if (uch == '"') {
            ++pos;
            return true;
        }
        if (uch < 0x20u) {
            return false;
        }
        if (uch != '\\') {
            out.push_back(static_cast<char>(uch));
            ++pos;
            continue;
        }
        ++pos;
        if (pos >= json.size()) {
            return false;
        }
        const char esc = json[pos++];
        switch (esc) {
            case '"': out.push_back('"'); break;
            case '\\': out.push_back('\\'); break;
            case '/': out.push_back('/'); break;
            case 'b': out.push_back('\b'); break;
            case 'f': out.push_back('\f'); break;
            case 'n': out.push_back('\n'); break;
            case 'r': out.push_back('\r'); break;
            case 't': out.push_back('\t'); break;
            case 'u': {
                uint32_t unit = 0;
                if (!ParseHex4(json, pos, unit)) {
                    return false;
                }
                pos += 4;
                if (unit >= 0xD800u && unit <= 0xDBFFu) {
                    if (pos + 6 > json.size() || json[pos] != '\\' || json[pos + 1] != 'u') {
                        return false;
                    }
                    uint32_t low = 0;
                    if (!ParseHex4(json, pos + 2, low) || low < 0xDC00u || low > 0xDFFFu) {
                        return false;
                    }
                    pos += 6;
                    const uint32_t cp = 0x10000u + (((unit - 0xD800u) << 10) | (low - 0xDC00u));
                    if (!AppendUtf8CodePoint(out, cp)) {
                        return false;
                    }
                } else if (unit >= 0xDC00u && unit <= 0xDFFFu) {
                    return false;
                } else if (!AppendUtf8CodePoint(out, unit)) {
                    return false;
                }
                break;
            }
            default:
                return false;
        }
    }
    return false;
}

bool ParseJsonStrictInt(const std::string& json, size_t& pos, int& out) {
    if (pos >= json.size()) {
        return false;
    }
    bool negative = false;
    if (json[pos] == '-') {
        negative = true;
        ++pos;
        if (pos >= json.size()) {
            return false;
        }
    }
    if (json[pos] < '0' || json[pos] > '9') {
        return false;
    }
    int64_t value = 0;
    if (json[pos] == '0') {
        ++pos;
        // 拒绝前导零（如 07897）。
        if (pos < json.size() && json[pos] >= '0' && json[pos] <= '9') {
            return false;
        }
    } else {
        while (pos < json.size() && json[pos] >= '0' && json[pos] <= '9') {
            const int digit = json[pos] - '0';
            if (value > (static_cast<int64_t>(std::numeric_limits<int>::max()) + 1 - digit) / 10) {
                return false;
            }
            value = value * 10 + digit;
            ++pos;
        }
    }
    // 严格拒绝小数、指数及尾部非法字符（例如 7897abc、7897.5）。
    if (pos < json.size()) {
        const char next = json[pos];
        if (next != ' ' && next != '\t' && next != '\r' && next != '\n' && next != ',' && next != '}') {
            return false;
        }
    }
    const int64_t signedValue = negative ? -value : value;
    if (signedValue < std::numeric_limits<int>::min() || signedValue > std::numeric_limits<int>::max()) {
        return false;
    }
    out = static_cast<int>(signedValue);
    return true;
}

bool SkipJsonValue(const std::string& json, size_t& pos, int depth) {
    if (depth > 32) {
        return false;
    }
    SkipJsonWhitespace(json, pos);
    if (pos >= json.size()) {
        return false;
    }
    const char ch = json[pos];
    if (ch == '"') {
        std::string ignored;
        return ParseJsonString(json, pos, ignored);
    }
    if (ch == '{') {
        ++pos;
        SkipJsonWhitespace(json, pos);
        if (pos < json.size() && json[pos] == '}') {
            ++pos;
            return true;
        }
        while (pos < json.size()) {
            SkipJsonWhitespace(json, pos);
            std::string ignoredKey;
            if (!ParseJsonString(json, pos, ignoredKey)) {
                return false;
            }
            SkipJsonWhitespace(json, pos);
            if (pos >= json.size() || json[pos] != ':') {
                return false;
            }
            ++pos;
            if (!SkipJsonValue(json, pos, depth + 1)) {
                return false;
            }
            SkipJsonWhitespace(json, pos);
            if (pos >= json.size()) {
                return false;
            }
            if (json[pos] == '}') {
                ++pos;
                return true;
            }
            if (json[pos] != ',') {
                return false;
            }
            ++pos;
        }
        return false;
    }
    if (ch == '[') {
        ++pos;
        SkipJsonWhitespace(json, pos);
        if (pos < json.size() && json[pos] == ']') {
            ++pos;
            return true;
        }
        while (pos < json.size()) {
            if (!SkipJsonValue(json, pos, depth + 1)) {
                return false;
            }
            SkipJsonWhitespace(json, pos);
            if (pos >= json.size()) {
                return false;
            }
            if (json[pos] == ']') {
                ++pos;
                return true;
            }
            if (json[pos] != ',') {
                return false;
            }
            ++pos;
        }
        return false;
    }
    if (json.compare(pos, 4, "true") == 0) {
        pos += 4;
        return true;
    }
    if (json.compare(pos, 5, "false") == 0) {
        pos += 5;
        return true;
    }
    if (json.compare(pos, 4, "null") == 0) {
        pos += 4;
        return true;
    }
    if (ch == '-' || (ch >= '0' && ch <= '9')) {
        if (json[pos] == '-') {
            ++pos;
        }
        if (pos >= json.size() || json[pos] < '0' || json[pos] > '9') {
            return false;
        }
        if (json[pos] == '0') {
            ++pos;
        } else {
            while (pos < json.size() && json[pos] >= '0' && json[pos] <= '9') {
                ++pos;
            }
        }
        if (pos < json.size() && json[pos] == '.') {
            ++pos;
            if (pos >= json.size() || json[pos] < '0' || json[pos] > '9') {
                return false;
            }
            while (pos < json.size() && json[pos] >= '0' && json[pos] <= '9') {
                ++pos;
            }
        }
        if (pos < json.size() && (json[pos] == 'e' || json[pos] == 'E')) {
            ++pos;
            if (pos < json.size() && (json[pos] == '+' || json[pos] == '-')) {
                ++pos;
            }
            if (pos >= json.size() || json[pos] < '0' || json[pos] > '9') {
                return false;
            }
            while (pos < json.size() && json[pos] >= '0' && json[pos] <= '9') {
                ++pos;
            }
        }
        return true;
    }
    return false;
}

} // namespace

static ClashRsStartOptionsNative ParseStartOptionsJson(const std::string& json) {
    ClashRsStartOptionsNative invalid {};
    invalid.listenPort = 0;

    ClashRsStartOptionsNative options {};
    options.listenPort = 7897;

    size_t pos = 0;
    SkipJsonWhitespace(json, pos);
    if (pos >= json.size() || json[pos] != '{') {
        return invalid;
    }
    ++pos;
    SkipJsonWhitespace(json, pos);
    if (pos < json.size() && json[pos] == '}') {
        ++pos;
        SkipJsonWhitespace(json, pos);
        return pos == json.size() ? options : invalid;
    }

    while (pos < json.size()) {
        SkipJsonWhitespace(json, pos);
        std::string key;
        if (!ParseJsonString(json, pos, key)) {
            return invalid;
        }
        SkipJsonWhitespace(json, pos);
        if (pos >= json.size() || json[pos] != ':') {
            return invalid;
        }
        ++pos;
        SkipJsonWhitespace(json, pos);

        if (key == "configPath" || key == "workDir" || key == "logPath" || key == "listenHost") {
            std::string value;
            if (!ParseJsonString(json, pos, value)) {
                return invalid;
            }
            if (key == "configPath") {
                options.configPath = std::move(value);
            } else if (key == "workDir") {
                options.workDir = std::move(value);
            } else if (key == "logPath") {
                options.logPath = std::move(value);
            } else {
                options.listenHost = std::move(value);
            }
        } else if (key == "listenPort") {
            int port = 0;
            if (!ParseJsonStrictInt(json, pos, port)) {
                return invalid;
            }
            options.listenPort = port;
        } else {
            if (!SkipJsonValue(json, pos, 0)) {
                return invalid;
            }
        }

        SkipJsonWhitespace(json, pos);
        if (pos >= json.size()) {
            return invalid;
        }
        if (json[pos] == '}') {
            ++pos;
            SkipJsonWhitespace(json, pos);
            return pos == json.size() ? options : invalid;
        }
        if (json[pos] != ',') {
            return invalid;
        }
        ++pos;
    }
    return invalid;
}

static napi_value StartClashRs(napi_env env, napi_callback_info info) {
    try {
        size_t argc = 1;
        napi_value args[1] = {nullptr};
        if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc < 1) {
            return MakeResult(env, {false, "INVALID_ARGUMENT", "缺少代理启动参数"});
        }
        std::string optionsJson;
        if (!ReadUtf8Arg(env, args[0], optionsJson)) {
            return MakeResult(env, {false, "INVALID_ARGUMENT", "代理启动参数必须是字符串"});
        }
        return MakeResult(env, StartClashRsRuntime(ParseStartOptionsJson(optionsJson)));
    } catch (...) {
        return MakeResult(env, {false, "START_FAILED", "代理核心启动异常"});
    }
}

static napi_value StopClashRs(napi_env env, napi_callback_info info) {
    (void)info;
    try {
        return MakeResult(env, StopClashRsRuntime());
    } catch (...) {
        return MakeResult(env, {false, "STOP_FAILED", "代理核心停止异常"});
    }
}

static napi_value GetClashRsStatus(napi_env env, napi_callback_info info) {
    (void)info;
    try {
        return MakeResult(env, GetClashRsRuntimeStatus());
    } catch (...) {
        return MakeResult(env, {false, "STATUS_FAILED", "代理状态查询异常"});
    }
}

static napi_value TestClashRsConfig(napi_env env, napi_callback_info info) {
    try {
        size_t argc = 1;
        napi_value args[1] = {nullptr};
        if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc < 1) {
            return MakeResult(env, {false, "INVALID_ARGUMENT", "缺少配置路径"});
        }
        std::string configPath;
        if (!ReadUtf8Arg(env, args[0], configPath)) {
            return MakeResult(env, {false, "INVALID_ARGUMENT", "配置路径必须是字符串"});
        }
        return MakeResult(env, TestClashRsConfigFile(configPath));
    } catch (...) {
        return MakeResult(env, {false, "INVALID_CONFIG", "代理配置检测异常"});
    }
}

static napi_value Test(napi_env env, napi_callback_info info) {
    (void)info;
    napi_value ret = nullptr;
    napi_create_int32(env, 42, &ret);
    return ret;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"startClashRs", nullptr, StartClashRs, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopClashRs", nullptr, StopClashRs, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getClashRsStatus", nullptr, GetClashRsStatus, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"testClashRsConfig", nullptr, TestClashRsConfig, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"test", nullptr, Test, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module proxyModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "proximodule",
    .nm_priv = ((void*)0),
    .reserved = { 0 },
};

extern "C" __attribute__((constructor)) void RegisterProxyModule(void) {
    napi_module_register(&proxyModule);
}
