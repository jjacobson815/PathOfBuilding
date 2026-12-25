# Path of Building (Qt6 / QML Native Port)

[![Release: v2.69.1-qt.1](https://img.shields.io/badge/Release-v2.69.1--qt.1-0969da)](https://github.com/jjacobson815/PathOfBuilding/releases/tag/v2.69.1-qt.1)
[![C++ / Qt6 / QML](https://img.shields.io/badge/Stack-C%2B%2B_%2F_Qt6_%2F_QML-41CD52?logo=qt&logoColor=white)](#architecture--engineering-highlights)
[![LuaJIT GC64](https://img.shields.io/badge/Calc_Engine-LuaJIT_(GC64)-2C2D72)](#architecture--engineering-highlights)
[![UI Tests: 321/321 QuickTest](https://img.shields.io/badge/Qt6%3A%3AQuickTest-321%2F321_Passing-2ea44f)](#architecture--engineering-highlights)

A native **C++ / Qt6 / QML** desktop port of [Path of Building Community](https://github.com/PathOfBuildingCommunity/PathOfBuilding), an offline build planner for Path of Exile. It replaces the legacy SimpleGraphic runtime with a modern C++/Qt6 host and GPU scene-graph passive tree renderer while embedding the unchanged **LuaJIT (GC64)** calculation engine.

| Passive Skill Tree (Qt Quick GPU Scene Graph) | Item Planner & Crafting | Calculations Breakdown |
| :---: | :---: | :---: |
| ![Passive Skill Tree](app/tests/capture-baseline/tree.png) | ![Items View](app/tests/capture-baseline/items.png) | ![Calcs Breakdown](app/tests/capture-baseline/calcs.png) |

---

## Architecture & Engineering Highlights

- **Native C++ / Qt6 Host + Embedded LuaJIT (GC64):** Preserves 100% calculation fidelity by running the upstream LuaJIT calculation engine unmodified behind a clean C++ bridge (`AppBootstrap` + Qt property/model bindings), eliminating legacy SimpleGraphic rendering constraints.
- **GPU Scene-Graph Passive Tree Renderer:** Hardware-accelerated Qt Quick scene graph supporting 39+ passive tree versions (including modern WebP ascendancy/bloodline assets), jewel radius overlays, cluster jewels, alternate path tracing, and node power heat maps.
- **Automated Verification Suite (`321/321` Passing):** Backed by a QML linter, unified `AppBootstrap`, **321 `Qt6::QuickTest` UI component & view tests** across 86 suites, XML persistence selftests, and an 8-view standalone deployment visual capture smoke test (`app/tests/capture-baseline/`).
- **Zero-Friction Packaging & Migration:** Ships both an NSIS Windows Installer (with `pob://` URI handler) and a self-contained Portable ZIP storing builds and settings in the OS app-data directory (`%LOCALAPPDATA%/Path of Building` on Windows, `~/.local/share/Path of Building` on Linux — configurable via **Options -> Build save path** or `POB_USER_DIR`).

---

## Download (`v2.69.1-qt.1`)

Head over to the [GitHub Releases](https://github.com/jjacobson815/PathOfBuilding/releases) page to download:
* **Windows Installer:** `PathOfBuilding-Qt-Setup-2.69.1-qt.1.exe` (NSIS installer with Start Menu / Desktop shortcuts and `pob://` URI handler)
* **Windows Portable ZIP:** `PathOfBuilding-Qt-Portable-2.69.1-qt.1.zip` (self-contained folder; extract and run `pob-qt.exe`)

> **Release Notes (v1):**
> * **Unsigned binaries:** v1 installers and executables are not yet Authenticode-signed. Windows SmartScreen may show a warning on first launch (*More info -> Run anyway*).
> * **Build & settings location:** Builds and `Settings.xml` are stored in the OS-standard per-user app-data directory (`%LOCALAPPDATA%\Path of Building` on Windows, `~/.local/share/Path of Building` on Linux) to avoid Windows Defender Controlled Folder Access and OneDrive sync blocks in `Documents`. On first start after updating, existing `Settings.xml` and `Builds/` (including subfolders) are automatically copied once from `Documents\Path of Building` without modifying or deleting the originals (any `Build save path` pointing at the old `Documents` location is updated to the new folder, while other custom paths are preserved). You can point builds at any folder via **Options -> Build save path** (or override the base folder with `POB_USER_DIR`).
> * **Update notifications:** Checks `jjacobson815/PathOfBuilding` GitHub Releases asynchronously on startup (and via **About -> Check for Updates**) and opens the release page in your browser.
> * **Deferred to v1.1:** In-app trade site search / `"Buy similar"` tooling is deferred to post-v1.

---

## Features
* **Comprehensive offence + defence calculations:** Skill DPS, damage over time, life/mana/ES totals, auras, buffs, charges, curses, monster resistances, minion & party support, and a full Calcs breakdown tab showing exact stat derivations.
* **Passive skill tree planner (Qt Quick GPU Scene Graph):** All 39+ passive tree versions, jewel radius/conversion, cluster jewels, Timeless Jewel finder, alternate path tracing, node power heat map, spec management, and PathOfExile.com / PoEPlanner.com / PoEURL.com imports.
* **Skill & Item planners:** Active/support gem toggling, socketed item modifiers, in-game copy-paste item import, searchable unique, rare template and Viscera databases, and full item crafting (Master, Essence, Enchant, Anoint, Corrupt, Crucible, and rare templates).
* **Import & Sharing:** Account import & OAuth, build codes, external share hosts, `pob://` deep links, Configuration / Notes / Party / Loadouts tabs, and async GitHub Releases update checks (`--dev` or `POB_DEV_MODE=1` enables engine dev mode / ModCache regen).

## Building from Source

* **Windows (MSYS2 MinGW64):**
  ```bash
  cmake -S app -B build-win -G Ninja -DCMAKE_BUILD_TYPE=Release
  PATH="/c/msys64/mingw64/bin:$PATH" ninja -C build-win
  bash app/deploy-win-standalone.sh        # creates self-contained dist/
  bash app/installer/build-installer.sh    # creates dist-installer/PathOfBuilding-Qt-Setup-*.exe
  bash app/installer/build-portable.sh     # creates dist-installer/PathOfBuilding-Qt-Portable-*.zip
  ```
* **Linux:**
  ```bash
  bash tools/linux-selftest.sh
  ```

## Changelog & Port Progress
Full upstream version history is in [CHANGELOG.md](CHANGELOG.md), and Qt6/QML port milestones live in [port-plan/STATUS.md](port-plan/STATUS.md).

## Contribute & License
See [CONTRIBUTING.md](CONTRIBUTING.md) and [LICENSE.md](LICENSE.md) (MIT).
