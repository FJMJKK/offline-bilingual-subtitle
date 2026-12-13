cmake_minimum_required(VERSION 3.22.1)
project(llama_jni LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# ==============================================================================
# Kirin 9010 (ARMv9 / arm64-v8a) 編譯最佳化設定
# 啟用 dotprod 與 fp16 指令集，純 CPU 推論避免非高通 GPU/Vulkan 驅動相容問題
# ==============================================================================
if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(KIRIN_CPU_FLAGS "-O3 -march=armv8.2-a+dotprod+fp16")
    set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} ${KIRIN_CPU_FLAGS}")
    set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} ${KIRIN_CPU_FLAGS}")
    set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod+fp16" CACHE STRING "Target ARM arch" FORCE)
endif()

# ==============================================================================
# llama.cpp / ggml 編譯選項
# 關閉 OpenMP，改用 llama.cpp 內建執行緒池 (推論時鎖定 n_threads = 4 大核心)
# ==============================================================================
set(BUILD_SHARED_LIBS OFF CACHE BOOL "Build static llama/ggml libs linked into llama_jni" FORCE)

set(GGML_OPENMP OFF CACHE BOOL "Disable OpenMP on Android NDK" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "Disable host native arch detection for cross-compilation" FORCE)
set(GGML_CPU ON CACHE BOOL "Enable CPU backend" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "Disable llamafile kernels" FORCE)
set(GGML_VULKAN OFF CACHE BOOL "Disable Vulkan GPU backend" FORCE)
set(GGML_CUDA OFF CACHE BOOL "Disable CUDA backend" FORCE)
set(GGML_METAL OFF CACHE BOOL "Disable Metal backend" FORCE)
set(GGML_RPC OFF CACHE BOOL "Disable RPC backend" FORCE)

set(LLAMA_BUILD_COMMON OFF CACHE BOOL "Skip common utilities" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "Skip unit tests" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "Skip CLI tools" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "Skip examples" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "Skip HTTP server" FORCE)
set(LLAMA_CURL OFF CACHE BOOL "Disable libcurl" FORCE)

# ==============================================================================
# 檢查並引入 llama.cpp 原始碼
# ==============================================================================
set(LLAMA_CPP_DIR "${CMAKE_CURRENT_SOURCE_DIR}/llama.cpp")
if(NOT EXISTS "${LLAMA_CPP_DIR}/CMakeLists.txt")
    message(FATAL_ERROR
        "找不到 llama.cpp 原始碼 (${LLAMA_CPP_DIR}/CMakeLists.txt)。\n"
        "請在專案根目錄執行：\n"
        "  git clone --depth 1 https://github.com/ggml-org/llama.cpp.git app/src/main/cpp/llama.cpp\n"
        "或改以 git submodule add 加入。"
    )
endif()

add_subdirectory(${LLAMA_CPP_DIR} ${CMAKE_CURRENT_BINARY_DIR}/llama_build EXCLUDE_FROM_ALL)

# ==============================================================================
# 建立 JNI 動態函式庫 libllama_jni.so
# ==============================================================================
add_library(
    llama_jni
    SHARED
    llama_jni.cpp
)

target_include_directories(
    llama_jni
    PRIVATE
    ${LLAMA_CPP_DIR}/include
    ${LLAMA_CPP_DIR}/ggml/include
)

target_compile_options(
    llama_jni
    PRIVATE
    -O3
    -Wall
    -Wextra
    -Wno-unused-parameter
    $<$<STREQUAL:${ANDROID_ABI},arm64-v8a>:-march=armv8.2-a+dotprod+fp16>
)

target_link_options(
    llama_jni
    PRIVATE
    -Wl,-z,max-page-size=16384
)

find_library(log-lib log)
find_library(android-lib android)

target_link_libraries(
    llama_jni
    PRIVATE
    llama
    ggml
    ${log-lib}
    ${android-lib}
)
