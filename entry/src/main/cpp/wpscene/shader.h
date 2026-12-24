// 把包内着色器翻译成 GLSL ES 3.00，并读出注释里声明的参数、贴图与开关。
#pragma once
#include <map>
#include <string>
#include <vector>

#include "json.h"
#include "package.h"

namespace wps {
struct ShaderUniform {
    std::string name;
    std::string type;
    /** 编辑器中的名字（constantshadervalues 的键）；没有注释时为空。 */
    std::string material;
    Json fallback;
    /** 贴图槽位，非贴图为 -1。 */
    int slot = -1;
    /** 该槽有贴图时自动打开的开关。 */
    std::string combo;
};

struct ShaderSource {
    std::string vertex;
    std::string fragment;
    /** 整数字面量补成浮点后的版本：桌面着色器常依赖 GLSL ES 不允许的隐式转换。 */
    std::string looseVertex;
    /** 补全类型转换的版本；无法推导时为空。 */
    std::string typedVertex, typedFragment;
    std::string looseFragment;
    std::vector<ShaderUniform> uniforms;
};

using Combos = std::map<std::string, int>;

/** bound：各槽是否已绑定贴图。找不到着色器时返回 false。 */
bool BuildShader(const Package& package, const std::string& name, const Combos& combos, const std::vector<bool>& bound,
    ShaderSource& out);
}  // namespace wps
