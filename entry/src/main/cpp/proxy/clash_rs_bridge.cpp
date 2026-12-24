#include "clash_rs_bridge.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>

#ifdef CLASH_RS_HAS_REAL_CORE
#include <arpa/inet.h>
#include <cerrno>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

extern "C" char* clash_start(const char* config, const char* log, const char* cwd, int multithread);
extern "C" int clash_shutdown();
extern "C" void clash_free_string(char* value);
#endif

namespace {
// 生命周期互斥锁：串行化 StartClashRsRuntime 与 StopClashRsRuntime，避免状态与线程竞态。
std::mutex g_lifecycle_mutex;
// 状态互斥锁：仅用于快速状态查询与线程句柄交接。
std::mutex g_mutex;
bool g_running = false;
bool g_starting = false;

#ifdef CLASH_RS_HAS_REAL_CORE
// 进程退出标记，避免已分离的后台线程在静态对象析构后继续访问互斥锁或字符串。
std::atomic<bool> g_process_exiting{false};
std::string g_last_error;
std::thread g_runtime_thread;
std::once_flag g_exit_cleanup_once;

void CleanupRuntimeOnExit() noexcept {
    bool shouldShutdown = false;
    std::thread toDetach;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        g_process_exiting.store(true, std::memory_order_release);
        shouldShutdown = g_running || g_starting;
        g_running = false;
        g_starting = false;
        toDetach = std::move(g_runtime_thread);
    }
    if (shouldShutdown) {
        clash_shutdown();
    }
    if (toDetach.joinable()) {
        toDetach.detach();
    }
}

// 在 g_runtime_thread 之后构造、之前析构，确保进程退出或动态库卸载时不会触发 ~std::thread 的 std::terminate。
struct RuntimeExitGuard {
    ~RuntimeExitGuard() {
        CleanupRuntimeOnExit();
    }
};
RuntimeExitGuard g_runtime_exit_guard;

std::string ReadFileToString(const std::string& path) {
    std::ifstream input(path, std::ios::in | std::ios::binary);
    if (!input.good()) {
        return "";
    }
    std::ostringstream buffer;
    buffer << input.rdbuf();
    return buffer.str();
}

void EnsureFileExists(const std::string& path) {
    if (path.empty()) {
        return;
    }
    std::ofstream output(path, std::ios::out | std::ios::app);
}

void JoinRuntimeThreadIfNeeded() {
    std::thread toJoin;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        toJoin = std::move(g_runtime_thread);
    }
    if (!toJoin.joinable()) {
        return;
    }
    if (toJoin.get_id() == std::this_thread::get_id()) {
        toJoin.detach();
    } else {
        toJoin.join();
    }
}

