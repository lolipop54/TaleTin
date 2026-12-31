cmake_minimum_required(VERSION 3.15)
project(taletin_installer LANGUAGES CXX)

add_executable(taletin_lock_check WIN32 lock_check.cpp)
target_link_options(taletin_lock_check PRIVATE /ENTRY:wmainCRTStartup)
set_property(TARGET taletin_lock_check PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded")
target_compile_options(taletin_lock_check PRIVATE /utf-8 /W4 /WX)
target_link_libraries(taletin_lock_check PRIVATE rstrtmgr)
