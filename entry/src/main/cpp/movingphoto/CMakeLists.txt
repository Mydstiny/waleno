# libmovingphoto.so：动态照片视频片段导出（解复用 → 解码 → 裁剪缩放 → H.264 编码 → MP4）。
cmake_minimum_required(VERSION 3.5.0)
project(movingphoto)

add_library(movingphoto SHARED
    ${CMAKE_CURRENT_SOURCE_DIR}/napi_moving_photo.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/clip_exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/video_encoder_config.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/video_color_prepare.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/smooth_timeline_exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/compact_mp4_repeat.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/frame_sequence_exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/gles_frame_interpolator.cpp
)

# Optional Huawei public frame-generation backend. Keep OpenHarmony-only SDK
# builds usable and resolve the vendor runtime lazily on supported devices.
find_path(WPE_GRAPHICS_ACCELERATE_INCLUDE graphics_game_sdk/frame_generation_gles.h
    HINTS "$ENV{DEVECO_SDK_HOME}/default/hms/native/sysroot/usr/include"
          "$ENV{DEVECO_SDK_HOME}/hms/native/sysroot/usr/include")
if(WPE_GRAPHICS_ACCELERATE_INCLUDE)
    target_include_directories(movingphoto PRIVATE ${WPE_GRAPHICS_ACCELERATE_INCLUDE})
    target_compile_definitions(movingphoto PRIVATE WPE_HAS_GRAPHICS_ACCELERATE=1)
    target_link_libraries(movingphoto PUBLIC EGL GLESv3 dl)
else()
    target_compile_definitions(movingphoto PRIVATE WPE_HAS_GRAPHICS_ACCELERATE=0)
endif()
target_include_directories(movingphoto PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_options(movingphoto PRIVATE -O2)
target_link_libraries(movingphoto PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libnative_media_core.so
    libnative_media_codecbase.so
    libnative_media_vdec.so
    libnative_media_venc.so
    libnative_media_avsource.so
    libnative_media_avdemuxer.so
    libnative_media_avmuxer.so
    libnative_window.so
    libnative_buffer.so
    dl
)

# Internal diagnostics must never ship in a release binary.
target_compile_definitions(movingphoto PRIVATE $<$<CONFIG:Debug>:WALENO_INTERNAL_PROBES=1>)
