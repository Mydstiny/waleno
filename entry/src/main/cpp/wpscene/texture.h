// .tex 贴图：桌面（BCn、RG88、R8、内嵌 PNG/JPG）与移动端（ETC2）两套编码。
#pragma once
#include <functional>
#include <string>

#include "package.h"

namespace wps {
struct SpriteFrame {
    int image = 0;
    float seconds = 0;
    /** 在图集中的位置与两条边向量，单位像素（旋转打包时两条边不与轴平行）。 */
    float x = 0, y = 0, ux = 0, uy = 0, vx = 0, vy = 0;
};

struct TextureData {
    enum class Format { RGBA8, RG8, R8, ETC2_RGBA };
    Format format = Format::RGBA8;
    /** 贴图存储尺寸与其中有效画面的尺寸。 */
    int width = 0, height = 0, imageWidth = 0, imageHeight = 0;
    bool nearest = false, clamp = false;
    /** 精灵图可有多张图集。 */
    std::vector<Bytes> images;
    std::vector<SpriteFrame> frames;
    /** 视频贴图的 MP4 原文；非空时 images 为空。 */
    Bytes video;
};

/** 平台解码器：把 PNG/JPG 等文件解成 RGBA（直通 alpha，首行在上）。 */
using ImageDecoder = std::function<bool(const Bytes& file, Bytes& rgba, int& width, int& height)>;

/** 失败时 error 给出原因（固定词，不含路径）。 */
bool LoadTex(const Bytes& data, const ImageDecoder& decode, TextureData& out, std::string& error);
bool LoadImageFile(const Bytes& data, const ImageDecoder& decode, TextureData& out);
}  // namespace wps
