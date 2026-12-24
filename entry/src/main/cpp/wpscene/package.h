// 壁纸资源的来源：桌面 scene.pkg（PKGV）、移动端 .mpkg（PKGM）或已解包目录，读取方式一致。
#pragma once
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace wps {
using Bytes = std::vector<uint8_t>;

class Package {
public:
    /** path 可以是包文件、目录或目录内的 project.json / scene.json；失败返回空。 */
    static std::unique_ptr<Package> Open(const std::string& path);
    ~Package();
    Package(const Package&) = delete;
    Package& operator=(const Package&) = delete;
    bool Read(const std::string& name, Bytes& out) const;
    bool ReadText(const std::string& name, std::string& out) const;
    bool Has(const std::string& name) const;
    /** 脚本用短路径引用创意工坊素材时，补全为 models/workshop/<编号>/… 的实际路径。 */
    std::string Locate(const std::string& name) const;

private:
    Package() = default;
    bool OpenContainer(const std::string& path);
    struct Entry { uint64_t offset; uint32_t size; };
    int fd_ = -1;
    std::string root_;
    std::unordered_map<std::string, Entry> entries_;
    std::unordered_map<std::string, std::string> paths_;
    /** 目录里同时有 scene.pkg 时先查包再查目录。 */
    std::unique_ptr<Package> inner_;
};
}  // namespace wps
