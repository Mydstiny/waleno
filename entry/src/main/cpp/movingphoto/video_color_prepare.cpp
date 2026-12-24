#include "video_color_prepare.h"
#include "video_encoder_config.h"
#include "video_color_policy.h"
#include "clip_exporter.h"
#include "decoder_startup.h"
#include "decoder_codec_config.h"
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/video_processing_engine/video_processing.h>
#include <native_buffer/native_buffer.h>
#include <native_window/external_window.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <dlfcn.h>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <thread>
#include <unistd.h>

namespace movingclip {
namespace {
// Optional public runtime. Never load a vendor SDK stub into the application.
// Keep one successful handle for process lifetime, including callback teardown.
struct VpeApi {
  void *library = nullptr;
  int type = 0;
  const int32_t *scaleType = nullptr;
#define WPE_VPE_API(name) decltype(&name) name = nullptr;
  WPE_VPE_API(OH_VideoProcessing_InitializeEnvironment)
  WPE_VPE_API(OH_VideoProcessing_DeinitializeEnvironment)
  WPE_VPE_API(OH_VideoProcessing_IsColorSpaceConversionSupported)
  WPE_VPE_API(OH_VideoProcessing_Create)
  WPE_VPE_API(OH_VideoProcessing_Destroy)
  WPE_VPE_API(OH_VideoProcessingCallback_Create)
  WPE_VPE_API(OH_VideoProcessingCallback_Destroy)
  WPE_VPE_API(OH_VideoProcessingCallback_BindOnError)
  WPE_VPE_API(OH_VideoProcessingCallback_BindOnNewOutputBuffer)
  WPE_VPE_API(OH_VideoProcessing_RegisterCallback)
  WPE_VPE_API(OH_VideoProcessing_SetSurface)
  WPE_VPE_API(OH_VideoProcessing_GetSurface)
  WPE_VPE_API(OH_VideoProcessing_Start)
  WPE_VPE_API(OH_VideoProcessing_Stop)
  WPE_VPE_API(OH_VideoProcessing_RenderOutputBuffer)
#undef WPE_VPE_API
  bool Load() {
    library = dlopen("libvideo_processing.so", RTLD_NOW | RTLD_LOCAL);
    if (!library) return false;
#define WPE_VPE_LOAD(name) name = reinterpret_cast<decltype(name)>(dlsym(library, #name)); if (!name) return false;
    WPE_VPE_LOAD(OH_VideoProcessing_InitializeEnvironment)
    WPE_VPE_LOAD(OH_VideoProcessing_DeinitializeEnvironment)
    WPE_VPE_LOAD(OH_VideoProcessing_IsColorSpaceConversionSupported)
    WPE_VPE_LOAD(OH_VideoProcessing_Create)
    WPE_VPE_LOAD(OH_VideoProcessing_Destroy)
    WPE_VPE_LOAD(OH_VideoProcessingCallback_Create)
    WPE_VPE_LOAD(OH_VideoProcessingCallback_Destroy)
    WPE_VPE_LOAD(OH_VideoProcessingCallback_BindOnError)
    WPE_VPE_LOAD(OH_VideoProcessingCallback_BindOnNewOutputBuffer)
    WPE_VPE_LOAD(OH_VideoProcessing_RegisterCallback)
    WPE_VPE_LOAD(OH_VideoProcessing_SetSurface)
    WPE_VPE_LOAD(OH_VideoProcessing_GetSurface)
    WPE_VPE_LOAD(OH_VideoProcessing_Start)
    WPE_VPE_LOAD(OH_VideoProcessing_Stop)
    WPE_VPE_LOAD(OH_VideoProcessing_RenderOutputBuffer)
#undef WPE_VPE_LOAD
    auto *value = static_cast<const int32_t *>(dlsym(library, "VIDEO_PROCESSING_TYPE_COLOR_SPACE_CONVERSION"));
    if (!value) return false;
    type = *value;
    scaleType = static_cast<const int32_t *>(dlsym(library, "VIDEO_PROCESSING_TYPE_DETAIL_ENHANCER"));
    return true;
  }
  static VpeApi *Get() {
    static VpeApi *api = []() -> VpeApi * {
      auto value = std::make_unique<VpeApi>();
      if (!value->Load()) { if (value->library) dlclose(value->library);return nullptr; }
      return value.release();
    }();
    return api;
  }
};

int Int(OH_AVFormat *f, const char *key, int fallback = -1) {
  int32_t value = fallback;return f && OH_AVFormat_GetIntValue(f, key, &value) ? value : fallback;
}
int64_t Long(OH_AVFormat *f, const char *key) {
  int64_t value = 0;return f && OH_AVFormat_GetLongValue(f, key, &value) ? value : 0;
}

struct ColorJob {
  VideoColorRequest request;
  VideoColorResult result;
  VpeApi *api = nullptr;
  OH_AVSource *source = nullptr;
  OH_AVDemuxer *demuxer = nullptr;
  OH_AVCodec *decoder = nullptr, *encoder = nullptr;
  OH_AVMuxer *muxer = nullptr;
  OH_AVBuffer *audioBuffer = nullptr;
  OH_VideoProcessing *processor = nullptr, *scaler = nullptr;
  VideoProcessing_Callback *callback = nullptr, *scaleCallback = nullptr;
  OHNativeWindow *input = nullptr, *output = nullptr, *scaleInput = nullptr;
  int srcFd = -1, dstFd = -1, videoTrack = -1, audioTrack = -1, outVideo = -1, outAudio = -1;
  std::string mime;
  struct stat sourceStat {};
  bool decoderStarted = false, encoderStarted = false, processorStarted = false, scalerStarted = false;
  bool environment = false, muxStarted = false, owned = false, heldOutput = false, vivid = false;
  uint32_t heldIndex = 0;
  std::atomic<int> converted {0}, scaled {0}, callbackError {0};
  ColorPtsLedger pts;

