/** Prime the decoder before configuring the encoder. Track metadata may omit
 * color information that is only available after the codec parses its headers.
 * One output buffer is retained and must be consumed or freed by the caller. */
#ifndef WPE_DECODER_STARTUP_H
#define WPE_DECODER_STARTUP_H
#include <atomic>
#include <cstdint>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>

namespace movingclip {
enum class DecoderStartStatus { Ok, Cancelled, ReadFailed, CodecFailed, Timeout };
struct DecoderStartup {
  DecoderStartStatus status = DecoderStartStatus::Timeout;
  bool inputEos = false;
  uint32_t outputIndex = 0;
  int matrix = -1, primaries = -1, transfer = -1, range = -1, stride = 0, slice = 0;
};

inline DecoderStartup PrimeVideoDecoder(OH_AVCodec *decoder, OH_AVDemuxer *demuxer,
  int track, int64_t endUs, const std::atomic<bool> &cancelled, int attempts = 3000) {
  DecoderStartup result;
  for (int i = 0; i < attempts; ++i) {
    if (cancelled.load()) { result.status = DecoderStartStatus::Cancelled;return result; }
    bool pushedInput = false;
    if (!result.inputEos) {
      uint32_t index = 0;
      const int q = OH_VideoDecoder_QueryInputBuffer(decoder, &index, 0);
      if (q == AV_ERR_OK) {
        OH_AVBuffer *buffer = OH_VideoDecoder_GetInputBuffer(decoder, index);
        OH_AVCodecBufferAttr attr {};
        if (!buffer || OH_AVDemuxer_ReadSampleBuffer(demuxer, track, buffer) != AV_ERR_OK ||
            OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK) {
          result.status = DecoderStartStatus::ReadFailed;return result;
        }
        if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0 || attr.pts > endUs + 500000) {
          attr.size = 0;attr.offset = 0;attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
          if (OH_AVBuffer_SetBufferAttr(buffer, &attr) != AV_ERR_OK) {
            result.status = DecoderStartStatus::CodecFailed;return result;
          }
          result.inputEos = true;
        }
        if (OH_VideoDecoder_PushInputBuffer(decoder, index) != AV_ERR_OK) {
          result.status = DecoderStartStatus::CodecFailed;return result;
        }
        pushedInput = true;
      } else if (q != AV_ERR_TRY_AGAIN_LATER) {
        result.status = DecoderStartStatus::CodecFailed;return result;
      }
    }
    uint32_t index = 0;
    // 连续喂入初始包期间使用 0 超时探查输出，避免每喂一包白等 10ms；队列满或到达 EOS 后再阻塞等待。
    const int q = OH_VideoDecoder_QueryOutputBuffer(decoder, &index, (pushedInput && !result.inputEos) ? 0 : 10000);
    if (q == AV_ERR_OK) {
      OH_AVFormat *format = OH_VideoDecoder_GetOutputDescription(decoder);
      if (!format) {
        OH_VideoDecoder_FreeOutputBuffer(decoder, index);
        result.status = DecoderStartStatus::CodecFailed;return result;
      }
      const auto read = [&](const char *key, int32_t fallback) {
        int32_t value = fallback;return OH_AVFormat_GetIntValue(format, key, &value) ? value : fallback;
      };
      result.matrix = read(OH_MD_KEY_MATRIX_COEFFICIENTS, -1);
      result.primaries = read(OH_MD_KEY_COLOR_PRIMARIES, -1);
      result.transfer = read(OH_MD_KEY_TRANSFER_CHARACTERISTICS, -1);
      result.range = read(OH_MD_KEY_RANGE_FLAG, -1);
      result.stride = read(OH_MD_KEY_VIDEO_STRIDE, 0);
      result.slice = read(OH_MD_KEY_VIDEO_SLICE_HEIGHT, 0);
      OH_AVFormat_Destroy(format);
      result.outputIndex = index;result.status = DecoderStartStatus::Ok;return result;
    }
    if (q != AV_ERR_TRY_AGAIN_LATER && q != AV_ERR_STREAM_CHANGED) {
      result.status = DecoderStartStatus::CodecFailed;return result;
    }
  }
  return result;
}
} // namespace movingclip
#endif
