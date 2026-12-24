// 引擎公共函数与通用着色器的自有实现：只按包内着色器的调用方式提供同名接口，不含 Wallpaper Engine 的源码。
#pragma once

namespace wps {
constexpr const char* kPrelude = R"(#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
#define GLSL 1
#define HLSL 0
#define mul(a, b) ((b) * (a))
#define frac fract
#define lerp mix
#define fmod(a, b) ((a) - (b) * trunc((a) / (b)))
#define atan2(a, b) atan(a, b)
#define saturate(x) clamp(x, 0.0, 1.0)
#define ddx dFdx
#define ddy dFdy
#define log10(x) (log(x) * 0.4342944819)
#define float2 vec2
#define float3 vec3
#define float4 vec4
#define int2 ivec2
#define int3 ivec3
#define int4 ivec4
#define uint2 uvec2
#define uint3 uvec3
#define uint4 uvec4
#define float2x2 mat2
#define float3x3 mat3
#define float4x4 mat4
#define CAST2(x) (vec2(x))
#define CAST3(x) (vec3(x))
#define CAST4(x) (vec4(x))
#define CAST3X3(x) (mat3(x))
#define texSample2D(s, uv) texture(s, uv)
#define texSample2DLod(s, uv, lod) textureLod(s, uv, lod)
#define texSample2DBias(s, uv, bias) texture(s, uv, bias)
#define texture2D texture
#define texture2DLod textureLod
)";

constexpr const char* kCommon = R"(
#ifndef M_PI
#define M_PI 3.14159265359
#define M_PI_2 6.28318530718
#define M_PI_HALF 1.57079632679
#define SQRT_2 1.41421356237
#define SQRT_3 1.73205080756
#endif
vec2 rotateVec2(vec2 v, float r) {
  float c = cos(r), s = sin(r);
  return vec2(v.x * c - v.y * s, v.x * s + v.y * c);
}
float greyscale(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }
vec3 hsv2rgb(vec3 c) {
  vec3 p = abs(fract(c.xxx + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
  return c.z * mix(vec3(1.0), clamp(p - 1.0, 0.0, 1.0), c.y);
}
vec3 rgb2hsv(vec3 c) {
  float top = max(c.r, max(c.g, c.b)), low = min(c.r, min(c.g, c.b)), d = top - low;
  float h = d < 1e-6 ? 0.0 : top == c.r ? (c.g - c.b) / d : top == c.g ? 2.0 + (c.b - c.r) / d : 4.0 + (c.r - c.g) / d;
  return vec3(fract(h / 6.0), top > 0.0 ? d / top : 0.0, top);
}
)";

constexpr const char* kCommonFragment = R"(
#ifndef WPS_FRAGMENT
#define WPS_FRAGMENT
vec3 DecompressNormal(vec4 n) {
  vec2 xy = n.wy * 2.0 - 1.0;
  return vec3(xy, sqrt(clamp(1.0 - dot(xy, xy), 0.0, 1.0)));
}
vec4 DecompressNormalWithMask(vec4 n) {
  vec2 xy = n.wy * 2.0 - 1.0;
  return vec4(xy, sqrt(clamp(1.0 - dot(xy, xy), 0.0, 1.0)), n.r);
}
vec4 ConvertSampleR8(vec4 s) { return s.rrrr; }
vec4 ConvertTexture0Format(vec4 s) { return s; }
#endif
)";

constexpr const char* kCommonVertex = R"(
#ifndef WPS_VERTEX
#define WPS_VERTEX
mat3 BuildTangentSpace(vec3 normal, vec4 tangent) {
  vec3 n = normalize(normal), t = normalize(tangent.xyz);
  return mat3(t, cross(n, t) * tangent.w, n);
}
mat3 BuildTangentSpace(mat3 model, vec3 normal, vec4 tangent) {
  vec3 n = normalize(model * normal), t = normalize(model * tangent.xyz);
  return mat3(t, cross(n, t) * tangent.w, n);
}
#endif
)";

