cmake_minimum_required(VERSION 3.20)
project(kt LANGUAGES C CXX OBJC OBJCXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_SOURCE_DIR}/bin")

set(BUILD_SHARED_LIBS OFF CACHE BOOL "")
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "")
set(WHISPER_BUILD_IS_DEV OFF CACHE BOOL "")
add_subdirectory(.build/whisper.cpp whisper EXCLUDE_FROM_ALL)
add_executable(kt-asr transcribe.cpp)
target_link_libraries(kt-asr PRIVATE whisper)

add_executable(kt-capture capture.mm)
target_compile_options(kt-capture PRIVATE -fobjc-arc -Wall -Wextra)
target_link_libraries(kt-capture PRIVATE "-framework Foundation" "-framework AVFoundation"
    "-framework AudioToolbox" "-framework CoreAudio")
target_link_options(kt-capture PRIVATE "LINKER:-sectcreate,__TEXT,__info_plist,${CMAKE_SOURCE_DIR}/Info.plist")
set_property(TARGET kt-capture APPEND PROPERTY LINK_DEPENDS "${CMAKE_SOURCE_DIR}/Info.plist")
