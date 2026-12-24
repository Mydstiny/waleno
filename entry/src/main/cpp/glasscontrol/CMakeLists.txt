# libglasscontrol.so：玻璃控件（滑块、开关、分段）的着色器与弹簧，只在控件被操作时绘制。
cmake_minimum_required(VERSION 3.5.0)
project(glasscontrol)

add_library(glasscontrol SHARED
    ${CMAKE_CURRENT_SOURCE_DIR}/glass_control.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/glass_control_napi.cpp
)
target_include_directories(glasscontrol PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_options(glasscontrol PRIVATE -O2 -fvisibility=hidden)
target_link_libraries(glasscontrol PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libnative_window.so
    libnative_vsync.so
    EGL
    GLESv3
)
