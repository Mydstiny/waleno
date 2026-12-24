#pragma once
#include <napi/native_api.h>
#include <cstring>
#include <new>
#include <string>
#include <vector>

struct NativeResult {
    bool ok;
    std::string code;
    std::string message;
};

inline bool ReadUtf8Arg(napi_env env, napi_value value, std::string& out) {
    napi_valuetype type = napi_undefined;
    if (napi_typeof(env, value, &type) != napi_ok || type != napi_string) {
        return false;
    }
    size_t size = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &size) != napi_ok) {
        return false;
    }
    // 限制单次参数字节上限，防止异常超长字符串耗尽内存。
    constexpr size_t kMaxUtf8ArgBytes = 16u * 1024u * 1024u;
    if (size > kMaxUtf8ArgBytes) {
        return false;
    }
    try {
        std::vector<char> buffer(size + 1, '\0');
        size_t copied = 0;
        if (napi_get_value_string_utf8(env, value, buffer.data(), buffer.size(), &copied) != napi_ok) {
            return false;
        }
        if (copied != size) {
            return false;
        }
        // 拒绝包含内嵌 NUL 的字符串，避免传入底层 C API 时发生静默截断。
        if (std::memchr(buffer.data(), '\0', copied) != nullptr) {
            return false;
        }
        out.assign(buffer.data(), copied);
        return true;
    } catch (const std::bad_alloc&) {
        out.clear();
        return false;
    }
}

inline napi_value MakeResult(napi_env env, const NativeResult& result) {
    napi_value ret = nullptr;
    if (napi_create_object(env, &ret) != napi_ok) {
        return nullptr;
    }

    napi_value okValue = nullptr;
    if (napi_get_boolean(env, result.ok, &okValue) == napi_ok) {
        napi_set_named_property(env, ret, "ok", okValue);
    }

    napi_value codeValue = nullptr;
    if (napi_create_string_utf8(env, result.code.c_str(), result.code.size(), &codeValue) == napi_ok) {
        napi_set_named_property(env, ret, "code", codeValue);
    }

    napi_value messageValue = nullptr;
    if (napi_create_string_utf8(env, result.message.c_str(), result.message.size(), &messageValue) == napi_ok) {
        napi_set_named_property(env, ret, "message", messageValue);
    }

    return ret;
}
