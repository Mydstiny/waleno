/** Preserve bounded track codec initialization when seeking to a later keyframe.
 * In-band parameter sets are optional after the first GOP. */
#ifndef WPE_DECODER_CODEC_CONFIG_H
#define WPE_DECODER_CODEC_CONFIG_H
#include <cstddef>
#include <cstdint>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avsource.h>
namespace movingclip {
inline bool CopyDecoderCodecConfig(OH_AVSource *source, int track, OH_AVFormat *destination) {
  OH_AVFormat *format = OH_AVSource_GetTrackFormat(source, track);
  if (!format || !destination) { if (format) OH_AVFormat_Destroy(format);return false; }
  uint8_t *bytes = nullptr;std::size_t size = 0;
  const bool present = OH_AVFormat_GetBuffer(format, OH_MD_KEY_CODEC_CONFIG, &bytes, &size);
  const bool ok = !present || (bytes && size > 0 && size <= 1024 * 1024 &&
    OH_AVFormat_SetBuffer(destination, OH_MD_KEY_CODEC_CONFIG, bytes, size));
  OH_AVFormat_Destroy(format);return ok;
}
}
#endif