bool CanConnectLocalPort(const std::string& host, int port) {
    if (host.empty() || port <= 0 || port > 65535) {
        return false;
    }
    std::string resolvedHost = host;
    // 兼容方括号包裹的 IPv6 地址（例如 [::1]）。
    if (resolvedHost.size() >= 2 && resolvedHost.front() == '[' && resolvedHost.back() == ']') {
        resolvedHost = resolvedHost.substr(1, resolvedHost.size() - 2);
    }
    if (resolvedHost.empty()) {
        return false;
    }

    addrinfo hints {};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;

    const std::string portStr = std::to_string(port);
    addrinfo* addresses = nullptr;
    if (getaddrinfo(resolvedHost.c_str(), portStr.c_str(), &hints, &addresses) != 0 || addresses == nullptr) {
        return false;
    }

    bool connected = false;
    for (addrinfo* current = addresses; current != nullptr && !connected; current = current->ai_next) {
        int sockType = current->ai_socktype;
#ifdef SOCK_NONBLOCK
        sockType |= SOCK_NONBLOCK;
#endif
#ifdef SOCK_CLOEXEC
        sockType |= SOCK_CLOEXEC;
#endif
        int fd = socket(current->ai_family, sockType, current->ai_protocol);
        if (fd < 0) {
            continue;
        }
#ifndef SOCK_CLOEXEC
        int fdFlags = fcntl(fd, F_GETFD, 0);
        if (fdFlags >= 0) {
            fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC);
        }
#endif
#ifndef SOCK_NONBLOCK
        int statusFlags = fcntl(fd, F_GETFL, 0);
        if (statusFlags < 0 || fcntl(fd, F_SETFL, statusFlags | O_NONBLOCK) < 0) {
            close(fd);
            continue;
        }
#endif
        const int rc = connect(fd, current->ai_addr, current->ai_addrlen);
        if (rc == 0) {
            connected = true;
        } else if (errno == EINPROGRESS || errno == EINTR) {
            pollfd pfd {};
            pfd.fd = fd;
            pfd.events = POLLOUT;
            const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(200);
            int prc = 0;
            while (true) {
                const auto now = std::chrono::steady_clock::now();
                if (now >= deadline) {
                    prc = 0;
                    break;
                }
                const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count();
                const int timeoutMs = static_cast<int>(std::max<long long>(1, remaining));
                prc = poll(&pfd, 1, timeoutMs);
                if (prc < 0 && errno == EINTR) {
                    continue;
                }
                break;
            }
            if (prc > 0 && (pfd.revents & (POLLOUT | POLLERR | POLLHUP)) != 0) {
                int soError = 0;
                socklen_t errorLen = sizeof(soError);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &errorLen) == 0 && soError == 0) {
                    connected = true;
                }
            }
        }
        close(fd);
    }
    freeaddrinfo(addresses);
    return connected;
}

bool RuntimeNoLongerStarting() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return !g_starting;
}

bool WaitForLocalListener(const std::string& host, int port) {
    for (int i = 0; i < 50; i++) {
        // 只要后台线程退出或被取消（!g_starting），无论错误字符串是否为空都立即结束等待。
        if (RuntimeNoLongerStarting()) {
            return false;
        }
        if (CanConnectLocalPort(host, port)) {
            return !RuntimeNoLongerStarting();
        }
        if (RuntimeNoLongerStarting()) {
            return false;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    return false;
}

std::string TakeOwnedCString(char* value) {
    if (value == nullptr) {
        return "native returned null";
    }
    std::string result(value);
    clash_free_string(value);
    return result;
}

std::string Lowercase(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(), [](unsigned char ch) {
        return static_cast<char>(std::tolower(ch));
    });
    return value;
}

std::string ErrorCodeForNativeMessage(const std::string& message) {
    const std::string lower = Lowercase(message);
    if (lower.find("address already in use") != std::string::npos ||
        lower.find("addrinuse") != std::string::npos ||
        lower.find("port") != std::string::npos) {
        return "PORT_IN_USE";
    }
    if (lower.find("config") != std::string::npos || lower.find("yaml") != std::string::npos) {
        return "INVALID_CONFIG";
    }
    return "START_FAILED";
}
#endif
} // namespace

NativeResult TestClashRsConfigFile(const std::string& configPath) {
    if (configPath.empty()) {
        return {false, "INVALID_CONFIG", "代理配置路径为空"};
    }
    std::ifstream input(configPath);
    if (!input.good()) {
        return {false, "INVALID_CONFIG", "代理配置文件不可读取"};
    }
    return {true, "", "代理配置可读取"};
}

