#pragma once

// 自有着色器。旧页面先做成一组由清到糊的画面（逐级缩小再平滑放大，见 Jimenez 2014 的多级泛光），
// 切换时按每处的失焦程度在它们之间取色：半径再大也没有方块，且每帧只需取几次样。
namespace Mist {

constexpr const char* kVertex = R"GLSL(#version 300 es
in vec2 aPos;
out vec2 vUv;
void main() { vUv = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }
)GLSL";

/** 缩小一半：13 次取样，避免细线和文字在缩小时闪烁。 */
constexpr const char* kShrink = R"GLSL(#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uFrom;
uniform vec2 uTexel;
out vec4 outColor;
vec3 at(float x, float y) { return texture(uFrom, vUv + vec2(x, y) * uTexel).rgb; }
void main() {
  vec3 near = at(-1.0, -1.0) + at(1.0, -1.0) + at(-1.0, 1.0) + at(1.0, 1.0);
  vec3 edge = at(0.0, -2.0) + at(-2.0, 0.0) + at(2.0, 0.0) + at(0.0, 2.0);
  vec3 corner = at(-2.0, -2.0) + at(2.0, -2.0) + at(-2.0, 2.0) + at(2.0, 2.0);
  outColor = vec4(near * 0.125 + edge * 0.0625 + corner * 0.03125 + at(0.0, 0.0) * 0.125, 1.0);
}
)GLSL";

/** 放大一倍：3x3 帐篷滤波，得到平滑的渐变。 */
constexpr const char* kGrow = R"GLSL(#version 300 es
precision highp float;
in vec2 vUv;
uniform sampler2D uFrom;
uniform vec2 uTexel;
out vec4 outColor;
vec3 at(float x, float y) { return texture(uFrom, vUv + vec2(x, y) * uTexel).rgb; }
void main() {
  vec3 sum = at(0.0, 0.0) * 4.0 + (at(0.0, -1.0) + at(-1.0, 0.0) + at(1.0, 0.0) + at(0.0, 1.0)) * 2.0 +
    at(-1.0, -1.0) + at(1.0, -1.0) + at(-1.0, 1.0) + at(1.0, 1.0);
  outColor = vec4(sum / 16.0, 1.0);
}
)GLSL";

constexpr const char* kMist = R"GLSL(#version 300 es
precision highp float;
precision highp sampler2DArray;
in vec2 vUv;
uniform sampler2D uPage;
uniform sampler2DArray uSoft;
uniform float uTop;
uniform vec2 uFrom;
uniform float uAspect;
uniform float uFar;
uniform float uGather;
uniform float uReveal;
uniform float uTime;
uniform vec4 uKeep;
uniform float uKeepRadius;
out vec4 outColor;

float ease(float x) { x = clamp(x, 0.0, 1.0); return x * x * x * (x * (x * 6.0 - 15.0) + 10.0); }
/** 0 为原图，1 起依次更糊；相邻两级之间平滑过渡。 */
vec3 defocus(vec2 at, float level) {
  if (level < 1.0) { return mix(texture(uPage, at).rgb, texture(uSoft, vec3(at, 0.0)).rgb, level); }
  float under = floor(level);
  return mix(texture(uSoft, vec3(at, under - 1.0)).rgb, texture(uSoft, vec3(at, min(under, uTop - 1.0))).rgb, level - under);
}
/** 很缓、很大的起伏，只用来错开各处的时间并让最糊的画面微微流动，不产生可见纹理。 */
vec2 swell(vec2 p, float t) {
  return vec2(sin(p.x * 2.1 + t) + sin(p.y * 2.7 - t * 0.8 + 1.3) + sin((p.x + p.y) * 1.7 + t * 0.6 + 4.1),
              sin(p.y * 2.3 + t * 0.9 + 2.2) + sin(p.x * 2.9 - t * 0.7) + sin((p.x - p.y) * 1.9 - t * 0.5 + 0.7)) / 3.0;
}
float keep(vec2 uv) {
  vec2 a = uKeep.xy, b = uKeep.zw;
  if (b.x <= a.x) { return 0.0; }
  vec2 k = vec2(uAspect, 1.0);
  vec2 side = (b - a) * 0.5 * k;
  float r = min(uKeepRadius, side.y);
  vec2 q = abs((uv - (a + b) * 0.5) * k) - side + r;
  float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
  return 1.0 - smoothstep(-0.002, 0.012, d);
}
void main() {
  vec2 uv = vec2(vUv.x, 1.0 - vUv.y);
  vec2 away = (uv - uFrom) * vec2(uAspect, 1.0);
  float far = length(away) / uFar;
  vec2 wave = swell(vec2(uv.x * uAspect, uv.y) * 1.3, uTime * 0.9);

  // 从手指处开始失焦，向外蔓延；先后只差一点，整页始终是一个整体。
  float late = far * 0.30 + wave.x * 0.05 + 0.05;
  float soft = ease(uGather * 1.38 - late);
  float gone = ease(uReveal * 1.24 - far * 0.18 - wave.y * 0.03 - 0.03);

  // 轻轻向外舒展；最糊时缓缓流动。
  vec2 at = uFrom + (uv - uFrom) * (1.0 - 0.045 * soft - 0.03 * gone);
  at += wave * vec2(1.0 / uAspect, 1.0) * 0.014 * soft;
  vec3 col = defocus(clamp(at, 0.001, 0.999), soft * (uTop - 1.2));
  // 光散开时略微提亮、保持色彩浓度（在线性光下计算）。
  float gray = dot(col, vec3(0.2126, 0.7152, 0.0722));
  col = mix(vec3(gray), col, 1.0 + 0.14 * soft) * (1.0 + 0.05 * soft);

  // 刚开始失焦时迅速接替下面真实的页面，此刻两者几乎相同，看不出交接。
  float alpha = smoothstep(0.0, 0.10, soft) * (1.0 - gone) * (1.0 - keep(uv));
  col = clamp(col, 0.0, 1.0);
  col = mix(col * 12.92, 1.055 * pow(col, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, col));
  // 抖动，避免大面积渐变出现色带。
  float grain = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
  outColor = vec4(clamp(col + grain / 200.0, 0.0, 1.0) * alpha, alpha);
}
)GLSL";

}  // namespace Mist
