# libwpscene.so：Wallpaper Engine 场景的读取与 GLES 3 渲染，供预览和转换共用。
cmake_minimum_required(VERSION 3.5.0)
project(wpscene)

add_library(wpscene SHARED json.cpp package.cpp texture.cpp shader.cpp shader_types.cpp scene.cpp session.cpp ohos_platform.cpp)
target_include_directories(wpscene PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_options(wpscene PRIVATE -O2 -fvisibility=hidden -fexceptions)
target_link_libraries(wpscene PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libnative_window.so
    libimage_source.so
    libpixelmap.so
    libnative_drawing.so
    libavimage_generator.so
    libjsvm.so
    EGL
    GLESv3
)
