// Host fault injection of the production compressed-sample repeat path.
// Codec execution is deliberately stubbed; this is not device encoder evidence.
#include <atomic>
#include <cstdint>
#include <cmath>
#include <fstream>
#include <iostream>
#include <limits>
#include <string>
#include <vector>
#include "clip_exporter.h"

enum OH_AVErrCode { AV_ERR_OK, MOCK_ERROR };
constexpr uint32_t AVCODEC_BUFFER_FLAGS_EOS = 1, AVCODEC_BUFFER_FLAGS_SYNC_FRAME = 2;
constexpr int AV_OUTPUT_FORMAT_MPEG_4 = 0, MEDIA_TYPE_VID = 1, SEEK_MODE_PREVIOUS_SYNC = 0;
constexpr const char *OH_AVCODEC_MIMETYPE_VIDEO_AVC = "video/avc";
constexpr const char *OH_MD_KEY_TRACK_COUNT = "count", *OH_MD_KEY_CODEC_MIME = "mime",
  *OH_MD_KEY_TRACK_TYPE = "type", *OH_MD_KEY_FRAME_RATE = "fps", *OH_MD_KEY_WIDTH = "width", *OH_MD_KEY_HEIGHT = "height";
struct OH_AVCodecBufferAttr { int64_t pts = 0; int32_t size = 0; int32_t offset = 0; uint32_t flags = 0; };
struct OH_AVBuffer { OH_AVCodecBufferAttr attr; };
struct OH_AVFormat {};
struct OH_AVSource {};
struct OH_AVDemuxer { int index = 0; };
struct OH_AVMuxer {};
std::string scenario;
int live = 0, reads = 0, seeks = 0, writes = 0, encodes = 0;
std::vector<int64_t> timestamps;
double TestRate() {
  if(scenario=="fractional_30" || scenario=="wrong_generated_fps" || scenario.rfind("encoded_", 0) == 0) return 30;
  return scenario=="cadence_60" || scenario=="crossfade_60" || scenario=="fractional_60" || scenario=="near_rate" ? 60 : 2;
}
namespace movingclip {
std::atomic<bool> g_cancel {false};
std::atomic<int> g_progressPermille {0};
ClipResult ExportClip(const ClipRequest &req) {
  ++encodes;
  if (scenario == "crossfade_60") {
    if (req.endMs != 2300 || req.crossfadeMs != 300 || req.totalDurationMs != 2000) std::abort();
  }
  std::ofstream(req.dstPath) << "own encoded cycle";
  ClipResult result;
  result.ok = scenario != "encode_failure";
  result.frames = 4; result.durationMs = 2000; result.width = result.height = 64;
  if (scenario == "unaligned_budget") { result.frames = 2; result.durationMs = 1000; }
  if (scenario == "cadence_60" || scenario == "crossfade_60" || scenario=="near_rate") result.frames = 120;
  if (scenario == "fractional_30" || scenario == "fractional_60") {
    result.frames = int(std::llround(1234*TestRate()/1000));result.durationMs=1233;
  }
  if (scenario == "duration_rounddown") result.durationMs = 1999;
  result.code = result.ok ? "ok" : "encoderFailed";
  return result;
}
}
OH_AVFormat *OH_AVFormat_Create() { ++live; return new OH_AVFormat; }
void OH_AVFormat_Destroy(OH_AVFormat *f) { --live; delete f; }
bool OH_AVFormat_SetFloatValue(OH_AVFormat *, const char *, float) { return true; }
bool OH_AVFormat_SetStringValue(OH_AVFormat *, const char *, const char *) { return true; }
bool OH_AVFormat_GetIntValue(OH_AVFormat *, const char *key, int32_t *v) {
  const std::string field = key;
  if (field == "width" || field == "height") {
    *v = scenario == "encoded_wrong_size" ? 128 : 64;
  } else { *v = field == "count" && scenario == "extra_track" ? 2 : 1; }
  return true;
}
bool OH_AVFormat_GetDoubleValue(OH_AVFormat *, const char *, double *v) {
  *v = scenario=="near_rate"?59.9995:TestRate(); return true;
}
bool OH_AVFormat_GetStringValue(OH_AVFormat *, const char *, const char **v) {
  *v = scenario == "wrong_codec" ? "video/hevc" : "video/avc"; return true;
}
OH_AVSource *OH_AVSource_CreateWithFD(int, int64_t, int64_t) { ++live; return new OH_AVSource; }
void OH_AVSource_Destroy(OH_AVSource *s) { --live; delete s; }
OH_AVFormat *OH_AVSource_GetSourceFormat(OH_AVSource *) { return OH_AVFormat_Create(); }
OH_AVFormat *OH_AVSource_GetTrackFormat(OH_AVSource *, int) { return OH_AVFormat_Create(); }
OH_AVDemuxer *OH_AVDemuxer_CreateWithSource(OH_AVSource *) { ++live; return new OH_AVDemuxer; }
void OH_AVDemuxer_Destroy(OH_AVDemuxer *d) { --live; delete d; }
OH_AVErrCode OH_AVDemuxer_SelectTrackByID(OH_AVDemuxer *, int) { return AV_ERR_OK; }
OH_AVErrCode OH_AVDemuxer_SeekToTime(OH_AVDemuxer *d, int64_t, int) {
  ++seeks; d->index = 0; return scenario == "seek_error" ? MOCK_ERROR : AV_ERR_OK;
}
OH_AVErrCode OH_AVDemuxer_ReadSampleBuffer(OH_AVDemuxer *d, int, OH_AVBuffer *b) {
  ++reads;
  if (scenario == "read_error") return MOCK_ERROR;
  const int index = d->index++;
  const double rate=TestRate();
  const int cycleFrames = scenario == "unaligned_budget" ? 2 :
    scenario=="fractional_30" || scenario=="fractional_60" ? int(std::llround(1234*rate/1000)) : int(rate*2);
  const int64_t pts = std::llround(index*1000000.0/rate);
  b->attr = {pts, index < cycleFrames ? 10 : 0, 0,
    index == 0 ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : index == cycleFrames ? AVCODEC_BUFFER_FLAGS_EOS : 0};
  if (scenario == "off_grid_sample" && index == 1) b->attr.pts += 100000;
  if (scenario == "combined_eos" && index == 3) b->attr.flags |= AVCODEC_BUFFER_FLAGS_EOS;
  if (scenario == "non_sync" && index == 0) b->attr.flags = 0;
  if (scenario == "non_monotonic" && index == 2) b->attr.pts = 0;
  if (scenario == "bad_offset") b->attr.offset = 2 * 1024 * 1024;
  if (scenario == "payload_limit") b->attr.size = 2 * 1024 * 1024;
  if (scenario == "cancel" && reads == 3) movingclip::g_cancel.store(true);
  return AV_ERR_OK;
}
OH_AVBuffer *OH_AVBuffer_Create(int32_t) { ++live; return new OH_AVBuffer; }
void OH_AVBuffer_Destroy(OH_AVBuffer *b) { --live; delete b; }
int32_t OH_AVBuffer_GetCapacity(OH_AVBuffer *) { return 2 * 1024 * 1024; }
OH_AVErrCode OH_AVBuffer_GetBufferAttr(OH_AVBuffer *b, OH_AVCodecBufferAttr *a) { *a = b->attr; return AV_ERR_OK; }
OH_AVErrCode OH_AVBuffer_SetBufferAttr(OH_AVBuffer *b, OH_AVCodecBufferAttr *a) { b->attr = *a; return AV_ERR_OK; }
OH_AVMuxer *OH_AVMuxer_Create(int, int) { ++live; return new OH_AVMuxer; }
void OH_AVMuxer_Destroy(OH_AVMuxer *m) { --live; delete m; }
OH_AVErrCode OH_AVMuxer_AddTrack(OH_AVMuxer *, int32_t *index, OH_AVFormat *) { *index = 0; return AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_SetFormat(OH_AVMuxer *, OH_AVFormat *) { return scenario == "metadata_error" ? MOCK_ERROR : AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_Start(OH_AVMuxer *) { return AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_Stop(OH_AVMuxer *) { return scenario == "stop_error" ? MOCK_ERROR : AV_ERR_OK; }
OH_AVErrCode OH_AVMuxer_WriteSampleBuffer(OH_AVMuxer *, int, OH_AVBuffer *b) {
  if (scenario == "write_error") return MOCK_ERROR;
  ++writes; timestamps.push_back(b->attr.pts); return AV_ERR_OK;
}
#include "smooth_timeline_exporter.cpp"
int main(int argc, char **argv) {
  if (argc != 4) return 2;
  scenario = argv[1];
  movingclip::ClipRequest request;
  request.srcPath = argv[2]; request.dstPath = argv[3];
  request.highFrameRate = false;request.systemBudget = true;request.maxFps = 2;
  if(scenario=="cadence_60" || scenario=="crossfade_60" || scenario.rfind("fractional_",0)==0 || scenario=="wrong_generated_fps" || scenario=="near_rate") {
    request.highFrameRate=true;request.systemBudget=false;request.maxFps=60;
  }
  request.totalDurationMs = scenario == "payload_limit" ? 20000 : 5000;
  if(scenario=="near_rate")request.totalDurationMs=250009;
  if (scenario == "invalid_duration") request.totalDurationMs = 86400001;
  // 系统帧预算：低帧率原速重复，最长 30 秒。
  if (scenario.rfind("budget", 0) == 0) {
    request.highFrameRate = false; request.systemBudget = true; request.maxFps = 2;
    if (scenario == "budget_too_long") request.totalDurationMs = 30001;
    if (scenario == "budget_bad_fps") request.maxFps = 31;
    if (scenario == "budget_with_smooth") request.highFrameRate = true;
    if (scenario == "budget_over_frames") request.maxFps = 30;
  }
  request.endMs = 2000;
  if (scenario == "fractional_30" || scenario == "fractional_60") {
    request.endMs=1234;request.totalDurationMs=2467;request.maxFps=TestRate();
  }
  if (scenario == "crossfade_60") { request.endMs = 2300;request.crossfadeMs = 300; }
  if (scenario == "bad_crossfade") request.crossfadeMs = 1000;
  if (scenario == "overflow_crossfade") request.crossfadeMs = std::numeric_limits<int64_t>::max();
  if (scenario == "audio_crossfade") { request.keepAudio = true;request.crossfadeMs = 300; }
  if (scenario == "unaligned_budget") {
    request.highFrameRate = false; request.systemBudget = true; request.maxFps = 2;
    request.endMs = 700; request.totalDurationMs = 30000;
  }
  request.outW = request.outH = request.dstW = request.dstH = 64;
  request.srcW = request.srcH = 64;
  if (scenario.rfind("encoded_", 0) == 0) {
    request.reuseEncodedCycle = true;
    request.highFrameRate = true;
    request.systemBudget = false;
    request.maxFps = 30;
    if (scenario == "encoded_cropped") request.srcW = 60;
  }
  const auto result = movingclip::ExportSmoothTimeline(request);
  std::cout << "{\"ok\":" << (result.ok ? "true" : "false") << ",\"code\":\"" << result.code
    << "\",\"frames\":" << result.frames << ",\"durationMs\":" << result.durationMs << ",\"live\":" << live
    << ",\"encodes\":" << encodes << ",\"seeks\":" << seeks << ",\"reads\":" << reads << ",\"timestamps\":[";
  for (size_t i = 0; i < timestamps.size(); ++i) std::cout << (i ? "," : "") << timestamps[i];
  std::cout << "]}\n";
}
