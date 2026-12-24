/**
 * napi_moving_photo.cpp — libmovingphoto.so 的 NAPI 绑定。
 *
 * exportClip(options): Promise<ClipResult>   在异步工作线程执行，不阻塞 ArkUI
 * cancelExport(): void                       请求取消当前导出
 * exportProgress(): number                   当前进度 0..1
 */
#include <napi/native_api.h>
#include <cmath>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <vector>
#include <string>
#include "clip_exporter.h"
#include "video_color_prepare.h"
#include "video_encoder_config.h"
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <unistd.h>
#include "packed_pixel_convert.h"
#include "frame_stream_queue.h"

namespace {

struct AsyncCtx {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  movingclip::ClipRequest req;
  movingclip::ClipResult res;
  bool ownsBusy = false;
};

struct FrameAsyncCtx {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  movingclip::FrameSequenceRequest req;
  movingclip::ClipResult res;
  bool ownsBusy = false;
};

std::atomic<bool> g_busy{false};
int g_headInspectionMode = 1;

napi_value NormalizePackedPixels(napi_env env, napi_callback_info info) {
  size_t argc = 2; napi_value args[2] {};void *input = nullptr;size_t length = 0;double mode = 0;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2 ||
      napi_get_arraybuffer_info(env, args[0], &input, &length) != napi_ok ||
      napi_get_value_double(env, args[1], &mode) != napi_ok || !input || length == 0 ||
      length > 64 * 1024 * 1024 || length % 4 != 0 || !std::isfinite(mode) ||
      mode < 0 || mode > 2 || std::floor(mode) != mode) {
    napi_throw_type_error(env, nullptr, "Invalid packed RGBA buffer or alpha mode");return nullptr;
  }
  movingclip::NormalizePackedRgba(static_cast<uint8_t *>(input), length, static_cast<int>(mode));
  napi_value value;napi_get_undefined(env, &value);return value;
}

napi_value ConvertPackedPixels(napi_env env, napi_callback_info info) {
  size_t argc = 3; napi_value args[3] {};
  void *input = nullptr; size_t length = 0; double width = 0, height = 0;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3 ||
      napi_get_arraybuffer_info(env, args[0], &input, &length) != napi_ok ||
      napi_get_value_double(env, args[1], &width) != napi_ok ||
      napi_get_value_double(env, args[2], &height) != napi_ok ||
      !std::isfinite(width) || !std::isfinite(height) || width < 2 || height < 2 ||
      width > 4096 || height > 4096 || std::fmod(width, 2) != 0 || std::fmod(height, 2) != 0 ||
      !input || length != static_cast<size_t>(width * height * 4)) {
    napi_throw_type_error(env, nullptr, "Invalid packed RGBA dimensions or buffer");return nullptr;
  }
  const size_t pixels = static_cast<size_t>(width * height);
  void *output = nullptr; napi_value value;
  if (napi_create_arraybuffer(env, pixels + pixels / 2, &output, &value) != napi_ok || !output) {
    napi_throw_error(env, nullptr, "Pixel buffer allocation failed");return nullptr;
  }
  movingclip::ConvertPackedRgbaToNv12(static_cast<const uint8_t *>(input),
    static_cast<int>(width), static_cast<int>(height), static_cast<uint8_t *>(output));
  return value;
}

napi_value BlendPackedPixels(napi_env env, napi_callback_info info) {
  size_t argc = 3; napi_value args[3] {};
  void *first = nullptr, *second = nullptr; size_t firstBytes = 0, secondBytes = 0; double mix = 0;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3 ||
      napi_get_arraybuffer_info(env, args[0], &first, &firstBytes) != napi_ok ||
      napi_get_arraybuffer_info(env, args[1], &second, &secondBytes) != napi_ok ||
      napi_get_value_double(env, args[2], &mix) != napi_ok || !std::isfinite(mix) ||
      !first || !second || firstBytes == 0 || firstBytes != secondBytes ||
      firstBytes > 64 * 1024 * 1024 || firstBytes % 4 != 0) {
    napi_throw_type_error(env, nullptr, "Invalid packed RGBA transition buffers or mix");return nullptr;
  }
  void *output = nullptr; napi_value value;
  if (napi_create_arraybuffer(env, firstBytes, &output, &value) != napi_ok || !output) {
    napi_throw_error(env, nullptr, "Transition buffer allocation failed");return nullptr;
  }
  movingclip::BlendPackedRgba(static_cast<const uint8_t *>(first), static_cast<const uint8_t *>(second),
    firstBytes, mix, static_cast<uint8_t *>(output));
  return value;
}

bool IsObjectArg(napi_env env, napi_value value) {
  napi_valuetype type = napi_undefined;
  return napi_typeof(env, value, &type) == napi_ok && type == napi_object;
}

std::string GetString(napi_env env, napi_value obj, const char *key) {
  napi_value v = nullptr;
  if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
    return std::string();
  }
  napi_valuetype type = napi_undefined;
  if (napi_typeof(env, v, &type) != napi_ok || type != napi_string) {
    return std::string();
  }
  size_t len = 0;
  if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) {
    return std::string();
  }
  std::string out(len, '\0');
  size_t copied = 0;
  if (napi_get_value_string_utf8(env, v, &out[0], len + 1, &copied) != napi_ok) {
    return std::string();
  }
  out.resize(copied);
  return out;
}

double GetNumber(napi_env env, napi_value obj, const char *key, double def) {
  napi_value v;
  double out = def;
  if (napi_get_named_property(env, obj, key, &v) == napi_ok) {
    napi_get_value_double(env, v, &out);
  }
  return out;
}