constexpr const char* kCommonBlending = R"(
#ifndef WPS_BLENDING
#define WPS_BLENDING
float wpsLum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }
vec3 wpsClip(vec3 c) {
  float l = wpsLum(c), n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
  if (n < 0.0) { c = l + (c - l) * l / max(l - n, 1e-5); }
  if (x > 1.0) { c = l + (c - l) * (1.0 - l) / max(x - l, 1e-5); }
  return c;
}
vec3 wpsSetLum(vec3 c, float l) { return wpsClip(c + (l - wpsLum(c))); }
float wpsSat(vec3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
vec3 wpsSetSat(vec3 c, float s) {
  float n = min(c.r, min(c.g, c.b)), d = wpsSat(c);
  return d > 0.0 ? (c - n) * s / d : vec3(0.0);
}
vec3 BlendLinearDodge(vec3 a, vec3 b) { return min(a + b, vec3(1.0)); }
vec3 BlendLinearBurn(vec3 a, vec3 b) { return max(a + b - 1.0, vec3(0.0)); }
vec3 BlendScreen(vec3 a, vec3 b) { return 1.0 - (1.0 - a) * (1.0 - b); }
vec3 BlendMultiply(vec3 a, vec3 b) { return a * b; }
vec3 BlendColorDodge(vec3 a, vec3 b) { return min(a / max(1.0 - b, vec3(1e-4)), vec3(1.0)); }
vec3 BlendColorBurn(vec3 a, vec3 b) { return max(1.0 - (1.0 - a) / max(b, vec3(1e-4)), vec3(0.0)); }
vec3 BlendHardLight(vec3 a, vec3 b) { return mix(2.0 * a * b, 1.0 - 2.0 * (1.0 - a) * (1.0 - b), step(0.5, b)); }
vec3 BlendOverlay(vec3 a, vec3 b) { return BlendHardLight(b, a); }
vec3 BlendSoftLight(vec3 a, vec3 b) {
  return mix(2.0 * a * b + a * a * (1.0 - 2.0 * b), sqrt(max(a, 0.0)) * (2.0 * b - 1.0) + 2.0 * a * (1.0 - b), step(0.5, b));
}
vec3 BlendVividLight(vec3 a, vec3 b) { return mix(BlendColorBurn(a, 2.0 * b), BlendColorDodge(a, 2.0 * b - 1.0), step(0.5, b)); }
vec3 BlendLinearLight(vec3 a, vec3 b) { return clamp(a + 2.0 * b - 1.0, 0.0, 1.0); }
vec3 BlendPinLight(vec3 a, vec3 b) { return mix(min(a, 2.0 * b), max(a, 2.0 * b - 1.0), step(0.5, b)); }
vec3 BlendReflect(vec3 a, vec3 b) { return min(a * a / max(1.0 - b, vec3(1e-4)), vec3(1.0)); }
vec3 wpsBlend(int mode, vec3 a, vec3 b) {
  if (mode == 1) return min(a, b);
  if (mode == 2) return a * b;
  if (mode == 3) return BlendColorBurn(a, b);
  if (mode == 4) return BlendLinearBurn(a, b);
  if (mode == 5) return wpsLum(a) < wpsLum(b) ? a : b;
  if (mode == 6) return max(a, b);
  if (mode == 7) return BlendScreen(a, b);
  if (mode == 8) return BlendColorDodge(a, b);
  if (mode == 9) return BlendLinearDodge(a, b);
  if (mode == 10) return wpsLum(a) > wpsLum(b) ? a : b;
  if (mode == 11) return BlendOverlay(a, b);
  if (mode == 12) return BlendSoftLight(a, b);
  if (mode == 13) return BlendHardLight(a, b);
  if (mode == 14) return BlendVividLight(a, b);
  if (mode == 15) return BlendLinearLight(a, b);
  if (mode == 16) return BlendPinLight(a, b);
  if (mode == 17) return step(0.5, BlendVividLight(a, b));
  if (mode == 18) return abs(a - b);
  if (mode == 19) return a + b - 2.0 * a * b;
  if (mode == 20) return max(a - b, vec3(0.0));
  if (mode == 21) return BlendReflect(a, b);
  if (mode == 22) return BlendReflect(b, a);
  if (mode == 23) return min(a, b) - max(a, b) + 1.0;
  if (mode == 24) return (a + b) * 0.5;
  if (mode == 25) return 1.0 - abs(1.0 - a - b);
  if (mode == 26) return wpsSetLum(wpsSetSat(b, wpsSat(a)), wpsLum(a));
  if (mode == 27) return wpsSetLum(wpsSetSat(a, wpsSat(b)), wpsLum(a));
  if (mode == 28) return wpsSetLum(b, wpsLum(a));
  if (mode == 29) return wpsSetLum(a, wpsLum(b));
  if (mode == 30) return max(a.r, max(a.g, a.b)) * b;
  return b;
}
vec3 ApplyBlending(const int mode, vec3 a, vec3 b, float opacity) {
  if (mode == 31) return a + b * opacity;
  return mix(a, wpsBlend(mode, a, b), opacity);
}
vec3 ContrastSaturationBrightness(vec3 color, float brightness, float saturation, float contrast) {
  vec3 lit = color * brightness;
  return mix(vec3(0.5), mix(vec3(dot(lit, vec3(0.2125, 0.7154, 0.0721))), lit, saturation), contrast);
}
#define BlendOpacity(base, blend, F, O) (F(base, blend) * (O) + (base) * (1.0 - (O)))
vec3 BlendAdd(vec3 a, vec3 b) { return min(a + b, vec3(1.0)); }
vec3 BlendLighten(vec3 a, vec3 b) { return max(a, b); }
vec3 BlendDarken(vec3 a, vec3 b) { return min(a, b); }
vec3 BlendNormal(vec3 a, vec3 b) { return b; }
vec3 BlendDifference(vec3 a, vec3 b) { return abs(a - b); }
vec3 ApplyBlending(float mode, vec3 a, vec3 b, float opacity) { return ApplyBlending(int(mode + 0.5), a, b, opacity); }
#endif
)";