  bool Check(int value, int stage) {
    if (value == 0) return true;
    result.stage = stage;result.nativeError = value;return false;
  }
  bool Fail(const char *code, const char *message) {
    result.code = code;result.message = message;return false;
  }
  bool Cancelled() {
    if (!g_cancel.load()) return false;
    Fail("cancelled", "已取消");return true;
  }
  bool CloseDecoder() {
    if (!decoder) return true;
    if (heldOutput) { OH_VideoDecoder_FreeOutputBuffer(decoder, heldIndex);heldOutput = false; }
    if (decoderStarted) { OH_VideoDecoder_Stop(decoder);decoderStarted = false; }
    const int code = OH_VideoDecoder_Destroy(decoder);
    // 无论销毁是否报错都置空句柄，保证幂等且不会二次释放。
    decoder = nullptr;
    if (code != 0) { if (result.cleanupError == 0) result.cleanupError = code;return false; }
    return true;
  }
  // A failed native destroy is not proof that callbacks stopped. Retain the
  // entire heap job at most once and reject further HDR work until restart.
  bool Close() {
    bool clean = true;
    const auto recordCleanupError = [&](int code) {
      if (code != 0) {
        clean = false;
        if (result.cleanupError == 0) result.cleanupError = code;
      }
    };
    // 即使某一项销毁失败，仍继续清理其余彼此独立的原生资源与文件描述符。
    if (!CloseDecoder()) clean = false;
    if (processorStarted && processor) { api->OH_VideoProcessing_Stop(processor);processorStarted = false; }
    if (scalerStarted && scaler) { api->OH_VideoProcessing_Stop(scaler);scalerStarted = false; }
    if (encoderStarted && encoder) { OH_VideoEncoder_Stop(encoder);encoderStarted = false; }
    if (processor) {
      const int code = api->OH_VideoProcessing_Destroy(processor);
      processor = nullptr;
      recordCleanupError(code);
    }
    if (callback) {
      const int code = api->OH_VideoProcessingCallback_Destroy(callback);
      callback = nullptr;
      recordCleanupError(code);
    }
    if (scaler) {
      recordCleanupError(api->OH_VideoProcessing_Destroy(scaler));
      scaler = nullptr;
    }
    if (scaleCallback) {
      recordCleanupError(api->OH_VideoProcessingCallback_Destroy(scaleCallback));
      scaleCallback = nullptr;
    }
    if (encoder) {
      const int code = OH_VideoEncoder_Destroy(encoder);
      encoder = nullptr;
      recordCleanupError(code);
    }
    if (input) { OH_NativeWindow_DestroyNativeWindow(input);input = nullptr; }
    if (scaleInput) { OH_NativeWindow_DestroyNativeWindow(scaleInput);scaleInput = nullptr; }
    if (output) { OH_NativeWindow_DestroyNativeWindow(output);output = nullptr; }
    if (muxer) {
      if (muxStarted) {
        const int stopCode = OH_AVMuxer_Stop(muxer);
        muxStarted = false;
        // 仅在结果仍为成功时更新失败码，不覆盖已有的 cancelled 或前置错误码。
        if (stopCode != 0 && result.ok) {
          Check(stopCode, 80);
          result.ok = false;
          Fail("colorPrepareFailed", "HDR临时文件未完整写入");
        }
      }
      const int code = OH_AVMuxer_Destroy(muxer);
      muxer = nullptr;
      recordCleanupError(code);
    }
    if (audioBuffer) { OH_AVBuffer_Destroy(audioBuffer);audioBuffer = nullptr; }
    if (demuxer) { OH_AVDemuxer_Destroy(demuxer);demuxer = nullptr; }
    if (source) { OH_AVSource_Destroy(source);source = nullptr; }
    if (srcFd >= 0) { close(srcFd);srcFd = -1; }
    if (dstFd >= 0) {
      // 仅在成功路径执行 fsync，失败或取消路径直接关闭并交由外层删除。
      if (result.ok && fsync(dstFd) != 0) {
        result.ok = false;
        Fail("colorPrepareFailed", "HDR临时文件未完整写入");
      }
      close(dstFd);dstFd = -1;
    }
    if (environment) {
      const int code = api->OH_VideoProcessing_DeinitializeEnvironment();
      environment = false;
      recordCleanupError(code);
    }
    return clean;
  }
  bool StorageAvailable() {
    struct stat st {};struct statvfs space {};
    if (dstFd < 0 || fstat(dstFd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size > kColorWorkBytes ||
        fstatvfs(dstFd, &space) != 0 || space.f_frsize == 0 ||
        space.f_bavail < static_cast<uint64_t>(kColorSpaceReserve) / space.f_frsize + 1) {
      return Fail("colorWorkLimit", "HDR转换的临时空间不足，请缩短片段或清理缓存");
    }
    return true;
  }
  bool Write(OH_AVBuffer *buffer, const OH_AVCodecBufferAttr &attr, int track, int stage) {
    struct stat st {};
    // Reserve final MP4 tables before handing bytes to the muxer, rather than
    // discover the limit only after a sample has already exceeded it.
    if (attr.size <= 0 || attr.size > 16 * 1024 * 1024 || fstat(dstFd, &st) != 0 ||
        st.st_size > kColorWorkBytes - attr.size - 8 * 1024 * 1024) {
      return Fail("colorWorkLimit", "HDR临时文件超过处理上限，请缩短片段");
    }
    return Check(OH_AVMuxer_WriteSampleBuffer(muxer, track, buffer), stage);
  }
};
std::mutex colorMutex;
ColorJob *quarantinedJob = nullptr;

void OnError(OH_VideoProcessing *, VideoProcessing_ErrorCode error, void *context) {
  static_cast<ColorJob *>(context)->callbackError.store(static_cast<int>(error));
}
void OnOutput(OH_VideoProcessing *processor, uint32_t index, void *context) {
  auto *job = static_cast<ColorJob *>(context);
  const int code = job->api->OH_VideoProcessing_RenderOutputBuffer(processor, index);
  if (code != 0) job->callbackError.store(code);else job->converted.fetch_add(1);
}
void OnScaledOutput(OH_VideoProcessing *processor, uint32_t index, void *context) {
  auto *job = static_cast<ColorJob *>(context);
  const int code = job->api->OH_VideoProcessing_RenderOutputBuffer(processor, index);
  if (code != 0) { job->callbackError.store(code); }
  else { job->scaled.fetch_add(1); }
}

bool Window(ColorJob &job, OHNativeWindow *window, const VideoProcessing_ColorSpaceInfo &info, int stage) {
  uint8_t metadata = static_cast<uint8_t>(info.metadataType);
  return job.Check(OH_NativeWindow_SetMetadataValue(window, OH_HDR_METADATA_TYPE, 1, &metadata), stage) &&
    job.Check(OH_NativeWindow_NativeWindowHandleOpt(window, SET_FORMAT, info.pixelFormat), stage + 1) &&
    job.Check(OH_NativeWindow_SetColorSpace(window, static_cast<OH_NativeBuffer_ColorSpace>(info.colorSpace)), stage + 2);
}

bool OpenAndProbe(ColorJob &job) {
  auto &r = job.result;
  job.srcFd = open(job.request.srcPath.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
  if (job.srcFd < 0 || fstat(job.srcFd, &job.sourceStat) != 0 || !S_ISREG(job.sourceStat.st_mode) ||
      job.sourceStat.st_size <= 0) return job.Fail("sourceUnreadable", "无法读取源视频");
  job.source = OH_AVSource_CreateWithFD(job.srcFd, 0, job.sourceStat.st_size);
  if (!job.source) return false;
  job.demuxer = OH_AVDemuxer_CreateWithSource(job.source);
  if (!job.demuxer) return false;
  OH_AVFormat *sf = OH_AVSource_GetSourceFormat(job.source);
  const int tracks = Int(sf, OH_MD_KEY_TRACK_COUNT, 0);
  r.sourceDurationUs = Long(sf, OH_MD_KEY_DURATION);
  if (sf) OH_AVFormat_Destroy(sf);
  if (tracks < 1 || tracks > 128) return false;
  for (int i = 0; i < tracks; ++i) {
    OH_AVFormat *tf = OH_AVSource_GetTrackFormat(job.source, i);
    const char *mime = nullptr;
    if (tf) OH_AVFormat_GetStringValue(tf, OH_MD_KEY_CODEC_MIME, &mime);
    if (Int(tf, OH_MD_KEY_TRACK_TYPE) == MEDIA_TYPE_VID && job.videoTrack < 0 && mime) {
      job.videoTrack = i;job.mime = mime;
      r.width = Int(tf, OH_MD_KEY_WIDTH, 0);r.height = Int(tf, OH_MD_KEY_HEIGHT, 0);
      r.rotation = ((Int(tf, OH_MD_KEY_ROTATION, 0) % 360) + 360) % 360;
      r.matrix = Int(tf, OH_MD_KEY_MATRIX_COEFFICIENTS);r.primaries = Int(tf, OH_MD_KEY_COLOR_PRIMARIES);
      r.transfer = Int(tf, OH_MD_KEY_TRANSFER_CHARACTERISTICS);
      r.range = Int(tf, OH_MD_KEY_RANGE_FLAG, 0);
      job.vivid = Int(tf, OH_MD_KEY_VIDEO_IS_HDR_VIVID, 0) == 1;
      if (!OH_AVFormat_GetDoubleValue(tf, OH_MD_KEY_FRAME_RATE, &r.fps)) r.fps = 30;
    } else if (Int(tf, OH_MD_KEY_TRACK_TYPE) == MEDIA_TYPE_AUD && job.audioTrack < 0 && mime &&
        std::string(mime) == OH_AVCODEC_MIMETYPE_AUDIO_AAC) { job.audioTrack = i; }
    if (tf) OH_AVFormat_Destroy(tf);
  }
  if (r.width < 2 || r.height < 2 || r.width > 8192 || r.height > 8192 ||
      static_cast<int64_t>(r.width) * r.height > 33554432 || job.videoTrack < 0 ||
      r.sourceDurationUs <= job.request.startMs * 1000 || !std::isfinite(r.fps) || r.fps <= 0 || r.fps > 240 ||
      (r.rotation != 0 && r.rotation != 90 && r.rotation != 180 && r.rotation != 270)) {
    return job.Fail("colorSourceUnsupported", "视频尺寸、帧率或方向暂不支持颜色预处理");
  }
  if (!job.Check(OH_AVDemuxer_SelectTrackByID(job.demuxer, job.videoTrack), 1) ||
      !job.Check(OH_AVDemuxer_SeekToTime(job.demuxer, job.request.startMs, SEEK_MODE_PREVIOUS_SYNC), 2)) return false;
  job.decoder = OH_VideoDecoder_CreateByMime(job.mime.c_str());
  OH_AVFormat *format = OH_AVFormat_CreateVideoFormat(job.mime.c_str(), r.width, r.height);
  if (!job.decoder || !format) { if (format) OH_AVFormat_Destroy(format);return false; }
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12);
  OH_AVFormat_SetIntValue(format, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
  if (!CopyDecoderCodecConfig(job.source, job.videoTrack, format)) {
    OH_AVFormat_Destroy(format);return job.Fail("colorProbeFailed", "视频解码初始化数据不完整");
  }
  const int configured = OH_VideoDecoder_Configure(job.decoder, format);OH_AVFormat_Destroy(format);
  if (!job.Check(configured, 3) || !job.Check(OH_VideoDecoder_Prepare(job.decoder), 4) ||
      !job.Check(OH_VideoDecoder_Start(job.decoder), 5)) return false;
  job.decoderStarted = true;
  const auto prime = PrimeVideoDecoder(job.decoder, job.demuxer, job.videoTrack, job.request.endMs * 1000, g_cancel);
  if (prime.status != DecoderStartStatus::Ok) {
    return job.Fail(prime.status == DecoderStartStatus::Cancelled ? "cancelled" : "colorProbeFailed",
      prime.status == DecoderStartStatus::Cancelled ? "已取消" : "无法读取视频色彩信息");
  }
  job.heldOutput = true;job.heldIndex = prime.outputIndex;
  if (prime.matrix > 0 && prime.matrix != 2) r.matrix = prime.matrix;
  if (prime.primaries > 0 && prime.primaries != 2) r.primaries = prime.primaries;
  if (prime.transfer > 0 && prime.transfer != 2) r.transfer = prime.transfer;
  if (prime.range == 0 || prime.range == 1) r.range = prime.range;
  OH_AVBuffer *buffer = OH_VideoDecoder_GetOutputBuffer(job.decoder, prime.outputIndex);
  OH_NativeBuffer *native = buffer ? OH_AVBuffer_GetNativeBuffer(buffer) : nullptr;
  if (native) {
    OH_NativeBuffer_Config config {};OH_NativeBuffer_GetConfig(native, &config);
    r.nativeFormat = config.format;OH_NativeBuffer_Unreference(native);
  }
  return job.CloseDecoder();
}

bool CopyAudio(ColorJob &job) {
  if (job.outAudio < 0) return true;
  if (!job.Check(OH_AVDemuxer_UnselectTrackByID(job.demuxer, job.videoTrack), 60) ||
      !job.Check(OH_AVDemuxer_SelectTrackByID(job.demuxer, job.audioTrack), 61) ||
      !job.Check(OH_AVDemuxer_SeekToTime(job.demuxer, std::max<int64_t>(0, job.pts.First() / 1000), SEEK_MODE_PREVIOUS_SYNC), 62)) return false;
  job.audioBuffer = OH_AVBuffer_Create(1024 * 1024);
  if (!job.audioBuffer) return false;
  int64_t previous = -1;
  const int64_t limit = std::min(job.result.sourceDurationUs, job.request.endMs * 1000 + 100000);
  for (int n = 0; n < kColorFrameLimit; ++n) {
    if (job.Cancelled()) return false;
    if ((n & 63) == 0 && !job.StorageAvailable()) return false;
    if (!job.Check(OH_AVDemuxer_ReadSampleBuffer(job.demuxer, job.audioTrack, job.audioBuffer), 63)) return false;
    OH_AVCodecBufferAttr attr {};
    if (!job.Check(OH_AVBuffer_GetBufferAttr(job.audioBuffer, &attr), 64)) return false;
    if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || attr.pts >= limit) return true;
    if (attr.size <= 0 || attr.pts < job.pts.First()) continue;
    attr.pts -= job.pts.First();
    if (attr.pts <= previous) return false;previous = attr.pts;
    if (!job.Check(OH_AVBuffer_SetBufferAttr(job.audioBuffer, &attr), 65) ||
        !job.Write(job.audioBuffer, attr, job.outAudio, 66)) return false;
    job.result.hasAudio = true;
  }
  return job.Fail("colorWorkLimit", "HDR片段的音频样本超过处理上限");
}

bool StartColorEncoder(ColorJob &job, EncoderSize &chosen, const VideoProcessing_ColorSpaceInfo &sdr) {
  const auto &r = job.result;
  const EncoderSize source {r.width, r.height};
  const double duration = (job.request.endMs - job.request.startMs) / 1000.0 + 30.1;
  for (const auto candidate : MotionEncoderCandidateSizes(source, r.fps)) {
    if (!(candidate == source) && job.api->scaleType == nullptr) break;
    const double rate = std::clamp(candidate.width * static_cast<double>(candidate.height) * r.fps * 0.20,
      4000000.0, 40000000.0);
    const int64_t bitRate = static_cast<int64_t>(std::min(rate, kColorWorkBytes * 7.0 / duration));
    for (const int64_t attemptRate : {bitRate, std::max<int64_t>(1000000, bitRate / 2)}) {
      if (job.Cancelled()) return false;
      job.encoder = OH_VideoEncoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
      if (!job.encoder) return job.Fail("colorEncoderUnavailable", "设备没有可用的 HDR 中间编码器");
      OH_AVFormat *enc = OH_AVFormat_CreateVideoFormat(OH_AVCODEC_MIMETYPE_VIDEO_AVC, candidate.width, candidate.height);
      if (!enc) return false;
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12);
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
      OH_AVFormat_SetDoubleValue(enc, OH_MD_KEY_FRAME_RATE, r.fps);
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_I_FRAME_INTERVAL, 1000);
      OH_AVFormat_SetLongValue(enc, OH_MD_KEY_BITRATE, attemptRate);
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_RANGE_FLAG, 0);
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_COLOR_PRIMARIES, COLOR_PRIMARY_BT709);
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_TRANSFER_CHARACTERISTICS, TRANSFER_CHARACTERISTIC_BT709);
      OH_AVFormat_SetIntValue(enc, OH_MD_KEY_MATRIX_COEFFICIENTS, MATRIX_COEFFICIENT_BT709);
      const int configured = OH_VideoEncoder_Configure(job.encoder, enc);
      OH_AVFormat_Destroy(enc);
      const int surface = configured == AV_ERR_OK ? OH_VideoEncoder_GetSurface(job.encoder, &job.output) : configured;
      const int described = surface == AV_ERR_OK && !Window(job, job.output, sdr, 18) ? job.result.nativeError : surface;
      const int prepared = described == AV_ERR_OK ? OH_VideoEncoder_Prepare(job.encoder) : described;
      const int started = prepared == AV_ERR_OK ? OH_VideoEncoder_Start(job.encoder) : prepared;
      if (started == AV_ERR_OK) {
        job.encoderStarted = true;
        chosen = candidate;
        job.result.stage = 0;job.result.nativeError = 0;
        return true;
      }
      if (described == surface) {
        job.Check(started, configured != AV_ERR_OK ? 16 : surface != AV_ERR_OK ? 17 : prepared != AV_ERR_OK ? 29 : 30);
      }
      const int closed = OH_VideoEncoder_Destroy(job.encoder);
      job.encoder = nullptr;
      if (job.output) { OH_NativeWindow_DestroyNativeWindow(job.output);job.output = nullptr; }
      if (closed != 0) { job.result.cleanupError = closed;return false; }
      if (started != AV_ERR_INVALID_VAL && started != AV_ERR_UNSUPPORT && started != AV_ERR_UNSUPPORTED_FORMAT &&
          started != AV_ERR_UNKNOWN) {
        return job.Fail("colorEncoderUnavailable", "HDR 中间编码器启动失败，请稍后重试");
      }
      if (attemptRate <= 1000000) break;
    }
  }
  return job.Fail("colorEncoderUnsupported", "当前设备无法按该尺寸和帧率转换 HDR 视频");
}