int GetInt(napi_env env, napi_value obj, const char *key, int def) {
  const double value = GetNumber(env, obj, key, static_cast<double>(def));
  if (!std::isfinite(value) || value < static_cast<double>(std::numeric_limits<int>::min()) ||
      value > static_cast<double>(std::numeric_limits<int>::max())) {
    return std::numeric_limits<int>::min();
  }
  return static_cast<int>(value);
}

int64_t GetInt64(napi_env env, napi_value obj, const char *key, int64_t def) {
  const double value = GetNumber(env, obj, key, static_cast<double>(def));
  // JSON/ArkTS numbers are doubles; stay well inside the exactly representable
  // integer range rather than casting a rounded 2^63 value to int64_t.
  constexpr double kSafeInt64 = 9.0e15;
  if (!std::isfinite(value) || value < -kSafeInt64 || value > kSafeInt64) {
    return std::numeric_limits<int64_t>::min();
  }
  return static_cast<int64_t>(value);
}

bool GetBool(napi_env env, napi_value obj, const char *key) {
  napi_value v;
  bool out = false;
  if (napi_get_named_property(env, obj, key, &v) == napi_ok) {
    napi_get_value_bool(env, v, &out);
  }
  return out;
}

void SetProp(napi_env env, napi_value obj, const char *key, napi_value v) {
  napi_set_named_property(env, obj, key, v);
}

struct StreamState {
  uint32_t id = 0;
  napi_env owner = nullptr;
  std::shared_ptr<movingclip::FrameStreamQueue> queue;
};
struct StreamCtx : FrameAsyncCtx { std::shared_ptr<StreamState> session; };
struct PushCtx {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  std::shared_ptr<StreamState> session;
  std::vector<uint8_t> pixels;
  bool ok = false;
};
std::mutex g_streamMutex;
std::shared_ptr<StreamState> g_stream;
uint32_t g_streamId = 0;

napi_value StreamResult(napi_env env, const movingclip::ClipResult &r) {
  napi_value obj, v;napi_create_object(env, &obj);
  napi_get_boolean(env, r.ok, &v);SetProp(env, obj, "ok", v);
  napi_create_string_utf8(env, r.code.c_str(), NAPI_AUTO_LENGTH, &v);SetProp(env, obj, "code", v);
  napi_create_string_utf8(env, r.message.c_str(), NAPI_AUTO_LENGTH, &v);SetProp(env, obj, "message", v);
  napi_create_int32(env, r.frames, &v);SetProp(env, obj, "frames", v);
  napi_create_double(env, static_cast<double>(r.durationMs), &v);SetProp(env, obj, "durationMs", v);
  napi_create_int32(env, r.width, &v);SetProp(env, obj, "width", v);
  napi_create_int32(env, r.height, &v);SetProp(env, obj, "height", v);
  napi_get_boolean(env, r.hasAudio, &v);SetProp(env, obj, "hasAudio", v);return obj;
}

std::shared_ptr<StreamState> FindStream(napi_env env, int id) {
  std::lock_guard<std::mutex> lock(g_streamMutex);
  return g_stream && g_stream->owner == env && id > 0 && g_stream->id == static_cast<uint32_t>(id)
    ? g_stream : nullptr;
}

void CloseStream(const std::shared_ptr<StreamState> &session) {
  session->queue->Abort();
  std::lock_guard<std::mutex> lock(g_streamMutex);
  if (g_stream == session) g_stream.reset();
}