constexpr const char* kCommonBlur = R"(
#ifndef WPS_BLUR
#define WPS_BLUR
vec4 wpsBlur(vec2 uv, vec2 d, int n, float sigma) {
  vec4 sum = vec4(0.0);
  float total = 0.0;
  for (int i = -n; i <= n; i++) {
    float w = exp(-float(i * i) / (2.0 * sigma * sigma));
    vec4 s = texture(g_Texture0, uv + d * float(i));
    sum += vec4(s.rgb * s.a, s.a) * w;
    total += w;
  }
  return vec4(sum.a > 0.0 ? sum.rgb / sum.a : vec3(0.0), sum.a / total);
}
vec4 blur13a(vec2 uv, vec2 d) { return wpsBlur(uv, d, 6, 2.6); }
vec4 blur7a(vec2 uv, vec2 d) { return wpsBlur(uv, d, 3, 1.5); }
vec4 blur3a(vec2 uv, vec2 d) { return wpsBlur(uv, d, 1, 0.8); }
vec3 blur13(vec2 uv, vec2 d) { return blur13a(uv, d).rgb; }
vec3 blur7(vec2 uv, vec2 d) { return blur7a(uv, d).rgb; }
vec3 blur3(vec2 uv, vec2 d) { return blur3a(uv, d).rgb; }
#endif
)";

constexpr const char* kCommonPerspective = R"(
#ifndef WPS_PERSPECTIVE
#define WPS_PERSPECTIVE
mat3 squareToQuad(vec2 a, vec2 b, vec2 c, vec2 d) {
  vec2 s = a - b + c - d, p = b - c, q = d - c;
  float k = p.x * q.y - q.x * p.y;
  float g = (s.x * q.y - q.x * s.y) / k, h = (p.x * s.y - s.x * p.y) / k;
  return mat3(b.x - a.x + g * b.x, b.y - a.y + g * b.y, g, d.x - a.x + h * d.x, d.y - a.y + h * d.y, h, a.x, a.y, 1.0);
}
#endif
)";

