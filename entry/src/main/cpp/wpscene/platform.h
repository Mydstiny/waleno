// 渲染器需要的平台能力。都可以缺省，缺少时对应内容不还原并记入报告。
#pragma once
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "texture.h"

namespace wps {
/** 脚本引擎：只有“执行一段源码、取回字符串”一个入口，脚本接触不到文件、网络或系统接口。 */
class ScriptEngine {
public:
    virtual ~ScriptEngine() = default;
    /** 抛出异常时返回 false，out 为错误说明。 */
    virtual bool Run(const std::string& source, std::string& out) = 0;
};

struct TextRequest {
    /** 已按换行拆开的 UTF-8 文本。 */
    std::vector<std::string> lines;
    /** 字体文件；空为系统字体。 */
    const Bytes* font = nullptr;
    float pixels = 32;
    /** -1 左，0 中，1 右。 */
    int align = 0;
};

/** 视频贴图的取帧器。 */
class VideoFrames {
public:
    virtual ~VideoFrames() = default;
    virtual double Seconds() const = 0;
    /** 取 seconds 处的画面，RGBA、首行在上。wait 为假时不等待解码，没有新画面就返回 false。 */
    virtual bool At(double seconds, bool wait, Bytes& rgba, int& width, int& height) = 0;
};

struct Platform {
    ImageDecoder image;
    /** 白色字形，透明底，直通 alpha。 */
    std::function<bool(const TextRequest&, Bytes& rgba, int& width, int& height)> text;
    std::function<std::unique_ptr<ScriptEngine>()> script;
    std::function<std::unique_ptr<VideoFrames>(const Bytes& file)> video;
    /** 装载时的系统时间（毫秒）；脚本里的时钟从这里按画面时间推进。 */
    double epoch = 0;
};
}  // namespace wps