napi_value BeginFrameStream(napi_env env, napi_callback_info info) {
  size_t argc = 2;napi_value args[2] {}, promise, obj, value;
  auto *ctx = new StreamCtx();
  napi_create_promise(env, &ctx->deferred, &promise);
  ctx->res.code = "badArgs";ctx->res.message = "流式帧参数无效";
  bool ownsBusy = false;
  void *header = nullptr;size_t size = 0;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) == napi_ok && argc == 2 &&
      IsObjectArg(env, args[0]) &&
      napi_get_arraybuffer_info(env, args[1], &header, &size) == napi_ok && size == 40 && header) {
    try {
      ctx->session = std::make_shared<StreamState>();
      ctx->session->queue = std::make_shared<movingclip::FrameStreamQueue>(static_cast<uint8_t *>(header), size);
      auto &r = ctx->req;const napi_value o = args[0];
      r.dstPath = GetString(env, o, "dstPath");
      r.outW = GetInt(env, o, "outW", 0);r.outH = GetInt(env, o, "outH", 0);
      r.dstX = GetInt(env, o, "dstX", 0);r.dstY = GetInt(env, o, "dstY", 0);
      r.dstW = GetInt(env, o, "dstW", 0);r.dstH = GetInt(env, o, "dstH", 0);
      r.srcX = GetNumber(env, o, "srcX", 0);r.srcY = GetNumber(env, o, "srcY", 0);
      r.srcW = GetNumber(env, o, "srcW", 0);r.srcH = GetNumber(env, o, "srcH", 0);
      r.fps = GetNumber(env, o, "fps", 0);
      r.extendedTimeline = true;
      r.highFrameRate = GetBool(env, o, "highFrameRate");
      r.highQuality = GetBool(env, o, "highQuality");
      r.coverMs = GetNumber(env, o, "coverMs", 0);r.startEpochMs = GetInt64(env, o, "startEpochMs", 0);
      r.videoId = GetString(env, o, "videoId");
      const bool fpsValid = r.highFrameRate ? (r.fps == 30 || r.fps == 60) : (r.fps >= 0.2 && r.fps <= 30);
      const uint32_t frameCount = ctx->session->queue->Count();
      if (ctx->session->queue->Valid() && fpsValid && frameCount <= (r.highFrameRate ? 18000U : 60U) &&
          frameCount / r.fps <= 300 && !r.dstPath.empty()) {
        if (g_busy.exchange(true)) {
          ctx->res.code = "busy";ctx->res.message = "已有导出任务在进行";
        } else {
          ownsBusy = true;
          movingclip::g_cancel.store(false);movingclip::g_progressPermille.store(0);
          std::lock_guard<std::mutex> lock(g_streamMutex);
          if (g_streamId >= static_cast<uint32_t>(std::numeric_limits<int>::max())) {
            g_busy.store(false);ownsBusy = false;
          } else {
            ctx->session->id = ++g_streamId;ctx->session->owner = env;
            g_stream = ctx->session;ctx->res.code = "pending";
          }
        }
      }
    } catch (...) {
      if (ownsBusy) {
        if (ctx->session) CloseStream(ctx->session);
        g_busy.store(false);
      }
      ctx->res.code = "memory";ctx->res.message = "无法准备流式帧缓冲";
    }
  }
  napi_create_object(env, &obj);napi_create_uint32(env, ctx->res.code == "pending" ? ctx->session->id : 0, &value);
  SetProp(env, obj, "id", value);SetProp(env, obj, "completion", promise);
  if (ctx->res.code != "pending") {
    napi_resolve_deferred(env, ctx->deferred, StreamResult(env, ctx->res));delete ctx;return obj;
  }
  napi_value name;napi_create_string_utf8(env, "movingPhotoFrameStream", NAPI_AUTO_LENGTH, &name);
  const napi_status created = napi_create_async_work(env, nullptr, name,
    [](napi_env, void *data) {
      auto *c = static_cast<StreamCtx *>(data);
      try { c->res = movingclip::ExportFrameSequence(c->req, c->session->queue.get()); }
      catch (...) { c->res.code = "encodeFailed";c->res.message = "流式帧编码失败"; }
      CloseStream(c->session);g_busy.store(false);
    },
    [](napi_env env, napi_status status, void *data) {
      auto *c = static_cast<StreamCtx *>(data);
      if (status != napi_ok && c->res.code == "pending") {
        c->res.code = "cancelled";c->res.message = "已取消";CloseStream(c->session);g_busy.store(false);
      }
      napi_resolve_deferred(env, c->deferred, StreamResult(env, c->res));
      napi_delete_async_work(env, c->work);delete c;
    }, ctx, &ctx->work);
  if (created != napi_ok || napi_queue_async_work(env, ctx->work) != napi_ok) {
    ctx->res.code = "nativeUnavailable";ctx->res.message = "无法启动流式帧编码";
    CloseStream(ctx->session);g_busy.store(false);
    napi_resolve_deferred(env, ctx->deferred, StreamResult(env, ctx->res));
    if (ctx->work) napi_delete_async_work(env, ctx->work);delete ctx;
  }
  return obj;
}

napi_value PushFrameStream(napi_env env, napi_callback_info info) {
  size_t argc = 3;napi_value args[3] {}, promise, value;napi_deferred deferred;
  napi_create_promise(env, &deferred, &promise);
  double id = 0, index = -1;void *bytes = nullptr;size_t size = 0;
  std::shared_ptr<StreamState> session;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) == napi_ok && argc == 3 &&
      napi_get_value_double(env, args[0], &id) == napi_ok && napi_get_value_double(env, args[1], &index) == napi_ok &&
      std::isfinite(id) && id > 0 && id <= std::numeric_limits<int>::max() && std::floor(id) == id &&
      std::isfinite(index) && index >= 0 && index <= 18000 && std::floor(index) == index &&
      napi_get_arraybuffer_info(env, args[2], &bytes, &size) == napi_ok && bytes) session = FindStream(env, static_cast<int>(id));
  if (!session || size != session->queue->FrameBytes() || !session->queue->Reserve(static_cast<uint32_t>(index))) {
    napi_get_boolean(env, false, &value);napi_resolve_deferred(env, deferred, value);return promise;
  }
  PushCtx *ctx = nullptr;
  try {
    ctx = new PushCtx();ctx->deferred = deferred;ctx->session = session;
    ctx->pixels = session->queue->AcquireBuffer();
    ctx->pixels.resize(size);
    std::memcpy(ctx->pixels.data(), bytes, size);
  } catch (...) {
    delete ctx;session->queue->ReleaseReservation();
    napi_get_boolean(env, false, &value);napi_resolve_deferred(env, deferred, value);return promise;
  }
  napi_value name;napi_create_string_utf8(env, "movingPhotoPushFrame", NAPI_AUTO_LENGTH, &name);
  const napi_status created = napi_create_async_work(env, nullptr, name,
    [](napi_env, void *data) {
      auto *c = static_cast<PushCtx *>(data);c->ok = c->session->queue->Push(std::move(c->pixels), movingclip::g_cancel);
    },
    [](napi_env env, napi_status status, void *data) {
      auto *c = static_cast<PushCtx *>(data);c->session->queue->ReleaseReservation();napi_value value;
      napi_get_boolean(env, status == napi_ok && c->ok, &value);napi_resolve_deferred(env, c->deferred, value);
      napi_delete_async_work(env, c->work);delete c;
    }, ctx, &ctx->work);
  if (created != napi_ok || napi_queue_async_work(env, ctx->work) != napi_ok) {
    session->queue->ReleaseReservation();napi_get_boolean(env, false, &value);napi_resolve_deferred(env, deferred, value);
    if (ctx->work) napi_delete_async_work(env, ctx->work);delete ctx;
  }
  return promise;
}

napi_value CancelFrameStream(napi_env env, napi_callback_info info) {
  size_t argc = 1;napi_value arg {};double id = 0;
  if (napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) == napi_ok && argc == 1 &&
      napi_get_value_double(env, arg, &id) == napi_ok && std::isfinite(id) && id > 0 &&
      id <= std::numeric_limits<int>::max() && std::floor(id) == id) {
    auto session = FindStream(env, static_cast<int>(id));
    if (session) { movingclip::g_cancel.store(true);session->queue->Abort(); }
  }
  napi_value value;napi_get_undefined(env, &value);return value;
}

