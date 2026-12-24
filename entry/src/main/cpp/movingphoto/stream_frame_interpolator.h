#ifndef MOVINGPHOTO_STREAM_FRAME_INTERPOLATOR_H
#define MOVINGPHOTO_STREAM_FRAME_INTERPOLATOR_H
#include "gles_frame_interpolator.h"
#include "nv12_color_convert.h"
#include <memory>
#include <new>
#include <string>
#include <vector>

namespace movingclip {
/** First integration deliberately accepts only a real 2:1 cadence whose
 * midpoint lies on the chosen output grid (1ms codec timestamp tolerance).
 * Other phases, sparse VFR and native-high-rate input retain causal holds;
 * they are never relabelled as successfully interpolated. */
inline int MidpointGridIndex(int64_t previousUs,int64_t incomingUs,int64_t startUs,
                             double fps,int nextIndex,int sourceFrames) {
  if((fps!=30&&fps!=60)||previousUs<0||incomingUs<=previousUs||startUs<0||
    nextIndex<0||sourceFrames<2||sourceFrames>18000||incomingUs>86401000000LL)return -1;
  const int64_t interval=incomingUs-previousUs;
  if(std::abs(interval-2000000.0/fps)>1000)return -1;
  const double midpoint=previousUs+interval*.5;
  const int64_t index=std::llround((midpoint-startUs)*fps/1000000.0);
  if(index<nextIndex||index>=sourceFrames)return -1;
  const int64_t targetUs=startUs+std::llround(index*1000000.0/fps);
  if(targetUs<=previousUs+500||targetUs>=incomingUs-500||std::abs(targetUs-midpoint)>1000)return -1;
  return static_cast<int>(index);
}

/** Two rendered NV12 endpoints, one RGBA upload and one midpoint readback;
 * never a whole-clip cache. The exporter keeps the unmodified endpoints and
 * consumes a successful midpoint only at the returned global-grid index. */
class StreamFrameInterpolator final {
 public:
  StreamFrameInterpolator(int width,int height,int stride,int slice,Nv12Matrix matrix,bool fullRange,
                           bool supportedColor):width_(width),height_(height),stride_(stride),slice_(slice),color_(matrix,fullRange) {
    nvBytes_=Nv12ColorConverter::Bytes(width,height,stride,slice);
    rgbBytes_=nvBytes_?static_cast<size_t>(width)*height*4:0;
    if(!supportedColor)Disable("colorUnsupported");
    else if(!nvBytes_||2*nvBytes_+3*rgbBytes_>128ULL*1024*1024)Disable("interpolationBudget");
  }
  int Between(const uint8_t* previous,const uint8_t* incoming,int64_t previousUs,int64_t incomingUs,
              int64_t startUs,double fps,int nextIndex,int sourceFrames) {
    const int index=MidpointGridIndex(previousUs,incomingUs,startUs,fps,nextIndex,sourceFrames);
    if(disabled_||index<0||!previous||!incoming)return -1;
    try {
      if(!gpu_||historyUs_!=previousUs) {
        gpu_.reset(new(std::nothrow) GlesFrameInterpolator());
        if(!gpu_||!gpu_->Open(width_,height_)) { Disable("gpuUnavailable");return -1; }
        upload_.resize(rgbBytes_);midpoint_.resize(nvBytes_);
        if(!color_.ToRgba(previous,nvBytes_,width_,height_,stride_,slice_,upload_.data(),upload_.size())||
          gpu_->Push(upload_.data(),upload_.size(),predicted_).step!=InterpolationStep::History) {
          Disable("frameGenerationFailed");return -1;
        }
      }
      if(!color_.ToRgba(incoming,nvBytes_,width_,height_,stride_,slice_,upload_.data(),upload_.size())||
        gpu_->Push(upload_.data(),upload_.size(),predicted_).step!=InterpolationStep::Frame||predicted_.size()!=rgbBytes_||
        !color_.FromRgba(predicted_.data(),predicted_.size(),width_,height_,stride_,slice_,midpoint_.data(),midpoint_.size())) {
        Disable("frameGenerationFailed");return -1;
      }
      historyUs_=incomingUs;reason_.clear();return index;
    } catch(const std::bad_alloc&) { Disable("interpolationMemory");return -1; }
  }
  bool Enabled() const { return !disabled_; }
  const uint8_t* Midpoint() const { return disabled_||midpoint_.empty()?nullptr:midpoint_.data(); }
  const std::string& FallbackReason() const { return reason_; }
 private:
  void Disable(const char* reason) {
    disabled_=true;reason_=reason;gpu_.reset();
    // 立即归还大尺寸帧缓冲堆内存，避免禁用后继续占用数十 MiB 内存。
    std::vector<uint8_t>().swap(upload_);
    std::vector<uint8_t>().swap(predicted_);
    std::vector<uint8_t>().swap(midpoint_);
  }
  int width_,height_,stride_,slice_;
  size_t nvBytes_=0,rgbBytes_=0;
  bool disabled_=false;
  int64_t historyUs_=-1;
  Nv12ColorConverter color_;
  std::unique_ptr<GlesFrameInterpolator> gpu_;
  std::vector<uint8_t> upload_,predicted_,midpoint_;
  std::string reason_="cadenceUnsupported";
};
}  // namespace movingclip
#endif
