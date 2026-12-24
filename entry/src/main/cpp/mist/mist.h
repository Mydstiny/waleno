#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

// 页面切换的雾化舞台：旧页面从手指处开始失焦化开，盖满后换页，再与同样模糊的新页面交融。
// 一个线程、一个上下文，只在切换期间绘制；静止时线程睡眠，画布完全透明。
namespace Mist {

namespace Param {
enum : size_t {
    FROM_X, FROM_Y, ASPECT, GATHER_MS, REVEAL_MS, SCALE, KEEP_L, KEEP_T, KEEP_R, KEEP_B, KEEP_RADIUS, COUNT
};
}

enum class Phase : int { IDLE = 0, GATHERING = 1, COVERED = 2, REVEALING = 3 };

/** 一页画面：RGBA 或 BGRA，首行在上。 */
struct Picture {
    std::vector<uint8_t> pixels;
    int width = 0;
    int height = 0;
    int stride = 0;
    bool bgra = false;
};

struct Stats {
    int frames = 0;
    float average = 0;
    float longest = 0;
    float draw = 0;
};

void Attach(uint64_t surfaceId, int width, int height);
void Detach();
void Gather(Picture page, std::vector<float> params);
void Reveal();
void Stop();
Phase Now();
Stats Last();

}  // namespace Mist
