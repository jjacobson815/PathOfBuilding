# Runs at `cmake --install` time (see app/CMakeLists.txt). Copies src/ to dist/src.
#
# In a git checkout only tracked files are copied. A working checkout also keeps
# git-ignored files under src/ (Settings.xml, Builds/, captures, API dumps), and
# the plain folder copy used before shipped some of them in v2.68.1-qt.2.
# app/check-dist.sh checks the result.

get_filename_component(_root "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)

if(NOT EXISTS "${_root}/.git")
    # A source archive has no local files to leave out.
    file(COPY "${_root}/src" DESTINATION "${CMAKE_INSTALL_PREFIX}/dist")
    return()
endif()

find_program(POB_GIT git HINTS "$ENV{ProgramFiles}/Git/cmd" "$ENV{ProgramW6432}/Git/cmd")
if(NOT POB_GIT)
    message(FATAL_ERROR "pack-src: git not found; it is needed to tell repository files from local ones")
endif()
execute_process(
    COMMAND "${POB_GIT}" -c core.quotepath=false ls-files -- src
    WORKING_DIRECTORY "${_root}"
    OUTPUT_VARIABLE _list
    RESULT_VARIABLE _rc
    OUTPUT_STRIP_TRAILING_WHITESPACE)
if(NOT _rc EQUAL 0 OR _list STREQUAL "")
    message(FATAL_ERROR "pack-src: could not list the repository files under src/ (git exit ${_rc})")
endif()

string(REGEX REPLACE "\r?\n" ";" _files "${_list}")
foreach(_file IN LISTS _files)
    get_filename_component(_dir "${_file}" DIRECTORY)
    file(COPY "${_root}/${_file}" DESTINATION "${CMAKE_INSTALL_PREFIX}/dist/${_dir}")
endforeach()
list(LENGTH _files _count)
message(STATUS "pack-src: copied ${_count} repository files to dist/src")
