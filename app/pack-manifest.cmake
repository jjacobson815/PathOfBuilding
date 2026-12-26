# Runs at `cmake --install` time (see app/CMakeLists.txt install(SCRIPT ...)).
#
# The repo-root manifest.xml has a <Version number="..."/> with NO branch/platform
# attributes. Launch.lua (OnInit) treats such a manifest as "remote-style" and
# enables devMode, which routes the user-data path into the SOURCE TREE instead of
# the OS app-data Path of Building folder — silently defeating the GetUserPath fix
# for every installed user. Stamp branch+platform onto the packaged copy so the
# installed app is NOT detected as a source checkout, and drop an installed.cfg
# marker. Dev builds (run from the build tree) still read the un-stamped repo
# manifest and keep devMode, which is the correct isolation for developers.
#
# Fails safe: if the regex ever fails to match, an un-stamped manifest simply won't
# parse as remote-style with branch/platform — but a malformed manifest still yields
# devMode=false (no version parsed), so userPath stays on GetUserPath either way.

if(NOT DEFINED POB_MANIFEST_SRC)
    message(FATAL_ERROR "pack-manifest: POB_MANIFEST_SRC not set; cannot stamp manifest")
endif()
if(NOT EXISTS "${POB_MANIFEST_SRC}")
    message(FATAL_ERROR "pack-manifest: source manifest not found: ${POB_MANIFEST_SRC}")
endif()

if(NOT DEFINED POB_MANIFEST_BRANCH OR POB_MANIFEST_BRANCH STREQUAL "")
    set(POB_MANIFEST_BRANCH "release")
endif()
if(NOT DEFINED POB_MANIFEST_PLATFORM OR POB_MANIFEST_PLATFORM STREQUAL "")
    set(POB_MANIFEST_PLATFORM "win32")
endif()

file(READ "${POB_MANIFEST_SRC}" _man)
if(NOT _man MATCHES "branch=")
    string(REGEX REPLACE
        "(<Version number=\"[^\"]*\")[ \t]*/>"
        "\\1 branch=\"${POB_MANIFEST_BRANCH}\" platform=\"${POB_MANIFEST_PLATFORM}\" />"
        _man "${_man}")
endif()
file(WRITE "${CMAKE_INSTALL_PREFIX}/dist/manifest.xml" "${_man}")
file(WRITE "${CMAKE_INSTALL_PREFIX}/dist/src/installed.cfg" "qt\n")
message(STATUS "pack-manifest: wrote branch/platform-stamped manifest + installed.cfg to dist/")
