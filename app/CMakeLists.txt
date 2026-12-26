cmake_minimum_required(VERSION 3.16)
project(pob-qt VERSION 0.1 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC ON)

find_package(Qt6 REQUIRED COMPONENTS Core Gui Network Qml Quick Svg QuickControls2 QuickTest Test)
find_package(PkgConfig REQUIRED)
pkg_check_modules(LUAJIT REQUIRED luajit)

# --- Native dependency bridges (Phase 0d) ----------------------------------
# zlib: Inflate/Deflate import-code bridge (l_pob_inflate/l_pob_deflate).
find_package(ZLIB REQUIRED)
# libcurl: synchronous HTTP backend for the lcurl.safe shim (l_pob_http).
pkg_check_modules(CURL REQUIRED libcurl)

# --- GUI application (QML shell) -------------------------------------------
add_executable(pob-qt
    src/main.cpp
    src/AppBootstrap.cpp
    src/AppBootstrap.h
    src/LuaEngine.cpp
    src/UserDataMigration.cpp
    src/SubScriptManager.cpp
    src/TextMetrics.cpp
    src/Theme.cpp
    src/ColorText.cpp
    src/BuildModel.cpp
    src/SocketGroupModel.cpp
    src/BuildListModel.cpp
    src/SaveLoadModel.cpp
    src/TreeModel.cpp
    src/TreeGroupModel.cpp
    src/TreeConnectorModel.cpp
    src/TreeViewController.cpp
    src/ItemModel.cpp
    src/ItemSlotModel.cpp
    src/JewelSocketModel.cpp
    src/SkillModel.cpp
    src/CalcModel.cpp
    src/ConfigModel.cpp
    src/NotesController.cpp
    src/CompareModel.cpp
    src/PartyModel.cpp
    src/TreeScene.cpp
    src/TintedTextureMaterial.cpp
    src/luabridge.cpp
    qml/qml.qrc
    shaders/shaders.qrc
)
target_include_directories(pob-qt PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${LUAJIT_INCLUDE_DIRS}
    ${CURL_INCLUDE_DIRS}
)
target_link_libraries(pob-qt PRIVATE
    Qt6::Core Qt6::Gui Qt6::Network Qt6::Qml Qt6::Quick Qt6::Svg Qt6::QuickControls2
    ${LUAJIT_LIBRARIES}
    ZLIB::ZLIB
    ${CURL_LIBRARIES}
)
target_compile_definitions(pob-qt PRIVATE
    POB_LUA_DIR="${CMAKE_CURRENT_SOURCE_DIR}/lua"
)

# --- Headless self-test (no GUI) -------------------------------------------
# Verifies the LuaJIT bridge loads the calc engine and runs a calculation.
add_executable(pob-selftest
    src/selftest.cpp
    src/LuaEngine.cpp
    src/UserDataMigration.cpp
    src/SubScriptManager.cpp
    src/TextMetrics.cpp
    src/luabridge.cpp
)
target_include_directories(pob-selftest PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${LUAJIT_INCLUDE_DIRS}
    ${CURL_INCLUDE_DIRS}
)
target_link_libraries(pob-selftest PRIVATE
    Qt6::Core
    # Qt6::Gui is needed HEADLESS: pob.imageSize (Phase 4) reads image
    # headers via QImageReader, which lives in QtGui. It needs no display
    # and no QGuiApplication -- QCoreApplication is enough -- but it does
    # need the library, and the imageformats plugins (qwebp) on the path.
    Qt6::Gui
    Qt6::Network
    ${LUAJIT_LIBRARIES}
    ZLIB::ZLIB
    ${CURL_LIBRARIES}
)
target_compile_definitions(pob-selftest PRIVATE
    POB_LUA_DIR="${CMAKE_CURRENT_SOURCE_DIR}/lua"
    POB_NO_GUI
)

