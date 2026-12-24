// 场景渲染器：在调用方已激活的 GLES 3 上下文里装载并绘制，时间由外部给定，因此预览与导出逐帧一致。
#pragma once
#include <memory>
#include <string>

#include "platform.h"

namespace wps {
class Scene {
public:
    Scene();
    ~Scene();
    /** 装载资源并编译着色器；没有任何可绘制图层时返回 false，原因在 Report 里。 */
    bool Load(const std::string& path, Platform platform);
    int Width() const;
    int Height() const;
    /** 画出 seconds 时刻，写入 framebuffer（0 为窗口）。cover：铺满并裁边，否则完整显示。 */
    void Draw(double seconds, unsigned framebuffer, int width, int height, bool cover, bool bottomUp);
    /** 触点位置（0..1，左上为原点），驱动视差与指针效果。 */
    void Pointer(float x, float y, bool down = false);
    /** JSON 数组：name、loop、silent、volume、file。 */
    std::string Sounds() const;
    bool SoundFile(size_t index, Bytes& out) const;
    /** JSON：尺寸、已绘制与总图层数、未能还原的内容。 */
    std::string Report() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}  // namespace wps