NativeResult StartClashRsRuntime(const ClashRsStartOptionsNative& options) {
    std::lock_guard<std::mutex> lifecycleLock(g_lifecycle_mutex);
#ifndef CLASH_RS_HAS_REAL_CORE
    (void)options;
    return {false, "NATIVE_UNAVAILABLE", "代理核心未集成"};
#else
    if (options.configPath.empty() || options.workDir.empty()) {
        return {false, "INVALID_CONFIG", "代理启动参数不完整"};
    }
    if (options.listenPort <= 0 || options.listenPort > 65535) {
        return {false, "INVALID_CONFIG", "代理监听端口无效"};
    }

    NativeResult configResult = TestClashRsConfigFile(options.configPath);
    if (!configResult.ok) {
        return configResult;
    }

    const std::string config = ReadFileToString(options.configPath);
    if (config.empty()) {
        return {false, "INVALID_CONFIG", "代理配置文件为空或不可读取"};
    }

    {
        std::lock_guard<std::mutex> lock(g_mutex);
        if (g_running || g_starting) {
            return {true, "", "代理核心已启动"};
        }
    }

    JoinRuntimeThreadIfNeeded();
    std::call_once(g_exit_cleanup_once, []() {
        std::atexit(CleanupRuntimeOnExit);
    });

    {
        std::lock_guard<std::mutex> lock(g_mutex);
        g_running = false;
        g_starting = true;
        g_last_error.clear();
    }

    const std::string workDir = options.workDir;
    const std::string logPath = options.logPath;
    EnsureFileExists(logPath);
    try {
        std::thread worker([config, workDir, logPath]() {
            char* rawResult = clash_start(config.c_str(), logPath.c_str(), workDir.c_str(), 1);
            const std::string result = TakeOwnedCString(rawResult);
            if (g_process_exiting.load(std::memory_order_acquire)) {
                return;
            }
            std::lock_guard<std::mutex> lock(g_mutex);
            g_running = false;
            g_starting = false;
            if (!result.empty()) {
                g_last_error = result;
            }
        });
        std::lock_guard<std::mutex> lock(g_mutex);
        g_runtime_thread = std::move(worker);
    } catch (...) {
        std::lock_guard<std::mutex> lock(g_mutex);
        g_running = false;
        g_starting = false;
        return {false, "START_FAILED", "代理核心启动失败"};
    }

    if (!WaitForLocalListener(options.listenHost, options.listenPort)) {
        clash_shutdown();
        // 先等待后台线程退出再读取 g_last_error，避免遗漏核心返回的诊断信息。
        JoinRuntimeThreadIfNeeded();
        std::string nativeMessage;
        {
            std::lock_guard<std::mutex> lock(g_mutex);
            nativeMessage = g_last_error;
            g_running = false;
            g_starting = false;
        }
        const std::string code = nativeMessage.empty() ? "START_FAILED" : ErrorCodeForNativeMessage(nativeMessage);
        const std::string message = code == "PORT_IN_USE" ? "代理端口被占用" : "代理核心启动失败";
        return {false, code, message};
    }

    bool becameRunning = false;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        // 再次确认仍在启动态，避免后台线程刚退出却误标为 RUNNING。
        if (g_starting) {
            g_running = true;
            g_starting = false;
            becameRunning = true;
        }
    }
    if (!becameRunning) {
        clash_shutdown();
        JoinRuntimeThreadIfNeeded();
        std::string nativeMessage;
        {
            std::lock_guard<std::mutex> lock(g_mutex);
            nativeMessage = g_last_error;
            g_running = false;
            g_starting = false;
        }
        const std::string code = nativeMessage.empty() ? "START_FAILED" : ErrorCodeForNativeMessage(nativeMessage);
        const std::string message = code == "PORT_IN_USE" ? "代理端口被占用" : "代理核心启动失败";
        return {false, code, message};
    }
    return {true, "", "代理核心已启动"};
#endif
}

NativeResult StopClashRsRuntime() {
    std::lock_guard<std::mutex> lifecycleLock(g_lifecycle_mutex);
#ifdef CLASH_RS_HAS_REAL_CORE
    bool shouldShutdown = false;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        shouldShutdown = g_running || g_starting;
        g_running = false;
        g_starting = false;
    }
    if (shouldShutdown) {
        clash_shutdown();
    }
    JoinRuntimeThreadIfNeeded();
#else
    std::lock_guard<std::mutex> lock(g_mutex);
    g_running = false;
    g_starting = false;
#endif
    return {true, "", "代理核心已停止"};
}

NativeResult GetClashRsRuntimeStatus() {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_running) {
        return {true, "RUNNING", "代理核心运行中"};
    }
    if (g_starting) {
        return {true, "STARTING", "代理核心启动中"};
    }
#ifndef CLASH_RS_HAS_REAL_CORE
    return {true, "DISABLED", "代理核心未集成"};
#else
    return {true, "DISABLED", "代理核心未运行"};
#endif
}