# --- Qt6::QuickTest UI harness ---------------------------------------------
add_executable(pob-ui-test
    tests/ui/main.cpp
    tests/ui/UiTestHelper.cpp
    tests/ui/UiTestHelper.h
    src/AppBootstrap.cpp
    src/AppBootstrap.h
    src/LuaEngine.cpp
    src/UserDataMigration.cpp
    src/SubScriptManager.cpp
    src/TextMetrics.cpp
    src/Theme.cpp
    src/ColorText.cpp
    src/BuildModel.cpp
    src/SocketGroupModel.cpp
    src/BuildListModel.cpp
    src/SaveLoadModel.cpp
    src/TreeModel.cpp
    src/TreeGroupModel.cpp
    src/TreeConnectorModel.cpp
    src/TreeViewController.cpp
    src/ItemModel.cpp
    src/ItemSlotModel.cpp
    src/JewelSocketModel.cpp
    src/SkillModel.cpp
    src/CalcModel.cpp
    src/ConfigModel.cpp
    src/NotesController.cpp
    src/CompareModel.cpp
    src/PartyModel.cpp
    src/TreeScene.cpp
    src/TintedTextureMaterial.cpp
    src/luabridge.cpp
    qml/qml.qrc
    shaders/shaders.qrc
)
target_include_directories(pob-ui-test PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/tests/ui
    ${LUAJIT_INCLUDE_DIRS}
    ${CURL_INCLUDE_DIRS}
)
target_link_libraries(pob-ui-test PRIVATE
    Qt6::Core Qt6::Gui Qt6::Network Qt6::Qml Qt6::Quick Qt6::Svg Qt6::QuickControls2
    Qt6::QuickTest Qt6::Test
    ${LUAJIT_LIBRARIES}
    ZLIB::ZLIB
    ${CURL_LIBRARIES}
)
target_compile_definitions(pob-ui-test PRIVATE
    POB_LUA_DIR="${CMAKE_CURRENT_SOURCE_DIR}/lua"
    POB_UI_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests/ui"
)
enable_testing()
add_test(
    NAME pob-ui-test
    COMMAND pob-ui-test -input ${CMAKE_CURRENT_SOURCE_DIR}/tests/ui
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/../src
)

# --- One-time user-data migration unit tests (temporary folders only) ------
add_executable(pob-migration-test
    tests/test_user_data_migration.cpp
    src/UserDataMigration.cpp
    src/UserDataMigration.h
)
target_include_directories(pob-migration-test PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)
target_link_libraries(pob-migration-test PRIVATE
    Qt6::Core
    Qt6::Test
)
add_test(
    NAME pob-migration-test
    COMMAND pob-migration-test
)

# --- Phase 6c: self-contained distribution layout -------------------------
# `cmake --install .` produces a `dist/` folder containing the Qt app plus ONLY
# the files the Qt/QML port needs at runtime. The legacy SimpleGraphic runtime
# (SimpleGraphic.dll, Path of Building.exe, lua51.dll, Update.exe,
# runtime/SimpleGraphic/) is deliberately NOT copied — the Qt app replaces that
# engine entirely. EXCEPTION: runtime/SimpleGraphic/Fonts/ (the .tgf metrics +
# .ttf render fonts TextMetrics/Theme load, Phase 1.2a) ships regardless — it's
# data the Qt port owns now, not the legacy engine. The host bootstrap lands at
# dist/lua/pob_host.lua and the engine sources at dist/src, matching the
# exe-relative resolution in main.cpp (which also chdir's to dist/src so the
# engine's relative TreeData/ + manifest.xml paths resolve).
# Phase 14.1: ensure `cmake --install` always overwrites dist/ binaries & scripts
# even when mtimes match or skew across rebuilds.
install(CODE "set(CMAKE_INSTALL_ALWAYS ON)")
install(TARGETS pob-qt RUNTIME DESTINATION dist)
install(DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/lua DESTINATION dist
        FILES_MATCHING PATTERN "*.lua")
# Repository files only: a working checkout also holds local files under src/.
install(SCRIPT ${CMAKE_CURRENT_SOURCE_DIR}/pack-src.cmake)
install(DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/../runtime/lua DESTINATION dist/runtime)
install(DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/../runtime/SimpleGraphic/Fonts
        DESTINATION dist/runtime/SimpleGraphic)
# Native Lua C module the engine require()s at boot. src/Modules/Common.lua does
# require('lua-utf8'); pob_host.lua resolves it from _RUNTIME_DIR (dist/runtime),
# so lua-utf8.dll (+ its lua51.dll Lua-API dependency) MUST ship there. Without
# it the engine fails to load its main script, no modes/tree are built, and the
# UI comes up blank — the exact symptom of an install that copied only
# runtime/lua/. (lcurl/lzip are covered by the bundled Lua shims in app/lua, so
# only lua-utf8 needs the native DLL.) These two are NOT part of the excluded
# legacy SimpleGraphic runtime above.
install(FILES ${CMAKE_CURRENT_SOURCE_DIR}/../runtime/lua-utf8.dll
              ${CMAKE_CURRENT_SOURCE_DIR}/../runtime/lua51.dll
        DESTINATION dist/runtime)
# Manifest: do NOT copy the repo-root manifest verbatim. It has a <Version> with
# no branch/platform, which Launch.lua treats as a source-checkout marker and
# enables devMode -> userPath routed into the source tree, defeating the
# OS app-data user-data fix (GetUserPath). pack-manifest.cmake stamps
# branch+platform onto the packaged copy (so the installed app is not seen as a
# checkout) and writes an installed.cfg marker into dist/src.
install(CODE "set(POB_MANIFEST_SRC \"${CMAKE_CURRENT_SOURCE_DIR}/../manifest.xml\")")
install(SCRIPT ${CMAKE_CURRENT_SOURCE_DIR}/pack-manifest.cmake)
