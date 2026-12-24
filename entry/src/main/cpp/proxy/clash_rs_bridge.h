#pragma once
#include "napi_util.h"
#include <string>

struct ClashRsStartOptionsNative {
    std::string configPath;
    std::string workDir;
    std::string logPath;
    std::string listenHost;
    int listenPort;
};

NativeResult StartClashRsRuntime(const ClashRsStartOptionsNative& options);
NativeResult StopClashRsRuntime();
NativeResult GetClashRsRuntimeStatus();
NativeResult TestClashRsConfigFile(const std::string& configPath);