struct ColorAsyncCtx {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  movingclip::VideoColorRequest req;
  movingclip::VideoColorResult res;
  bool ownsJob = false;
};

napi_value ColorResult(napi_env env, const movingclip::VideoColorResult &result) {
  napi_value object;napi_create_object(env, &object);
  const auto boolean = [&](const char *key, bool value) { napi_value v;napi_get_boolean(env, value, &v);SetProp(env, object, key, v); };
  const auto number = [&](const char *key, double value) { napi_value v;napi_create_double(env, value, &v);SetProp(env, object, key, v); };
  const auto string = [&](const char *key, const std::string &value) {
    napi_value v;napi_create_string_utf8(env, value.c_str(), value.size(), &v);SetProp(env, object, key, v);
  };
  boolean("ok", result.ok);boolean("prepared", result.prepared);boolean("hasAudio", result.hasAudio);
  string("code", result.code);string("message", result.message);
  number("timelineOffsetUs", result.timelineOffsetUs);number("sourceDurationUs", result.sourceDurationUs);
  number("firstSourcePtsUs", result.firstSourcePtsUs);number("lastSourcePtsUs", result.lastSourcePtsUs);
  number("frames", result.frames);number("width", result.width);number("height", result.height);
  number("rotation", result.rotation);number("fps", result.fps);number("matrix", result.matrix);
  number("primaries", result.primaries);number("transfer", result.transfer);number("range", result.range);
  number("nativeFormat", result.nativeFormat);number("stage", result.stage);
  number("nativeError", result.nativeError);number("cleanupError", result.cleanupError);
  number("surfaceFrames", result.surfaceFrames);number("zeroSizedSurfaceFrames", result.zeroSizedSurfaceFrames);
  number("convertedFrames", result.convertedFrames);number("encodedFrames", result.encodedFrames);
  return object;
}

napi_value ClipResultObject(napi_env env, const movingclip::ClipResult &res, bool inspectHead) {
  napi_value obj = nullptr;
  napi_create_object(env, &obj);
  napi_value v = nullptr;
  napi_get_boolean(env, res.ok, &v);
  SetProp(env, obj, "ok", v);
  napi_create_string_utf8(env, res.code.c_str(), NAPI_AUTO_LENGTH, &v);
  SetProp(env, obj, "code", v);
  napi_create_string_utf8(env, res.message.c_str(), NAPI_AUTO_LENGTH, &v);
  SetProp(env, obj, "message", v);
  napi_create_int32(env, res.frames, &v);
  SetProp(env, obj, "frames", v);
  napi_create_double(env, static_cast<double>(res.durationMs), &v);
  SetProp(env, obj, "durationMs", v);
  napi_create_int32(env, res.width, &v);
  SetProp(env, obj, "width", v);
  napi_create_int32(env, res.height, &v);
  SetProp(env, obj, "height", v);
  napi_get_boolean(env, res.hasAudio, &v);
  SetProp(env, obj, "hasAudio", v);
  napi_get_boolean(env, res.hdrToneMapped, &v);
  SetProp(env, obj, "hdrToneMapped", v);
  napi_create_int64(env, res.encoderBitrate, &v);
  SetProp(env, obj, "encoderBitrate", v);
  napi_get_boolean(env, res.bitrateFallback, &v);
  SetProp(env, obj, "bitrateFallback", v);
  napi_create_int32(env, res.interpolatedFrames, &v);
  SetProp(env, obj, "interpolatedFrames", v);
  napi_create_string_utf8(env, res.interpolationFallback.c_str(), NAPI_AUTO_LENGTH, &v);
  SetProp(env, obj, "interpolationFallback", v);
  if (inspectHead) {
    napi_create_int32(env, res.maxTransitionMs, &v);SetProp(env, obj, "maxTransitionMs", v);
    napi_create_int32(env, res.headFrames, &v);SetProp(env, obj, "headFrames", v);
    napi_create_int32(env, res.inspectedFrames, &v);SetProp(env, obj, "inspectedFrames", v);
    napi_create_int32(env, res.cachedFrames, &v);SetProp(env, obj, "cachedFrames", v);
    napi_create_int32(env, res.frameBytes, &v);SetProp(env, obj, "frameBytes", v);
    napi_create_double(env, static_cast<double>(res.headMemoryBytes), &v);SetProp(env, obj, "headMemoryBytes", v);
    napi_create_double(env, static_cast<double>(res.headSpoolBytes), &v);SetProp(env, obj, "headSpoolBytes", v);
    napi_get_boolean(env, res.headAnonymous, &v);SetProp(env, obj, "headAnonymous", v);
    napi_create_int32(env, res.headSpoolFallback, &v);SetProp(env, obj, "headSpoolFallback", v);
  }
  return obj;
}

