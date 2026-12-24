#include "package.h"

#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cstring>

namespace wps {
namespace {
constexpr uint32_t kMaxEntries = 200000;
constexpr uint32_t kMaxName = 4096;
constexpr uint64_t kMaxEntryBytes = 512ULL * 1024 * 1024;

/** 统一为小写正斜杠；含越界段时返回空，保证读不到包外文件。 */
std::string Normalize(const std::string& name) {
    std::string out;
    std::string part;
    for (size_t i = 0; i <= name.size(); i++) {
        const char c = i < name.size() ? name[i] : '/';
        if (c == '/' || c == '\\') {
            if (part == "..") { return ""; }
            if (!part.empty() && part != ".") { out += out.empty() ? part : "/" + part; }
            part.clear();
        } else {
            if (c == '\0') { return ""; }
            part += static_cast<char>(c >= 'A' && c <= 'Z' ? c + 32 : c);
        }
    }
    return out;
}

bool ReadAt(int fd, uint64_t offset, void* data, size_t size) {
    auto* p = static_cast<uint8_t*>(data);
    while (size > 0) {
        const ssize_t n = pread(fd, p, size, static_cast<off_t>(offset));
        if (n <= 0) { return false; }
        p += n;
        offset += static_cast<uint64_t>(n);
        size -= static_cast<size_t>(n);
    }
    return true;
}

void Walk(const std::string& root, const std::string& relative, int depth, std::unordered_map<std::string, std::string>& out) {
    if (depth > 12 || out.size() > 20000) { return; }
    DIR* dir = opendir((root + relative).c_str());
    if (dir == nullptr) { return; }
    while (const dirent* e = readdir(dir)) {
        const std::string name = e->d_name;
        if (name == "." || name == "..") { continue; }
        const std::string child = relative + "/" + name;
        struct stat st {};
        // 不跟随符号链接，避免读到应用沙箱其它位置。
        if (lstat((root + child).c_str(), &st) != 0) { continue; }
        if (S_ISDIR(st.st_mode)) { Walk(root, child, depth + 1, out); }
        else if (S_ISREG(st.st_mode)) { out[Normalize(child)] = root + child; }
    }
    closedir(dir);
}
}  // namespace

Package::~Package() {
    if (fd_ >= 0) { close(fd_); }
}

bool Package::OpenContainer(const std::string& path) {
    fd_ = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    struct stat st {};
    if (fd_ < 0 || fstat(fd_, &st) != 0 || !S_ISREG(st.st_mode)) { return false; }
    const auto total = static_cast<uint64_t>(st.st_size);
    uint64_t at = 0;
    const auto u32 = [&](uint32_t& v) {
        if (total - at < 4 || !ReadAt(fd_, at, &v, 4)) { return false; }
        at += 4;
        return true;
    };
    const auto text = [&](std::string& s, uint32_t limit) {
        uint32_t n = 0;
        if (!u32(n) || n == 0 || n > limit || total - at < n) { return false; }
        s.resize(n);
        if (!ReadAt(fd_, at, s.data(), n)) { return false; }
        at += n;
        return true;
    };
    std::string magic;
    uint32_t count = 0;
    if (!text(magic, 64) || (magic.compare(0, 4, "PKGV") != 0 && magic.compare(0, 4, "PKGM") != 0) || !u32(count) ||
        count > kMaxEntries) { return false; }
    std::vector<std::pair<std::string, Entry>> list;
    for (uint32_t i = 0; i < count; i++) {
        std::string name;
        uint32_t offset = 0;
        uint32_t size = 0;
        if (!text(name, kMaxName) || !u32(offset) || !u32(size)) { return false; }
        list.push_back({ Normalize(name), { offset, size } });
    }
    for (auto& [name, entry] : list) {
        entry.offset += at;
        if (entry.offset > total || entry.size > total - entry.offset) { return false; }
        if (!name.empty()) { entries_.emplace(name, entry); }
    }
    return true;
}

std::unique_ptr<Package> Package::Open(const std::string& path) {
    struct stat st {};
    if (stat(path.c_str(), &st) != 0) { return nullptr; }
    std::unique_ptr<Package> out(new Package());
    std::string directory = path;
    if (S_ISREG(st.st_mode)) {
        const std::string lower = Normalize(path);
        const bool json = lower.size() > 5 && lower.compare(lower.size() - 5, 5, ".json") == 0;
        const size_t slash = path.rfind('/');
        const bool pkg = lower.size() > 4 && lower.compare(lower.size() - 4, 4, ".pkg") == 0;
        if (!json && !pkg) { return out->OpenContainer(path) ? std::move(out) : nullptr; }
        if (slash == std::string::npos) { return nullptr; }
        directory = path.substr(0, slash);
    }
    out->root_ = directory;
    for (const char* name : { "/scene.pkg", "/gifscene.pkg" }) {
        if (stat((directory + name).c_str(), &st) == 0) {
            out->inner_.reset(new Package());
            if (!out->inner_->OpenContainer(directory + name)) { return nullptr; }
            break;
        }
    }
    std::unordered_map<std::string, std::string> files;
    Walk(directory, "", 0, files);
    for (const auto& [name, file] : files) { out->entries_[name] = { 0, 0 }; }
    // 目录模式把真实路径放在 paths 里：大小写不敏感查找需要它。
    out->paths_ = std::move(files);
    return out;
}

bool Package::Has(const std::string& name) const {
    const std::string key = Normalize(name);
    return (inner_ && inner_->Has(name)) || (!key.empty() && entries_.count(key) != 0);
}

std::string Package::Locate(const std::string& name) const {
    if (Has(name)) { return name; }
    if (inner_) { const std::string deep = inner_->Locate(name); if (!deep.empty()) { return deep; } }
    const std::string key = Normalize(name);
    const size_t slash = key.find('/');
    if (slash == std::string::npos) { return ""; }
    const std::string folder = key.substr(0, slash) + "/workshop/", rest = key.substr(slash);
    std::string found;
    for (const auto& [entry, _] : entries_) {
        const bool hit = entry.size() > folder.size() + rest.size() && entry.compare(0, folder.size(), folder) == 0 &&
            entry.compare(entry.size() - rest.size(), rest.size(), rest) == 0 && entry.find('/', folder.size()) == entry.size() - rest.size();
        // 多个同名素材时取编号最小的，保证每次结果一致。
        if (hit && (found.empty() || entry < found)) { found = entry; }
    }
    return found;
}

bool Package::Read(const std::string& name, Bytes& out) const {
    if (inner_ && inner_->Read(name, out)) { return true; }
    const std::string key = Normalize(name);
    const auto found = entries_.find(key);
    if (key.empty() || found == entries_.end()) { return false; }
    if (fd_ >= 0) {
        if (found->second.size > kMaxEntryBytes) { return false; }
        out.resize(found->second.size);
        return out.empty() || ReadAt(fd_, found->second.offset, out.data(), out.size());
    }
    const int fd = open(paths_.at(key).c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    struct stat st {};
    bool ok = fd >= 0 && fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && static_cast<uint64_t>(st.st_size) <= kMaxEntryBytes;
    if (ok) {
        out.resize(static_cast<size_t>(st.st_size));
        ok = out.empty() || ReadAt(fd, 0, out.data(), out.size());
    }
    if (fd >= 0) { close(fd); }
    return ok;
}

bool Package::ReadText(const std::string& name, std::string& out) const {
    Bytes data;
    if (!Read(name, data)) { return false; }
    out.assign(data.begin(), data.end());
    return true;
}
}  // namespace wps
