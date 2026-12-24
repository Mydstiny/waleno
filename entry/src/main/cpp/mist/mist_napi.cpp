#include "mist.h"

#include <multimedia/image_framework/image/pixelmap_native.h>
#include <napi/native_api.h>

#include <cmath>
#include <cstdlib>

namespace {

constexpr int kMaxSide = 8192;

float Number(napi_env env, napi_value value) {
    double out = 0;
    return napi_get_value_double(env, value, &out) == napi_ok && std::isfinite(out) ? static_cast<float>(out) : 0.0F;
}

napi_value Bool(napi_env env, bool value) {
    napi_value out = nullptr;
    napi_get_boolean(env, value, &out);
    return out;
}

napi_value Nothing(napi_env env) {
    napi_value out = nullptr;
    napi_get_undefined(env, &out);
    return out;
}

napi_value Attach(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = { nullptr };
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    char surface[32] = { 0 };
    size_t length = 0;
    if (argc != 3 || napi_get_value_string_utf8(env, args[0], surface, sizeof(surface), &length) != napi_ok) { return Bool(env, false); }
    const int width = static_cast<int>(Number(env, args[1]));
    const int height = static_cast<int>(Number(env, args[2]));
    const uint64_t id = std::strtoull(surface, nullptr, 10);
    if (id == 0 || width <= 0 || height <= 0 || width > kMaxSide || height > kMaxSide) { return Bool(env, false); }
    Mist::Attach(id, width, height);
    return Bool(env, true);
}

napi_value Detach(napi_env env, napi_callback_info /*info*/) {
    Mist::Detach();
    return Nothing(env);
}

/** 只接受 8 位 RGBA / BGRA；其他格式返回 false，页面改用普通淡入。 */
bool ReadPage(napi_env env, napi_value value, Mist::Picture& page) {
    OH_PixelmapNative* map = nullptr;
    if (OH_PixelmapNative_ConvertPixelmapNativeFromNapi(env, value, &map) != IMAGE_SUCCESS || map == nullptr) { return false; }
    OH_Pixelmap_ImageInfo* about = nullptr;
    bool read = false;
    if (OH_PixelmapImageInfo_Create(&about) == IMAGE_SUCCESS && OH_PixelmapNative_GetImageInfo(map, about) == IMAGE_SUCCESS) {
        uint32_t width = 0;
        uint32_t height = 0;
        int32_t format = 0;
        OH_PixelmapImageInfo_GetWidth(about, &width);
        OH_PixelmapImageInfo_GetHeight(about, &height);
        OH_PixelmapImageInfo_GetPixelFormat(about, &format);
        if (width > 0 && height > 0 && width <= kMaxSide && height <= kMaxSide &&
            (format == PIXEL_FORMAT_RGBA_8888 || format == PIXEL_FORMAT_BGRA_8888)) {
            size_t bytes = static_cast<size_t>(width) * height * 4;
            page.pixels.resize(bytes);
            // 读出的行是紧凑排列的。
            read = OH_PixelmapNative_ReadPixels(map, page.pixels.data(), &bytes) == IMAGE_SUCCESS;
            page.width = static_cast<int>(width);
            page.height = static_cast<int>(height);
            page.stride = page.width * 4;
            page.bgra = format == PIXEL_FORMAT_BGRA_8888;
        }
    }
    if (about != nullptr) { OH_PixelmapImageInfo_Release(about); }
    OH_PixelmapNative_Release(map);
    return read;
}

napi_value Gather(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = { nullptr };
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    uint32_t count = 0;
    if (argc != 2 || napi_get_array_length(env, args[1], &count) != napi_ok || count != Mist::Param::COUNT) { return Bool(env, false); }
    std::vector<float> params(count);
    for (uint32_t i = 0; i < count; i++) {
        napi_value item = nullptr;
        params[i] = napi_get_element(env, args[1], i, &item) == napi_ok ? Number(env, item) : 0.0F;
    }
    Mist::Picture page;
    if (params[Mist::Param::ASPECT] <= 0 || !ReadPage(env, args[0], page)) { return Bool(env, false); }
    Mist::Gather(std::move(page), std::move(params));
    return Bool(env, true);
}

napi_value Reveal(napi_env env, napi_callback_info /*info*/) {
    Mist::Reveal();
    return Nothing(env);
}

napi_value Stop(napi_env env, napi_callback_info /*info*/) {
    Mist::Stop();
    return Nothing(env);
}

napi_value Phase(napi_env env, napi_callback_info /*info*/) {
    napi_value out = nullptr;
    napi_create_int32(env, static_cast<int32_t>(Mist::Now()), &out);
    return out;
}

napi_value Stats(napi_env env, napi_callback_info /*info*/) {
    const Mist::Stats stats = Mist::Last();
    const double numbers[] = { static_cast<double>(stats.frames), stats.average, stats.longest, stats.draw };
    napi_value out = nullptr;
    napi_create_array_with_length(env, 4, &out);
    for (uint32_t i = 0; i < 4; i++) {
        napi_value item = nullptr;
        napi_create_double(env, numbers[i], &item);
        napi_set_element(env, out, i, item);
    }
    return out;
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor methods[] = {
        { "mistAttach", nullptr, Attach, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "mistDetach", nullptr, Detach, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "mistGather", nullptr, Gather, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "mistReveal", nullptr, Reveal, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "mistStop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "mistPhase", nullptr, Phase, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "mistStats", nullptr, Stats, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods);
    return exports;
}

napi_module g_mistModule = { .nm_version = 1, .nm_flags = 0, .nm_filename = nullptr, .nm_register_func = Init,
    .nm_modname = "mist", .nm_priv = nullptr, .reserved = { nullptr } };

}  // namespace

extern "C" __attribute__((constructor)) void RegisterMistModule(void) { napi_module_register(&g_mistModule); }