bool ConnectColorOutput(ColorJob &job, EncoderSize size, const VideoProcessing_ColorSpaceInfo &to) {
  OHNativeWindow *target = job.output;
  const auto &r = job.result;
  if (size.width != r.width || size.height != r.height) {
    if (!job.api->scaleType ||
        !job.Check(job.api->OH_VideoProcessing_Create(&job.scaler, *job.api->scaleType), 70) ||
        !job.Check(job.api->OH_VideoProcessingCallback_Create(&job.scaleCallback), 70) ||
        !job.Check(job.api->OH_VideoProcessingCallback_BindOnError(job.scaleCallback, OnError), 70) ||
        !job.Check(job.api->OH_VideoProcessingCallback_BindOnNewOutputBuffer(job.scaleCallback, OnScaledOutput), 70) ||
        !job.Check(job.api->OH_VideoProcessing_RegisterCallback(job.scaler, job.scaleCallback, &job), 70) ||
        !job.Check(OH_NativeWindow_NativeWindowHandleOpt(job.output, SET_BUFFER_GEOMETRY, size.width, size.height), 71) ||
        !job.Check(job.api->OH_VideoProcessing_SetSurface(job.scaler, job.output), 71) ||
        !job.Check(job.api->OH_VideoProcessing_GetSurface(job.scaler, &job.scaleInput), 72) ||
        !job.Check(OH_NativeWindow_NativeWindowHandleOpt(job.scaleInput, SET_BUFFER_GEOMETRY, r.width, r.height), 72) ||
        !Window(job, job.scaleInput, to, 73) ||
        !job.Check(job.api->OH_VideoProcessing_Start(job.scaler), 76)) {
      return job.Fail("colorResizeUnavailable", "设备不支持缩放这组 HDR 预处理画面");
    }
    job.scalerStarted = true;
    target = job.scaleInput;
  }
  return job.Check(job.api->OH_VideoProcessing_SetSurface(job.processor, target), 21);
}

