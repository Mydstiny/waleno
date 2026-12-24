cmake_minimum_required(VERSION 3.5.0)
project(proxy)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})
set(PROJECT_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../)

include_directories(${NATIVERENDER_ROOT_PATH})
include_directories("$ENV{OHOS_SDK_HOME}/native/napi")
include_directories("$ENV{DEVECO_SDK_HOME}/native/napi")

add_library(proximodule SHARED
    ${NATIVERENDER_ROOT_PATH}/napi_clash_rs.cpp
    ${NATIVERENDER_ROOT_PATH}/clash_rs_bridge.cpp
)

target_include_directories(proximodule PRIVATE
    ${NATIVERENDER_ROOT_PATH}
)

option(CLASH_RS_REQUIRE_REAL_CORE "Fail configure when the pinned clash-rs static library is missing" ON)

if(DEFINED CLASH_RS_RUST_TARGET AND NOT "${CLASH_RS_RUST_TARGET}" STREQUAL "")
    set(DETECTED_CLASH_RS_RUST_TARGET "${CLASH_RS_RUST_TARGET}")
elseif(DEFINED OHOS_ARCH AND "${OHOS_ARCH}" MATCHES "arm64|aarch64")
    set(DETECTED_CLASH_RS_RUST_TARGET "aarch64-unknown-linux-ohos")
elseif(DEFINED CMAKE_OHOS_ARCH_ABI AND "${CMAKE_OHOS_ARCH_ABI}" MATCHES "arm64|aarch64")
    set(DETECTED_CLASH_RS_RUST_TARGET "aarch64-unknown-linux-ohos")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(DETECTED_CLASH_RS_RUST_TARGET "aarch64-unknown-linux-ohos")
else()
    set(DETECTED_CLASH_RS_RUST_TARGET "x86_64-unknown-linux-ohos")
endif()

set(DEFAULT_CLASH_RS_LIB_PATH
    ${PROJECT_ROOT_PATH}/third_party/clash-rs/src/target/${DETECTED_CLASH_RS_RUST_TARGET}/release/libclashrs.a
)
set(CLASH_RS_LIB_PATH "${DEFAULT_CLASH_RS_LIB_PATH}" CACHE FILEPATH "Path to pinned clash-rs static library")

if(EXISTS "${CLASH_RS_LIB_PATH}")
    add_library(clashrs STATIC IMPORTED)
    set_target_properties(clashrs PROPERTIES IMPORTED_LOCATION "${CLASH_RS_LIB_PATH}")
    target_compile_definitions(proximodule PRIVATE CLASH_RS_HAS_REAL_CORE=1)
    # Rust staticlib objects keep native C dependencies separate. Discover the
    # per-target archives emitted by aws-lc-sys, zstd-sys, ring and blake3 so
    # the final OHOS shared object has no unresolved symbols.
    set(CLASH_RS_NATIVE_LIBS "")
    set(CLASH_RS_NATIVE_BUILD_ROOTS
        ${PROJECT_ROOT_PATH}/third_party/clash-rs/build/cargo-target/${DETECTED_CLASH_RS_RUST_TARGET}/release/build
        ${PROJECT_ROOT_PATH}/third_party/clash-rs/src/target/${DETECTED_CLASH_RS_RUST_TARGET}/release/build
    )
    foreach(CLASH_RS_NATIVE_BUILD_ROOT IN LISTS CLASH_RS_NATIVE_BUILD_ROOTS)
        if(EXISTS "${CLASH_RS_NATIVE_BUILD_ROOT}")
            file(GLOB_RECURSE CLASH_RS_NATIVE_FOUND CONFIGURE_DEPENDS
                "${CLASH_RS_NATIVE_BUILD_ROOT}/aws-lc-sys-*/out/build/artifacts/*.a"
                "${CLASH_RS_NATIVE_BUILD_ROOT}/zstd-sys-*/out/*.a"
                "${CLASH_RS_NATIVE_BUILD_ROOT}/ring-*/out/*.a"
                "${CLASH_RS_NATIVE_BUILD_ROOT}/blake3-*/out/*.a"
            )
            list(APPEND CLASH_RS_NATIVE_LIBS ${CLASH_RS_NATIVE_FOUND})
        endif()
    endforeach()
    list(REMOVE_DUPLICATES CLASH_RS_NATIVE_LIBS)
    if(NOT CLASH_RS_NATIVE_LIBS)
        message(FATAL_ERROR "clash-rs native dependency archives are missing; run tools/build-clash-rs-ohos.ps1 or .sh first")
    endif()
    # AWS-LC and the Rust staticlib reference each other through generated
    # crypto helpers; keep the archives in a linker group so lld revisits them
    # until all symbols are resolved.
    target_link_libraries(proximodule PUBLIC
        "-Wl,--start-group"
        clashrs
        ${CLASH_RS_NATIVE_LIBS}
        "-Wl,--end-group"
    )
    message(STATUS "Using clash-rs core: ${CLASH_RS_LIB_PATH}")
    message(STATUS "Using clash-rs native dependencies: ${CLASH_RS_NATIVE_LIBS}")
elseif(CLASH_RS_REQUIRE_REAL_CORE)
    message(FATAL_ERROR "CLASH_RS_REQUIRE_REAL_CORE=ON but libclashrs.a is missing: ${CLASH_RS_LIB_PATH}")
else()
    message(WARNING "clash-rs core not linked; proxy start will return NATIVE_UNAVAILABLE. Expected: ${CLASH_RS_LIB_PATH}")
endif()

target_link_libraries(proximodule PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libnet_connection.so
    pthread
    dl
)

set_target_properties(proximodule PROPERTIES
    PREFIX "lib"
    SUFFIX ".so"
    OUTPUT_NAME "proximodule"
)
