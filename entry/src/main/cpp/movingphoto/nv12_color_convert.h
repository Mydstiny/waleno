#ifndef MOVINGPHOTO_NV12_COLOR_CONVERT_H
#define MOVINGPHOTO_NV12_COLOR_CONVERT_H
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace movingclip {
enum class Nv12Matrix { Bt601, Bt709 };

/** Opaque SDR RGB, using the same matrix and quantization range in both
 * directions. Stride/slice padding belongs to the codec, not the RGB image. */
class Nv12ColorConverter {
 public:
  Nv12ColorConverter(Nv12Matrix matrix, bool fullRange):full_(fullRange) {
    const double kr=matrix==Nv12Matrix::Bt709?.2126:.299;
    const double kb=matrix==Nv12Matrix::Bt709?.0722:.114,kg=1-kr-kb;
    const double yScale=full_?1:219.0/255,uvScale=full_?1:224.0/255;
    yR_=Q(kr*yScale);yG_=Q(kg*yScale);yB_=Q(kb*yScale);
    uR_=Q(-kr*uvScale/(2*(1-kb)));uG_=Q(-kg*uvScale/(2*(1-kb)));uB_=Q(uvScale/2);
    vR_=Q(uvScale/2);vG_=Q(-kg*uvScale/(2*(1-kr)));vB_=Q(-kb*uvScale/(2*(1-kr)));
    invY_=Q(1/yScale);invRV_=Q(2*(1-kr)/uvScale);invBU_=Q(2*(1-kb)/uvScale);
    invGU_=Q(-2*kb*(1-kb)/(kg*uvScale));invGV_=Q(-2*kr*(1-kr)/(kg*uvScale));
  }

  static size_t Bytes(int width,int height,int stride,int slice) {
    if(width<2||height<2||width>4096||height>4096||width%2||height%2||
      stride<width||slice<height||stride>8192||slice>8192||stride%2||slice%2)return 0;
    return static_cast<size_t>(stride)*slice*3/2;
  }
  bool ToRgba(const uint8_t* nv12,size_t nvBytes,int width,int height,int stride,int slice,
              uint8_t* rgba,size_t rgbaBytes) const {
    const size_t bytes=Bytes(width,height,stride,slice);
    if(!bytes||!nv12||!rgba||nvBytes<bytes||rgbaBytes<static_cast<size_t>(width)*height*4)return false;
    const uint8_t* uvPlane=nv12+static_cast<size_t>(stride)*slice;
    const int yOffset=full_?0:16;
    const size_t rgbaRowBytes=static_cast<size_t>(width)*4;
    const auto writePixel=[&](uint8_t* pixel,int luma,int cr,int cg,int cb) {
      const int base=(luma-yOffset)*invY_;
      pixel[0]=Byte(Round(base+cr));
      pixel[1]=Byte(Round(base+cg));
      pixel[2]=Byte(Round(base+cb));
      pixel[3]=255;
    };
    // 按 2x2 像素块复用 UV 色度项，减少 75% 色度寻址与乘法，并与逐像素计算保持逐位一致。
    for(int y=0;y<height;y+=2) {
      const uint8_t* yRow0=nv12+static_cast<size_t>(y)*stride;
      const uint8_t* yRow1=yRow0+stride;
      const uint8_t* uvRow=uvPlane+static_cast<size_t>(y/2)*stride;
      uint8_t* outRow0=rgba+static_cast<size_t>(y)*rgbaRowBytes;
      uint8_t* outRow1=outRow0+rgbaRowBytes;
      for(int x=0;x<width;x+=2) {
        const int u=uvRow[x]-128;
        const int v=uvRow[x+1]-128;
        const int cr=v*invRV_;
        const int cg=u*invGU_+v*invGV_;
        const int cb=u*invBU_;
        uint8_t* p0=outRow0+static_cast<size_t>(x)*4;
        uint8_t* p1=outRow1+static_cast<size_t>(x)*4;
        writePixel(p0,yRow0[x],cr,cg,cb);
        writePixel(p0+4,yRow0[x+1],cr,cg,cb);
        writePixel(p1,yRow1[x],cr,cg,cb);
        writePixel(p1+4,yRow1[x+1],cr,cg,cb);
      }
    }
    return true;
  }
  bool FromRgba(const uint8_t* rgba,size_t rgbaBytes,int width,int height,int stride,int slice,
                uint8_t* nv12,size_t nvBytes) const {
    const size_t bytes=Bytes(width,height,stride,slice);
    if(!bytes||!nv12||!rgba||nvBytes<bytes||rgbaBytes<static_cast<size_t>(width)*height*4)return false;
    const size_t yBytes=static_cast<size_t>(stride)*slice;
    std::memset(nv12,full_?0:16,yBytes);std::memset(nv12+yBytes,128,yBytes/2);
    for(int y=0;y<height;++y)for(int x=0;x<width;++x) {
      const uint8_t* pixel=rgba+(static_cast<size_t>(y)*width+x)*4;
      nv12[static_cast<size_t>(y)*stride+x]=Byte((full_?0:16)+Round(pixel[0]*yR_+pixel[1]*yG_+pixel[2]*yB_));
    }
    for(int y=0;y<height;y+=2)for(int x=0;x<width;x+=2) {
      int r=0,g=0,b=0;
      for(int dy=0;dy<2;++dy)for(int dx=0;dx<2;++dx) {
        const uint8_t* p=rgba+(static_cast<size_t>(y+dy)*width+x+dx)*4;r+=p[0];g+=p[1];b+=p[2];
      }
      const size_t c=yBytes+static_cast<size_t>(y/2)*stride+x;
      nv12[c]=Byte(128+Round4(r*uR_+g*uG_+b*uB_));
      nv12[c+1]=Byte(128+Round4(r*vR_+g*vG_+b*vB_));
    }
    return true;
  }
 private:
  static int Q(double value) { return static_cast<int>(std::lround(value*16384)); }
  static int Round(int value) { return value<0?-((-value+8192)/16384):(value+8192)/16384; }
  static int Round4(int value) { return value<0?-((-value+32768)/65536):(value+32768)/65536; }
  static uint8_t Byte(int value) { return static_cast<uint8_t>(std::clamp(value,0,255)); }
  bool full_;
  int yR_,yG_,yB_,uR_,uG_,uB_,vR_,vG_,vB_,invY_,invRV_,invBU_,invGU_,invGV_;
};
}  // namespace movingclip
#endif
