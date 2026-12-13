cmake_minimum_required(VERSION 3.16)
project(qwitter_native LANGUAGES CXX)

# Existing HLS-to-MP4 remuxer for video downloads
add_library(qwitter_media SHARED media_remux.cpp)
target_compile_features(qwitter_media PRIVATE cxx_std_17)
target_link_libraries(qwitter_media PUBLIC
  libace_napi.z.so
  libnative_media_avsource.so
  libnative_media_avdemuxer.so
  libnative_media_avmuxer.so
  libnative_media_core.so
  libnative_media_codecbase.so)

# Qflick-derived native libmpv + OHCodec + Vulkan low-latency video player
set(QWITTER_MPV_LIBRARY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/mpv/libqwitter_mpv.so")
if(NOT EXISTS "${QWITTER_MPV_LIBRARY}")
  message(FATAL_ERROR "Missing ${QWITTER_MPV_LIBRARY}")
endif()

add_library(qwitter_mpv_shim SHARED mpv_ohcodec_shim.cpp)

add_library(qwitter_player SHARED mpv_player.cpp)
target_compile_features(qwitter_player PRIVATE cxx_std_17)
target_link_libraries(qwitter_player PRIVATE ace_napi.z hilog_ndk.z native_media_codecbase dl)
add_dependencies(qwitter_player qwitter_mpv_shim)
add_custom_command(TARGET qwitter_player POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${QWITTER_MPV_LIBRARY}"
    "$<TARGET_FILE_DIR:qwitter_player>/libqwitter_mpv.so")

# Native SSH2 client (libssh2 + mbedTLS + zlib) for direct phone->VPS one-click bridge deployment
set(QWITTER_SSH2_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/ssh2")
add_library(qwitter_ssh SHARED ssh_client.cpp)
target_compile_features(qwitter_ssh PRIVATE cxx_std_17)
target_include_directories(qwitter_ssh PRIVATE "${QWITTER_SSH2_DIR}/include")
target_link_options(qwitter_ssh PRIVATE "-Wl,--gc-sections")
target_link_libraries(qwitter_ssh PRIVATE
  "${QWITTER_SSH2_DIR}/lib/libssh2.a"
  "${QWITTER_SSH2_DIR}/lib/libmbedcrypto.a"
  "${QWITTER_SSH2_DIR}/lib/libeverest.a"
  "${QWITTER_SSH2_DIR}/lib/libp256m.a"
  z
  ace_napi.z
  hilog_ndk.z)