constexpr const char* kCommonComposite = R"(
#ifndef WPS_COMPOSITE
#define WPS_COMPOSITE
vec2 ApplyCompositeOffset(vec2 uv, vec2 size) { return uv; }
#ifndef COMPOSITE
#define COMPOSITE 0
#endif
#ifndef COMPOSITEMONO
#define COMPOSITEMONO 0
#endif
vec4 ApplyComposite(vec4 original, vec4 effect) {
#if COMPOSITEMONO
  effect.rgb = vec3(dot(effect.rgb, vec3(0.299, 0.587, 0.114)));
#endif
#if COMPOSITE == 1
#ifndef BLENDMODE
#define BLENDMODE 0
#endif
  return vec4(ApplyBlending(BLENDMODE, original.rgb, effect.rgb, effect.a), max(original.a, effect.a));
#elif COMPOSITE == 2
  return vec4(mix(effect.rgb, original.rgb, original.a), max(original.a, effect.a));
#elif COMPOSITE == 3
  return vec4(effect.rgb, effect.a * (1.0 - original.a));
#else
  return effect;
#endif
}
#endif
)";

constexpr const char* kCommonParticles = R"(
#ifndef WPS_PARTICLES
#define WPS_PARTICLES
#ifndef WPS_FRAGMENT_STAGE
uniform mat4 g_ModelViewProjectionMatrix;
uniform vec4 g_Texture0Resolution;
uniform vec4 g_RenderVar0;
uniform vec4 g_RenderVar1;
void ComputeParticleTangents(vec3 rotation, out vec3 right, out vec3 up) {
  float c = cos(rotation.z), s = sin(rotation.z);
  right = vec3(c, s, 0.0);
  up = vec3(-s, c, 0.0);
}
void ComputeParticleTrailTangents(vec3 position, vec3 velocity, out vec3 right, out vec3 up) {
  vec2 d = velocity.xy / max(length(velocity.xy), 1e-3);
  right = vec3(d.y, -d.x, 0.0);
  up = vec3(velocity.xy * g_RenderVar0.x, 0.0);
  float reach = length(up);
  up = vec3(d * max(min(reach, g_RenderVar0.y), 1.0), 0.0);
}
vec3 ComputeParticlePosition(vec2 uv, float ratio, vec4 place, vec3 right, vec3 up) {
  return place.xyz + right * ((uv.x - 0.5) * place.w) - up * ((uv.y - 0.5) * place.w * ratio);
}
void ComputeSpriteFrame(float life, inout vec4 uv, out vec2 offset, out float blend) { offset = vec2(0.0); blend = 0.0; }
void ComputeSpriteFrame(float life, inout vec2 uv, out vec2 offset, out float blend) { offset = vec2(0.0); blend = 0.0; }
void ComputeScreenRefractionTangents(vec3 clip, mat3 rotation, out vec3 coord, out vec4 tangents) {
  coord = vec3(clip.x * 0.5 + clip.z * 0.5, clip.y * 0.5 + clip.z * 0.5, clip.z);
  tangents = vec4(1.0, 0.0, 0.0, 1.0);
}
#endif
#endif
)";

constexpr const char* kImageVertex = R"(
uniform mat4 g_ModelViewProjectionMatrix;
in vec3 a_Position;
in vec2 a_TexCoord;
out vec2 v_TexCoord;
void main() {
  gl_Position = g_ModelViewProjectionMatrix * vec4(a_Position, 1.0);
  v_TexCoord = a_TexCoord;
}
)";