napi_value ProbeMotionCanvas(napi_env env, napi_callback_info info) {
  struct Probe {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    movingclip::EncoderSize size;
    double fps = 0;
    int64_t durationMs = 0;
    bool highQuality = false;
    movingclip::ClipResult result;
  };
  auto ctx = std::make_unique<Probe>();
  napi_value promise = nullptr;
  if (napi_create_promise(env, &ctx->deferred, &promise) != napi_ok) return nullptr;
  const auto reply = [&]() { napi_resolve_deferred(env, ctx->deferred, StreamResult(env, ctx->result));return promise; };
  napi_value args[1] = {};
  size_t argc = 1;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
      !argc || !IsObjectArg(env, args[0])) return reply();
  const auto width = GetInt64(env, args[0], "width", 0);
  const auto height = GetInt64(env, args[0], "height", 0);
  ctx->fps = GetNumber(env, args[0], "fps", 0);
  ctx->durationMs = GetInt64(env, args[0], "durationMs", 0);
  ctx->highQuality = GetBool(env, args[0], "highQuality");
  if (width < 64 || width > 4096 || height < 64 || height > 4096 || width % 2 || height % 2 ||
      !std::isfinite(ctx->fps) || ctx->fps < 0.2 || ctx->fps > 60 || ctx->durationMs < 1 || ctx->durationMs > 300000) {
    return reply();
  }
  if (g_busy.exchange(true)) { ctx->result.code = "busy";return reply(); }
  ctx->size = {static_cast<int>(width), static_cast<int>(height)};
  movingclip::g_cancel.store(false);
  const auto execute = [](napi_env, void *data) {
    auto *probe = static_cast<Probe *>(data);
    try {
      const movingclip::EncoderColor color {0, MATRIX_COEFFICIENT_BT601_525,
        COLOR_PRIMARY_BT709, TRANSFER_CHARACTERISTIC_BT709};
      OH_AVCodec *encoder = movingclip::StartMotionEncoder(probe->size,
        {probe->fps, 1.0, 4000000.0, probe->highQuality, probe->durationMs, true}, color, probe->result);
      if (encoder != nullptr) {
        OH_VideoEncoder_Stop(encoder);
        const int closed = OH_VideoEncoder_Destroy(encoder);
        probe->result.ok = closed == 0 && !movingclip::g_cancel.load();
        probe->result.width = probe->size.width;
        probe->result.height = probe->size.height;
      }
    } catch (...) {
      probe->result.ok = false;
    }
  };
  const auto complete = [](napi_env env, napi_status status, void *data) {
    std::unique_ptr<Probe> probe(static_cast<Probe *>(data));
    if (status != napi_ok) probe->result.ok = false;
    g_busy.store(false);
    napi_resolve_deferred(env, probe->deferred, StreamResult(env, probe->result));
    napi_delete_async_work(env, probe->work);
  };
  napi_value name = nullptr;
  napi_create_string_utf8(env, "motionCanvas", NAPI_AUTO_LENGTH, &name);
  if (napi_create_async_work(env, nullptr, name, execute, complete, ctx.get(), &ctx->work) != napi_ok ||
      napi_queue_async_work(env, ctx->work) != napi_ok) {
    if (ctx->work) napi_delete_async_work(env, ctx->work);
    g_busy.store(false);return reply();
  }
  ctx.release();
  return promise;
}

napi_value PrepareVideoColor(napi_env env, napi_callback_info info) {
  size_t argc = 1;napi_value args[1] {};
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok) argc = 0;
  auto context = std::make_unique<ColorAsyncCtx>();napi_value promise = nullptr;
  if (napi_create_promise(env, &context->deferred, &promise) != napi_ok) return nullptr;
  context->res.code = "badArgs";context->res.message = "缺少颜色预处理参数";
  if (argc < 1 || !IsObjectArg(env, args[0])) {
    napi_resolve_deferred(env, context->deferred, ColorResult(env, context->res));return promise;
  }
  if (g_busy.exchange(true)) {
    context->res.code = "busy";context->res.message = "已有转换任务在进行";
    napi_resolve_deferred(env, context->deferred, ColorResult(env, context->res));return promise;
  }
  context->ownsJob = true;movingclip::g_cancel.store(false);movingclip::g_progressPermille.store(0);
  try {
    context->req.srcPath = GetString(env, args[0], "srcPath");context->req.dstPath = GetString(env, args[0], "dstPath");
    context->req.startMs = GetInt64(env, args[0], "startMs", 0);context->req.endMs = GetInt64(env, args[0], "endMs", 0);
    context->req.keepAudio = GetBool(env, args[0], "keepAudio");
  } catch (...) {
    context->ownsJob = false;g_busy.store(false);
    context->res.code = "memory";context->res.message = "无法读取颜色预处理参数";
    napi_resolve_deferred(env, context->deferred, ColorResult(env, context->res));return promise;
  }
  napi_value name = nullptr;napi_create_string_utf8(env, "videoColorPrepare", NAPI_AUTO_LENGTH, &name);
  const auto execute = [](napi_env, void *data) {
    auto *c = static_cast<ColorAsyncCtx *>(data);
    try {
      c->res = movingclip::PrepareVideoColor(c->req);
    } catch (...) {
      c->res.ok = false;c->res.code = "colorPrepareFailed";c->res.message = "颜色预处理发生内部异常";
    }
    // PrepareVideoColor has finished closing native objects before releasing
    // the job; a queued cancellation is never reset by this worker.
    c->ownsJob = false;g_busy.store(false);
  };
  const auto complete = [](napi_env env, napi_status status, void *data) {
    auto *c = static_cast<ColorAsyncCtx *>(data);
    if (c->ownsJob) { c->ownsJob = false;g_busy.store(false); }
    if (status != napi_ok) {
      if (c->res.ok && c->res.prepared) unlink(c->req.dstPath.c_str());
      c->res.ok = false;c->res.code = "cancelled";c->res.message = "已取消";
    }
    napi_resolve_deferred(env, c->deferred, ColorResult(env, c->res));
    if (c->work != nullptr) napi_delete_async_work(env, c->work);
    delete c;
  };
  if (napi_create_async_work(env, nullptr, name, execute, complete, context.get(), &context->work) != napi_ok ||
      napi_queue_async_work(env, context->work) != napi_ok) {
    context->ownsJob = false;g_busy.store(false);
    context->res.code = "queueFailed";context->res.message = "无法启动颜色预处理";
    if (context->work != nullptr) napi_delete_async_work(env, context->work);
    napi_resolve_deferred(env, context->deferred, ColorResult(env, context->res));return promise;
  }
  context.release();return promise;
}

