// Host-only fault injection for the production frame-sequence exporter.
// Empty SDK include shims are supplied by animated-moving-photo-native.test.mjs.
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <deque>
#include <iostream>
#include <string>
#include <vector>
#include "clip_exporter.h"

namespace movingclip {
std::atomic<bool> g_cancel {false};
std::atomic<int> g_progressPermille {0};
}

enum OH_AVErrCode { AV_ERR_OK, AV_ERR_TRY_AGAIN_LATER, AV_ERR_STREAM_CHANGED, AV_ERR_INVALID_VAL, MOCK_ERROR,
  AV_ERR_NO_MEMORY, AV_ERR_UNKNOWN, AV_ERR_UNSUPPORT, AV_ERR_UNSUPPORTED_FORMAT, AV_ERR_SERVICE_DIED };
constexpr uint32_t AVCODEC_BUFFER_FLAGS_NONE = 0;
constexpr uint32_t AVCODEC_BUFFER_FLAGS_EOS = 1;
constexpr uint32_t AVCODEC_BUFFER_FLAGS_SYNC_FRAME = 2;
constexpr uint32_t AVCODEC_BUFFER_FLAGS_CODEC_DATA = 8;
constexpr int AV_OUTPUT_FORMAT_MPEG_4 = 0, AV_PIXEL_FORMAT_NV12 = 0, VBR = 1, BITRATE_MODE_VBR = 1;
constexpr const char *OH_AVCODEC_MIMETYPE_VIDEO_AVC = "video/avc";
constexpr const char *OH_MD_KEY_WIDTH = "width", *OH_MD_KEY_HEIGHT = "height",
  *OH_MD_KEY_VIDEO_STRIDE = "stride", *OH_MD_KEY_VIDEO_SLICE_HEIGHT = "slice",
  *OH_MD_KEY_PIXEL_FORMAT = "pixel", *OH_MD_KEY_FRAME_RATE = "fps", *OH_MD_KEY_BITRATE = "bitrate",
  *OH_MD_KEY_VIDEO_ENCODE_BITRATE_MODE = "mode", *OH_MD_KEY_I_FRAME_INTERVAL = "iframe",
  *OH_MD_KEY_ENABLE_SYNC_MODE = "sync", *OH_MD_KEY_RANGE_FLAG = "range",
  *OH_MD_KEY_MATRIX_COEFFICIENTS = "matrix", *OH_MD_KEY_COLOR_PRIMARIES = "primaries",
  *OH_MD_KEY_TRANSFER_CHARACTERISTICS = "transfer";
constexpr int COLOR_PRIMARY_BT709 = 1, TRANSFER_CHARACTERISTIC_BT709 = 1, MATRIX_COEFFICIENT_BT601_525 = 6;
#define OH_LOG_INFO(...) ((void)0)
#define OH_LOG_WARN(...) ((void)0)

struct OH_AVCodecBufferAttr { int64_t pts = 0; int32_t size = 0; int32_t offset = 0; uint32_t flags = 0; };
struct OH_AVBuffer { OH_AVCodecBufferAttr attr; std::vector<uint8_t> bytes = std::vector<uint8_t>(64 * 64 * 3 / 2); };
struct OH_AVFormat { int width = 0, height = 0; int64_t bitrate = 0; double fps = 0; };
struct OH_AVCodec { OH_AVFormat requested; };
struct OH_AVMuxer {};
struct OH_AVCapability {};
struct OH_AVRange { int32_t minVal = 0, maxVal = 0; };
struct Event { OH_AVErrCode code; uint32_t flags = 0; int size = 0; int64_t pts = 0; };