bool Convert(ColorJob &job) {
  auto &r = job.result;
  job.api = VpeApi::Get();
  if (!job.api) return job.Fail("hdrUnavailable", "设备未提供可用的HDR颜色转换引擎");
  if (!job.Check(job.api->OH_VideoProcessing_InitializeEnvironment(), 10)) return false;
  job.environment = true;
  const bool hlg = r.transfer == TRANSFER_CHARACTERISTIC_HLG;
  // Surface decode selects its real ten-bit output independently of the probe's
  // requested CPU NV12 format. HDR P010 is the public, queried VPE contract.
  const int colorSpace = r.range == 1 ? (hlg ? OH_COLORSPACE_BT2020_HLG_FULL : OH_COLORSPACE_BT2020_PQ_FULL) :
    (hlg ? OH_COLORSPACE_BT2020_HLG_LIMIT : OH_COLORSPACE_BT2020_PQ_LIMIT);
  const VideoProcessing_ColorSpaceInfo from {job.vivid ? OH_VIDEO_HDR_VIVID : hlg ? OH_VIDEO_HDR_HLG : OH_VIDEO_HDR_HDR10,
    colorSpace, NATIVEBUFFER_PIXEL_FMT_YCBCR_P010};
  const VideoProcessing_ColorSpaceInfo to {OH_VIDEO_NONE, OH_COLORSPACE_BT709_LIMIT, NATIVEBUFFER_PIXEL_FMT_YCBCR_420_SP};
  if (!job.api->OH_VideoProcessing_IsColorSpaceConversionSupported(&from, &to)) {
    return job.Fail("hdrUnavailable", "设备不支持这组HDR到SDR的颜色转换");
  }
  job.dstFd = open(job.request.dstPath.c_str(), O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
  if (job.dstFd < 0) return job.Fail("outputCreateFailed", "无法创建HDR临时文件");job.owned = true;
  if (!job.StorageAvailable() || job.Cancelled()) return false;
  if (!job.Check(job.api->OH_VideoProcessing_Create(&job.processor, job.api->type), 11) ||
      !job.Check(job.api->OH_VideoProcessingCallback_Create(&job.callback), 12) ||
      !job.Check(job.api->OH_VideoProcessingCallback_BindOnError(job.callback, OnError), 13) ||
      !job.Check(job.api->OH_VideoProcessingCallback_BindOnNewOutputBuffer(job.callback, OnOutput), 14) ||
      !job.Check(job.api->OH_VideoProcessing_RegisterCallback(job.processor, job.callback, &job), 15)) return false;
  EncoderSize outputSize;
  if (!StartColorEncoder(job, outputSize, to) || !ConnectColorOutput(job, outputSize, to) ||
      !job.Check(job.api->OH_VideoProcessing_GetSurface(job.processor, &job.input), 22) ||
      !Window(job, job.input, from, 23)) return false;
  // Header probing may have read ahead to EOS. Use a fresh demuxer/source for
  // surface decoding instead of depending on a same-position seek to reset its
  // cached stream state. The original, already opened file descriptor stays.
  OH_AVDemuxer_Destroy(job.demuxer);job.demuxer = nullptr;
  OH_AVSource_Destroy(job.source);job.source = nullptr;
  job.source = OH_AVSource_CreateWithFD(job.srcFd, 0, job.sourceStat.st_size);
  job.demuxer = job.source ? OH_AVDemuxer_CreateWithSource(job.source) : nullptr;
  if (!job.demuxer || !job.Check(OH_AVDemuxer_SelectTrackByID(job.demuxer, job.videoTrack), 26) ||
      !job.Check(OH_AVDemuxer_SeekToTime(job.demuxer, job.request.startMs, SEEK_MODE_PREVIOUS_SYNC), 26)) return false;
  job.decoder = OH_VideoDecoder_CreateByMime(job.mime.c_str());
  OH_AVFormat *dec = OH_AVFormat_CreateVideoFormat(job.mime.c_str(), r.width, r.height);
  if (!job.decoder || !dec) { if (dec) OH_AVFormat_Destroy(dec);return false; }
  OH_AVFormat_SetIntValue(dec, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
  if (!CopyDecoderCodecConfig(job.source, job.videoTrack, dec)) {
    OH_AVFormat_Destroy(dec);return job.Fail("colorProbeFailed", "视频解码初始化数据不完整");
  }
  const int dc = OH_VideoDecoder_Configure(job.decoder, dec);OH_AVFormat_Destroy(dec);
  if (!job.Check(dc, 27) || !job.Check(OH_VideoDecoder_SetSurface(job.decoder, job.input), 28)) return false;
  if (!job.Check(job.api->OH_VideoProcessing_Start(job.processor), 31)) return false;job.processorStarted = true;
  if (!job.Check(OH_VideoDecoder_Prepare(job.decoder), 32) || !job.Check(OH_VideoDecoder_Start(job.decoder), 33)) return false;
  job.decoderStarted = true;
  job.muxer = OH_AVMuxer_Create(job.dstFd, AV_OUTPUT_FORMAT_MPEG_4);
  OH_AVFormat *vf = OH_AVFormat_CreateVideoFormat(OH_AVCODEC_MIMETYPE_VIDEO_AVC, outputSize.width, outputSize.height);
  if (!job.muxer || !vf) { if (vf) OH_AVFormat_Destroy(vf);return false; }
  OH_AVFormat_SetDoubleValue(vf, OH_MD_KEY_FRAME_RATE, r.fps);
  const int add = OH_AVMuxer_AddTrack(job.muxer, &job.outVideo, vf);OH_AVFormat_Destroy(vf);
  if (!job.Check(add, 34) || !job.Check(OH_AVMuxer_SetRotation(job.muxer, r.rotation), 35)) return false;
  if (job.request.keepAudio && job.audioTrack >= 0) {
    OH_AVFormat *af = OH_AVSource_GetTrackFormat(job.source, job.audioTrack);
    const int aa = af ? OH_AVMuxer_AddTrack(job.muxer, &job.outAudio, af) : AV_ERR_UNKNOWN;
    if (af) OH_AVFormat_Destroy(af);if (!job.Check(aa, 36)) return false;
  }
  if (!job.Check(OH_AVMuxer_Start(job.muxer), 37)) return false;job.muxStarted = true;
  g_progressPermille.store(100);
  bool inputEOS = false, decoderEOS = false, encoderEOS = false, notified = false;
  bool anchored = false;
  int64_t inputAnchorUs = 0;
  const int64_t startUs = job.request.startMs * 1000;
  const int64_t endUs = std::min(r.sourceDurationUs, job.request.endMs * 1000 + 100000);
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(
    std::min<int64_t>(900, std::max<int64_t>(45, (job.request.endMs - job.request.startMs) / 500 + 60)));
  int writesSinceStorageCheck = 0;
  bool storageDirty = false;
  while (!encoderEOS && std::chrono::steady_clock::now() < deadline) {
    if (job.Cancelled()) return false;
    // 仅在写入一定样本后周期检查剩余磁盘空间，避免空转时高频执行 statvfs。
    if (storageDirty && writesSinceStorageCheck >= 32) {
      writesSinceStorageCheck = 0;
      storageDirty = false;
      if (!job.StorageAvailable()) return false;
    }
    if (job.callbackError.load() != 0) { job.Check(job.callbackError.load(), 38);return false; }
    bool progressed = false;
    if (!inputEOS) {
      uint32_t index = 0;const int q = OH_VideoDecoder_QueryInputBuffer(job.decoder, &index, 0);
      if (q == AV_ERR_OK) {
        progressed = true;
        OH_AVBuffer *buffer = OH_VideoDecoder_GetInputBuffer(job.decoder, index);OH_AVCodecBufferAttr attr {};
        if (!buffer || !job.Check(OH_AVDemuxer_ReadSampleBuffer(job.demuxer, job.videoTrack, buffer), 39) ||
            !job.Check(OH_AVBuffer_GetBufferAttr(buffer, &attr), 40)) return false;
        inputEOS = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || attr.pts > endUs + 500000;
        if (inputEOS) {
          attr.size = 0;attr.offset = 0;attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
          attr.pts = std::max<int64_t>(0, endUs - inputAnchorUs);
        } else {
          if (!anchored) { inputAnchorUs = attr.pts;anchored = true; }
          attr.pts -= inputAnchorUs;
        }
        // Rebase compressed input before PushInputBuffer. Changing a decoded
        // output wrapper's attributes is not a surface-timestamp contract.
        if (!job.Check(OH_AVBuffer_SetBufferAttr(buffer, &attr), 41)) return false;
        if (!job.Check(OH_VideoDecoder_PushInputBuffer(job.decoder, index), 42)) return false;
      } else if (q != AV_ERR_TRY_AGAIN_LATER) { job.Check(q, 43);return false; }
    }
    const int delivered = job.scaler ? job.scaled.load() : job.converted.load();
    if (!decoderEOS && job.pts.Count() - delivered < 2) {
      uint32_t index = 0;const int q = OH_VideoDecoder_QueryOutputBuffer(job.decoder, &index, progressed ? 0 : 1000);
      if (q == AV_ERR_OK) {
        progressed = true;
        OH_AVBuffer *buffer = OH_VideoDecoder_GetOutputBuffer(job.decoder, index);OH_AVCodecBufferAttr attr {};
        if (!buffer || !job.Check(OH_AVBuffer_GetBufferAttr(buffer, &attr), 44)) {
          OH_VideoDecoder_FreeOutputBuffer(job.decoder, index);return false;
        }
        const int64_t originalPts = attr.pts + inputAnchorUs;
        decoderEOS = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || originalPts >= endUs;
        if (decoderEOS) OH_VideoDecoder_FreeOutputBuffer(job.decoder, index);
        else {
          ++r.surfaceFrames;if (attr.size == 0) ++r.zeroSizedSurfaceFrames;
          // Surface pictures can have no CPU payload. Size==0 is not EOS.
          // 首帧时间戳若已晚于 startUs 则立即快速失败，避免整段编码后才发现定位失败。
          if (!anchored || (job.pts.Count() == 0 && (attr.pts != 0 || originalPts > startUs)) ||
              !job.pts.Submit(originalPts, startUs, endUs)) {
            OH_VideoDecoder_FreeOutputBuffer(job.decoder, index);
            return job.Fail("colorTimelineUnsupported", "HDR源时间戳或关键帧间隔超过处理范围");
          }
          if (!job.Check(OH_VideoDecoder_RenderOutputBuffer(job.decoder, index), 46)) return false;
          const double fraction = (job.pts.Last() - job.pts.First()) / static_cast<double>(endUs - job.pts.First());
          g_progressPermille.store(101 + static_cast<int>(std::min(0.99, fraction) * 799));
        }
      } else if (q == AV_ERR_STREAM_CHANGED) {
        progressed = true;
      } else if (q != AV_ERR_TRY_AGAIN_LATER) { job.Check(q, 47);return false; }
    }
    uint32_t index = 0;const int q = OH_VideoEncoder_QueryOutputBuffer(job.encoder, &index, progressed ? 0 : 1000);
    if (q == AV_ERR_OK) {
      progressed = true;
      OH_AVBuffer *buffer = OH_VideoEncoder_GetOutputBuffer(job.encoder, index);OH_AVCodecBufferAttr attr {};
      if (!buffer || !job.Check(OH_AVBuffer_GetBufferAttr(buffer, &attr), 48)) {
        OH_VideoEncoder_FreeOutputBuffer(job.encoder, index);return false;
      }
      encoderEOS = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
      // 兼容 CODEC_DATA | SYNC_FRAME 合并包，并忽略全部帧写完后 EOS 附带的哑载荷。
      const bool picture = (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) == 0 ||
        (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0;
      const bool trailingEosDummy = encoderEOS && job.pts.Complete();
      const bool writeSample = attr.size > 0 && !trailingEosDummy;
      bool good = attr.size >= 0;
      if (good && writeSample) {
        good = !picture || job.pts.Accept(attr.pts);
        if (good) {
          good = job.Write(buffer, attr, job.outVideo, 49);
          if (good) { storageDirty = true;++writesSinceStorageCheck; }
        }
      }
      OH_VideoEncoder_FreeOutputBuffer(job.encoder, index);
      if (!good) {
        if (job.result.code == "colorPrepareFailed" && job.result.stage != 49) {
          job.Fail("colorTimelineUnsupported", "HDR转换未保留源帧时间，已丢弃临时结果");
        }
        return false;
      }
    } else if (q == AV_ERR_STREAM_CHANGED) {
      progressed = true;
    } else if (q != AV_ERR_TRY_AGAIN_LATER) { job.Check(q, 50);return false; }
    if (decoderEOS && job.converted.load() == job.pts.Count() &&
        (!job.scaler || job.scaled.load() == job.pts.Count()) && !notified) {
      if (!job.Check(OH_VideoEncoder_NotifyEndOfStream(job.encoder), 51)) return false;
      notified = true;
      progressed = true;
    }
    if (!progressed) {
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
  }
  if (!encoderEOS || !job.pts.Complete() || job.converted.load() != job.pts.Count() ||
      (job.scaler && job.scaled.load() != job.pts.Count()) || job.pts.First() > startUs) {
    return job.Fail("colorTimelineUnsupported", "HDR片段未完整转换或定位失败，请调整区间后重试");
  }
  if (!CopyAudio(job) || !job.Check(OH_AVMuxer_Stop(job.muxer), 52)) return false;job.muxStarted = false;
  struct stat current {};
  struct stat pathStat {};
  if (fstat(job.srcFd, &current) != 0 || lstat(job.request.srcPath.c_str(), &pathStat) != 0 ||
      !S_ISREG(pathStat.st_mode) || pathStat.st_ino != current.st_ino || pathStat.st_dev != current.st_dev ||
      current.st_size != job.sourceStat.st_size || current.st_mtime != job.sourceStat.st_mtime ||
      current.st_ctime != job.sourceStat.st_ctime || current.st_mtim.tv_nsec != job.sourceStat.st_mtim.tv_nsec ||
      current.st_ctim.tv_nsec != job.sourceStat.st_ctim.tv_nsec) {
    return job.Fail("sourceRangeChanged", "源视频已变化，请重新打开转换页");
  }
  r.timelineOffsetUs = job.pts.First();r.firstSourcePtsUs = job.pts.First();r.lastSourcePtsUs = job.pts.Last();
  r.width = outputSize.width;r.height = outputSize.height;
  r.frames = job.pts.Count();r.prepared = true;return job.StorageAvailable();
}
} // namespace

VideoColorResult PrepareVideoColor(const VideoColorRequest &request) {
  std::lock_guard<std::mutex> lock(colorMutex);
  VideoColorResult rejected;
  rejected.code = "badRange";rejected.message = "颜色预处理需要5分钟以内的有效源区间";
  if (!ColorRangeValid(request.startMs, request.endMs) || request.srcPath.empty() || request.dstPath.empty() ||
      request.srcPath == request.dstPath) return rejected;
  if (quarantinedJob) { rejected.code = "colorCleanupFailed";rejected.message = "HDR资源未完整释放，请重新启动应用后重试";return rejected; }
  auto job = std::make_unique<ColorJob>();job->request = request;
  job->result.code = "colorPrepareFailed";job->result.message = "无法完成HDR颜色转换";
  if (!job->Cancelled() && OpenAndProbe(*job) && !job->Cancelled()) {
    const bool hdr = job->result.transfer == TRANSFER_CHARACTERISTIC_PQ || job->result.transfer == TRANSFER_CHARACTERISTIC_HLG;
    if (!hdr && (job->result.nativeFormat == NATIVEBUFFER_PIXEL_FMT_YCBCR_P010 ||
        job->result.nativeFormat == NATIVEBUFFER_PIXEL_FMT_YCRCB_P010)) {
      job->Fail("colorSourceUnsupported", "这组10位SDR视频暂不支持转换，未按8位像素读取");
    } else if (!hdr) { job->result.ok = true;job->result.code = "sourceReady";job->result.message.clear(); }
    else if (job->result.matrix != MATRIX_COEFFICIENT_BT2020_NCL || job->result.primaries != COLOR_PRIMARY_BT2020) {
      job->Fail("colorSourceUnsupported", "这组HDR色彩原色或矩阵暂不支持转换");
    } else if (Convert(*job) && !job->Cancelled()) {
      job->result.ok = true;job->result.code = "colorPrepared";job->result.message.clear();
    }
  }
  job->result.frames = job->pts.Count();job->result.convertedFrames = job->converted.load();
  job->result.encodedFrames = job->pts.Written();
  job->result.firstSourcePtsUs = job->pts.First();job->result.lastSourcePtsUs = job->pts.Last();
  const bool closed = job->Close();
  job->result.convertedFrames = job->converted.load();
  if (job->result.ok && job->callbackError.load() != 0) {
    job->result.ok = false;job->Check(job->callbackError.load(), 81);
    job->Fail("colorPrepareFailed", "HDR转换引擎报告错误，已清理临时结果");
  }
  if (!closed) {
    job->result.ok = false;job->Fail("colorCleanupFailed", "HDR资源未完整释放，请重新启动应用后重试");
  }
  if (!job->result.ok && job->owned) unlink(request.dstPath.c_str());
  VideoColorResult result = job->result;
  if (result.ok) g_progressPermille.store(1000);
  if (!closed) quarantinedJob = job.release();
  return result;
}
} // namespace movingclip