napi_value ExportClip(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] {};
  void *mode = nullptr;
  if (napi_get_cb_info(env, info, &argc, args, nullptr, &mode) != napi_ok) {
    argc = 0;
  }
  napi_value promise = nullptr;
  auto ctx = std::make_unique<AsyncCtx>();
  if (napi_create_promise(env, &ctx->deferred, &promise) != napi_ok) {
    return nullptr;
  }
  // 参数缺失或类型无效时不要置 busy；否则一次错误调用会永久锁住后续导出。
  if (argc < 1) {
    ctx->res.code = "badArgs";
    ctx->res.message = "缺少参数";
  } else if (!IsObjectArg(env, args[0])) {
    ctx->res.code = "badArgs";
    ctx->res.message = "参数无效";
  } else if (g_busy.exchange(true)) {
    ctx->res.code = "busy";
    ctx->res.message = "已有导出任务在进行";
  } else {
    // Reset on acquisition, before queuing. A cancel arriving before the worker
    // starts must not be erased by that worker.
    ctx->ownsBusy = true;
    movingclip::g_cancel.store(false);
    movingclip::g_progressPermille.store(0);
    try {
      ctx->req.inspectHead = mode == &g_headInspectionMode;
      napi_value o = args[0];
      ctx->req.srcPath = GetString(env, o, "srcPath");
      ctx->req.dstPath = GetString(env, o, "dstPath");
      ctx->req.startMs = GetInt64(env, o, "startMs", 0);
      ctx->req.endMs = GetInt64(env, o, "endMs", 0);
      ctx->req.srcX = GetNumber(env, o, "srcX", 0);
      ctx->req.srcY = GetNumber(env, o, "srcY", 0);
      ctx->req.srcW = GetNumber(env, o, "srcW", 0);
      ctx->req.srcH = GetNumber(env, o, "srcH", 0);
      ctx->req.outW = GetInt(env, o, "outW", 0);
      ctx->req.outH = GetInt(env, o, "outH", 0);
      ctx->req.dstX = GetInt(env, o, "dstX", 0);
      ctx->req.dstY = GetInt(env, o, "dstY", 0);
      ctx->req.dstW = GetInt(env, o, "dstW", 0);
      ctx->req.dstH = GetInt(env, o, "dstH", 0);
      ctx->req.keepAudio = GetBool(env, o, "keepAudio");
      ctx->req.highFrameRate = GetBool(env, o, "highFrameRate");
      ctx->req.maxFps = GetNumber(env, o, "maxFps", 30);
      ctx->req.reuseEncodedCycle = !ctx->req.inspectHead && GetBool(env, o, "reuseEncodedCycle");
      ctx->req.totalDurationMs = GetInt64(env, o, "totalDurationMs", 0);
      ctx->req.systemBudget = GetBool(env, o, "systemBudget");
      ctx->req.highQuality = GetBool(env, o, "highQuality");
      ctx->req.motionBlur = GetNumber(env, o, "motionBlur", 0);
      ctx->req.crossfadeMs = GetInt64(env, o, "crossfadeMs", 0);
      ctx->req.motionInterpolation = GetBool(env, o, "motionInterpolation");
      ctx->req.inputTimelineOffsetUs = GetInt64(env, o, "inputTimelineOffsetUs", 0);
      ctx->req.coverMs = GetNumber(env, o, "coverMs", 0);
      ctx->req.startEpochMs = GetInt64(env, o, "startEpochMs", 0);
      ctx->req.videoId = GetString(env, o, "videoId");
      ctx->res.code = "pending";
    } catch (...) {
      ctx->ownsBusy = false;
      g_busy.store(false);
      ctx->res.code = "memory";
      ctx->res.message = "无法读取导出参数";
    }
  }
  if (ctx->res.code != "pending") {
    napi_resolve_deferred(env, ctx->deferred, ClipResultObject(env, ctx->res, ctx->req.inspectHead));
    return promise;
  }
  napi_value name = nullptr;
  napi_create_string_utf8(env, "movingPhotoExport", NAPI_AUTO_LENGTH, &name);
  const napi_status created = napi_create_async_work(env, nullptr, name,
    [](napi_env, void *data) {
      auto *c = static_cast<AsyncCtx *>(data);
      if (c->res.code == "pending") {
        try {
          // 防止 startMs / endMs 为 INT64_MIN 时做减法触发有符号整数溢出。
          const bool validRange = c->req.startMs >= 0 && c->req.endMs > c->req.startMs;
          const bool repeat = !c->req.inspectHead && (c->req.reuseEncodedCycle || c->req.highFrameRate ||
            (c->req.systemBudget && validRange && c->req.totalDurationMs > c->req.endMs - c->req.startMs));
          c->res = repeat ? movingclip::ExportSmoothTimeline(c->req) : movingclip::ExportClip(c->req);
        } catch (...) {
          c->res.ok = false;
          c->res.code = "exportFailed";
          c->res.message = "视频导出发生内部异常";
        }
        c->ownsBusy = false;
        g_busy.store(false);
      }
    },
    [](napi_env env, napi_status status, void *data) {
      auto *c = static_cast<AsyncCtx *>(data);
      if (c->ownsBusy) {
        c->ownsBusy = false;
        g_busy.store(false);
      }
      if (status != napi_ok) {
        if (c->res.ok && !c->req.inspectHead && !c->req.dstPath.empty()) {
          unlink(c->req.dstPath.c_str());
        }
        c->res.ok = false;
        c->res.code = "cancelled";
        c->res.message = "已取消";
      }
      napi_resolve_deferred(env, c->deferred, ClipResultObject(env, c->res, c->req.inspectHead));
      if (c->work != nullptr) {
        napi_delete_async_work(env, c->work);
      }
      delete c;
    },
    ctx.get(), &ctx->work);
  if (created != napi_ok || napi_queue_async_work(env, ctx->work) != napi_ok) {
    if (ctx->ownsBusy) {
      ctx->ownsBusy = false;
      g_busy.store(false);
    }
    ctx->res.ok = false;
    ctx->res.code = "queueFailed";
    ctx->res.message = "无法启动导出任务";
    if (ctx->work != nullptr) {
      napi_delete_async_work(env, ctx->work);
    }
    napi_resolve_deferred(env, ctx->deferred, ClipResultObject(env, ctx->res, ctx->req.inspectHead));
    return promise;
  }
  ctx.release();
  return promise;
}