constexpr const char* kImageFragment = R"(
uniform sampler2D g_Texture0; // {"material":"albedo"}
uniform vec4 g_Color4;
uniform float g_Brightness;
uniform float g_UserAlpha;
uniform float wpsAlpha; // {"material":"alpha","default":1}
uniform float wpsBright; // {"material":"brightness","default":1}
in vec2 v_TexCoord;
void main() {
  vec4 c = texture(g_Texture0, v_TexCoord);
  gl_FragColor = vec4(c.rgb * g_Color4.rgb * g_Brightness * wpsBright, c.a * g_Color4.a * g_UserAlpha * wpsAlpha);
}
)";

constexpr const char* kColorFragment = R"(
uniform vec4 g_Color4;
uniform float g_Brightness;
uniform float g_UserAlpha;
void main() { gl_FragColor = vec4(g_Color4.rgb * g_Brightness, g_Color4.a * g_UserAlpha); }
)";

/** 需要读取背景的图层混合（colorBlendMode）。 */
constexpr const char* kBlendFragment = R"(
#include "common_blending.h"
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform vec4 g_Color4;
uniform float g_Brightness;
uniform float g_UserAlpha;
uniform vec4 g_TargetSize;
in vec2 v_TexCoord;
void main() {
  vec4 c = texture(g_Texture0, v_TexCoord);
  vec3 under = texture(g_Texture1, gl_FragCoord.xy * g_TargetSize.xy).rgb;
  gl_FragColor = vec4(ApplyBlending(BLENDMODE, under, c.rgb * g_Color4.rgb * g_Brightness, c.a * g_Color4.a * g_UserAlpha), 1.0);
}
)";

constexpr const char* kSpriteVertex = R"(
uniform mat4 g_ModelViewProjectionMatrix;
in vec3 a_Position;
in vec2 a_TexCoord;
in vec4 a_Color;
out vec2 v_TexCoord;
out vec4 v_Color;
void main() {
  gl_Position = g_ModelViewProjectionMatrix * vec4(a_Position, 1.0);
  v_TexCoord = a_TexCoord;
  v_Color = a_Color;
}
)";

constexpr const char* kSpriteFragment = R"(
uniform sampler2D g_Texture0;
uniform float wpsBright; // {"material":"ui_editor_properties_overbright","default":1}
in vec2 v_TexCoord;
in vec4 v_Color;
void main() {
  vec4 c = texture(g_Texture0, v_TexCoord);
#if WPS_R8
  c = vec4(1.0, 1.0, 1.0, c.r);
#endif
  gl_FragColor = vec4(c.rgb * v_Color.rgb * wpsBright, c.a * v_Color.a);
}
)";

constexpr const char* kBrightFragment = R"(
uniform sampler2D g_Texture0;
uniform vec4 g_Bloom;
in vec2 v_TexCoord;
void main() {
  vec3 c = texture(g_Texture0, v_TexCoord).rgb;
  float top = max(c.r, max(c.g, c.b));
  gl_FragColor = vec4(c * smoothstep(g_Bloom.x * 0.8, g_Bloom.x * 1.2 + 0.01, top), 1.0);
}
)";

constexpr const char* kGaussFragment = R"(
uniform sampler2D g_Texture0;
uniform vec4 g_Bloom;
in vec2 v_TexCoord;
void main() {
  vec3 sum = vec3(0.0);
  float total = 0.0;
  for (int i = -8; i <= 8; i++) {
    float w = exp(-float(i * i) / 28.0);
    sum += texture(g_Texture0, v_TexCoord + g_Bloom.xy * float(i)).rgb * w;
    total += w;
  }
  gl_FragColor = vec4(sum / total, 1.0);
}
)";

constexpr const char* kFinalFragment = R"(
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform vec4 g_Bloom;
in vec2 v_TexCoord;
void main() {
  gl_FragColor = vec4(texture(g_Texture0, v_TexCoord).rgb + texture(g_Texture1, v_TexCoord).rgb * g_Bloom.x, 1.0);
}
)";
}  // namespace wps