std::string scenario;
OH_AVBuffer inputBuffer, outputBuffer;
std::deque<Event> events;
std::vector<int64_t> submittedPts, writtenPts;
int submitted = 0, mediaWrites = 0, configWrites = 0, inputQueries = 0, outputQueries = 0;
int freedOutputs = 0, acquiredOutputs = 0, descriptionReads = 0, liveEncoders = 0, liveMuxers = 0;
bool eosSubmitted = false;
OH_AVCapability capability;
int encoderAttempts = 0, muxWidth = 0, muxHeight = 0;
int64_t configuredBitrate = 0;
double configuredFps = 0;

OH_AVCapability *OH_AVCodec_GetCapability(const char *, bool) {
  return scenario.rfind("encoder_config_", 0) == 0 ? &capability : nullptr;
}
bool OH_AVCapability_IsEncoderBitrateModeSupported(OH_AVCapability *, int) { return true; }
OH_AVErrCode OH_AVCapability_GetEncoderBitrateRange(OH_AVCapability *, OH_AVRange *v) {
  const bool bitrateCase = scenario.rfind("encoder_config_bitrate_", 0) == 0;
  *v = {0, bitrateCase ? 50000000 : 16000000}; return AV_ERR_OK;
}
OH_AVErrCode OH_AVCapability_GetVideoWidthAlignment(OH_AVCapability *, int32_t *v) { *v = 16; return AV_ERR_OK; }
OH_AVErrCode OH_AVCapability_GetVideoHeightAlignment(OH_AVCapability *, int32_t *v) { *v = 8; return AV_ERR_OK; }
OH_AVErrCode OH_AVCapability_GetVideoWidthRange(OH_AVCapability *, OH_AVRange *v) { *v = {64, 4096}; return AV_ERR_OK; }
OH_AVErrCode OH_AVCapability_GetVideoHeightRange(OH_AVCapability *, OH_AVRange *v) { *v = {64, 4096}; return AV_ERR_OK; }
bool OH_AVCapability_IsVideoSizeSupported(OH_AVCapability *, int width, int height) {
  return width % 16 == 0 && height % 8 == 0 && width >= 64 && height >= 64;
}
bool OH_AVCapability_AreVideoSizeAndFrameRateSupported(OH_AVCapability *c, int width, int height, double fps) {
  return OH_AVCapability_IsVideoSizeSupported(c, width, height) &&
    (scenario != "encoder_config_size_rate" || fps <= 30 || height <= 2080);
}