napi_value ExportFrameSequence(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1] {};
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok) {
    argc = 0;
  }
  napi_value promise = nullptr;
  auto ctx = std::make_unique<FrameAsyncCtx>();
  if (napi_create_promise(env, &ctx->deferred, &promise) != napi_ok) {
    return nullptr;
  }
  // 参数缺失或类型无效时不要置 busy；否则一次错误调用会永久锁住后续导出。
  if (argc < 1) {
    ctx->res.code = "badArgs";
    ctx->res.message = "缺少参数";
  } else if (!IsObjectArg(env, args[0])) {
    ctx->res.code = "badArgs";
    ctx->res.message = "参数无效";
  } else if (g_busy.exchange(true)) {
    ctx->res.code = "busy";
    ctx->res.message = "已有导出任务在进行";
  } else {
    // 占锁后在主线程同步重置取消与进度标记，避免后台线程覆盖排队期间到达的取消请求。
    ctx->ownsBusy = true;
    movingclip::g_cancel.store(false);
    movingclip::g_progressPermille.store(0);
    try {
      napi_value o = args[0];
      ctx->req.srcPath = GetString(env, o, "srcPath");
      ctx->req.dstPath = GetString(env, o, "dstPath");
      ctx->req.outW = GetInt(env, o, "outW", 0);
      ctx->req.outH = GetInt(env, o, "outH", 0);
      ctx->req.dstX = GetInt(env, o, "dstX", 0);
      ctx->req.dstY = GetInt(env, o, "dstY", 0);
      ctx->req.dstW = GetInt(env, o, "dstW", 0);
      ctx->req.dstH = GetInt(env, o, "dstH", 0);
      ctx->req.srcX = GetNumber(env, o, "srcX", 0);
      ctx->req.srcY = GetNumber(env, o, "srcY", 0);
      ctx->req.srcW = GetNumber(env, o, "srcW", 0);
      ctx->req.srcH = GetNumber(env, o, "srcH", 0);
      ctx->req.fps = GetNumber(env, o, "fps", 30);
      ctx->req.extendedTimeline = GetBool(env, o, "extendedTimeline");
      ctx->req.highFrameRate = GetBool(env, o, "highFrameRate");
      ctx->req.highQuality = GetBool(env, o, "highQuality");
      ctx->req.coverMs = GetNumber(env, o, "coverMs", 0);
      ctx->req.startEpochMs = GetInt64(env, o, "startEpochMs", 0);
      ctx->req.videoId = GetString(env, o, "videoId");
      ctx->res.code = "pending";
    } catch (...) {
      ctx->ownsBusy = false;
      g_busy.store(false);
      ctx->res.code = "memory";
      ctx->res.message = "无法读取帧序列参数";
    }
  }
  if (ctx->res.code != "pending") {
    napi_resolve_deferred(env, ctx->deferred, StreamResult(env, ctx->res));
    return promise;
  }
  napi_value name = nullptr;
  napi_create_string_utf8(env, "movingPhotoExportFrames", NAPI_AUTO_LENGTH, &name);
  const napi_status created = napi_create_async_work(env, nullptr, name,
    [](napi_env, void *data) {
      auto *c = static_cast<FrameAsyncCtx *>(data);
      if (c->res.code == "pending") {
        try {
          c->res = movingclip::ExportFrameSequence(c->req);
        } catch (...) {
          c->res.ok = false;
          c->res.code = "encodeFailed";
          c->res.message = "帧序列编码发生内部异常";
        }
        c->ownsBusy = false;
        g_busy.store(false);
      }
    },
    [](napi_env env, napi_status status, void *data) {
      auto *c = static_cast<FrameAsyncCtx *>(data);
      if (c->ownsBusy) {
        c->ownsBusy = false;
        g_busy.store(false);
      }
      if (status != napi_ok) {
        if (c->res.ok && !c->req.dstPath.empty()) {
          unlink(c->req.dstPath.c_str());
        }
        c->res.ok = false;
        c->res.code = "cancelled";
        c->res.message = "已取消";
      }
      napi_resolve_deferred(env, c->deferred, StreamResult(env, c->res));
      if (c->work != nullptr) {
        napi_delete_async_work(env, c->work);
      }
      delete c;
    },
    ctx.get(), &ctx->work);
  if (created != napi_ok || napi_queue_async_work(env, ctx->work) != napi_ok) {
    if (ctx->ownsBusy) {
      ctx->ownsBusy = false;
      g_busy.store(false);
    }
    ctx->res.ok = false;
    ctx->res.code = "queueFailed";
    ctx->res.message = "无法启动帧序列编码";
    if (ctx->work != nullptr) {
      napi_delete_async_work(env, ctx->work);
    }
    napi_resolve_deferred(env, ctx->deferred, StreamResult(env, ctx->res));
    return promise;
  }
  ctx.release();
  return promise;
}

napi_value CancelExport(napi_env env, napi_callback_info) {
  movingclip::g_cancel.store(true);
  napi_value undef;
  napi_get_undefined(env, &undef);
  return undef;
}

