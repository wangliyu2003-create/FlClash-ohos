cmake_minimum_required(VERSION 3.22.1)

project("core")

message("CMAKE_SOURCE_DIR ${CMAKE_SOURCE_DIR}")

message("CMAKE_BUILD_TYPE ${CMAKE_BUILD_TYPE}")


if (NOT "${CMAKE_BUILD_TYPE}" STREQUAL "Debug")
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
    add_compile_options(-O3 -flto -g -fno-exceptions -fno-rtti)
    add_link_options(-flto -Wl,--gc-sections)
endif ()

add_library(concord SHARED IMPORTED)
set_target_properties(concord PROPERTIES IMPORTED_LOCATION
        "${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libconcord.so")
add_library(core SHARED concord_session.cpp)
target_compile_features(core PRIVATE cxx_std_17)
target_link_libraries(core PRIVATE libace_napi.z.so concord)
