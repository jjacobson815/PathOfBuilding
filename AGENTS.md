# Path of Building (Qt6/QML Port)

## Architecture & App Disambiguation
- Ports legacy PoB (Lua + SimpleGraphic) to a **Qt6/QML C++ host** (`app/src/main.cpp` + `app/lua/pob_host.lua` -> `build-win/pob-qt.exe`) embedding the unchanged **LuaJIT (GC64)** calc engine (`src/`).
- **"Launch/run/open the app"** or **"start the GUI"** ALWAYS means the Qt/QML port (`build-win/pob-qt.exe`) unless **"legacy"** (`src/Launch.lua`) is explicit.
- Never emulate SimpleGraphic draw globals or modify `src/` calc logic. QML owns rendering over marshalled Lua tables; run binaries with `cwd = src/`.

## Build, Selftest & Headless Smoke
- **Windows (MSYS2 MinGW64 / Git Bash):** Prepend `PATH="/c/msys64/mingw64/bin:$PATH"` for `ninja` (prevents silent `FAILED: [code=1]` from missing `cc1plus.exe` DLLs) and `.exe` runs (prevents exit `127`):
  ```bash
  PATH="/c/msys64/mingw64/bin:$PATH" ninja -C build-win
  cd src && PATH="/c/msys64/mingw64/bin:$PATH" QT_FORCE_STDERR_LOGGING=1 \
    ../build-win/pob-selftest.exe "$PWD" "$PWD/../runtime" "$PWD/../app/lua/pob_host.lua"
  cd src && PATH="/c/msys64/mingw64/bin:$PATH" QT_FORCE_STDERR_LOGGING=1 \
    ../build-win/pob-qt.exe --headless
  ```
- **Linux / Cloud:** Run `tools/linux-selftest.sh` from repo root (`SKIP_DEPS=1` after first run). Exit `0` on `pob-selftest` and `pob-qt --headless` is the gate verdict.

## Manual Test Cases
- `docs/test-cases.csv` holds the test cases the owner runs by hand. The owner's Google Sheet is filled from it, so it is part of every change.
- A change that adds, alters or removes something a user can see or do (`app/qml/`, `app/lua/`, `app/src/`, `src/`) updates that file **in the same pull request** and sets `Changed` to that day (`YYYY-MM-DD`). A fix for a fault marked "Known fault" also removes that remark.
- If no case needs a change, the pull request says so in one line.
- Never reuse or renumber an ID. New cases get the next free number; put the row in the area it belongs to.
- One thing per case, in plain words, with exact button names and what the user should see.
- After the merge, an agent with Google Drive access copies the changed rows into the sheet by ID. The columns Result, Tested on and Notes belong to the owner and are never overwritten.

## Progressive Context Protocol
1. Read `port-plan/STATUS.md` first (active phase, hard invariants, done log).
2. Read the named handoff (e.g., `port-plan/handoff/HANDOFF-phase6.md`), then ONLY the single active `port-plan/phases/PHASE-N-*.md`.
3. Load `port-plan/reference/*.md` only when directed by the active phase.
4. Avoid bulk-scanning `src/TreeData/`, `TreeData/`, `build-win/`, `dist/`, or `captures/`.

## Model Routing & Workspace `.agents/`
- **Orchestrator (Neon)** *(default)*: Phased port work (Neon plans, Hydrogen executes; escalates after 2 failed verification gates).
- **Gemini 4 Carbon / Orchestrator (Carbon)**: LuaJIT calc/marshalling invariants, C++<->Lua bridge (`LuaEngine.cpp`, `pob_host.lua`), deep audits.
- **Gemini 4 Hydrogen**: QML UI wiring, selftests, visual captures, docs. Fallback: **Claude Opus 5.5 / Sonnet 5.5**.
- Scoped rules: `.agents/rules/`. Skills: `.agents/skills/pob-selftest/`, `.agents/skills/pob-visual-capture/`.
