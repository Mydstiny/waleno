# libmist.so：页面切换的雾化舞台，只在切换期间绘制。
cmake_minimum_required(VERSION 3.5.0)
project(mist)

add_library(mist SHARED ${CMAKE_CURRENT_SOURCE_DIR}/mist.cpp ${CMAKE_CURRENT_SOURCE_DIR}/mist_napi.cpp)
target_include_directories(mist PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_options(mist PRIVATE -O2 -fvisibility=hidden)
target_link_libraries(mist PUBLIC libace_napi.z.so libhilog_ndk.z.so libnative_window.so libnative_vsync.so libpixelmap.so EGL GLESv3)
