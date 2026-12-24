// 作者着色器按 HLSL 的宽松规则书写；这里推导每个表达式的类型，补上 GLSL ES 要求的显式转换。
#pragma once
#include <map>
#include <string>

namespace wps {
/** 顶点输出的名字与类型，供片元阶段对齐。 */
using Varyings = std::map<std::string, std::string>;
/**
 * source 不含 #version 与 precision 行。返回改写后的完整源码；遇到无法理解的语法时返回空串。
 * 顶点阶段填写 varyings，片元阶段据此修正声明。
 */
std::string TypeShader(const std::string& source, bool fragment, Varyings& varyings);
}  // namespace wps