OH_AVFormat *OH_AVFormat_Create() { return new OH_AVFormat; }
OH_AVFormat *OH_AVFormat_CreateVideoFormat(const char *, int width, int height) {
  return new OH_AVFormat {width, height};
}
void OH_AVFormat_Destroy(OH_AVFormat *f) { delete f; }
bool OH_AVFormat_SetIntValue(OH_AVFormat *f, const char *key, int value) {
  if (std::string(key) == "width") f->width = value;
  if (std::string(key) == "height") f->height = value;
  return true;
}
bool OH_AVFormat_SetDoubleValue(OH_AVFormat *f, const char *, double value) { f->fps = value; return true; }
bool OH_AVFormat_SetLongValue(OH_AVFormat *f, const char *, int64_t value) { f->bitrate = value; return true; }
bool OH_AVFormat_SetFloatValue(OH_AVFormat *, const char *, float) { return true; }
bool OH_AVFormat_SetStringValue(OH_AVFormat *, const char *, const char *) { return true; }
bool OH_AVFormat_GetIntValue(OH_AVFormat *, const char *, int32_t *v) { *v = 64; return true; }
OH_AVCodec *OH_VideoEncoder_CreateByMime(const char *) { ++liveEncoders; return new OH_AVCodec; }
OH_AVErrCode OH_VideoEncoder_Configure(OH_AVCodec *encoder, OH_AVFormat *requested) {
  ++encoderAttempts;
  encoder->requested = *requested;
  if (scenario == "encoder_config_rejected") return AV_ERR_INVALID_VAL;
  if (scenario == "encoder_config_bitrate_retry" && requested->bitrate > 20000000) return AV_ERR_INVALID_VAL;
  return AV_ERR_OK;
}
OH_AVErrCode OH_VideoEncoder_Prepare(OH_AVCodec *encoder) {
  if (scenario == "encoder_config_bitrate_prepare" && encoder->requested.bitrate > 20000000) return AV_ERR_INVALID_VAL;
  return AV_ERR_OK;
}
OH_AVErrCode OH_VideoEncoder_Start(OH_AVCodec *encoder) {
  const OH_AVFormat &r = encoder->requested;
  if ((scenario == "encoder_config_align" || scenario == "encoder_config_size_rate") &&
      !OH_AVCapability_AreVideoSizeAndFrameRateSupported(&capability, r.width, r.height, r.fps)) return AV_ERR_UNSUPPORT;
  if (scenario == "encoder_config_bitrate_start" && r.bitrate > 20000000) return AV_ERR_INVALID_VAL;
  if (scenario == "encoder_config_service_died") return AV_ERR_SERVICE_DIED;
  if (scenario == "encoder_config_cancelled") movingclip::g_cancel.store(true);
  inputBuffer.bytes.resize(static_cast<size_t>(r.width) * r.height * 3 / 2);
  configuredBitrate = r.bitrate;
  configuredFps = r.fps;
  return AV_ERR_OK;
}
OH_AVErrCode OH_VideoEncoder_Stop(OH_AVCodec *) { return scenario == "encoder_stop_error" ? MOCK_ERROR : AV_ERR_OK; }
OH_AVErrCode OH_VideoEncoder_Destroy(OH_AVCodec *c) { --liveEncoders; delete c; return AV_ERR_OK; }
OH_AVFormat *OH_VideoEncoder_GetInputDescription(OH_AVCodec *) { return OH_AVFormat_Create(); }
OH_AVFormat *OH_VideoEncoder_GetOutputDescription(OH_AVCodec *) {
  ++descriptionReads;
  return scenario == "description_error" ? nullptr : OH_AVFormat_Create();
}
OH_AVErrCode OH_VideoEncoder_QueryInputBuffer(OH_AVCodec *, uint32_t *index, int64_t timeout) {
  if (timeout < 0) std::abort();
  ++inputQueries;
  *index = 0;
  if (scenario == "input_error") return MOCK_ERROR;
  if (scenario == "input_stall") return AV_ERR_TRY_AGAIN_LATER;
  if (scenario == "input_retry" && inputQueries < 3) return AV_ERR_TRY_AGAIN_LATER;
  if (scenario == "cancel_eos_input" && submitted == 2) {
    movingclip::g_cancel.store(true);
    return AV_ERR_TRY_AGAIN_LATER;
  }
  return AV_ERR_OK;
}
OH_AVBuffer *OH_VideoEncoder_GetInputBuffer(OH_AVCodec *, uint32_t) { return &inputBuffer; }
OH_AVErrCode OH_AVBuffer_SetBufferAttr(OH_AVBuffer *buffer, OH_AVCodecBufferAttr *attr) {
  buffer->attr = *attr;
  return scenario == "input_attr_error" ? MOCK_ERROR : AV_ERR_OK;
}
OH_AVErrCode OH_VideoEncoder_PushInputBuffer(OH_AVCodec *, uint32_t) {
  if (inputBuffer.attr.flags & AVCODEC_BUFFER_FLAGS_EOS) {
    if (scenario == "eos_push_error") return MOCK_ERROR;
    eosSubmitted = true;
    // Nothing is produced until input EOS; these events must all be drained afterward.
    events = {{AV_ERR_STREAM_CHANGED}, {AV_ERR_TRY_AGAIN_LATER}, {AV_ERR_TRY_AGAIN_LATER},
      {AV_ERR_OK, AVCODEC_BUFFER_FLAGS_CODEC_DATA, 4}};
    if (scenario == "stream_budget_single") events[3].size = 64 * 1024 * 1024 + 1;
    if (scenario == "stream_budget_total") events[3].size = 64 * 1024 * 1024;
    for (const int64_t pts : submittedPts) events.push_back({AV_ERR_OK, 0, 32, pts});
    if (scenario == "config_sync_frame" || scenario == "config_sync_dropped_sample") {
      // Same buffer holds SPS/PPS + IDR, as allowed by the official muxer example.
      events.erase(events.begin() + 3);
      events[3].flags = AVCODEC_BUFFER_FLAGS_CODEC_DATA | AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
    }
    if (scenario == "dropped_sample" || scenario == "config_sync_dropped_sample" ||
        scenario == "eos_outside_dropped_sample") events.pop_back();
    if (scenario == "duplicate_pts") events.back().pts = 0;
    if (scenario == "unexpected_pts") events.back().pts += 1;
    if (scenario == "non_eos_outside_window") events.back().pts = inputBuffer.attr.pts;
    if (scenario == "device_eos_outside_window") events.back().size = 41223;
    if (scenario == "eos_payload") events.back().flags = AVCODEC_BUFFER_FLAGS_EOS;
    else if (scenario != "missing_eos") {
      const bool extraPayload = scenario == "device_eos_outside_window" || scenario == "eos_outside_dropped_sample" ||
        scenario == "device_eos_sync_outside_window";
      const uint32_t eosFlags = AVCODEC_BUFFER_FLAGS_EOS |
        (scenario == "device_eos_sync_outside_window" ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : 0);
      events.push_back({AV_ERR_OK, eosFlags, extraPayload ? 42854 : 0, inputBuffer.attr.pts});
    }
  } else {
    if (scenario == "push_error") return MOCK_ERROR;
    ++submitted;
    submittedPts.push_back(inputBuffer.attr.pts);
  }
  return AV_ERR_OK;
}
OH_AVErrCode OH_VideoEncoder_QueryOutputBuffer(OH_AVCodec *, uint32_t *index, int64_t timeout) {
  if (timeout < 0) std::abort();
  ++outputQueries;
  *index = 0;
  if (!eosSubmitted) return AV_ERR_TRY_AGAIN_LATER;
  if (scenario == "output_error") return MOCK_ERROR;
  if (scenario == "stream_changed_stall") return AV_ERR_STREAM_CHANGED;
  if (scenario == "cancel_drain") {
    movingclip::g_cancel.store(true);
    return AV_ERR_TRY_AGAIN_LATER;
  }
  if (events.empty()) return AV_ERR_TRY_AGAIN_LATER;
  const Event next = events.front();
  events.pop_front();
  if (next.code == AV_ERR_OK) {
    ++acquiredOutputs;
    if (next.size > static_cast<int>(outputBuffer.bytes.size())) outputBuffer.bytes.resize(next.size);
    outputBuffer.attr = {next.pts, next.size, 0, next.flags};
  }
  return next.code;
}
OH_AVBuffer *OH_VideoEncoder_GetOutputBuffer(OH_AVCodec *, uint32_t) { return &outputBuffer; }
OH_AVErrCode OH_AVBuffer_GetBufferAttr(OH_AVBuffer *buffer, OH_AVCodecBufferAttr *attr) {
  *attr = buffer->attr;
  return scenario == "output_attr_error" ? MOCK_ERROR : AV_ERR_OK;
}
int32_t OH_AVBuffer_GetCapacity(OH_AVBuffer *buffer) { return static_cast<int32_t>(buffer->bytes.size()); }
uint8_t *OH_AVBuffer_GetAddr(OH_AVBuffer *buffer) { return buffer->bytes.data(); }
OH_AVErrCode OH_VideoEncoder_FreeOutputBuffer(OH_AVCodec *, uint32_t) {
  ++freedOutputs;
  return scenario == "free_output_error" ? MOCK_ERROR : AV_ERR_OK;
}
OH_AVMuxer *OH_AVMuxer_Create(int, int) { ++liveMuxers; return new OH_AVMuxer; }
OH_AVErrCode OH_AVMuxer_AddTrack(OH_AVMuxer *, int32_t *track, OH_AVFormat *f) {
  *track = 0; muxWidth = f->width; muxHeight = f->height; return AV_ERR_OK;
}
OH_AVErrCode OH_AVMuxer_SetFormat(OH_AVMuxer *, OH_AVFormat *) { return scenario == "metadata_error" ? MOCK_ERROR : AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_Start(OH_AVMuxer *) { return AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_WriteSampleBuffer(OH_AVMuxer *, int32_t, OH_AVBuffer *buffer) {
  if (scenario == "write_error") return MOCK_ERROR;
  if (buffer->attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) ++configWrites;
  if (!(buffer->attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) ||
      (buffer->attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME)) {
    ++mediaWrites;
    writtenPts.push_back(buffer->attr.pts);
  }
  return AV_ERR_OK;
}
OH_AVErrCode OH_AVMuxer_Stop(OH_AVMuxer *) { return scenario == "mux_stop_error" ? MOCK_ERROR : AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_Destroy(OH_AVMuxer *m) { --liveMuxers; delete m; return AV_ERR_OK; }

// Compile the actual implementation, not a second copy of its state machine.
#include "video_encoder_config.cpp"
#include "frame_sequence_exporter.cpp"

bool CheckRenderRegion(double x, double y, int sw, int sh, int dw, int dh, int dx = 6, int dy = 10) {
  constexpr int sourceStride = 80, sourceHeight = 64, targetStride = 112, targetSlice = 104;
  std::vector<uint8_t> source(sourceStride * sourceHeight * 3 / 2, 231);
  for (int row = 0; row < sourceHeight; ++row) for (int col = 0; col < 64; ++col)
    source[row * sourceStride + col] = static_cast<uint8_t>(10 + row + col);
  for (int row = 0; row < sourceHeight / 2; ++row) for (int col = 0; col < 64; ++col)
    source[sourceStride * sourceHeight + row * sourceStride + col] = static_cast<uint8_t>(64 + (3 * row + col) % 128);
  movingclip::FrameSequenceRequest r;
  r.outW = r.outH = 96;r.dstX = dx;r.dstY = dy;r.dstW = dw;r.dstH = dh;
  r.srcX = x;r.srcY = y;r.srcW = sw;r.srcH = sh;
  movingclip::AxisMap columns, rows;movingclip::BuildMaps(r, 64, sourceHeight, columns, rows);
  std::vector<uint8_t> actual;movingclip::RenderFrame(source.data(), sourceStride, sourceHeight,
    r, columns, rows, actual, targetStride, targetSlice);
  const int targetYBytes = targetStride * targetSlice;
  std::vector<uint8_t> expected(targetYBytes * 3 / 2, 128);
  std::fill(expected.begin(), expected.begin() + targetYBytes, 16);
  // A linear luma ramp has an analytic result under these exact integer/half-pixel transforms.
  for (int row = 0; row < dh; ++row) for (int col = 0; col < dw; ++col) {
    const double sx = x + (col + .5) * sw / dw - .5;
    const double sy = y + (row + .5) * sh / dh - .5;
    expected[(dy + row) * targetStride + dx + col] = static_cast<uint8_t>(std::lround(10 + sx + sy));
  }
  for (int row = 0; row < dh / 2; ++row) for (int col = 0; col < dw / 2; ++col) {
    const int sx = static_cast<int>(std::floor(x + (col * 2 + .5) * sw / dw - .5)) & ~1;
    const int sy = static_cast<int>(std::floor(y + (row * 2 + .5) * sh / dh - .5)) / 2;
    const int input = sourceStride * sourceHeight + sy * sourceStride + sx;
    const int output = targetYBytes + (dy / 2 + row) * targetStride + (dx & ~1) + col * 2;
    expected[output] = source[input];expected[output + 1] = source[input + 1];
  }
  return actual == expected;
}

int main(int argc, char **argv) {
  if (argc != 4 && argc != 6) return 2;
  scenario = argv[1];
  if (scenario == "render_regions") {
    const bool full = CheckRenderRegion(0, 0, 64, 64, 64, 64);
    const bool crop = CheckRenderRegion(2, 4, 32, 16, 32, 16);
    const bool fractional = CheckRenderRegion(.5, .5, 32, 16, 32, 16);
    const bool scale = CheckRenderRegion(0, 0, 64, 64, 32, 32);
    const bool oddBox = CheckRenderRegion(0, 0, 32, 16, 32, 16, 3, 5);
    std::cout << "{\"full\":" << full << ",\"crop\":" << crop << ",\"fractional\":" << fractional
      << ",\"scale\":" << scale << ",\"oddBox\":" << oddBox << "}\n";
    return full && crop && fractional && scale && oddBox ? 0 : 1;
  }
  movingclip::FrameSequenceRequest request;
  request.srcPath = argv[2];
  request.dstPath = argv[3];
  request.outW = request.outH = request.dstW = request.dstH = 64;
  request.srcW = request.srcH = 2;
  request.fps = scenario == "device_eos_outside_window" ? 10 : 2;
  if (argc == 6) {
    request.extendedTimeline = std::string(argv[4]) == "extended" || std::string(argv[4]) == "smooth" ||
      std::string(argv[4]) == "stream" || std::string(argv[4]) == "compat_stream";
    request.highFrameRate = std::string(argv[4]) == "smooth" || std::string(argv[4]) == "stream";
    request.fps = std::stod(argv[5]);
  }
  if (scenario.rfind("encoder_config_", 0) == 0) {
    request.outW = request.dstW = 1320;
    request.outH = request.dstH = 2848;
    request.fps = scenario == "encoder_config_size_rate" ? 60 : 30;
    request.extendedTimeline = request.highFrameRate = request.highQuality = true;
  }
  class StreamInput final : public movingclip::FrameSequenceInput {
   public:
    explicit StreamInput(const std::string &path) : fd(open(path.c_str(), O_RDONLY)) {}
    ~StreamInput() { if (fd >= 0) close(fd); }
    bool Read(void *out, size_t bytes) override {
      size_t done = 0;
      while (done < bytes) { const ssize_t n = read(fd, static_cast<uint8_t *>(out) + done, bytes - done);if (n <= 0) return false;done += n; }
      return true;
    }
   private:int fd;
  } input(request.srcPath);
  const bool stream = argc == 6 && (std::string(argv[4]) == "stream" || std::string(argv[4]) == "compat_stream");
  const auto result = movingclip::ExportFrameSequence(request, stream ? &input : nullptr);
  std::cout << "{\"ok\":" << (result.ok ? "true" : "false") << ",\"code\":\"" << result.code
    << "\",\"frames\":" << result.frames << ",\"durationMs\":" << result.durationMs << ",\"mediaWrites\":" << mediaWrites
    << ",\"configWrites\":" << configWrites << ",\"inputQueries\":" << inputQueries
    << ",\"outputQueries\":" << outputQueries << ",\"descriptionReads\":" << descriptionReads
    << ",\"acquiredOutputs\":" << acquiredOutputs << ",\"freedOutputs\":" << freedOutputs
    << ",\"liveEncoders\":" << liveEncoders << ",\"liveMuxers\":" << liveMuxers
    << ",\"width\":" << result.width << ",\"height\":" << result.height
    << ",\"muxWidth\":" << muxWidth << ",\"muxHeight\":" << muxHeight
    << ",\"attempts\":" << encoderAttempts << ",\"bitrate\":" << configuredBitrate << ",\"fps\":" << configuredFps
    << ",\"lastWrittenPts\":" << (writtenPts.empty() ? -1 : writtenPts.back()) << "}\n";
}
