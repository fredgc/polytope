cmake_minimum_required(VERSION 3.22.1)
project(polytope_openxr LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(OpenXR REQUIRED CONFIG)

add_library(polytope_openxr SHARED
    openxr_polytope.cpp
)

target_link_libraries(polytope_openxr
    OpenXR::openxr_loader
    android
    EGL
    GLESv3
    log
)
