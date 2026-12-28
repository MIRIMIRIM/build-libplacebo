include("${VCPKG_ROOT_DIR}/triplets/community/x64-linux-release.cmake")

# glibc 2.17 predates the _DEFAULT_SOURCE macro used by GLFW in C99 mode.
if(PORT STREQUAL "glfw3")
    set(VCPKG_C_FLAGS "-D_GNU_SOURCE")
    set(VCPKG_CXX_FLAGS "-D_GNU_SOURCE")
endif()