napi_value ExportProgress(napi_env env, napi_callback_info) {
  napi_value v;
  napi_create_double(env, movingclip::g_progressPermille.load() / 1000.0, &v);
  return v;
}

#if defined(WALENO_INTERNAL_PROBES)
/**
 * Invoke the documented system-only @ohos.wallpaper.setVideo export without
 * putting that hidden method into the stable ArkTS SDK surface.  The public
 * API 26 declarations omit setVideo, while some HarmonyOS system images still
 * export it at runtime.  This probe is explicit and user-triggered; failure
 * (normally permission error 202) is returned to ArkTS rather than treated as
 * support.
 */
void ClearPendingException(napi_env env) {
  bool pending = false;
  if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
    napi_value ignored = nullptr;
    napi_get_and_clear_last_exception(env, &ignored);
  }
}

napi_value RejectHiddenVideoCall(napi_env env, int32_t code, const char *message) {
  ClearPendingException(env);
  napi_deferred deferred = nullptr;
  napi_value promise = nullptr;
  if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
    napi_get_undefined(env, &promise);
    return promise;
  }
  napi_value msg = nullptr;
  napi_value error = nullptr;
  napi_create_string_utf8(env, message, NAPI_AUTO_LENGTH, &msg);
  napi_create_error(env, nullptr, msg, &error);
  napi_value codeValue = nullptr;
  napi_create_int32(env, code, &codeValue);
  napi_set_named_property(env, error, "code", codeValue);
  napi_reject_deferred(env, deferred, error);
  return promise;
}

napi_value ProbeHiddenSetVideo(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2] {};
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc < 2) {
    return RejectHiddenVideoCall(env, 401, "hidden-setVideo: source/type 参数缺失");
  }
  size_t sourceLen = 0;
  if (napi_get_value_string_utf8(env, args[0], nullptr, 0, &sourceLen) != napi_ok || sourceLen == 0 || sourceLen > 4096) {
    return RejectHiddenVideoCall(env, 401, "hidden-setVideo: source 无效");
  }
  std::string source;
  try {
    source.resize(sourceLen);
  } catch (...) {
    return RejectHiddenVideoCall(env, 401, "hidden-setVideo: 内存不足");
  }
  size_t copied = 0;
  if (napi_get_value_string_utf8(env, args[0], &source[0], sourceLen + 1, &copied) != napi_ok || copied == 0) {
    return RejectHiddenVideoCall(env, 401, "hidden-setVideo: source 读取失败");
  }
  source.resize(copied);
  int32_t wallpaperType = 1;
  if (napi_get_value_int32(env, args[1], &wallpaperType) != napi_ok) {
    return RejectHiddenVideoCall(env, 401, "hidden-setVideo: wallpaperType 无效");
  }

  napi_value module = nullptr;
  if (napi_load_module(env, "@ohos.wallpaper", &module) != napi_ok) {
    ClearPendingException(env);
    return RejectHiddenVideoCall(env, 404, "hidden-setVideo: @ohos.wallpaper 模块不可加载");
  }
  napi_value method = nullptr;
  if (napi_get_named_property(env, module, "setVideo", &method) != napi_ok) {
    ClearPendingException(env);
    return RejectHiddenVideoCall(env, 404, "hidden-setVideo: 运行时未导出 setVideo");
  }
  napi_valuetype methodType = napi_undefined;
  if (napi_typeof(env, method, &methodType) != napi_ok || methodType != napi_function) {
    ClearPendingException(env);
    return RejectHiddenVideoCall(env, 404, "hidden-setVideo: 运行时 setVideo 不可调用");
  }

  napi_value sourceValue = nullptr;
  napi_value typeValue = nullptr;
  napi_create_string_utf8(env, source.c_str(), source.size(), &sourceValue);
  napi_create_int32(env, wallpaperType, &typeValue);
  napi_value callArgs[2] = { sourceValue, typeValue };
  napi_value result = nullptr;
  if (napi_call_function(env, module, method, 2, callArgs, &result) != napi_ok) {
    ClearPendingException(env);
    return RejectHiddenVideoCall(env, 202, "hidden-setVideo: 系统调用失败");
  }
  return result;
}

#endif

}  // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    {"prepareVideoColor", nullptr, PrepareVideoColor, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"probeMotionCanvas", nullptr, ProbeMotionCanvas, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"normalizePackedRgba", nullptr, NormalizePackedPixels, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"convertPackedRgbaToNv12", nullptr, ConvertPackedPixels, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"blendPackedRgba", nullptr, BlendPackedPixels, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"exportClip", nullptr, ExportClip, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"inspectVideoHead", nullptr, ExportClip, nullptr, nullptr, nullptr, napi_default, &g_headInspectionMode},
    {"exportFrameSequence", nullptr, ExportFrameSequence, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"beginFrameStream", nullptr, BeginFrameStream, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"pushFrameStream", nullptr, PushFrameStream, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"cancelFrameStream", nullptr, CancelFrameStream, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"cancelExport", nullptr, CancelExport, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"exportProgress", nullptr, ExportProgress, nullptr, nullptr, nullptr, napi_default, nullptr},
#if defined(WALENO_INTERNAL_PROBES)
    {"probeHiddenSetVideo", nullptr, ProbeHiddenSetVideo, nullptr, nullptr, nullptr, napi_default, nullptr},
#endif
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}
EXTERN_C_END

static napi_module g_module = {
  .nm_version = 1,
  .nm_flags = 0,
  .nm_filename = nullptr,
  .nm_register_func = Init,
  .nm_modname = "movingphoto",
  .nm_priv = nullptr,
  .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterMovingPhotoModule(void) {
  napi_module_register(&g_module);
}
