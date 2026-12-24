// 场景文件用的小型 JSON 读取器：容忍注释、尾逗号与 BOM（创意工坊里都出现过）。
#pragma once
#include <cstdlib>
#include <map>
#include <string>
#include <vector>

namespace wps {
class Json {
public:
    enum class Type { Null, Bool, Number, String, Array, Object };
    Type type = Type::Null;
    bool flag = false;
    double number = 0;
    std::string text;
    std::vector<Json> items;
    std::map<std::string, Json> fields;

    static bool Parse(const std::string& source, Json& out);
    bool IsObject() const { return type == Type::Object; }
    bool IsArray() const { return type == Type::Array; }
    bool IsString() const { return type == Type::String; }
    bool IsNumber() const { return type == Type::Number; }
    bool IsNull() const { return type == Type::Null; }
    bool Has(const std::string& key) const { return IsObject() && fields.count(key) != 0; }
    /** 缺少的键返回共享的空值，便于连续取用。 */
    const Json& operator[](const std::string& key) const;
    std::string Str(const std::string& fallback = "") const { return IsString() ? text : fallback; }
    double Num(double fallback = 0) const;
    bool Bool(bool fallback = false) const;
    /** 数字或 "1 2 3" 形式的字符串。 */
    std::vector<float> Floats() const;
    std::string Dump() const;
};
}  // namespace wps
