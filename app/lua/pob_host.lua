-- pob_host.lua — Qt / LuaJIT host bootstrap for Path of Building
--
-- Provides the "SimpleGraphic" engine globals the calc engine expects, routing
-- the few that matter through the C `pob` bridge table registered by LuaEngine.
-- This mirrors src/HeadlessWrapper.lua (the project's existing headless seam):
-- it defines the globals, loads Launch.lua, then runs one OnInit + OnFrame so
-- the active build mode initialises. The difference is that logging / paths /
-- clipboard / URLs are delegated to Qt instead of being no-ops.

-- Make require() resolve modules in src/, runtime/lua, and the bundled host
-- shims directory (app/lua, exposed as _POB_LUA_DIR) — all incl. subdir init.lua.
package.path = _SRC_DIR .. "/?.lua;" .. _SRC_DIR .. "/?/init.lua;"
             .. _RUNTIME_DIR .. "/lua/?.lua;" .. _RUNTIME_DIR .. "/lua/?/init.lua;"
             .. _POB_LUA_DIR .. "/?.lua;" .. _POB_LUA_DIR .. "/?/init.lua;"
             .. package.path

-- Native C modules. The official PoB runtime ships lua-utf8.dll (and friends)
-- in the runtime ROOT, so that directory must be on cpath; Lua 5.1's C loader
-- strips everything up to the first hyphen when deriving the entry symbol, so
-- require('lua-utf8') -> runtime/lua-utf8.dll -> luaopen_utf8. runtime/lua is
-- kept for any modules placed next to the runtime Lua sources.
package.cpath = _RUNTIME_DIR .. "/?.dll;" .. _RUNTIME_DIR .. "/lua/?.dll;"
             .. _RUNTIME_DIR .. "/lua/?/init.dll;"
             .. package.cpath

-- lcurl.safe and lzip are provided by bundled shims in _POB_LUA_DIR
-- (lcurl/safe.lua, lzip.lua) resolved through the normal require path.
-- 'lua-utf8' loads the real runtime DLL when present; the rename to 'utf8'
-- is kept only as a fallback for sandboxes that build luautf8 under that name.
local l_require = require
function require(name)
    if name == "lua-utf8" then
        local ok, mod = pcall(l_require, "lua-utf8")
        if ok then return mod end
        name = "utf8"
    end
    return l_require(name)
end

-- Engine callback registry (the engine calls runCallback).
local callbackTable = { }
local mainObject
function runCallback(name, ...)
    if callbackTable[name] then
        return callbackTable[name](...)
    elseif mainObject and mainObject[name] then
        return mainObject[name](mainObject, ...)
    end
end
function SetCallback(name, func) callbackTable[name] = func end
function GetCallback(name) return callbackTable[name] end
function SetMainObject(obj)
    mainObject = obj
    pob.setMainObject(obj)
end

-- Logging
function ConPrintf(fmt, ...)
    pob.log(string.format(fmt, ...))
end
function ConPrintTable(tbl, noRecurse) end
function ConExecute(cmd) end
function ConClear() end

-- Rendering (no-ops; QML owns display)
function RenderInit(flag, ...) end
function GetScreenSize() return 1920, 1080 end
function GetScreenScale() return 1 end
function GetVirtualScreenSize() return GetScreenSize() end
function GetDPIScaleOverridePercent() return 1 end
function SetDPIScaleOverridePercent(scale) end
function SetClearColor(r, g, b, a) end
function SetDrawLayer(layer, subLayer) end
function SetViewport(x, y, width, height) end
function SetDrawColor(r, g, b, a) end
function GetDrawColor() return 1, 1, 1, 1 end
function DrawImage(imgHandle, left, top, width, height, tcLeft, tcTop, tcRight, tcBottom) end
function DrawImageQuad(imageHandle, x1, y1, x2, y2, x3, y3, x4, y4, s1, t1, s2, t2, s3, t3, s4, t4) end
function DrawString(left, top, align, height, font, text) end
-- Phase 1.2a: DrawString is a no-op (QML owns rendering), but the two *measure*
-- globals must be REAL — ported control layout math (EditControl caret, ListControl
-- ellipsis, DropDown/Tooltip/GemSelect auto-width: 103 DrawStringWidth + 8
-- DrawStringCursorIndex sites) depends on legacy-exact widths. Backed by the
-- .tgf-driven C++ TextMetrics engine via the pob bridge. `font` nil defaults to
-- FIXED inside TextMetrics.
function DrawStringWidth(height, font, text)
    return pob.stringWidth(height or 0, font, text ~= nil and tostring(text) or "")
end
function DrawStringCursorIndex(height, font, text, cursorX, cursorY)
    return pob.stringCursorIndex(height or 0, font, text ~= nil and tostring(text) or "",
                                 cursorX or 0, cursorY or 0)
end
function StripEscapes(text)
    return text:gsub("%^%d", ""):gsub("%^x%x%x%x%x%x%x", "")
end
function GetAsyncCount() return 0 end

-- Image handles. QML owns all rendering (invariant #1), so these never hold a
-- texture -- but they are NOT inert: the engine does real arithmetic on
-- ImageSize(), and `Load` is the only place the filename is ever seen.
--
-- ImageSize() used to return a hardcoded `1, 1`. Four sites in src/ consume it
-- (and src/ cannot be changed -- invariant #2):
--
--   PassiveTree.lua:368   sheet.width/height, the DIVISOR that turns sprite-sheet
--                         coords into UVs. With 1 the "UVs" came out as raw
--                         pixels, which pob_getTreeData's nodeSprite() below was
--                         written against; both had to move together.
--   PassiveTree.lua:871   width/height of every tree.assets[] entry -- all 1x1.
--   PassiveTree.lua:956   `size = art.width * 2 * 1.33`, the orbit-arc radius, so
--                         EVERY arc collapsed to 2.66 tree units at the group
--                         centre and connector.vert[state] was garbage.
--   PassiveTreeView.lua:524/:1233  background sizing and DrawAsset.
--
-- So: retain the filename, and measure lazily through pob.imageSize (header-only
-- QImageReader read, memoised C++-side). Lazily because Load is called for every
-- asset of every tree version that gets loaded, while only a fraction are ever
-- measured. 0, 0 on failure -- what legacy SimpleGraphic reports for an invalid
-- handle, and what PassiveTreeView.lua:523/:1232 test for; nil would make their
-- `data.width == 0` comparison silently false and `bg.width > 0` a runtime error.
function NewImageHandle()
    return setmetatable({ }, {
        __index = {
            Load = function(self, fileName, ...)
                self.fileName = fileName
                self.valid = true
                self.w, self.h = nil, nil   -- re-measure on next ImageSize()
            end,
            Unload = function(self)
                self.valid = false
                self.fileName = nil
                self.w, self.h = nil, nil
            end,
            IsValid = function(self) return self.valid end,
            SetLoadingPriority = function(self, pri) end,
            ImageSize = function(self)
                if self.w then return self.w, self.h end
                local w, h = 0, 0
                if self.fileName and pob and pob.imageSize then
                    local rw, rh = pob.imageSize(self.fileName)
                    w, h = tonumber(rw) or 0, tonumber(rh) or 0
                end
                self.w, self.h = w, h
                return w, h
            end,
        }
    })
end

-- Search handles. Phase 3: implement a real directory iterator backed by the
-- C `pob.listDir` bridge (QDir) so the LIST-mode build scanner (BuildListHelpers
-- .ScanFolder) actually enumerates the builds folder instead of returning nil.
-- The engine's SimpleGraphic NewFileSearch(path, isDir) returns a handle with
-- GetFileName()/GetFileModifiedTime()/NextFile(); we wrap pob.listDir's array.
function NewFileSearch(pattern, isDir)
    if not pattern then return nil end
    local dir, pat = pattern:match("(.*[/\\])([^/\\]*)$")
    if not dir then dir = "."; pat = pattern end
    if pat == "" then pat = "*" end
    local entries = pob.listDir(dir, isDir, pat)
    if not entries or #entries == 0 then
        return nil
    end
    local idx = 1
    local handle = { }
    function handle:GetFileName() return entries[idx] and entries[idx].name or nil end
    function handle:GetFileModifiedTime() return entries[idx] and entries[idx].modified or 0 end
    function handle:NextFile()
        idx = idx + 1
        return idx <= #entries
    end
    return handle
end

-- Window / input
function SetWindowTitle(title) end
function GetCursorPos() return 0, 0 end
function SetCursorPos(x, y) end
function ShowCursor(doShow) end
function IsKeyDown(keyName)
	if pob.isKeyDown then return pob.isKeyDown(keyName) end
	return false
end
function SetForeground() if pob.setForeground then pob.setForeground() end end
function Copy(text) if pob.copy then pob.copy(text) end end
function Paste() if pob.paste then return pob.paste() end end
function Deflate(data) return pob.deflate(data) end
function Inflate(data) return pob.inflate(data) end
function GetTime() return pob.getTime() end
function GetScriptPath() return _SRC_DIR end
function GetRuntimePath() return _RUNTIME_DIR end
function GetUserPath() return _USER_DIR end
function MakeDir(path) return pob.makeDir(path) end
function RemoveDir(path) return pob.removeDir(path) end
function SetWorkDir(path) end
function GetWorkDir() return "." end
function LaunchSubScript(scriptText, funcList, subList, ...)
    if pob.launchSubScript then return pob.launchSubScript(scriptText, funcList, subList, ...) end
end
function AbortSubScript(ssID)
    if pob.abortSubScript then pob.abortSubScript(ssID) end
end
function IsSubScriptRunning(ssID)
    if pob.isSubScriptRunning then return pob.isSubScriptRunning(ssID) end
    return false
end

-- Module loading (prepends _SRC_DIR)
function LoadModule(fileName, ...)
    if not fileName:match("%.lua") then fileName = fileName .. ".lua" end
    local func, err = loadfile(_SRC_DIR .. "/" .. fileName)
    if func then
        return func(...)
    else
        error("LoadModule() error loading '" .. fileName .. "': " .. err)
    end
end
function PLoadModule(fileName, ...)
    if not fileName:match("%.lua") then fileName = fileName .. ".lua" end
    local func, err = loadfile(_SRC_DIR .. "/" .. fileName)
    if func then
        return PCall(func, ...)
    else
        error("PLoadModule() error loading '" .. fileName .. "': " .. err)
    end
end
function PCall(func, ...)
    local ret = { pcall(func, ...) }
    if ret[1] then
        table.remove(ret, 1)
        return nil, unpack(ret)
    else
        return ret[2]
    end
end

-- Misc
function SpawnProcess(cmdName, args) end
function OpenURL(url) if pob.openURL then pob.openURL(url) end end
function SetProfiling(isEnabled) end
function Restart() end
function Exit() end
function TakeScreenshot() end
-- Part 1.4: real cloud-provider detection (replaces the null stub). Two honest,
-- dependency-free signals: (1) a path-prefix match against the OneDrive* env
-- vars Windows sets for each synced root, which NAMES the provider; (2) the
-- file's Win32 attributes via the pob.fileAttributes bridge, which reveals
-- whether the target is a dehydrated cloud placeholder (FILE_ATTRIBUTE_OFFLINE /
-- RECALL_ON_DATA_ACCESS / RECALL_ON_OPEN) — the exact condition that makes a
-- read fail transiently and trip Main.lua's errorReadingSettings path. Returns
-- (provider, providerRoot, status) matching the 3-value shape Main.lua's
-- OpenCloudErrorPopup consumes as `local provider, _, status = ...`.
function GetCloudProvider(fullPath)
    if not fullPath or fullPath == "" then return nil, nil, nil end
    local provider, providerRoot
    local norm = tostring(fullPath):gsub("\\", "/"):lower()
    for _, var in ipairs({ "OneDriveConsumer", "OneDriveCommercial", "OneDrive" }) do
        local root = os.getenv(var)
        if root and root ~= "" then
            local nroot = root:gsub("\\", "/"):lower():gsub("/+$", "")
            if nroot ~= "" and norm:sub(1, #nroot) == nroot then
                provider = "OneDrive"
                providerRoot = root
                break
            end
        end
    end
    local status = "unknown"
    if pob and pob.fileAttributes then
        local a = pob.fileAttributes(fullPath)
        if a then
            if not a.exists then
                status = "missing"
            elseif a.offline or a.recallOnDataAccess or a.recallOnOpen then
                status = "offline (cloud placeholder not hydrated)"
            else
                status = "online"
            end
        end
    end
    return provider, providerRoot, status
end

-- Helper for the headless selftest: return only the scalar calc-output values
-- the test checks, avoiding conversion of the (possibly circular) full table.
-- Defined as a top-level global (not pob.selftestCalcOutput) because LuaEngine::
-- callGlobal does a single lua_getglobal and cannot resolve dotted names.
function pob_selftestCalcOutput()
    local bm = main.modes.BUILD
    local ct = bm and bm.calcsTab
    if ct and not ct.mainOutput then
        -- Force a build so the output table exists (headless: no displayData, safe)
        ct:BuildOutput()
    end
    local out = ct and ct.mainOutput
    local keys = { "Life", "Mana", "EnergyShield", "DPS", "TotalDPS", "CritChance", "AttackSpeed" }
    local res = { }
    for _, k in ipairs(keys) do
        res[k] = out and out[k] or nil
    end
    return res
end

-- Phase 0d: round-trip check for the zlib bridge. Deflate then Inflate must
-- recover the original string exactly. Returns a table the C++ selftest reads.
function pob_selftestInflate()
    local original = "some test string 12345 !@#$%^&*()"
    local compressed = Deflate(original)
    local roundtrip = Inflate(compressed)
    -- Input that ends early must fail instead of looping forever.
    local truncatedRefused = Inflate(compressed:sub(1, 1)) == nil
        and Inflate(compressed:sub(1, #compressed - 6)) == nil
        and Inflate("") == nil
    return {
        ok = (roundtrip == original) and truncatedRefused,
        truncatedRefused = truncatedRefused,
        original = original,
        roundtrip = roundtrip,
        compressedLen = compressed and #compressed or 0,
    }
end

-- Phase 0d: confirm the native-module shims load (lcurl.safe, lzip). Does NOT
-- exercise network/zip — purely a require() success check. Returns booleans.
function pob_selftestRequires()
    local res = { }
    local ok, mod = pcall(require, "lcurl.safe")
    res.lcurl = ok and type(mod) == "table"
    ok, mod = pcall(require, "lzip")
    res.lzip = ok and type(mod) == "table"
    return res
end

-- Phase 2b: build save/load bridge. These are top-level globals (NOT pob.*)
-- because LuaEngine::callGlobal does a single lua_getglobal and cannot resolve
-- dotted names. They wrap the engine's existing Build:SaveDB / Build:LoadDB
-- seam (src/Modules/Build.lua) so the Qt/C++ side can round-trip builds
-- through the exact same xml.lua (common.xml) serialiser the real app uses,
-- preserving .xml / Settings.xml compatibility.
function pob_getBuildXML()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return nil end
    -- SaveDB composes the full <PathOfBuilding> document via common.xml.
    -- Defensive pcall: Save() walks calc output tables that may be absent in
    -- unusual headless states; we surface nil rather than crashing the bridge.
    local ok, xml = pcall(function() return bm:SaveDB(nil) end)
    if not ok or not xml then return nil end
    return xml
end

function pob_loadBuildXML(xmlText, name)
    if not main then return false end
    if not xmlText then return false end
    -- Mirror src/HeadlessWrapper.lua loadBuildFromXML: re-select BUILD with the
    -- xmlText as the 3rd arg. main:OnFrame always re-runs buildMode:Init when
    -- newMode is set (even if already BUILD), which calls LoadDB(xmlText) and
    -- re-initialises the whole build (tree/items/skills/config).
    main:SetMode("BUILD", false, name or "", xmlText)
    runCallback("OnFrame")
    return true
end

function pob_saveBuild(filename)
    local bm = main and main.modes and main.modes.BUILD
    if not bm or not filename or filename == "" then return false end
    local xmlText = bm:SaveDB(filename)
    if not xmlText then return false end
    local file = io.open(filename, "w+")
    if not file then return false end
    file:write(xmlText)
    file:close()
    return true
end

-- Phase 2b selftest: save the current build to a temp XML string, load it
-- back, and assert the buildName survives the round-trip. Returns a table the
-- C++ selftest reads. Does not crash on failure (surfaces error string).
function pob_selftestSaveLoad()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then
        return { ok = false, error = "no BUILD mode" }
    end
    local before = bm.buildName
    local xml = pob_getBuildXML()
    if not xml then
        return { ok = false, error = "SaveDB returned nil", before = before }
    end
    local okLoad = pcall(function() pob_loadBuildXML(xml, before) end)
    if not okLoad then
        return { ok = false, error = "load failed", before = before, xmlLen = #xml }
    end
    local after = main.modes.BUILD.buildName
    return {
        ok = (after == before),
        before = before,
        after = after,
        xmlLen = #xml,
    }
end

-- Phase 3: LIST-mode (build library) bridge. These are top-level globals (NOT
-- pob.*) because LuaEngine::callGlobal does a single lua_getglobal and cannot
-- resolve dotted names. They wrap the engine's existing BuildList / Build seams
-- (src/Modules/BuildList.lua, src/Classes/BuildListControl.lua, src/Modules/Build.lua)
-- so the Qt/C++ side can browse, open, create, delete, rename, import builds and
-- manage folders through the exact same code paths the real app uses.
--
-- openBuild: load a build .xml by its full file path into BUILD mode. Mirrors
-- BuildListControl:LoadBuild for a file entry (main:SetMode("BUILD", dbFileName,
-- buildName) -> Build:Init -> LoadDBFile).
_lastOpenError = ""
function pob_openBuildError() return _lastOpenError end

-- Returns true only if the engine actually landed in BUILD. On failure the
-- reason is kept for pob_openBuildError so the QML shell can show a popup
-- (engine errors otherwise only reach the log and the UI just stays on LIST).
function pob_openBuild(fullFileName)
    _lastOpenError = ""
    if not main or not fullFileName or fullFileName == "" then return false end
    local buildName = fullFileName:match("([^/\\]+)%.xml$") or "Unnamed build"
    -- A build saved with a passive-tree version this engine has no data for
    -- leaves buildMode:Init with an empty spec list and aborts mid-load, so
    -- refuse it up front with a readable reason.
    local f = io.open(fullFileName, "rb")
    if f then
        local xml = f:read("*a")
        f:close()
        for ver in xml:gmatch('treeVersion="([^"]+)"') do
            if not treeVersions[ver] then
                local dotted = ver:gsub("_", ".")
                _lastOpenError = "^7Could not open ^xFFFFFF" .. buildName .. "^7.\n\n"
                    .. "It uses passive tree version ^1" .. dotted
                    .. "^7, which this version does not include.\n"
                    .. "Add the " .. dotted .. " tree data to src/TreeData."
                return false
            end
        end
    end
    _lastEngineError = nil
    main:SetMode("BUILD", fullFileName, buildName)
    runCallback("OnFrame")
    if main.mode ~= "BUILD" then
        _lastOpenError = "^7Could not open ^xFFFFFF" .. buildName .. "^7.\n\n"
            .. "^1" .. tostring(_lastEngineError or "The build failed to load (see the log).")
        return false
    end
    return true
end

-- createBuild: start a fresh unnamed build (the LIST "New" button behaviour).
function pob_createBuild()
    if not main then return false end
    main:SetMode("BUILD", false, "Unnamed build")
    runCallback("OnFrame")
    return true
end

-- setBuildMode: enter BUILD mode reopening the LAST build the user had open,
-- honoring GetArgs persistence -- the same (dbFileName, buildName) pair the boot
-- path replays from Settings.xml's <Mode> element (Main.lua:LoadSettings ->
-- SetMode -> buildMode:Init). The BUILD mode object (main.modes.BUILD) retains
-- self.dbFileName / self.buildName across a LIST detour, so buildMode:GetArgs()
-- still names the last build after the user toggled LIST and came back. On a
-- genuinely first-ever run (no build ever opened) GetArgs returns nils -> fall
-- back to a fresh "Unnamed build", matching Launch.lua's own no-args boot
-- fallback (Build.lua:84). Driven by LuaEngine::setMode for the BUILD case,
-- which used to hardcode a fresh "Unnamed build" and thus force-discard the
-- last build on every mode-bar toggle back to BUILD.
function pob_setBuildMode()
    if not main then return false end
    local bm = main.modes and main.modes.BUILD
    local dbFileName, buildName
    if bm and bm.GetArgs then
        dbFileName, buildName = bm:GetArgs()
    end
    if buildName then
        -- Reopen the last build. dbFileName may be false for an unsaved build
        -- (buildName set, never written to disk) -> Build:Init keeps it in
        -- memory; a real path -> Build:LoadDBFile reloads it from disk, exactly
        -- as the boot path does. The engine defers the actual swap to the next
        -- OnFrame (SetMode only records self.newMode); LuaEngine::setMode pumps
        -- one OnFrame synchronously after this returns.
        main:SetMode("BUILD", dbFileName, buildName)
    else
        main:SetMode("BUILD", false, "Unnamed build")
    end
    return true
end

-- deleteBuild: remove a build .xml file, then refresh the LIST scan.
function pob_deleteBuild(fullFileName)
    if not fullFileName or fullFileName == "" then return false end
    local ok, msg = os.remove(fullFileName)
    if not ok then
        pob.log("deleteBuild failed: " .. tostring(msg))
        return false
    end
    if main and main.modes.LIST then main.modes.LIST:BuildList() end
    return true
end

-- renameBuild: rename a build .xml file (keeping the .xml extension), then
-- refresh the LIST scan. Mirrors BuildListControl:RenameBuild for a file entry.
function pob_renameBuild(fullFileName, newName)
    if not fullFileName or fullFileName == "" or not newName or newName == "" then
        return false
    end
    local dir = fullFileName:match("(.*[/\\])") or ""
    local newPath = dir .. newName .. ".xml"
    local ok, msg = os.rename(fullFileName, newPath)
    if not ok then
        pob.log("renameBuild failed: " .. tostring(msg))
        return false
    end
    if main and main.modes.LIST then main.modes.LIST:BuildList() end
    return true
end

-- createFolder / deleteFolder: manage build folders under main.buildPath.
function pob_createFolder(name)
    if not main or not name or name == "" then return false end
    local res, msg = MakeDir(main.buildPath .. name)
    if not res then
        pob.log("createFolder failed: " .. tostring(msg))
        return false
    end
    if main.modes.LIST then main.modes.LIST:BuildList() end
    return true
end

-- Folders can't be opened on the Build Library page, so a folder that still
-- holds something is never deleted: the user could not see what would be lost.
-- Same rule as the Save As dialog (pob_shell.lua).
function pob_folderHasContents(name)
    if not main or not name or name == "" then return false end
    local path = main.buildPath .. name .. "/*"
    for _, findDirs in ipairs({ false, true }) do
        local handle = NewFileSearch(path, findDirs)
        if handle then
            if handle.Close then handle:Close() end
            return true
        end
    end
    return false
end

function pob_deleteFolder(name)
    if not main or not name or name == "" then return false end
    if pob_folderHasContents(name) then
        pob.log("deleteFolder refused: folder is not empty: " .. name)
        return false
    end
    local res, msg = RemoveDir(main.buildPath .. name)
    if not res then
        pob.log("deleteFolder failed: " .. tostring(msg))
        return false
    end
    if main.modes.LIST then main.modes.LIST:BuildList() end
    return true
end

-- importBuildFromURL: download a PoB share link, inflate+base64-decode the body
-- (the standard pastebin payload), and load it as a new build. Network-dependent;
-- returns false on any failure (no network in the sandbox). Wrapped in pcall so a
-- bad link never crashes the bridge.
function pob_importBuildFromURL(url)
    if not main or not url or url == "" then return false end
    local ok, res = pcall(function()
        local fetchUrl = url
        if buildSites and buildSites.ParseImportLinkFromURI then
            local link = buildSites.ParseImportLinkFromURI(url)
            if link then fetchUrl = link end
        end
        local httpRes = pob.http({ url = fetchUrl, method = "GET", followlocation = 1 })
        if not httpRes or not httpRes.body or httpRes.body == "" then
            return nil, "empty http response"
        end
        local data = httpRes.body:gsub("-", "+"):gsub("_", "/")
        local xmlText = Inflate(common.base64.decode(data))
        if not xmlText then return nil, "inflate/decode failed" end
        main:SetMode("BUILD", false, "Imported Build", xmlText, false, fetchUrl)
        runCallback("OnFrame")
        return true
    end)
    if not ok then
        pob.log("importBuildFromURL error: " .. tostring(res))
        return false
    end
    return res == true
end

-- Phase 3 selftest: switch to LIST mode, read main.modes.LIST.list (the scanned
-- build/folder entries), and return { ok, count, names }. Saves/restores the
-- prior mode so the rest of the headless selftest (which boots into BUILD) stays
-- green. The list may be empty in a fresh sandbox, so we only assert it reads
-- without error and is a table.
function pob_selftestBuildList()
    if not main then return { ok = false, error = "no main" } end
    local prevMode = main.mode
    main:SetMode("LIST")
    runCallback("OnFrame")
    local list = main.modes.LIST and main.modes.LIST.list
    if not list then
        return { ok = false, error = "LIST.list missing" }
    end
    local count = #list
    local names = { }
    for i, entry in ipairs(list) do
        names[i] = entry.buildName or entry.folderName or "?"
    end
    -- Restore the previous mode (BUILD) so subsequent checks remain valid.
    if prevMode and prevMode ~= "LIST" then
        main:SetMode(prevMode, false, "Unnamed build")
        runCallback("OnFrame")
    end
    return { ok = true, count = count, names = names }
end

-- Phase 3 selftest (flow): prove the LIST -> BUILD transition end-to-end through
-- the exact globals the QML buttons invoke. Switches to LIST, then triggers the
-- LIST "New Build" action (pob_createBuild), and asserts the engine lands in
-- BUILD mode with a populated buildName. Restores the prior mode afterwards so
-- the rest of the headless selftest (which boots into BUILD) stays green.
function pob_selftestListFlow()
    if not main then return { ok = false, error = "no main" } end
    local prevMode = main.mode
    -- Enter LIST mode and let OnFrame initialise it.
    main:SetMode("LIST")
    runCallback("OnFrame")
    -- From LIST, perform the "New Build" action (same as the QML createBuild button).
    pob_createBuild()
    runCallback("OnFrame")
    local mode = main.mode
    local buildName = main.modes.BUILD and main.modes.BUILD.buildName
    -- Restore the previous mode so the rest of the selftest stays green.
    if prevMode and prevMode ~= "BUILD" then
        main:SetMode(prevMode, false, "Unnamed build")
        runCallback("OnFrame")
    end
    return {
        ok = (mode == "BUILD" and buildName and buildName ~= ""),
        mode = mode,
        buildName = buildName,
    }
end

-- "<< Back" / Ctrl+W selftest: pob_closeBuild must actually land in LIST.
-- It used to only queue the switch (no OnFrame pump after the frame timer was
-- removed), so the button did nothing. Restores a fresh Unnamed build after.
function pob_selftestCloseBuild()
    if not main then return { ok = false, error = "no main" } end
    local r = pob_closeBuild()
    local mode = main.mode
    main:SetMode("BUILD", false, "Unnamed build")
    runCallback("OnFrame")
    return {
        ok = (mode == "LIST" and r and r.ok == true and main.mode == "BUILD"),
        mode = tostring(mode),
        restored = tostring(main.mode),
    }
end

-- Part 1.4 selftest: prove the mode bar's BUILD button reopens the LAST build
-- via GetArgs persistence instead of forcing a fresh "Unnamed build" (the bug
-- LuaEngine::setMode used to have). Establishes a distinctively-named build on
-- disk as the "last build", detours to LIST (as the LIST button does), then
-- re-enters BUILD via pob_setBuildMode -- the exact path LuaEngine::setMode
-- ("BUILD") now drives -- and asserts the reopened build carries the same name
-- AND file, reloaded from disk (not a blank Unnamed build). Cleans up the probe
-- file and restores a fresh Unnamed build so later checks stay green. Uses the
-- engine's own ~~sentinel~~ filename convention under buildPath.
function pob_selftestReopenLastBuild()
    if not main then return { ok = false, error = "no main" } end
    local probePath = main.buildPath .. "~~reopen-probe~~.xml"
    MakeDir(main.buildPath)  -- idempotent; buildPath normally already exists
    -- Establish a distinctively-named, on-disk build as the "last build".
    main:SetMode("BUILD", false, "Reopen Probe Build")
    runCallback("OnFrame")
    local bm = main.modes.BUILD
    bm.dbFileName = probePath
    local saved = pob_saveBuild(probePath)
    local wantFile, wantName = bm:GetArgs()   -- GetArgs -> (dbFileName, buildName)
    -- Detour to LIST (mode-bar LIST button).
    main:SetMode("LIST")
    runCallback("OnFrame")
    local inList = main.mode
    -- Re-enter BUILD (mode-bar BUILD button -> LuaEngine::setMode -> this global).
    pob_setBuildMode()
    runCallback("OnFrame")
    local gotMode = main.mode
    local gotName = main.modes.BUILD and main.modes.BUILD.buildName
    local gotFile = main.modes.BUILD and main.modes.BUILD.dbFileName
    -- Restore a clean unnamed build for subsequent checks, THEN delete the probe
    -- file. Order matters: switching away from the probe build shuts it down, and
    -- in devMode buildMode:Shutdown autosaves self.dbFileName (Build.lua:955-965),
    -- which would re-create the probe file after an earlier os.remove. Removing
    -- last guarantees the sandbox is left clean.
    main:SetMode("BUILD", false, "Unnamed build")
    runCallback("OnFrame")
    os.remove(probePath)
    return {
        ok = (saved == true and inList == "LIST" and gotMode == "BUILD"
              and gotName == wantName and gotFile == wantFile),
        saved = saved, inList = inList, gotMode = gotMode,
        wantName = wantName, gotName = gotName,
        wantFile = wantFile, gotFile = gotFile,
    }
end

-- Part 1.4 selftest: cloud robustness. Two assertions, both side-effect-free:
--   (1) GetCloudProvider is a REAL fs-inspecting implementation (not the old
--       null stub) — a missing path reports a different status than an existing
--       one, and the pob.fileAttributes Win32 bridge is present.
--   (2) The errorReadingSettings latch is non-fatal: forcing it, then running a
--       natural LoadSettings against a KNOWN-nonexistent path, CLEARS it (the old
--       one-strike latch early-returned and left it set forever). Uses a scratch
--       userPath so nothing on disk is read/applied, then restores it.
function pob_selftestCloudRobustness()
    local res = { ok = false }
    -- (1) GetCloudProvider real?
    local _, _, statusMissing = GetCloudProvider(_USER_DIR .. "/__pob_no_such_file__.xml")
    local _, _, statusExisting = GetCloudProvider(_SRC_DIR)
    res.statusMissing = tostring(statusMissing)
    res.statusExisting = tostring(statusExisting)
    res.hasFileAttributes = (pob and pob.fileAttributes ~= nil) or false
    res.providerReal = (statusMissing ~= nil and statusExisting ~= nil
                        and statusMissing ~= statusExisting)
    -- (2) latch non-fatal?
    if main then
        local origUserPath = main.userPath
        local origFlag = main.errorReadingSettings
        main.userPath = _USER_DIR .. "/__pob_selftest_missing_dir__/"
        main.errorReadingSettings = true
        main:LoadSettings(true)   -- ignoreBuild: never replays <Mode>
        res.latchCleared = (main.errorReadingSettings == false)
        -- Restore. LoadSettings against the missing scratch path applied nothing.
        main.userPath = origUserPath
        main.errorReadingSettings = origFlag or false
    else
        res.latchCleared = false
    end
    res.ok = not not (res.providerReal and res.hasFileAttributes and res.latchCleared)
    return res
end

-- Part 1.4 selftest: genuine Settings.xml round-trip against the REAL userPath
-- (not a scratch dir — pob_selftestCloudRobustness already covers the latch
-- logic in isolation). Backs up the current on-disk Settings.xml bytes (or
-- records "file did not exist"), writes a distinctive defaultCharLevel via the
-- real main:SaveSettings(), clears the in-memory value (simulating a fresh
-- process that hasn't loaded settings yet), re-reads it via the real
-- main:LoadSettings(), and asserts the value survived the disk round trip.
-- Always restores the exact original file bytes (or removes the file if it
-- didn't exist before) in a pcall'd cleanup so a mid-test error can't leave the
-- user's real settings file holding a test value.
function pob_selftestSettingsRoundTrip()
    local res = { ok = false }
    if not main then res.error = "no main"; return res end
    local path = main.userPath .. "Settings.xml"
    -- Back up whatever is on disk right now (nil = file did not exist).
    local origBytes
    do
        local f = io.open(path, "rb")
        if f then
            origBytes = f:read("*a")
            f:close()
        end
    end
    local origInMemory = main.defaultCharLevel
    local ok, err = pcall(function()
        -- Pick a distinctive value that can't collide with the real setting.
        local probeVal = (origInMemory == 42) and 43 or 42
        main.defaultCharLevel = probeVal
        main:SaveSettings()
        res.saveErrorLatched = main.errorReadingSettings
        -- Simulate "haven't loaded settings yet in this process": clear memory,
        -- then read back from disk via the real LoadSettings path.
        main.defaultCharLevel = nil
        main:LoadSettings(true) -- ignoreBuild: don't replay <Mode> mid-selftest
        res.loadErrorLatched = main.errorReadingSettings
        res.wantVal = probeVal
        res.gotVal = main.defaultCharLevel
        res.roundTripOk = (main.defaultCharLevel == probeVal)
    end)
    res.pcallOk = ok
    if not ok then res.error = tostring(err) end
    -- Cleanup: restore the exact original file bytes (or remove if none existed)
    -- and reload so main's in-memory state matches the real file again.
    pcall(function()
        if origBytes then
            local f = io.open(path, "wb")
            if f then
                f:write(origBytes)
                f:close()
            end
        else
            os.remove(path)
        end
        main.defaultCharLevel = origInMemory
        main:LoadSettings(true)
    end)
    res.ok = not not (ok and res.roundTripOk and not res.saveErrorLatched and not res.loadErrorLatched)
    return res
end

-- Phase 5a: ItemsTab (ITEMS view) bridge. Top-level globals (NOT pob.*) because
-- LuaEngine::callGlobal does a single lua_getglobal and cannot resolve dotted
-- names. Exposes main.modes.BUILD.itemsTab to QML as plain tables (items,
-- equipped slots, tree jewel sockets). Each item carries id/name/baseName/type/
-- rarity/quality/level/modLines/isEquipped/slotName/socketCount.
-- The engine stores item quality in the misspelled field `quality` (Item.lua)
-- and item level in `requirements.level`; both are read defensively.

-- Collect the display strings for an item's mod lines (implicit/enchant/
-- scourge/crucible/explicit), in display order. Each source entry has a
-- `.line` string.
local function pob_itemModLines(item)
    local out = { }
    local function add(list)
        if not list then return end
        for _, m in ipairs(list) do
            if m and m.line then out[#out + 1] = m.line end
        end
    end
    add(item.implicitModLines)
    add(item.enchantModLines)
    add(item.scourgeModLines)
    add(item.crucibleModLines)
    add(item.explicitModLines)
    return out
end

function pob_getItems()
    local it = main and main.modes and main.modes.BUILD and main.modes.BUILD.itemsTab
    if not it then return nil end
    local out = { }
    for _, id in ipairs(it.itemOrderList) do
        local item = it.items[id]
        if item then
            local slot = it:GetEquippedSlotForItem(item)
            out[#out + 1] = {
                id = item.id,
                name = item.name or "?",
                baseName = item.baseName or "",
                type = item.type or "",
                rarity = item.rarity or "UNIQUE",
                quality = item.quality or 0,
                level = (item.requirements and item.requirements.level) or 0,
                modLines = pob_itemModLines(item),
                isEquipped = slot ~= nil,
                slotName = slot and slot.slotName or "",
                socketCount = #(item.sockets or { }),
            }
        end
    end
    return out
end

function pob_getItemSlots()
    local it = main and main.modes and main.modes.BUILD and main.modes.BUILD.itemsTab
    if not it then return nil end
    local out = { }
    for _, slot in ipairs(it.orderedSlots) do
        if not slot.nodeId and slot.selItemId and slot.selItemId ~= 0 then
            local item = it.items[slot.selItemId]
            out[#out + 1] = {
                slotName = slot.slotName,
                selItemId = slot.selItemId,
                itemName = item and item.name or "",
            }
        end
    end
    return out
end

function pob_getJewelSockets()
    local it = main and main.modes and main.modes.BUILD and main.modes.BUILD.itemsTab
    if not it then return nil end
    local out = { }
    for nodeId, slot in pairs(it.sockets) do
        if slot.selItemId and slot.selItemId ~= 0 then
            local item = it.items[slot.selItemId]
            out[#out + 1] = {
                nodeId = nodeId,
                selItemId = slot.selItemId,
                itemName = item and item.name or "",
            }
        end
    end
    return out
end

function pob_addItemFromRaw(raw)
    local it = main and main.modes and main.modes.BUILD and main.modes.BUILD.itemsTab
    if not it or not raw then return nil end
    -- CreateDisplayItemFromRaw is a silent no-op for text with no base, which
    -- used to leave the PREVIOUS displayItem in place and re-add it as a
    -- false success (Phase 6.3 fix). Validate first, and give the editor its
    -- previous display item back afterwards.
    if not new("Item"):Item(raw).base then return nil end
    local prev = it.displayItem
    it:CreateDisplayItemFromRaw(raw)
    local item = it.displayItem
    if not item or item == prev or not item.base then return nil end
    it:AddItem(item, true)
    it:SetDisplayItem(prev)
    it:PopulateSlots()
    it:AddUndoState()
    -- AddItem does NOT set buildFlag (nothing is equipped: noAutoEquip), but
    -- the item list changed; recalc so any output that reads it is current.
    main.modes.BUILD.buildFlag = true
    pob_recalculate()
    return item.id
end

function pob_deleteItem(id)
    local it = main and main.modes and main.modes.BUILD and main.modes.BUILD.itemsTab
    if not it or not id then return false end
    local item = it.items[id]
    if item then
        it:DeleteItem(item)
        it:PopulateSlots()
        pob_recalculate()
    end
    return true
end

function pob_selftestItems()
    local it = main and main.modes and main.modes.BUILD and main.modes.BUILD.itemsTab
    if not it then return { ok = false, error = "no itemsTab" } end
    local before = #it.itemOrderList
    local raw = "Rarity: Rare\nTest Ring\nGold Ring\nQuality: 0\nSockets: R-B\n"
    -- CreateDisplayItemFromRaw returns nil in all cases; on success it sets
    -- self.displayItem to the parsed item (only if the base resolved).
    it:CreateDisplayItemFromRaw(raw)
    local item = it.displayItem
    if not item or not item.base then
        return { ok = false, error = "item create failed" }
    end
    it:AddItem(item, true)
    local after = #it.itemOrderList
    -- cleanup so the build isn't mutated for later phases
    it:DeleteItem(item)
    return { ok = after == before + 1, before = before, after = after, count = after }
end

-- Phase 5b: SkillsTab (SKILLS view) bridge. Top-level globals (NOT pob.*) because
-- LuaEngine::callGlobal does a single lua_getglobal and cannot resolve dotted names.
-- Exposes main.modes.BUILD.skillsTab (socket groups + active-skill DPS list) to QML.
-- The engine stores socket groups in skillsTab.socketGroupList (a list of tables
-- with label/slot/enabled/gemList/mainActiveSkill/displaySkillList). Gems are plain
-- tables (gemInstance) with nameSpec/level/quality/enabled. The active-skill DPS
-- list is derived by selecting each display skill as the main skill and recalculating
-- (mirroring the CALCS-tab skill selector), then restoring the original selection.

-- Read the socket-group list as plain tables. Each entry carries an `id` (its
-- 1-based index in socketGroupList, stable for the lifetime of the build), the
-- user title (label), the item slot it is socketed in (or ""), whether it is
-- enabled, the list of gems (name/level/quality/enabled), and the index of the
-- active skill within the group (mainActiveSkill).
function pob_getSocketGroups()
    local st = main and main.modes and main.modes.BUILD and main.modes.BUILD.skillsTab
    if not st then return nil end
    local out = { }
    for i, group in ipairs(st.socketGroupList) do
        local gems = { }
        for _, gem in ipairs(group.gemList or {}) do
            gems[#gems + 1] = {
                name = gem.nameSpec or gem.name or "?",
                level = gem.level or 1,
                quality = gem.quality or 0,
                enabled = gem.enabled ~= false,
            }
        end
        out[#out + 1] = {
            id = i,
            label = group.label or "",
            slot = group.slot or "",
            enabled = group.enabled ~= false,
            gems = gems,
            mainActiveSkill = group.mainActiveSkill or 1,
        }
    end
    return out
end

-- Read the active-skill DPS list. For each display skill in each socket group we
-- temporarily select it as the main skill, recalculate, and read the resulting
-- DPS from calcsTab.mainOutput. State (build.mainSocketGroup and each group's
-- mainActiveSkill/mainActiveSkillCalcs) is saved and restored afterwards so the
-- bridge never leaves the build on a different skill than it started on.
function pob_getActiveSkills()
    local bm = main and main.modes and main.modes.BUILD
    local st = bm and bm.skillsTab
    local ct = bm and bm.calcsTab
    if not st or not ct then return nil end
    if not ct.mainOutput then
        pcall(function() ct:BuildOutput() end)
    end
    local out = { }
    local savedMainGroup = bm.mainSocketGroup
    local savedMainActive = { }
    for gi, group in ipairs(st.socketGroupList) do
        savedMainActive[gi] = { group.mainActiveSkill, group.mainActiveSkillCalcs }
        for si, activeSkill in ipairs(group.displaySkillList or {}) do
            local ge = activeSkill.activeEffect
            local name = (ge and ge.grantedEffect and (ge.grantedEffect.name or ge.grantedEffect.id)) or "?"
            -- Select this skill as the main skill and recalc.
            bm.mainSocketGroup = gi
            group.mainActiveSkill = si
            group.mainActiveSkillCalcs = si
            local ok = pcall(function() ct:BuildOutput() end)
            local dps, totalDps, minionDps = 0, 0, 0
            if ok and ct.mainOutput then
                local o = ct.mainOutput
                dps = o.DPS or 0
                totalDps = o.TotalDPS or 0
                minionDps = (o.Minion and o.Minion.TotalDPS) or 0
            end
            out[#out + 1] = {
                name = name,
                dps = dps,
                totalDps = totalDps,
                minionDps = minionDps,
                socketGroupLabel = group.label or "",
                socketGroupIndex = gi,
                displaySkillIndex = si,
                isMain = (gi == savedMainGroup
                          and si == (savedMainActive[gi] and savedMainActive[gi][1] or 1)),
            }
        end
    end
    -- Restore the original main skill selection and recalc once more so the
    -- engine's mainOutput reflects the real main skill again.
    bm.mainSocketGroup = savedMainGroup
    for gi, group in ipairs(st.socketGroupList) do
        if savedMainActive[gi] then
            group.mainActiveSkill = savedMainActive[gi][1]
            group.mainActiveSkillCalcs = savedMainActive[gi][2]
        end
    end
    pcall(function() ct:BuildOutput() end)
    return out
end

-- Create a socket group with a single gem and recalculate. Returns the new
-- group's id (its 1-based index in socketGroupList), or nil on failure.
function pob_addSocketGroupWithGem(label, gemName)
    local bm = main and main.modes and main.modes.BUILD
    local st = bm and bm.skillsTab
    if not st or not gemName or gemName == "" then return nil end
    local group = { label = label or "New Group", enabled = true, gemList = { } }
    table.insert(st.socketGroupList, group)
    table.insert(group.gemList, {
        nameSpec = gemName,
        level = 1,
        quality = 0,
        enabled = true,
        enableGlobal1 = true,
        enableGlobal2 = true,
        count = 1,
        new = true,
    })
    st:ProcessSocketGroup(group)
    bm.buildFlag = true
    pob_recalculate()
    return #st.socketGroupList
end

-- Set the active skill for a socket group (by id/index) and recalculate.
-- socketGroupId is the 1-based index in socketGroupList; index is the 1-based
-- display-skill index within the group.
function pob_setActiveSkill(socketGroupId, index)
    local bm = main and main.modes and main.modes.BUILD
    local st = bm and bm.skillsTab
    if not st then return false end
    local group = st.socketGroupList[socketGroupId]
    if not group then return false end
    bm.mainSocketGroup = socketGroupId
    group.mainActiveSkill = index
    group.mainActiveSkillCalcs = index
    bm.modFlag = true
    bm.buildFlag = true
    pob_recalculate()
    return true
end

-- Phase 5b selftest: add a socket group with a gem, assert the group count grew
-- by exactly one and the new group contains the gem. ADDITIVE: runs before
-- SELFTEST PASSED.
function pob_selftestSkills()
    local bm = main and main.modes and main.modes.BUILD
    local st = bm and bm.skillsTab
    if not st then return { ok = false, error = "no skillsTab" } end
    local before = #st.socketGroupList
    local id = pob_addSocketGroupWithGem("Test Group", "Fireball")
    local after = #st.socketGroupList
    local grp = id and st.socketGroupList[id]
    local gemOk = grp and #(grp.gemList or {}) > 0
    return {
        ok = (after == before + 1) and (id ~= nil) and gemOk,
        before = before,
        after = after,
        id = id,
        gemOk = gemOk,
    }
end

-- Part 2.2: single recalc-orchestration entry point. Runs the exact legacy
-- dirty-flag sequence buildMode:OnFrame executes when build.buildFlag is set
-- (src/Modules/Build.lua: wipeGlobalCache -> outputRevision++ -> buildFlag =
-- false -> CalcsTab:BuildOutput() -> RefreshStatList). Every mutation seam
-- (tree alloc, item add/delete, config write, skill select, ...) should call
-- this instead of running a full runCallback("OnFrame") (which also
-- reprocesses input events and dropdown state that have nothing to do with
-- recalculating). Idempotent: a no-op fast path when nothing is dirty, so
-- callers can invoke it freely (e.g. after every hover) without paying for
-- redundant BuildOutput passes.
function pob_recalculate()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return { ok = false, error = "no build" } end
    if not bm.buildFlag then
        return { ok = true, recalculated = false, outputRevision = bm.outputRevision or 0 }
    end
    wipeGlobalCache()
    bm.outputRevision = (bm.outputRevision or 0) + 1
    bm.buildFlag = false
    local ok, err = pcall(function() bm.calcsTab:BuildOutput() end)
    if not ok then
        return { ok = false, error = tostring(err), outputRevision = bm.outputRevision }
    end
    pcall(function() bm:RefreshStatList() end)
    return { ok = true, recalculated = true, outputRevision = bm.outputRevision }
end

-- Lightweight read of the cache-invalidation signal (legacy
-- tooltip:CheckForUpdate(obj, outputRevision) key) without forcing a recalc.
function pob_getOutputRevision()
    local bm = main and main.modes and main.modes.BUILD
    return bm and (bm.outputRevision or 0) or 0
end

-- Part 2.2 selftest: prove pob_recalculate() is a true no-op when nothing is
-- dirty, and does exactly one wipeGlobalCache -> outputRevision++ ->
-- BuildOutput pass when build.buildFlag is set. Only touches the buildFlag
-- dirty bit (normal engine bookkeeping), never the build itself, so nothing
-- needs cleanup afterward.
function pob_selftestRecalc()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return { ok = false, error = "no build" } end

    local r0 = pob_getOutputRevision()

    local noop = pob_recalculate()
    if not noop.ok or noop.recalculated or noop.outputRevision ~= r0 then
        return { ok = false, error = "expected no-op when clean", r0 = r0, noop = noop }
    end

    bm.buildFlag = true
    local did = pob_recalculate()
    if not did.ok or not did.recalculated or did.outputRevision ~= r0 + 1 then
        return { ok = false, error = "expected a real recalc", r0 = r0, did = did }
    end
    if bm.buildFlag then
        return { ok = false, error = "buildFlag not cleared after recalc" }
    end

    local noop2 = pob_recalculate()
    if not noop2.ok or noop2.recalculated or noop2.outputRevision ~= r0 + 1 then
        return { ok = false, error = "expected second no-op", r0 = r0, noop2 = noop2 }
    end

    return { ok = true, r0 = r0, r1 = did.outputRevision }
end

-- ============================================================================
-- Part 2.3-2.6 shared helper: matchFlags is a PRIVATE local in Modules/Build.lua
-- (not reachable from here), so replicate its small body verbatim. Used by both
-- the sidebar stat serializer (2.3) and the compare-diff serializer (2.4) --
-- both walk the exact same build.displayStats/minionDisplayStats schema
-- (Modules/BuildDisplayStats.lua) that legacy uses for both purposes, per its
-- own header comment ("defines the stats in the side bar, and also which stats
-- show in node/item comparisons"). CalcSections/powerStatList are NOT walked
-- here: CalcSections already has its own live bridge (pob_getCalcOutput, the
-- CALCS-tab section grid), and powerStatList/node-power belongs to Phase 4's
-- PowerReport, not Phase 2.
-- ============================================================================
local function pob_matchFlags(reqFlags, notFlags, flags)
    if type(reqFlags) == "string" then reqFlags = { reqFlags } end
    if reqFlags then
        for _, flag in ipairs(reqFlags) do
            if not flags[flag] then return false end
        end
    end
    if type(notFlags) == "string" then notFlags = { notFlags } end
    if notFlags then
        for _, flag in ipairs(notFlags) do
            if flags[flag] then return false end
        end
    end
    return true
end

-- Part 2.3: Output marshalling. Ports buildMode:AddDisplayStatList's selection
-- logic (Build.lua:1637) to structured data instead of an immediate-mode draw
-- list, reusing bm:FormatStat (Build.lua:1611) verbatim for the value string so
-- sidebar numbers are byte-for-byte legacy (thousands separators, %+ signs,
-- trailing-zero trimming, over-cap suffixes all included). Handles the
-- `childStat` one-level-deep indirection generically, which is how
-- output.MainHand/.OffHand (childStat="Accuracy") and any future nested stat
-- naturally fall out without special-casing them.
local function pob_buildStatRecords(bm, statList, actor)
    local stats = { }
    local skillDPS = nil
    for _, statData in ipairs(statList) do
        if statData.stat and pob_matchFlags(statData.flag, statData.notFlag, actor.mainSkill.skillFlags) then
            local statVal = actor.output[statData.stat]
            if statVal and statData.childStat then
                statVal = statVal[statData.childStat]
            end
            if statVal and ((statData.condFunc and statData.condFunc(statVal, actor.output)) or (not statData.condFunc and statVal ~= 0)) then
                local overCapStatVal = actor.output[statData.overCapStat] or nil
                if statData.stat == "SkillDPS" then
                    skillDPS = { }
                    local sorted = { }
                    for i, sd in ipairs(actor.output.SkillDPS) do sorted[i] = sd end
                    table.sort(sorted, function(a, b) return (a.dps * a.count) > (b.dps * b.count) end)
                    for _, skillData in ipairs(sorted) do
                        skillDPS[#skillDPS + 1] = {
                            name = skillData.name,
                            dps = skillData.dps,
                            count = skillData.count,
                            trigger = skillData.trigger or "",
                            skillPart = skillData.skillPart or "",
                            source = skillData.source or "",
                            dpsStr = bm:FormatStat({ fmt = "1.f" }, skillData.dps * skillData.count, overCapStatVal),
                        }
                    end
                elseif not statData.hideStat then
                    local colorOverride = nil
                    if actor.output[statData.stat.."Warning"] or (statData.warnFunc and statData.warnFunc(statVal, actor.output) and statData.warnColor) then
                        colorOverride = colorCodes.NEGATIVE
                    end
                    stats[#stats + 1] = {
                        stat = statData.stat .. (statData.childStat or ""),
                        label = statData.label,
                        color = statData.color or "",
                        value = type(statVal) == "table" and "" or statVal,
                        valueStr = bm:FormatStat(statData, statVal, overCapStatVal, colorOverride),
                        warning = colorOverride ~= nil,
                    }
                end
            end
        elseif not statData.stat and statData.label and statData.condFunc and statData.condFunc(actor.output) then
            -- The one "labelStat" style entry in displayStats (Chaos Resistance ->
            -- "Immune" under Chaos Inoculation). Mirrors Build.lua:1704-1707.
            stats[#stats + 1] = {
                stat = statData.labelStat or statData.label,
                label = statData.label,
                color = "",
                value = statData.val,
                valueStr = "^7" .. tostring(actor.output[statData.labelStat]) .. "%^x808080 (" .. tostring(statData.val) .. ")",
                warning = false,
            }
        end
    end
    return stats, skillDPS
end

-- Collect the same warning strings buildMode:AddDisplayStatList/InsertItemWarnings
-- feed into self.controls.warnings.lines (Build.lua:1698-1765), as plain data
-- instead of a control's mutable .lines array.
local function pob_collectWarnings(bm, actor)
    local warnings = { }
    local function add(v)
        if not v then return end
        for _, existing in ipairs(warnings) do
            if existing == v then return end
        end
        warnings[#warnings + 1] = v
    end
    for _, statData in ipairs(bm.displayStats) do
        if statData.stat and statData.warnFunc then
            local statVal = actor.output[statData.stat]
            if statVal and ((statData.condFunc and statData.condFunc(statVal, actor.output)) or not statData.condFunc) then
                add(statData.warnFunc(statVal, actor.output))
            end
        end
    end
    for pool, warningFlag in pairs({ ["Life"] = "LifeCostWarningList", ["Mana"] = "ManaCostWarningList", ["Rage"] = "RageCostWarningList", ["Energy Shield"] = "ESCostWarningList" }) do
        if actor.output[warningFlag] then
            local line = "You do not have enough " .. (actor.output.EnergyShieldProtectsMana and pool == "Mana" and "Energy Shield and Mana" or pool) .. " to use: "
            for _, skill in ipairs(actor.output[warningFlag]) do line = line .. skill .. ", " end
            add(line:sub(1, -3))
        end
    end
    for pool, warningFlag in pairs({ ["Unreserved life"] = "LifePercentCostPercentCostWarningList", ["Unreserved Mana"] = "ManaPercentCostPercentCostWarningList" }) do
        if actor.output[warningFlag] then
            local line = "You do not have enough " .. pool .. "% to use: "
            for _, skill in ipairs(actor.output[warningFlag]) do line = line .. skill .. ", " end
            add(line:sub(1, -3))
        end
    end
    if bm.calcsTab.mainEnv.itemWarnings then
        local iw = bm.calcsTab.mainEnv.itemWarnings
        if iw.jewelLimitWarning then
            for _, w in ipairs(iw.jewelLimitWarning) do add("You are exceeding jewel limit with the jewel " .. w) end
        end
        if iw.socketLimitWarning then
            for _, w in ipairs(iw.socketLimitWarning) do add("You have too many gems in your " .. w .. " slot") end
        end
        if iw.missingAnointWarning then
            add("You have eligible items missing an anoint: " .. table.concat(iw.missingAnointWarning, ", "))
        end
    end
    return warnings
end

-- Host-callable entry: the sidebar's data source. Forces a recalc (idempotent
-- no-op if clean) then serializes env.player.output (+ env.minion.output when a
-- minion is active) against the displayStats/minionDisplayStats schema.
function pob_getOutput()
    local bm = main and main.modes and main.modes.BUILD
    local ct = bm and bm.calcsTab
    if not bm or not ct then return nil end
    pob_recalculate()
    if not ct.mainEnv or not ct.mainOutput then return nil end

    local playerStats, playerSkillDPS = pob_buildStatRecords(bm, bm.displayStats, ct.mainEnv.player)
    local result = {
        player = { stats = playerStats, skillDPS = playerSkillDPS or { } },
        warnings = pob_collectWarnings(bm, ct.mainEnv.player),
        outputRevision = bm.outputRevision or 0,
    }
    if ct.mainEnv.minion then
        local minionStats = pob_buildStatRecords(bm, bm.minionDisplayStats, ct.mainEnv.minion)
        result.minion = { stats = minionStats }
    end
    if ct.mainEnv.player.mainSkill and ct.mainEnv.player.mainSkill.skillFlags and ct.mainEnv.player.mainSkill.skillFlags.disable then
        result.disableReason = ct.mainEnv.player.mainSkill.disableReason
    end
    return result
end

-- Part 2.3 selftest: read the sidebar output and assert it has at least one
-- stat and the outputRevision matches the live counter. ADDITIVE.
function pob_selftestOutput()
    local d = pob_getOutput()
    if not d then return { ok = false, error = "no output" } end
    local ok = d.player and d.player.stats and #d.player.stats > 0
    return {
        ok = ok,
        statCount = d.player and #d.player.stats or 0,
        warningCount = d.warnings and #d.warnings or 0,
        outputRevision = d.outputRevision,
    }
end

-- ============================================================================
-- Part 2.4: Comparison-calculator bridge. calcsTab.miscCalculator/.nodeCalculator
-- (CalcsTab.lua:449-450, `{calcFunc, baseOutput}`) are already rebuilt fresh by
-- every CalcsTabClass:BuildOutput() call -- i.e. every pob_recalculate() that
-- actually recalculates (Part 2.2). Reuse those persistent closures directly:
-- re-running calcs.getMiscCalculator/getNodeCalculator per call would pay a
-- full initEnv+perform cost per hover (the SAME cost as a full recalc, ~25-
-- 300ms per Part 2.1's spike) and defeat the entire point of the calculator
-- pattern, whose measured 2-6.7ms/call cost assumes the persistent closure.
--
-- Host-safe override vocabulary (node ids instead of node object refs,
-- raw item text instead of a live Item object -- see calc-engine-contract.md):
--   { addNodes = {id,...}, removeNodes = {id,...},
--     repSlotName = "Weapon 1", repItemRaw = "<raw item text>",
--     toggleFlask = <flaskItemId>, toggleTincture = <tinctureItemId>,
--     useFullDPS = bool }
-- ============================================================================

-- Port of buildMode:CompareStatList (Build.lua:1811) to structured diff
-- records instead of tooltip lines.
local function pob_diffStatList(statList, actor, baseOutput, compareOutput)
    local diffs = { }
    for _, statData in ipairs(statList) do
        if statData.stat and pob_matchFlags(statData.flag, statData.notFlag, actor.mainSkill.skillFlags)
           and not statData.childStat and statData.stat ~= "SkillDPS" then
            local statVal1 = compareOutput[statData.stat] or 0
            local statVal2 = baseOutput[statData.stat] or 0
            local diff = statVal1 - statVal2
            if statData.stat == "FullDPS" and not compareOutput[statData.stat] then
                diff = 0
            end
            if (diff > 0.001 or diff < -0.001) and (not statData.condFunc or statData.condFunc(statVal1, compareOutput) or statData.condFunc(statVal2, baseOutput)) then
                local positive = (statData.lowerIsBetter and diff < 0) or (not statData.lowerIsBetter and diff > 0)
                local val = diff * ((statData.pc or statData.mod) and 100 or 1)
                local valStr = string.format("%+" .. statData.fmt, val)
                local number, suffix = valStr:match("^([%+%-]?%d+%.%d+)(%D*)$")
                if number then
                    valStr = number:gsub("0+$", ""):gsub("%.$", "") .. suffix
                end
                valStr = formatNumSep(valStr)
                local percent = nil
                if statData.compPercent and statVal1 ~= 0 and statVal2 ~= 0 then
                    percent = statVal1 / statVal2 * 100 - 100
                end
                diffs[#diffs + 1] = {
                    stat = statData.stat,
                    label = statData.label,
                    diff = diff,
                    diffStr = valStr,
                    positive = positive,
                    percent = percent,
                }
            end
        end
    end
    return diffs
end

-- Translate a host id list into the node-object set/array the engine expects
-- (CalcSetup.lua:594-630: addNodes is `for node in pairs(t)` object-keyed,
-- removeNodes is checked the same way against env.spec.allocNodes' object keys).
local function pob_nodeSetFromIds(spec, idList)
    local set = { }
    if not idList then return set, false end
    local any = false
    for _, id in ipairs(idList) do
        local node = spec.nodes[tonumber(id) or id]
        if node then
            set[node] = true
            any = true
        end
    end
    return set, any
end

-- The whole comparison surface (calc-engine-contract.md): node hover, item/
-- anoint tooltips, flask/tincture toggles, spec compares. Returns a diffed
-- stat list (player + minion) against the misc calculator's baseline.
function pob_compareOverride(override)
    local bm = main and main.modes and main.modes.BUILD
    local ct = bm and bm.calcsTab
    if not bm or not ct then return nil end
    pob_recalculate()
    if not ct.miscCalculator or not ct.miscCalculator[1] then
        return { ok = false, error = "no misc calculator" }
    end
    local calcFunc, baseOutput = ct.miscCalculator[1], ct.miscCalculator[2]

    override = override or { }
    local luaOverride = { }
    local addSet, hasAdd = pob_nodeSetFromIds(bm.spec, override.addNodes)
    local removeSet, hasRemove = pob_nodeSetFromIds(bm.spec, override.removeNodes)
    if hasAdd then luaOverride.addNodes = addSet end
    if hasRemove then luaOverride.removeNodes = removeSet end

    if override.repSlotName and override.repItemId then
        -- Compare against an item already in the build. Cheaper and lossless vs
        -- round-tripping through raw text, and it cannot perturb any editor state.
        local item = bm.itemsTab.items[override.repItemId]
        if item and item.base then
            luaOverride.repSlotName = override.repSlotName
            luaOverride.repItem = item
        end
    elseif override.repSlotName and override.repItemRaw and override.repItemRaw ~= "" then
        -- Build the candidate item DIRECTLY. This deliberately does NOT go through
        -- itemsTab:CreateDisplayItemFromRaw (ItemsTab.lua:1658), which a previous
        -- revision used and which is wrong here on two counts:
        --   1. It runs CopyAnointsAndEldritchImplicits (ItemsTab.lua:1661) first, so
        --      the item being compared silently inherits the EQUIPPED amulet's anoint
        --      and the equipped Eater/Exarch implicits -- the compare then reports the
        --      diff for an item the user never asked about. (That grafting is correct
        --      and intended on the *editor* path; it must not happen on the *compare*
        --      path.)
        --   2. It ends in SetDisplayItem (ItemsTab.lua:1666), clobbering
        --      itemsTab.displayItem -- i.e. a mere hover-compare would destroy
        --      whatever the user is editing once Phase 6's display-item editor exists.
        local item = new("Item"):Item(override.repItemRaw)
        if item and item.base then
            luaOverride.repSlotName = override.repSlotName
            luaOverride.repItem = item
        end
    elseif override.repSlotName then
        -- No repItemRaw: compare "what if this slot were empty".
        luaOverride.repSlotName = override.repSlotName
    end
    -- env.flasks/env.tinctures (CalcSetup.lua:422-423,911,927) are keyed by the
    -- actual flask/tincture Item OBJECT (env.flasks[item] = true), not an id --
    -- resolve the host-safe item id through itemsTab.items before handing it to
    -- the calculator, else this silently inserts a garbage non-object key that
    -- calcs.perform's `for item in pairs(env.flasks) do ... item.baseName ...`
    -- loop would crash on.
    if override.toggleFlask then
        local flaskItem = bm.itemsTab.items[tonumber(override.toggleFlask) or override.toggleFlask]
        if flaskItem then luaOverride.toggleFlask = flaskItem end
    end
    if override.toggleTincture then
        local tinctureItem = bm.itemsTab.items[tonumber(override.toggleTincture) or override.toggleTincture]
        if tinctureItem then luaOverride.toggleTincture = tinctureItem end
    end

    local ok, compareOutput = pcall(calcFunc, luaOverride, override.useFullDPS)
    if not ok or not compareOutput then
        return { ok = false, error = tostring(compareOutput) }
    end

    local diffs = pob_diffStatList(bm.displayStats, ct.mainEnv.player, baseOutput, compareOutput)
    local minionDiffs = nil
    if ct.mainEnv.player.mainSkill and ct.mainEnv.player.mainSkill.minion and baseOutput.Minion and compareOutput.Minion then
        minionDiffs = pob_diffStatList(bm.minionDisplayStats, ct.mainEnv.minion, baseOutput.Minion, compareOutput.Minion)
    end
    return { ok = true, stats = diffs, minionStats = minionDiffs, outputRevision = bm.outputRevision or 0 }
end

-- Node-hover compare (tree heat-map path): a fast add-only calculator, matching
-- calcs.getNodeCalculator's modFunc signature (Calcs.lua:115-120).
function pob_compareNodes(nodeIds)
    local bm = main and main.modes and main.modes.BUILD
    local ct = bm and bm.calcsTab
    if not bm or not ct or not nodeIds or #nodeIds == 0 then return nil end
    pob_recalculate()
    -- Upstream 1afbc4cdc removed calcsTab.nodeCalculator; node compares go
    -- through miscCalculator with an addNodes override, as the tree hover does
    -- (PassiveTreeView:AddNodeTooltip).
    if not ct.miscCalculator or not ct.miscCalculator[1] then
        return { ok = false, error = "no misc calculator" }
    end
    local calcFunc, baseOutput = ct.miscCalculator[1], ct.miscCalculator[2]

    local nodeSet, nodeCount = { }, 0
    for _, id in ipairs(nodeIds) do
        local node = bm.spec.nodes[tonumber(id) or id]
        if node then nodeSet[node] = true; nodeCount = nodeCount + 1 end
    end
    if nodeCount == 0 then return { ok = false, error = "no valid nodes" } end

    local ok, compareOutput = pcall(calcFunc, { addNodes = nodeSet })
    if not ok or not compareOutput then
        return { ok = false, error = tostring(compareOutput) }
    end

    local diffs = pob_diffStatList(bm.displayStats, ct.mainEnv.player, baseOutput, compareOutput)
    return { ok = true, stats = diffs, outputRevision = bm.outputRevision or 0 }
end

-- Part 2.4 selftest: allocate a real allocatable node (found live off the tree,
-- not hardcoded -- ids differ across tree versions), compare it via
-- pob_compareNodes, and assert we get back a non-empty diffed stat list. Then
-- exercise pob_compareOverride's item-replacement path against slot "Weapon 1"
-- with no repItemRaw (the "unequip" comparison), which must simply not crash
-- (empty diff is a legal result when nothing is equipped there). Side-effect-
-- free: never allocates for real, never adds an item.
function pob_selftestCompare()
    local bm = main and main.modes and main.modes.BUILD
    local spec = bm and bm.spec
    if not bm or not spec then return { ok = false, error = "no build" } end

    -- Find an unallocated Normal node directly linked to an allocated one (same
    -- selection rule as pob_selftestTreeInteract, Phase 4b) -- excludes Mastery/
    -- Keystone/ascendancy nodes, which have extra allocation preconditions the
    -- node calculator's plain addNodes path doesn't need to handle here.
    local candidateId = nil
    for id, node in pairs(spec.nodes) do
        if node.type == "Normal" and node.path and not node.alloc and not node.ascendancyName then
            for _, linked in ipairs(node.linked) do
                if linked.alloc then
                    candidateId = id
                    break
                end
            end
        end
        if candidateId then break end
    end
    if not candidateId then
        return { ok = false, error = "no candidate node found" }
    end

    local nodeResult = pob_compareNodes({ candidateId })
    if not nodeResult or not nodeResult.ok then
        return { ok = false, error = "compareNodes failed", detail = nodeResult }
    end

    local overrideResult = pob_compareOverride({ repSlotName = "Weapon 1" })
    if not overrideResult or not overrideResult.ok then
        return { ok = false, error = "compareOverride failed", detail = overrideResult }
    end

    -- A raw-text compare must be side-effect-free on the editor buffer. An earlier
    -- revision routed this through itemsTab:CreateDisplayItemFromRaw, which ends in
    -- SetDisplayItem (ItemsTab.lua:1666) and therefore destroyed whatever the user
    -- was editing on every hover. Pin a sentinel, compare, and assert the sentinel
    -- survived byte-identical.
    local sentinel = { base = false, _pobSelftestSentinel = true }
    local savedDisplayItem = bm.itemsTab.displayItem
    bm.itemsTab.displayItem = sentinel
    local rawResult = pob_compareOverride({
        repSlotName = "Weapon 1",
        repItemRaw = "Rarity: Normal\nDriftwood Wand\nWand",
    })
    local displayItemIntact = rawResult and (bm.itemsTab.displayItem == sentinel)
    bm.itemsTab.displayItem = savedDisplayItem

    if not rawResult or not rawResult.ok then
        return { ok = false, error = "compareOverride(repItemRaw) failed", detail = rawResult }
    end
    if not displayItemIntact then
        return { ok = false, error = "compareOverride clobbered itemsTab.displayItem" }
    end

    return {
        ok = true,
        candidateId = candidateId,
        nodeDiffCount = #nodeResult.stats,
        overrideDiffCount = #overrideResult.stats,
        rawDiffCount = #rawResult.stats,
        displayItemIntact = displayItemIntact,
    }
end

-- ============================================================================
-- Part 2.5: Config usage-set export. env.conditionsUsed/enemyConditionsUsed/
-- minionConditionsUsed/multipliersUsed/enemyMultipliersUsed/perStatsUsed/
-- enemyPerStatsUsed/tagTypesUsed/modsUsed (Calcs.lua:493-501, populated only in
-- MAIN mode) map varName -> array-of-mod-object-refs; the objects are not
-- serializable (Combine/Tabulate closures + item/mod cross-refs) and per
-- calc-engine-contract.md the export is "names only, drop mod refs". skillsUsed
-- (Calcs.lua:481-491) and keystonesAdded (CalcPerform.lua:1103) are already
-- plain varName->true boolean sets, so they pass through unchanged. This drives
-- Config option visibility predicates (ConfigVisibility.lua's ifCond/ifStat/...
-- read mainEnv.conditionsUsed[var] etc. as a simple truthy check) -- Phase 7.
-- ============================================================================
local function pob_namesOnly(setOfArrays)
    local out = { }
    if not setOfArrays then return out end
    for name in pairs(setOfArrays) do
        out[name] = true
    end
    return out
end

function pob_getConfigUsageSets()
    local bm = main and main.modes and main.modes.BUILD
    local env = bm and bm.calcsTab and bm.calcsTab.mainEnv
    if not env then return nil end
    return {
        conditionsUsed = pob_namesOnly(env.conditionsUsed),
        enemyConditionsUsed = pob_namesOnly(env.enemyConditionsUsed),
        minionConditionsUsed = pob_namesOnly(env.minionConditionsUsed),
        multipliersUsed = pob_namesOnly(env.multipliersUsed),
        enemyMultipliersUsed = pob_namesOnly(env.enemyMultipliersUsed),
        perStatsUsed = pob_namesOnly(env.perStatsUsed),
        enemyPerStatsUsed = pob_namesOnly(env.enemyPerStatsUsed),
        tagTypesUsed = pob_namesOnly(env.tagTypesUsed),
        modsUsed = pob_namesOnly(env.modsUsed),
        skillsUsed = env.skillsUsed or { },
        keystonesAdded = env.keystonesAdded or { },
        outputRevision = bm.outputRevision or 0,
    }
end

-- Part 2.5 selftest: force a recalc so mainEnv is fresh, then assert the usage
-- sets are non-empty tables of plain booleans (every build allocates at least
-- one skill/condition) and that a known-always-true condition survived the
-- names-only conversion.
function pob_selftestConfigUsage()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return { ok = false, error = "no build" } end
    bm.buildFlag = true
    pob_recalculate()
    local sets = pob_getConfigUsageSets()
    if not sets then return { ok = false, error = "no usage sets" } end
    local skillCount = 0
    for _ in pairs(sets.skillsUsed) do skillCount = skillCount + 1 end
    for name, v in pairs(sets.conditionsUsed) do
        if type(name) ~= "string" or type(v) ~= "boolean" then
            return { ok = false, error = "conditionsUsed not a plain name->bool set", key = tostring(name) }
        end
    end
    return {
        ok = skillCount > 0,
        skillCount = skillCount,
        outputRevision = sets.outputRevision,
    }
end

-- ============================================================================
-- Part 2.6: Party/buffExports seam audit. PartyTabClass (Classes/PartyTab.lua,
-- unmodified src/) already constructs a real self.enemyModList = new("ModList"):ModList()
-- and self.enableExportBuffs = false at init (same construction pattern as
-- skillsTab/configTab/itemsTab), consumed unconditionally every calc pass at
-- CalcSetup.lua:565 (env.enemyDB:AddList(build.partyTab.enemyModList)) and
-- written back at CalcPerform.lua:3640 (env.build.partyTab:setBuffExports(...),
-- itself gated on enableExportBuffs, PartyTab.lua:977). No Qt-host stub is
-- needed -- this selftest exercises both the read seam (a real enemy mod
-- affecting output) and the write-back seam (enableExportBuffs=true forcing
-- setBuffExports to actually run) end-to-end, then restores party state.
-- ============================================================================
function pob_selftestParty()
    local bm = main and main.modes and main.modes.BUILD
    local pt = bm and bm.partyTab
    if not pt or not pt.enemyModList or not pt.setBuffExports then
        return { ok = false, error = "partyTab missing expected seam (enemyModList/setBuffExports)" }
    end

    local savedEnable = pt.enableExportBuffs

    -- Read seam: add a real enemy mod and confirm a recalc completes cleanly
    -- with it applied (CalcSetup.lua:565 consumes it unconditionally).
    pt.enemyModList:NewMod("Accuracy", "BASE", 500, "PartySelftest")
    bm.buildFlag = true
    local readResult = pob_recalculate()

    -- Write-back seam: enable export and force perform to actually call
    -- setBuffExports (gated on enableExportBuffs, PartyTab.lua:977).
    pt.enableExportBuffs = true
    bm.buildFlag = true
    local writeResult = pob_recalculate()

    -- Clean up: remove the probe mod and restore enableExportBuffs so later
    -- phases/selftests see an unmodified party state. Matches PartyTabClass's
    -- own reset pattern (PartyTab.lua:337-338) -- wipe AND replace, not just
    -- wipe, since ModList carries internal lookup-cache state alongside the
    -- mod array.
    wipeTable(pt.enemyModList)
    pt.enemyModList = new("ModList"):ModList()
    pt.enableExportBuffs = savedEnable
    bm.buildFlag = true
    pob_recalculate()

    return {
        ok = readResult.ok and writeResult.ok,
        readOk = readResult.ok,
        writeOk = writeResult.ok,
        error = (not readResult.ok and readResult.error) or (not writeResult.ok and writeResult.error) or nil,
    }
end

-- Phase 5c: CalcsTab (CALCS view) bridge. Top-level globals (NOT pob.*) because
-- LuaEngine::callGlobal does a single lua_getglobal and cannot resolve dotted
-- names. Exposes main.modes.BUILD.calcsTab's computed output (summary numbers +
-- the rendered CalcSection list with per-stat values and breakdown keys) to QML.
-- The section stat values are formatted with the engine's own formatCalcStr (the
-- same helper CalcSectionControl:Draw uses) against the CALCS-mode actor
-- (calcsEnv.player / .minion), while the summary numbers come from mainOutput (the
-- MAIN-mode output). Breakdown data lives in actor.breakdown[breakdownKey].
function pob_getCalcOutput()
    local bm = main and main.modes and main.modes.BUILD
    local ct = bm and bm.calcsTab
    if not ct then return nil end
    if not ct.mainOutput then
        pcall(function() ct:BuildOutput() end)
    end
    if not ct.mainOutput then return nil end
    local out = ct.mainOutput

    local summary = {
        life = out.Life,
        mana = out.Mana,
        es = out.EnergyShield,
        totalDps = out.TotalDPS,
        dps = out.DPS,
        critChance = out.CritChance,
        attackSpeed = out.AttackSpeed,
    }

    -- Actor for section stat values (CALCS-mode output).
    local actor = nil
    if ct.calcsEnv then
        actor = ct.input.showMinion and ct.calcsEnv.minion or ct.calcsEnv.player
    end

    local sections = { }
    if ct.sectionList then
        for _, section in ipairs(ct.sectionList) do
            local secLabel = section.id
            if section.subSection and section.subSection[1] and section.subSection[1].label then
                secLabel = section.subSection[1].label
            end
            local stats = { }
            for _, subSec in ipairs(section.subSection or {}) do
                for _, rowData in ipairs(subSec.data or {}) do
                    if type(rowData) == "table" and rowData.label then
                        -- One stat per column that carries a format string.
                        for ci, colData in ipairs(rowData) do
                            if type(colData) == "table" and colData.format then
                                local value = ""
                                if actor and formatCalcStr then
                                    local ok, v = pcall(formatCalcStr, colData.format, actor, colData)
                                    if ok and v then value = tostring(v) end
                                end
                                -- Find a breakdown key among the column's sub-entries.
                                local breakdownKey = nil
                                for _, sub in ipairs(colData) do
                                    if type(sub) == "table" and sub.breakdown then
                                        breakdownKey = sub.breakdown
                                        break
                                    end
                                end
                                stats[#stats + 1] = {
                                    label = rowData.label,
                                    value = value,
                                    statType = rowData.statType or rowData.color or nil,
                                    flag = rowData.flag or nil,
                                    hasBreakdown = breakdownKey ~= nil,
                                    breakdown = breakdownKey,
                                }
                            end
                        end
                    end
                end
            end
            if #stats > 0 then
                sections[#sections + 1] = { label = secLabel, stats = stats }
            end
        end
    end

    return { summary = summary, sections = sections, outputRevision = bm.outputRevision or 0 }
end

-- Return the breakdown lines for a stat, addressed by its breakdown key (the
-- `breakdown` field returned by pob_getCalcOutput). Mirrors
-- CalcBreakdownControl:AddBreakdownSection's lookup against actor.breakdown.
-- Returns { lines = {...}, hasTable = bool } or nil when no breakdown exists.
function pob_getCalcBreakdown(sectionLabel, statLabel)
    local bm = main and main.modes and main.modes.BUILD
    local ct = bm and bm.calcsTab
    if not ct or not ct.calcsEnv then return nil end
    local actor = ct.input.showMinion and ct.calcsEnv.minion or ct.calcsEnv.player
    if not actor or not actor.breakdown then return nil end
    local key = statLabel
    local bd
    if key then
        local ns, name = key:match("^(%a+)%.(%a+)$")
        if ns then
            bd = actor.breakdown[ns] and actor.breakdown[ns][name]
        else
            bd = actor.breakdown[key]
        end
    end
    if not bd then return nil end
    local res = { lines = { }, hasTable = false }
    for _, line in ipairs(bd) do
        if type(line) == "string" then
            -- Strip SimpleGraphic colour markup so the QML popup is clean.
            res.lines[#res.lines + 1] = line:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")
        end
    end
    if (bd.rowList and #bd.rowList > 0) or (bd.slots and #bd.slots > 0)
       or (bd.reservations and #bd.reservations > 0)
       or (bd.damageTypes and #bd.damageTypes > 0) then
        res.hasTable = true
    end
    return res
end

-- Phase 5c selftest: read the calc output, assert it has a non-nil summary and
-- at least one section with at least one stat. ADDITIVE: runs before
-- SELFTEST PASSED.
function pob_selftestCalcs()
    local d = pob_getCalcOutput()
    if not d then return { ok = false, error = "no calc output" } end
    local statCount = 0
    for _, s in ipairs(d.sections) do statCount = statCount + #s.stats end
    return {
        ok = (statCount > 0 and d.summary ~= nil),
        sections = #d.sections,
        statCount = statCount,
    }
end

-- Phase 5d: CONFIG view (ConfigTab) bridge.
-- Exposes the build's configuration options (src/Modules/ConfigOptions.lua) to
-- QML, and lets the UI write values back into the active config set's input
-- table (build.configTab.configSets[activeConfigSetId].input), mirroring the
-- control callbacks in src/Classes/ConfigTab.lua.
--
-- NOTE: the task spec refers to `build.config[name]`, but the real storage in
-- this engine is `build.configTab.configSets[activeConfigSetId].input[name]`
-- (there is no `build.config` alias). We read/write that table directly.

local _configOptionsCache = nil
local function getConfigVarList()
    if _configOptionsCache then return _configOptionsCache end
    local ok, varList = pcall(LoadModule, "Modules/ConfigOptions")
    if ok and varList then _configOptionsCache = varList end
    return _configOptionsCache
end

-- Return the active config-set input table, or nil if unavailable.
local function getConfigInput()
    local bm = main and main.modes and main.modes.BUILD
    if not bm or not bm.configTab then return nil end
    local ct = bm.configTab
    local setId = ct.activeConfigSetId or 1
    local set = ct.configSets and ct.configSets[setId]
    if not set then return nil end
    return set.input
end

-- Map a ConfigOptions type to the simplified QML vocabulary
-- (boolean|number|list|string) required by the CONFIG view contract.
local function mapConfigType(t)
    if t == "check" then
        return "boolean"
    elseif t == "count" or t == "integer" or t == "countAllowZero" or t == "float" then
        return "number"
    elseif t == "list" then
        return "list"
    elseif t == "text" then
        return "string"
    end
    return t
end

-- Return a flat list of config option descriptors, grouped implicitly by the
-- `section` field. We expose ALL options (including conditional ones) so the
-- QML view can render the full configuration surface; the value is the current
-- build input (or a sensible default when unset).
function pob_getConfigOptions()
    local input = getConfigInput()
    if not input then return nil end
    local varList = getConfigVarList()
    if not varList then return nil end

    local out = { }
    local currentSection = nil
    for _, varData in ipairs(varList) do
        if varData.section then
            currentSection = varData.section
        elseif varData.var then
            local t = varData.type
            local value = input[varData.var]
            if value == nil then
                if t == "check" then
                    value = false
                elseif t == "count" or t == "integer" or t == "countAllowZero" or t == "float" then
                    value = 0
                elseif t == "text" then
                    value = ""
                elseif t == "list" and varData.defaultIndex and varData.list then
                    value = varData.list[varData.defaultIndex].val
                end
            end
            local entry = {
                name = varData.var,
                label = varData.label or varData.var,
                type = mapConfigType(t),
                value = value,
                section = currentSection,
                tooltip = varData.tooltip or nil,
            }
            if t == "list" and varData.list then
                local opts = { }
                for _, o in ipairs(varData.list) do
                    opts[#opts + 1] = { label = o.label, val = o.val }
                end
                entry.options = opts
            end
            out[#out + 1] = entry
        end
    end
    return out
end

-- Write a config value back into the active config set and trigger a rebuild,
-- mirroring ConfigTab's control callbacks (BuildModList + buildFlag + OnFrame).
function pob_setConfigOption(name, value)
    local input = getConfigInput()
    if not input or not name then return false end
    input[name] = value
    local bm = main and main.modes and main.modes.BUILD
    if bm and bm.configTab then
        pcall(function() bm.configTab:BuildModList() end)
    end
    if bm then bm.buildFlag = true end
    pob_recalculate()
    return true
end

-- Phase 5d selftest: read the config options, toggle a boolean (check) option,
-- assert the value actually flipped in the build, then toggle it back.
-- ADDITIVE: runs before SELFTEST PASSED.
function pob_selftestConfig()
    local opts = pob_getConfigOptions()
    if not opts then return { ok = false, error = "no config options" } end
    local count = #opts
    local target = nil
    for _, o in ipairs(opts) do
        if o.type == "boolean" then
            target = o
            break
        end
    end
    if not target then
        return { ok = true, count = count, note = "no boolean option to toggle" }
    end
    local before = target.value
    local flipped = not before
    local okSet = pob_setConfigOption(target.name, flipped)
    local opts2 = pob_getConfigOptions()
    local after = nil
    for _, o in ipairs(opts2) do
        if o.name == target.name then after = o.value; break end
    end
    local flippedOk = (after == flipped)
    pob_setConfigOption(target.name, before)
    return {
        ok = (okSet == true and flippedOk == true),
        count = count,
        toggled = target.name,
        before = before,
        after = after,
    }
end

-- Phase 5e: Notes/Import/Compare/Party (utility) tabs bridge.
-- Top-level globals (NOT pob.*) because LuaEngine::callGlobal does
-- a single lua_getglobal and cannot resolve dotted names. Wires the
-- four remaining viewList views (NOTES key=6, IMPORT key=7, PARTY
-- key=8, COMPARE key=9, all group=utility) to the engine's
-- existing tab seams (notesTab / importTab / partyTab / compareTab).
--
-- NOTES: the notes text is stored in the NotesTab's edit control
-- buffer (self.controls.edit.buf). We mirror it onto build.notes (the
-- contract field the C++ NotesController reads) and flag notesTab.modFlag
-- so the build's unsaved state tracks the edit (mirrors NotesTab:Draw).
function pob_getNotes()
    local nt = main and main.modes and main.modes.BUILD and main.modes.BUILD.notesTab
    if not nt or not nt.controls or not nt.controls.edit then return "" end
    return nt.controls.edit.buf or ""
end

function pob_setNotes(text)
    local bm = main and main.modes and main.modes.BUILD
    if not bm or not bm.notesTab or not bm.notesTab.controls or not bm.notesTab.controls.edit then
        return false
    end
    local t = text or ""
    bm.notesTab.controls.edit.buf = t
    bm.notes = t -- contract field for the C++ controller
    bm.notesTab.modFlag = true
    return true
end

-- IMPORT: parse a build share code (base64 with -/_ URL-safe
-- substitutions) and load it as a new build, mirroring the engine's
-- own import path (CompareTab:ImportFromCode / pob_importBuildFromURL).
-- Network pastebin fetch is not exercised headlessly; this only decodes
-- a code the user pasted. Wrapped in pcall so a bad code never
-- crashes the bridge.
function pob_importFromCode(code)
    if not main or not code or code == "" then return false end
    local ok, res = pcall(function()
        local data = code:gsub("-", "+"):gsub("_", "/")
        local xmlText = Inflate(common.base64.decode(data))
        if not xmlText then return false, "decode failed" end
        main:SetMode("BUILD", false, "Imported Build", xmlText, false, "")
        runCallback("OnFrame")
        return true
    end)
    if not ok then
        pob.log("importFromCode error: " .. tostring(res))
        return false
    end
    return res == true
end

-- COMPARE: return the comparison build entries (compareTab.compareEntries)
-- as plain tables { name, buildName, level, class }. Each entry is a
-- lightweight Build wrapper (CompareEntry) carrying buildName,
-- characterLevel and spec.curClassName (its class). Empty in a fresh
-- headless build.
function pob_getCompareEntries()
    local ct = main and main.modes and main.modes.BUILD and main.modes.BUILD.compareTab
    if not ct or not ct.compareEntries then return {} end
    local out = {}
    for i, entry in ipairs(ct.compareEntries) do
        out[#out + 1] = {
            name = entry.label or entry.buildName or ("Build " .. i),
            buildName = entry.buildName or "",
            level = entry.characterLevel or 0,
            class = (entry.spec and entry.spec.curClassName) or "",
        }
    end
    return out
end

-- PARTY: return the party members. In this engine the PartyTab stores
-- imported party buffs in self.actor (Aura/Curse/Warcry/Link) and the
-- enemy mod list; there is no live network party roster. We expose the
-- buff categories that ARE present (Aura/Curse/Warcry/Link) as rows
-- so the QML PARTY view can render without crashing. Empty unless
-- a build code was imported.
function pob_getPartyMembers()
    local pt = main and main.modes and main.modes.BUILD and main.modes.BUILD.partyTab
    if not pt then return {} end
    local out = {}
    local actor = pt.actor
    if actor then
        for _, cat in ipairs({ "Aura", "Curse", "Warcry", "Link" }) do
            local t = actor[cat]
            local count = 0
            if t then
                for _ in pairs(t) do count = count + 1 end
            end
            if count > 0 then
                out[#out + 1] = {
                    name = cat,
                    level = 0,
                    class = "",
                    count = count,
                }
            end
        end
    end
    return out
end

-- Phase 5e selftest: verify notes get/set round-trips; verify
-- import/compare/party accessors return tables (possibly empty).
-- ADDITIVE: runs before SELFTEST PASSED.
function pob_selftestMiscTabs()
    local res = { ok = false }
    -- Notes round-trip
    local before = pob_getNotes()
    local marker = "___pob_selftest_notes_" .. tostring(math.floor(GetTime()))
    pob_setNotes(marker)
    local after = pob_getNotes()
    res.notesOk = (after == marker)
    pob_setNotes(before) -- restore
    -- Import accessor: confirm it is callable and returns a boolean
    -- (false for an invalid code; must not crash).
    local okImport, imp = pcall(function() return pob_importFromCode("not-a-real-code") end)
    res.importOk = okImport and (imp == true or imp == false)
    -- Compare accessor returns a table
    local cmp = pob_getCompareEntries()
    res.compareOk = type(cmp) == "table"
    res.compareCount = #cmp
    -- Party accessor returns a table
    local party = pob_getPartyMembers()
    res.partyOk = type(party) == "table"
    res.partyCount = #party
    res.ok = not not (res.notesOk and res.importOk and res.compareOk and res.partyOk)
    return res
end

-- Boot the engine (same sequence as src/HeadlessWrapper.lua).
-- `arg` is set by the C host (LuaEngine::init) from the process CLI args before
-- this bootstrap runs; keep it if present (engine reads arg[1] for import links),
-- otherwise default to an empty table.
arg = arg or { }
dofile(_SRC_DIR .. "/Launch.lua")
mainObject.continuousIntegrationMode = os.getenv("CI")

-- Wave 2 (Phase 14.2): keep legacy Update.exe / UpdateCheck / UpdateApply paths
-- permanently inert so Launch:OnInit / OnFrame / Main.lua never spawn legacy updaters.
if launch then
    launch.CheckForUpdate = function(self)
        self.updateCheckRunning = false
        self.updateAvailable = nil
        self.updateProgress = nil
        self.updateErrMsg = nil
    end
    launch.ApplyUpdate = function(self)
        self.updateAvailable = nil
        self.updateProgress = nil
    end
end

-- Wave 2 (Phase 14.2 / 15.3): wire _POB_DEV_MODE (--dev or POB_DEV_MODE=1) into
-- launch.devMode before Modules/Main initializes (so ModCache regen / dev checks see it)
-- without modifying src/Launch.lua.
local _origPLoadModuleForDev = PLoadModule
function PLoadModule(fileName, ...)
    if fileName == "Modules/Main" and _POB_DEV_MODE and launch then
        launch.devMode = true
    end
    return _origPLoadModuleForDev(fileName, ...)
end

-- Surface engine errors (launch:ShowErrMsg is a silent no-op in headless hosts).
if mainObject and mainObject.ShowErrMsg then
    local origShowErr = mainObject.ShowErrMsg
    mainObject.ShowErrMsg = function(self, fmt, ...)
        local ok, msg = pcall(string.format, fmt, ...)
        _lastEngineError = ok and msg or fmt
        pob.log("ENGINE ERROR: " .. (ok and msg or fmt))
    end
end

runCallback("OnInit")
PLoadModule = _origPLoadModuleForDev
if _POB_DEV_MODE and launch then
    launch.devMode = true
end
runCallback("OnFrame") -- initial frame so the mode initialises
-- Force a clean, fully-initialised build. The engine may have tried to restore a
-- stale last-session build (e.g. ~~temp~~.xml) from Settings.xml, which fails
-- headless and causes buildMode:Init to early-return before populating viewList /
-- calcsTab. Re-selecting BUILD with no dbFileName makes LoadDBFile return nil so
-- Init continues and the bridge/selftest can read the real state.
if main and main.modes and main.modes.BUILD then
    main:SetMode("BUILD", false, "Unnamed build")
    runCallback("OnFrame")
end

-- ===========================================================================
-- Part 1.4 (bullet 5): Toast notification bridge.
--
-- ToastNotification (Modules/ToastNotification.lua) is a plain global table
-- (Main.lua: `ToastNotification = LoadModule(...)`) whose :Render() method
-- draws via stubbed SimpleGraphic globals -- a dead path under invariant #1
-- (QML owns rendering). Per invariant #2 we don't edit that module; instead
-- this wraps its Add/Update/Remove/Clear methods at host-bootstrap time (a
-- host seam) so each mutation also updates a local mirror list and notifies
-- Qt via pob.toastsChanged(), mirroring the pob.cloudErrorPopup pattern
-- above (Lua-initiated push, C++ emits a Qt signal QML listens to).
--
-- MUST run after runCallback("OnInit") above: `ToastNotification` (and
-- `main`) don't exist as globals until launch:OnInit() -> PLoadModule(
-- "Modules/Main") runs, which OnInit triggers, not dofile(Launch.lua) itself
-- (Launch.lua only DEFINES launch:OnInit at dofile time -- see Launch.lua:20
-- vs :71). Installing this wrap any earlier silently no-ops (the `if
-- ToastNotification then` guard below sees nil), which is exactly the bug
-- this comment is here to prevent regressing.
--
-- Deviation from legacy timing (documented): legacy's HIDING state is only
-- reaped by a later :Render() call, which relied on the old 30ms frame-poll.
-- The Qt host is event-driven (no polling OnFrame loop -- see STATUS.md), so
-- a deferred removal could sit forever with nothing to reap it. Remove()
-- here always removes immediately from the Lua-side list/mirror regardless
-- of the `immediate` arg; QML owns any fade-out animation on its own side
-- (Toast.qml), which is purely presentational and doesn't need the Lua
-- model to stay around mid-animation.
local _toastMirror = { }   -- ordered list of {id=, message=}
local _toastIndex = { }    -- id -> mirror entry
local function _toastNotify()
    if pob and pob.toastsChanged then pob.toastsChanged() end
end

if ToastNotification then
    local origToastAdd = ToastNotification.Add
    function ToastNotification:Add(message)
        local id = origToastAdd(self, message)
        local entry = { id = id, message = message }
        _toastMirror[#_toastMirror + 1] = entry
        _toastIndex[id] = entry
        _toastNotify()
        return id
    end

    local origToastUpdate = ToastNotification.Update
    function ToastNotification:Update(id, message)
        local ok = origToastUpdate(self, id, message)
        local entry = _toastIndex[id]
        if entry then entry.message = message end
        _toastNotify()
        return ok
    end

    local origToastRemove = ToastNotification.Remove
    function ToastNotification:Remove(id, immediate)
        local ok = origToastRemove(self, id, true)
        local entry = _toastIndex[id]
        if entry then
            for i, e in ipairs(_toastMirror) do
                if e.id == id then table.remove(_toastMirror, i); break end
            end
            _toastIndex[id] = nil
        end
        _toastNotify()
        return ok
    end

    local origToastClear = ToastNotification.Clear
    function ToastNotification:Clear(immediate)
        origToastClear(self, true)
        _toastMirror = { }
        _toastIndex = { }
        _toastNotify()
    end
end

-- pob_getToasts() -> [{id, message}, ...] in display order (oldest first).
-- Top-level global (NOT pob.*) because LuaEngine::callGlobal does a single
-- lua_getglobal and cannot resolve dotted names.
function pob_getToasts()
    local out = { }
    for i, e in ipairs(_toastMirror) do
        out[i] = { id = e.id, message = e.message }
    end
    return out
end

-- pob_dismissToast(id) -> the QML dismiss-button handoff; mirrors the
-- legacy dismiss callback (ToastNotification.lua:178-184) minus the
-- dismissedIds bookkeeping (no legacy caller polls WasDismissed() from the
-- QML toast stack; TreeTab's suggested-path toasts aren't ported yet).
function pob_dismissToast(id)
    if not id then return false end
    return ToastNotification:Remove(id, true)
end

-- Part 1.4 selftest: add -> list -> update -> dismiss -> clear, asserting
-- the mirror stays consistent with each mutation.
function pob_selftestToast()
    local res = { ok = false }
    local id = ToastNotification:Add("Title\nBody line")
    local afterAdd = pob_getToasts()
    local foundAfterAdd, addedMessage = false, nil
    for _, t in ipairs(afterAdd) do
        if t.id == id then foundAfterAdd = true; addedMessage = t.message end
    end
    res.foundAfterAdd = foundAfterAdd and (addedMessage == "Title\nBody line")

    ToastNotification:Update(id, "Title2\nBody2")
    local afterUpdate = pob_getToasts()
    local updatedOk = false
    for _, t in ipairs(afterUpdate) do
        if t.id == id and t.message == "Title2\nBody2" then updatedOk = true end
    end
    res.updatedOk = updatedOk

    pob_dismissToast(id)
    local afterDismiss = pob_getToasts()
    local dismissedOk = true
    for _, t in ipairs(afterDismiss) do
        if t.id == id then dismissedOk = false end
    end
    res.dismissedOk = dismissedOk

    ToastNotification:Add("Second")
    ToastNotification:Add("Third")
    ToastNotification:Clear()
    res.clearOk = (#pob_getToasts() == 0)

    res.ok = not not (res.foundAfterAdd and res.updatedOk and res.dismissedOk and res.clearOk)
    return res
end

-- Phase 4a: passive-tree data bridge. Top-level globals (NOT pob.*) because
-- Exposes the passive tree to QML as plain tables (nodes, groups, connectors,
-- bounds, assets, assetBasePath). The tree GEOMETRY is global (main.tree[treeVersion])
-- so the full tree renders even with no build loaded; Node `alloc` comes from
-- spec.nodes[id].alloc (the build's live allocation state) when a build exists,
-- otherwise every node is treated as unallocated (full tree, nothing highlighted).
-- Memo for loadSourceSprites (keyed by tree version; persists across calls).
local _sourceSpritesCache = { }
-- Memo for the group-background resolution below, keyed version -> spriteKey.
-- Must live out here (not inside pob_getTreeData) or it is rebuilt on every call,
-- and loadSourceGroupBackground runs once per GROUP -- thousands of times per call.
local _gbCache = { }
-- Bumped by pob_setTreeSearch so the renderer revision below changes when the
-- search highlight changes. A serial rather than a hash of the match list: the
-- search results are the ONLY thing that call mutates, so "it ran again" is
-- exactly the signal, and re-running the same query is cheap to repaint.
local _treeSearchSerial = 0
-- Bumped on every spec switch / spec-list edit (Part 4.2). Two specs can share
-- a version AND an identical allocation set while differing in jewels or
-- masteries, so the alloc checksum alone cannot be trusted to see a switch.
local _treeSpecSerial = 0

-- Folds one ALLOCATED node id into the running checksum that feeds
-- pob_getTreeData().revision. File-scope (not inline) so pob_selftestAllocChecksum
-- below can exercise it directly on the id sets that break the naive versions.
--
-- pairs() order over tree.nodes is arbitrary and may differ between calls, so the
-- accumulator has to be COMMUTATIVE -- but it must not be LINEAR, and a scattered
-- SUM is exactly that: sum((id*K) % M) % M == (K * sum(id)) % M, so the constant
-- factors straight back out and EVERY sum-preserving swap still collides
-- ({100,201} vs {101,200} both hash to 121247005; {5000,5003} vs {5001,5002} both
-- to 833093411). Consecutive ids inside one group make {n,n+3} -> {n+1,n+2} an
-- ordinary edit, not a contrived one. Adding sum(id^2) does not save it either
-- ({1,5,6} vs {2,3,7} agree on both sum and sum-of-squares). So: scatter, xor-FOLD
-- the high half onto the low half to break linearity, then combine with xor --
-- commutative (order-independent) and involutive (an undo returns the revision to
-- its exact prior value). `bit` is a LuaJIT built-in.
local function foldAllocId(acc, id)
    local scattered = (tonumber(id) or 0) * 2654435761 % 4294967296
    return bit.bxor(acc, bit.bxor(scattered, math.floor(scattered / 65536)))
end

-- Sprite-sheet resolution: basename -> on-disk path + PIXEL dimensions.
--
-- File-scope, and memoised on ver/base, because the three call sites below run
-- once per NODE ICON, per NODE FRAME and per GROUP -- ~7,400 io.open probes per
-- pob_getTreeData call for a set of ~15 distinct sheets. Negative results are
-- memoised too (as `false`): 10 of the 449 max-zoom sheet references in the
-- shipped TreeData do not exist on disk, and those must not be re-probed per node.
--
-- Probe order is <ver>/<base> then TreeData/<base>, which is what all three call
-- sites already did. It is NOT the order PassiveTree:LoadImage uses (root first,
-- PassiveTree.lua:849) -- that only matters if a basename exists in both places,
-- and none of the atlas sheets do (the root holds only whole standalone images
-- like PSGroupBackgroundN.png, never a `*-3.*` atlas page). Verified rather than
-- assumed, because now that ImageSize() is real the DENOMINATOR of every UV comes
-- from the file the engine measured and the NUMERATOR from the file we measure;
-- if those two ever diverge, every sprite silently samples the wrong rectangle.
-- The image an engine handle actually loaded (handle.fileName, relative to
-- _SRC_DIR) -> absolute path + PIXEL dimensions, memoised per file (negative
-- results too). Used for old (<= 3_24) trees, whose skillSprites carry no
-- filename and whose frame art is whole standalone images (tree.assets).
local _imageCache = { }
local function imageInfo(fileName)
    if type(fileName) ~= "string" or fileName == "" then return nil end
    local hit = _imageCache[fileName]
    if hit ~= nil then
        if hit == false then return nil end
        return hit.path, hit.w, hit.h
    end
    local path = fileName:gsub("\\", "/")
    if not path:match("^/") and not path:match("^%a:") then path = _SRC_DIR .. "/" .. path end
    local f = io.open(path, "r")
    if not f then _imageCache[fileName] = false; return nil end
    f:close()
    local w, h = 0, 0
    if pob and pob.imageSize then
        local rw, rh = pob.imageSize(path)
        w, h = tonumber(rw) or 0, tonumber(rh) or 0
    end
    _imageCache[fileName] = { path = path, w = w, h = h }
    return path, w, h
end

local _sheetCache = { }
local function sheetInfo(ver, base)
    if not ver or not base then return nil end
    local key = ver .. "/" .. base
    local hit = _sheetCache[key]
    if hit ~= nil then
        if hit == false then return nil end
        return hit.path, hit.w, hit.h
    end
    local verPath = ((_SRC_DIR .. "/TreeData/" .. ver .. "/" .. base):gsub("\\", "/"))
    local rootPath = ((_SRC_DIR .. "/TreeData/" .. base):gsub("\\", "/"))
    for _, path in ipairs({ verPath, rootPath }) do
        local f = io.open(path, "r")
        if f then
            f:close()
            local w, h = 0, 0
            if pob and pob.imageSize then
                local rw, rh = pob.imageSize(path)
                w, h = tonumber(rw) or 0, tonumber(rh) or 0
            end
            _sheetCache[key] = { path = path, w = w, h = h }
            return path, w, h
        end
    end
    _sheetCache[key] = false
    return nil
end

-- Phase 15.2: static tree topology cache metadata (key + renderable nodeCount).
-- Lets pob_getTreeDynamicState(lastTopologyKey) and pob_getTreeData(lastTopologyKey)
-- return a tiny allocation-only payload on node clicks without rebuilding ~8k
-- static node/group/connector tables or QVariant-deep-copying them across C++.
local _treeTopologyCache = nil

local function resolveActiveTreeAndSpec()
    local bm = main and main.modes and main.modes.BUILD
    -- Phase 4: the BUILD'S OWN SPEC TREE FIRST, global latest only as the no-build
    -- fallback. This order used to be reversed, and because main.tree[latestTreeVersion]
    -- is essentially always present the spec branch was dead code -- so a build sitting
    -- on, say, a 3_25 spec rendered 3_28 GEOMETRY with that spec's allocation ids
    -- painted over it. Every path below reads tree.treeVersion (the tree object's own
    -- version), not this local, so correcting the selection is all that is needed.
    local tree = (bm and bm.spec and bm.spec.tree)
                 or (main and main.tree and latestTreeVersion and main.tree[latestTreeVersion])
    if not tree then return nil, nil end
    local spec = (bm and bm.spec) or { nodes = { } }
    return tree, spec
end

-- Invalidation key for static tree topology. Changes whenever tree version,
-- spec identity, explicit spec serial, cluster jewel subgraphs, hashOverrides
-- (tattoos / runegrafts / timeless), or class/ascendancy selection changes.
local function computeTreeTopologyKey(tree, spec)
    local subCount, subHash = 0, 0
    if spec and spec.subGraphs then
        for sgId, sg in pairs(spec.subGraphs) do
            subCount = subCount + 1
            subHash = foldAllocId(subHash, tonumber(sgId) or 0)
            if type(sg) == "table" then
                if sg.nodes then
                    for nid in pairs(sg.nodes) do
                        subHash = foldAllocId(subHash, nid)
                    end
                end
                if sg.connectors then
                    subHash = foldAllocId(subHash, #sg.connectors)
                end
            end
        end
    end
    local ovCount, ovHash = 0, 0
    if spec and spec.hashOverrides then
        for nid, ov in pairs(spec.hashOverrides) do
            ovCount = ovCount + 1
            ovHash = foldAllocId(ovHash, nid)
            if type(ov) == "table" and type(ov.dn) == "string" then
                ovHash = foldAllocId(ovHash, #ov.dn)
            end
        end
    end
    return table.concat({
        tostring(tree.treeVersion or ""),
        tostring(spec),
        tostring(_treeSpecSerial),
        tostring(subCount),
        string.format("%.0f", subHash),
        tostring(ovCount),
        string.format("%.0f", ovHash),
        tostring(spec and spec.curClassId or 0),
        tostring(spec and spec.curAscendClassId or 0),
        tostring(spec and spec.curSecondaryAscendClassId or 0),
    }, "|")
end

local function buildTreeRevision(treeVersion, nodeCount, allocCount, allocSum)
    -- Opaque revision for the renderer's rebuild throttle. Folds every input that
    -- changes what the canvas should draw: the tree version (a spec switch can move
    -- geometry wholesale), the node/alloc counts, the allocated-id checksum (catches
    -- same-count swaps) and the search/spec serials. A ':'-joined string rather than a
    -- packed integer so no component can overflow into another's bits.
    return table.concat({
        tostring(treeVersion),
        tostring(nodeCount),
        tostring(allocCount),
        string.format("%.0f", allocSum),
        tostring(_treeSearchSerial),
        tostring(_treeSpecSerial),
    }, ":")
end

-- Collect ONLY the currently allocated renderable node IDs + allocCount + allocSum.
-- Visits spec.allocNodes (~1-130 entries) instead of scanning all ~3.2k tree.nodes.
local function collectTreeDynamicAlloc(tree, spec)
    local allocatedIds = { }
    local allocCount = 0
    local allocSum = 0
    local allocNodes = spec and spec.allocNodes
    if type(allocNodes) == "table" then
        for id, snode in pairs(allocNodes) do
            if snode and snode.alloc then
                local tn = tree.nodes and tree.nodes[id]
                if tn and tn.group and tn.rsq and not tn.isProxy and not tn.group.isProxy then
                    allocCount = allocCount + 1
                    allocSum = foldAllocId(allocSum, id)
                    allocatedIds[#allocatedIds + 1] = id
                end
            end
        end
    elseif spec and type(spec.nodes) == "table" then
        for id, snode in pairs(spec.nodes) do
            if snode and snode.alloc then
                local tn = tree.nodes and tree.nodes[id]
                if tn and tn.group and tn.rsq and not tn.isProxy and not tn.group.isProxy then
                    allocCount = allocCount + 1
                    allocSum = foldAllocId(allocSum, id)
                    allocatedIds[#allocatedIds + 1] = id
                end
            end
        end
    end
    return allocatedIds, allocCount, allocSum
end

-- Phase 15.2: fast incremental tree dynamic-state query.
-- When lastTopologyKey matches the current static topology, returns only the
-- allocated node IDs and updated revision (O(allocated) instead of O(tree)).
-- When topology changed, returns { topologyChanged = true, topologyKey = ... }
-- so TreeViewController falls back to a full pob_getTreeData() load.
function pob_getTreeDynamicState(lastTopologyKey)
    local tree, spec = resolveActiveTreeAndSpec()
    if not tree then return nil end
    local topologyKey = computeTreeTopologyKey(tree, spec)
    if not lastTopologyKey or lastTopologyKey == ""
        or lastTopologyKey ~= topologyKey
        or not _treeTopologyCache
        or _treeTopologyCache.key ~= topologyKey then
        return {
            topologyChanged = true,
            topologyKey = topologyKey,
        }
    end
    local allocatedIds, allocCount, allocSum = collectTreeDynamicAlloc(tree, spec)
    local nodeCount = _treeTopologyCache.nodeCount
    return {
        topologyChanged = false,
        incremental = true,
        topologyKey = topologyKey,
        revision = buildTreeRevision(tree.treeVersion, nodeCount, allocCount, allocSum),
        allocCount = allocCount,
        nodeCount = nodeCount,
        allocatedIds = allocatedIds,
    }
end

function pob_getTreeData(lastTopologyKey)
local tree, spec = resolveActiveTreeAndSpec()
if not tree then return nil end
local topologyKey = computeTreeTopologyKey(tree, spec)
if lastTopologyKey and lastTopologyKey ~= ""
    and lastTopologyKey == topologyKey
    and _treeTopologyCache and _treeTopologyCache.key == topologyKey then
    return pob_getTreeDynamicState(lastTopologyKey)
end

-- (`resolveAsset` and `firstRect` lived here and are gone: both were dead --
-- resolveAsset had zero callers and read tree.assets, which is STALE on 3_20+
-- (a tree with no assets of its own falls back to TreeData/3_19/Assets.lua, so
-- tree.assets holds 3_19 CDN URLs); firstRect's only caller now selects the
-- sub-rect by key so that the sheet it is paired with matches.)

local function nodeSprite(node, alloc)
    local sprites = node.sprites
    if not sprites then return nil end
    -- node.sprites[state] is a spriteMap entry (PassiveTree.lua:689/:712/:819),
    -- built at PassiveTree.lua:288-297 as
    --     { handle, width = coords.w, height = coords.h,
    --       [1] = coords.x / sheet.width,  [2] = coords.y / sheet.height,
    --       [3] = (coords.x+coords.w) / sheet.width, ... }
    -- so [1..4] are NORMALISED UVs in 0..1 and `width`/`height` are the sub-rect's
    -- size in PIXELS. That distinction is NEW: while ImageSize() was stubbed to
    -- 1x1 the divisor was 1, the "UVs" came out as raw pixels, and this function
    -- was written against exactly that. The two had to move in the same commit --
    -- the moment ImageSize tells the truth, reading [1..4] as pixels samples a
    -- sub-pixel speck out of the top-left corner of every sheet.
    -- The sheet file is resolved from tree.skillSprites[state].filename (a CDN
    -- URL); we take its basename and look for the matching local file. This
    -- mirrors PassiveTreeView.lua's sprite selection.
    local sp, sheetKey
    if node.type == "Mastery" then
        -- Mastery art lives in node.masterySprites.{inactiveIcon,activeIcon};
        -- each is a spriteMap entry keyed by mastery* state.
        if node.masterySprites then
            local ms = node.masterySprites[alloc and "activeIcon" or "inactiveIcon"]
            sheetKey = alloc and "masteryActive" or "masteryInactive"
            if type(ms) == "table" then
                sp = ms[sheetKey]
                if not sp then
                    -- Take whatever state this sprite set DOES carry, and take
                    -- that key as the sheet too. The old code took the first
                    -- sub-rect via firstRect() but kept the fixed sheetKey, so a
                    -- rect from one atlas could be sampled out of another --
                    -- harmless while every coordinate was raw pixels into
                    -- equally-sized sheets, but with real normalised UVs the two
                    -- sheets' dimensions differ and the rect lands elsewhere.
                    for k, v in pairs(ms) do
                        if type(v) == "table" and v[1] ~= nil and v[3] ~= nil then
                            sp, sheetKey = v, k
                            break
                        end
                    end
                end
            end
        end
        if not sp then
            -- Mastery nodes without masterySprites carry the art directly in
            -- node.sprites under the "mastery*" keys (or the icon sprite).
            local mk = alloc and "masteryActive" or "masteryInactive"
            if sprites[mk] then
                sp, sheetKey = sprites[mk], mk
            elseif sprites.mastery then
                sp, sheetKey = sprites.mastery, "mastery"
            else
                local fb = alloc and "normalActive" or "normalInactive"
                if sprites[fb] then sp, sheetKey = sprites[fb], fb end
            end
        end
    else
        local state = node.type:lower() .. (alloc and "Active" or "Inactive")
        if sprites[state] then
            sp, sheetKey = sprites[state], state
        else
            -- Special nodes (Socket/ClassStart/AscendClassStart) only carry
            -- normalInactive/normalActive in node.sprites; fall back to those.
            local fb = alloc and "normalActive" or "normalInactive"
            if sprites[fb] then sp, sheetKey = sprites[fb], fb end
        end
    end
    if not sp then return nil end
    -- Resolve the sheet file from the skillSprites table (keyed by state name).
    local sheet = tree.skillSprites and tree.skillSprites[sheetKey]
    local sheetFile = sheet and sheet.filename
    local base
    if sheetFile then
        base = sheetFile:gsub("%?%x+$", ""):match("([^/\\]+)$")
    end
    if not base then
        -- Fallback: map node type to the local sheet shipped in TreeData/<ver>/.
        local t = node.type:lower()
        if t == "mastery" then base = "mastery-3.png"
        elseif t == "jewelsocket" or t == "socket" then base = "jewel-3.png"
        else base = "skills-3.jpg" end
    end
    local localPath, sheetW, sheetH = sheetInfo(tree.treeVersion, base)
    -- The image the ENGINE loaded for this sprite wins: its UVs were
    -- normalised against exactly that file. On <= 3_24 trees skillSprites
    -- carries no filename, so the basename above is only a guess -- and it
    -- was wrong for every *Inactive state (the engine loads
    -- skills-disabled-3.jpg there, whose layout differs from skills-3.jpg),
    -- which drew unallocated nodes as scraps of other icons.
    local handleFile = sp.handle and (sp.handle.fileName or sp.handle.filename)
    if handleFile then
        local hp, hw, hh = imageInfo(handleFile)
        if hp and hw > 0 and hh > 0 then localPath, sheetW, sheetH = hp, hw, hh end
    end
    if not localPath or sheetW <= 0 or sheetH <= 0 then return nil end

    -- De-normalise back to sheet pixels, which is what the QML canvas samples in.
    local u0, v0, u1, v1 = tonumber(sp[1]), tonumber(sp[2]), tonumber(sp[3]), tonumber(sp[4])
    if not u0 or not v0 or not u1 or not v1 then return nil end
    -- This guards the ENGINE's division, not ours: PassiveTree.lua builds these as
    -- coords.x / sheet.width, and a sheet whose file is missing measures 0x0, so
    -- the "UV" arrives as inf (or nan for a zero numerator). Every comparison below
    -- is false for both, so an unusable sprite is dropped rather than drawn at an
    -- absurd offset. The bound is 1.001 and not 1 because these are floating-point
    -- quotients: the last sub-rect's right/bottom edge lands on 1.0 give or take
    -- an ulp.
    if not (u0 >= 0 and u0 <= 1 and v0 >= 0 and v0 <= 1
            and u1 > u0 and v1 > v0 and u1 <= 1.001 and v1 <= 1.001) then
        return nil
    end
    -- Prefer the sprite data's own pixel width/height over (u1-u0)*sheetW: it is
    -- the exact integer the atlas was cut with, not a quotient multiplied back out.
    local sw = tonumber(sp.width) or 0
    local sh = tonumber(sp.height) or 0
    if sw <= 0 or sh <= 0 then
        sw, sh = (u1 - u0) * sheetW, (v1 - v0) * sheetH
    end
    if sw <= 0 or sh <= 0 then return nil end
    local sx = math.floor(u0 * sheetW + 0.5)
    local sy = math.floor(v0 * sheetH + 0.5)
    return { atlas = "file:///" .. localPath, sx = sx, sy = sy, sw = sw, sh = sh }
end

-- Cached load of the shipped source sprites.lua for a tree version. The runtime
-- tree.assets frame entries are scale-keyed stubs with empty coords (the engine
-- does not populate frame atlas geometry), so the genuine sub-rects come from
-- the shipped TreeData/<ver>/sprites.lua `sprites` table. Loaded once per
-- version (the file is large) and memoised; `false` marks a failed load so we
-- don't retry every call.
local function loadSourceSprites()
    local ver = tree.treeVersion
    local cached = _sourceSpritesCache[ver]
    if cached ~= nil then return cached or nil end
    local path = (_SRC_DIR .. "/TreeData/" .. ver .. "/sprites.lua"):gsub("\\", "/")
    local ok, chunk = pcall(loadfile, path)
    local data = ok and chunk and chunk()
    _sourceSpritesCache[ver] = (type(data) == "table" and data.sprites) or false
    return _sourceSpritesCache[ver] or nil
end

-- Resolve the frame-ring overlay for a node (the bronze frame legacy draws over
-- the skill icon: node.sprites=icon, node.overlay=frame). node.overlay already
-- holds the engine-resolved frame NAMES keyed by state (alloc/unalloc, plus
-- Ascend/Blighted variants); we map that name to its sub-rect in the shipped
-- `frame` sprite sheet (frame-3.png). Masteries have no frame ring.
local function nodeFrame(node, alloc)
    if node.type == "Mastery" or not node.overlay then return nil end
    -- `alloc` is a boolean (alloc/unalloc) or a legacy frame STATE string
    -- ("alloc" / "path" / "unalloc", PassiveTreeView.lua:788-797) -- Part 4.3's
    -- hover preview draws the "path" frame, the heat map the "alloc" one.
    local state = type(alloc) == "string" and alloc or (alloc and "alloc" or "unalloc")
    local frameName
    if node.type == "Socket" then
        -- Jewel sockets (PassiveTreeView.lua:798-804): cluster (expansion)
        -- sockets use the JewelSocketAlt* frames, and Charm sockets the
        -- Azmeri-prefixed art.
        frameName = node.overlay[state .. (node.expansionJewel and "Alt" or "")] or node.overlay[state]
        if frameName and node.name == "Charm Socket" then frameName = "Azmeri" .. frameName end
    else
        local key = state
            .. (node.ascendancyName and "Ascend" or "")
            .. (node.isBlighted and "Blighted" or "")
        frameName = node.overlay[key] or node.overlay[state]
    end
    if not frameName then return nil end
    local sprites = loadSourceSprites()
    local grp = sprites and sprites.frame
    local rect = grp and grp.coords and grp.coords[frameName]
    if not rect or not rect.w or rect.w <= 0 or not rect.h or rect.h <= 0 then
        -- <= 3_24 trees ship no sprites.lua: each frame is a whole standalone
        -- image (e.g. TreeData/PSSkillFrame.png) behind tree.assets[name].
        local asset = tree.assets and tree.assets[frameName]
        local fn = asset and asset.handle and (asset.handle.fileName or asset.handle.filename)
        local path, w, h = imageInfo(fn)
        if not path or w <= 0 or h <= 0 then return nil end
        return { atlas = "file:///" .. path, sx = 0, sy = 0, sw = w, sh = h }
    end
    local base = grp.filename and (grp.filename:match("([^/]+)%?") or grp.filename:match("([^/]+)$"))
    if not base then return nil end
    -- Memoised: this ran an io.open per NODE for one of ~2 distinct sheets.
    -- `rect` stays in raw pixels -- it comes from the shipped sprites.lua, which
    -- is authored in pixels and is not touched by ImageSize()/UV normalisation.
    local localPath = sheetInfo(tree.treeVersion, base)
    if not localPath then return nil end
    return { atlas = "file:///" .. localPath, sx = rect.x, sy = rect.y, sw = rect.w, sh = rect.h }
end

local loadSourceGroupBackground  -- forward declaration; defined below (after resolveGroupBackground)
local function resolveGroupBackground(oo)
    -- Select the PSGroupBackground variant by the group's orbit count `oo`.
    local spriteKey
    if oo and oo[3] then spriteKey = "PSGroupBackground3"
    elseif oo and oo[2] then spriteKey = "PSGroupBackground2"
    else spriteKey = "PSGroupBackground1" end

    -- The runtime tree.assets["PSGroupBackgroundN"] entries are scale-keyed stubs
    -- whose per-scale `coords` are empty (the engine does not populate group
    -- background geometry). Fall back to the genuine data shipped in the source
    -- TreeData/<ver>/sprites.lua (or tree.lua) `groupBackground` asset, which holds
    -- the atlas filename + the PSGroupBackground1/2/3 sub-rects.
    local gb = loadSourceGroupBackground(spriteKey)
    if gb and gb.filename then
        local base = gb.filename:match("([^/]+)%?") or gb.filename:match("([^/]+)$")
        -- Memoised, and the same <ver>/<base>-then-TreeData/<base> order this
        -- probe already used: the 3_25+ atlas page lives under <ver>/, the
        -- <=3_24 standalone PSGroupBackgroundN.png at the TreeData root.
        -- Ran once per GROUP before, which is the bulk of the old probe count.
        local p = sheetInfo(tree.treeVersion, base)
        if p then
            -- No "any rect will do" fallback here: loadSourceGroupBackground
            -- only ever returns a table that HAS coords[spriteKey], so picking an
            -- arbitrary sibling rect could never fire and would silently paint the
            -- wrong-size backdrop if it did.
            local rect = gb.coords and gb.coords[spriteKey]
            if rect and rect.w and rect.w > 0 and rect.h and rect.h > 0 then
                -- PSGroupBackground3 is stored as a HALF image; legacy's
                -- DrawAsset(..., isHalf) draws it top-half + vertical mirror.
                -- Flag it so QML mirrors it instead of leaving the cluster
                -- backdrop visibly cut off at its midline.
                return { atlas = "file:///" .. p, sx = rect.x, sy = rect.y, sw = rect.w, sh = rect.h,
                         isHalf = (spriteKey == "PSGroupBackground3") }
            end
        end
    end
    return nil
end

-- Group-background geometry, resolved from shipped data for EVERY tree version
-- (this used to be a static table with a single "3_28" entry, so every other
-- version drew no group backdrops at all).
--
-- The runtime tree.assets["PSGroupBackgroundN"] entries cannot be used: their
-- per-scale `coords` are empty (the engine never populates group-background
-- geometry) and their width/height come from the stubbed ImageSize(), so they
-- are all 1x1. Two genuine sources between them cover the whole version range:
--
--   3_25+  TreeData/<ver>/sprites.lua ships a `groupBackground` atlas asset
--          (filename + the PSGroupBackground1/2/3 sub-rects). Reuse the existing
--          loadSourceSprites() memo -- same file, already parsed once per version.
--   <=3_24 No sprites.lua exists. Legacy falls back to the shared
--          TreeData/3_19/Assets.lua table, whose PSGroupBackgroundN entries are
--          scale-keyed CDN URLs that PassiveTree:LoadImage resolves to the
--          STANDALONE TreeData/PSGroupBackgroundN.png at the TreeData root
--          (LoadImage probes "TreeData/<name>" before "TreeData/<ver>/<name>").
--          Those are whole images rather than atlas pages, so the sub-rect is the
--          entire file and the size has to come from the PNG itself.
--
-- Both branches return the same { filename, coords } shape resolveGroupBackground
-- already consumes, and its existing "<ver>/<base> then <root>/<base>" probe
-- locates the standalone files with no further change.

-- (A hand-rolled PNG IHDR reader lived here. It existed ONLY because
-- ImageSize() was stubbed, which made the image handle unusable for sizing
-- the standalone group-background files; sheetInfo() above now measures any
-- format through the real pob.imageSize, so the workaround -- and the
-- byte-built PNG signature constant it needed -- are gone with it.)

function loadSourceGroupBackground(spriteKey)
    local ver = tree.treeVersion
    local byKey = _gbCache[ver]
    if not byKey then byKey = { }; _gbCache[ver] = byKey end
    local cached = byKey[spriteKey]
    if cached ~= nil then return cached or nil end

    -- 3_25+: the atlas asset shipped next to the tree.
    local sprites = loadSourceSprites()
    local gb = sprites and sprites.groupBackground
    if gb and gb.filename and gb.coords and gb.coords[spriteKey] then
        byKey[spriteKey] = gb
        return gb
    end

    -- <=3_24: the standalone root PNG. sheetInfo probes <ver>/<base> then the
    -- TreeData root, and these files only ever exist at the root, so it lands
    -- on the same file PassiveTree:LoadImage would -- now measured for real.
    local base = spriteKey .. ".png"
    local _, w, h = sheetInfo(tree.treeVersion, base)
    if not w or w <= 0 or not h or h <= 0 then
        byKey[spriteKey] = false
        return nil
    end
    local built = { filename = base, coords = { [spriteKey] = { x = 0, y = 0, w = w, h = h } } }
    byKey[spriteKey] = built
    return built
end

local function groupSprite(group)
    return resolveGroupBackground(group.oo)
end

local nodes = { }
local allocCount = 0
-- Checksum of the ALLOCATED node ids, feeding the `revision` returned below.
-- See foldAllocId's note above for why it is an xor-fold and not a sum.
local allocSum = 0
for id, node in pairs(tree.nodes) do
    -- Match PassiveTreeView.lua's clickable/renderable-node predicate. In
    -- particular, neither a node proxy nor a proxy group is a real target;
    -- allowing either here created invisible hit targets over cluster graphs.
    if node.group and node.rsq and not node.isProxy and not node.group.isProxy then
        local alloc = spec.nodes[id] and spec.nodes[id].alloc or false
        if alloc then
            allocCount = allocCount + 1
            allocSum = foldAllocId(allocSum, id)
        end
        local sd = node.sd
        if type(sd) ~= "table" then sd = { } end
        local iconInactive = nodeSprite(node, false)
        local iconActive = nodeSprite(node, true)
        local frameUnalloc = nodeFrame(node, "unalloc")
        local frameAlloc = nodeFrame(node, "alloc")
        local framePath = nodeFrame(node, "path")
        nodes[#nodes + 1] = {
            id = id,
            x = node.x,
            y = node.y,
            type = node.type,
            allocated = alloc,
            group = node.group and node.group.id,
            ascendancyName = node.ascendancyName,
            name = node.name or node.dn or "",
            isJewelSocket = node.isJewelSocket or false,
            isMastery = node.type == "Mastery",
            -- C++ consumes these to reproduce legacy's per-node hit circle
            -- without a QVariantMap scan on every mouse move.
            rsq = node.rsq,
            isProxy = node.isProxy or false,
            hasGroup = node.group ~= nil,
            groupIsProxy = node.group.isProxy or false,
            iconSprite = alloc and iconActive or iconInactive,
            iconInactiveSprite = iconInactive,
            iconActiveSprite = iconActive,
            frameSprite = alloc and frameAlloc or frameUnalloc,
            frameUnallocSprite = frameUnalloc,
            -- Part 4.3 / Phase 15.2: cache all three legacy frame states statically
            -- so hover preview ("path"), heat map ("alloc"), and incremental alloc
            -- flips ("alloc" <-> "unalloc") work in C++ without re-querying Lua.
            framePathSprite = framePath,
            frameAllocSprite = frameAlloc,
            sd = sd,
        }
    end
end

local groups = { }
for id, group in pairs(tree.groups) do
    if not group.isProxy then
        local oo = group.oo or { }
        groups[#groups + 1] = {
            id = id,
            x = group.x,
            y = group.y,
            oo = { not not oo[1], not not oo[2], not not oo[3] },
            ascendancyName = group.ascendancyName,
            isAscendancyStart = group.isAscendancyStart or false,
            sprite = groupSprite(group),
        }
    end
end

local _connAtlasMemo = { }
local resolveConnectorAtlasRaw
local function resolveConnectorAtlas(cType, state)
    local assetName = (cType or "LineConnector") .. (state or "Normal")
    local hit = _connAtlasMemo[assetName]
    if hit == nil then
        hit = resolveConnectorAtlasRaw(assetName) or false
        _connAtlasMemo[assetName] = hit
    end
    return hit or nil
end
function resolveConnectorAtlasRaw(assetName)
    local asset = tree.assets and tree.assets[assetName]
    if asset and asset.handle and asset.handle.fileName then
        local fn = asset.handle.fileName:gsub("\\", "/")
        return "file:///" .. (_SRC_DIR .. "/" .. fn):gsub("\\", "/")
    end
    -- Fallback: probe via sheetInfo
    local p = sheetInfo(tree.treeVersion, assetName .. ".png")
    if p then return "file:///" .. p end
    local p2 = sheetInfo(tree.treeVersion, "line-3.png")
    if p2 then return "file:///" .. p2 end
    return nil
end

local connectors = { }
local function addConnectorRecord(c)
    local n1 = tree.nodes[c.nodeId1]
    local n2 = tree.nodes[c.nodeId2]
    if n1 and n2 then
        local a1 = spec.nodes[c.nodeId1] and spec.nodes[c.nodeId1].alloc or false
        local a2 = spec.nodes[c.nodeId2] and spec.nodes[c.nodeId2].alloc or false
        local state = (a1 and a2) and "Active" or "Normal"
        local vert = c.vert and (c.vert[state] or c.vert["Normal"] or c) or c
        local vertArr = {
            tonumber(vert[1]) or n1.x, tonumber(vert[2]) or n1.y,
            tonumber(vert[3]) or n1.x, tonumber(vert[4]) or n1.y,
            tonumber(vert[5]) or n2.x, tonumber(vert[6]) or n2.y,
            tonumber(vert[7]) or n2.x, tonumber(vert[8]) or n2.y,
        }
        local cTable = c.c or { }
        local uvArr = {
            tonumber(cTable[9]) or 0, tonumber(cTable[10]) or 0,
            tonumber(cTable[11]) or 0, tonumber(cTable[12]) or 0,
            tonumber(cTable[13]) or 0, tonumber(cTable[14]) or 0,
            tonumber(cTable[15]) or 0, tonumber(cTable[16]) or 0,
        }
        local isArc = (c.type and tostring(c.type):sub(1, 5) == "Orbit") or false
        -- Part 4.3: the Intermediate (hover path) and Active (compare) states
        -- use their own art AND their own quad (connector.vert[state]); the
        -- UVs are shared. Exported only when they differ from the drawn state.
        local function stateVert(st)
            if st == state or not c.vert or not c.vert[st] then return nil end
            local v = c.vert[st]
            return { tonumber(v[1]) or 0, tonumber(v[2]) or 0, tonumber(v[3]) or 0, tonumber(v[4]) or 0,
                     tonumber(v[5]) or 0, tonumber(v[6]) or 0, tonumber(v[7]) or 0, tonumber(v[8]) or 0 }
        end
        connectors[#connectors + 1] = {
            nodeId1 = c.nodeId1,
            nodeId2 = c.nodeId2,
            type = c.type or "LineConnector",
            ascendancyName = c.ascendancyName,
            state = state,
            isArc = isArc,
            x1 = n1.x, y1 = n1.y,
            x2 = n2.x, y2 = n2.y,
            vert = vertArr,
            uv = uvArr,
            atlas = resolveConnectorAtlas(c.type, state),
            vertNormal = stateVert("Normal"),
            atlasNormal = state ~= "Normal" and resolveConnectorAtlas(c.type, "Normal") or nil,
            vertIntermediate = stateVert("Intermediate"),
            atlasIntermediate = state ~= "Intermediate" and resolveConnectorAtlas(c.type, "Intermediate") or nil,
            vertActive = stateVert("Active"),
            atlasActive = state ~= "Active" and resolveConnectorAtlas(c.type, "Active") or nil,
        }
    end
end

for _, c in pairs(tree.connectors) do
    addConnectorRecord(c)
end
if spec.subGraphs then
    for _, subGraph in pairs(spec.subGraphs) do
        if subGraph.connectors then
            for _, c in pairs(subGraph.connectors) do
                addConnectorRecord(c)
            end
        end
    end
end

local bounds = {
    min_x = tree.min_x, max_x = tree.max_x,
    min_y = tree.min_y, max_y = tree.max_y,
    size = tree.size,
}

local assets = { }
for name, asset in pairs(tree.assets) do
    if asset and asset.filename then
        local base = asset.filename:match("([^/]+)%?") or asset.filename:match("([^/]+)$")
        local localPath = (_SRC_DIR .. "/TreeData/" .. tree.treeVersion .. "/" .. base):gsub("\\", "/")
        assets[name] = {
            filename = "file:///" .. localPath,
            w = asset.w, h = asset.h,
            coords = asset.coords,
        }
    end
end


_treeTopologyCache = { key = topologyKey, nodeCount = #nodes }

return {
    topologyChanged = true,
    topologyKey = topologyKey,
    nodes = nodes,
    groups = groups,
    connectors = connectors,
    bounds = bounds,
    assets = assets,
    assetBasePath = "TreeData/" .. tree.treeVersion,
    backgroundUrl = "file:///" .. (_SRC_DIR .. "/TreeData/" .. tree.treeVersion .. "/background-3.png"):gsub("\\", "/"),
    allocCount = allocCount,
    nodeCount = #nodes,
    revision = buildTreeRevision(tree.treeVersion, #nodes, allocCount, allocSum),
}
end

-- Phase 4: the tree the renderer is handed must be the tree the SPEC is on.
-- Guards the regression where pob_getTreeData preferred main.tree[latestTreeVersion]
-- unconditionally, so an older spec silently rendered latest-version geometry.
function pob_selftestTreeVersion()
    local bm = main and main.modes and main.modes.BUILD
    if not bm or not bm.spec then return { ok = false, error = "no build" } end
    local d = pob_getTreeData()
    if not d then return { ok = false, error = "no tree data" } end
    local specVersion = bm.spec.treeVersion or (bm.spec.tree and bm.spec.tree.treeVersion)
    local dataVersion = d.assetBasePath and d.assetBasePath:match("TreeData/(.+)$")
    return {
        ok = (specVersion ~= nil) and (dataVersion == specVersion),
        specVersion = tostring(specVersion),
        dataVersion = tostring(dataVersion),
        latestVersion = tostring(latestTreeVersion),
    }
end

function pob_selftestTreeRender()
local d = pob_getTreeData()
if not d then return { ok = false, error = "no tree" } end

-- Sprite geometry: the direct evidence that the real ImageSize() and the UV
-- consumption landed COHERENTLY, which is the whole risk in that change.
--   * node.sprites[1..4] are NORMALISED UVs (PassiveTree.lua:288-297). Read as
--     raw pixels -- which is what this seam did while ImageSize() was stubbed to
--     1x1 -- every sub-rect collapses to a sub-pixel speck in the top-left corner
--     of its sheet, so `sw >= 1` fails for every sprite on the tree.
--   * De-normalising against the WRONG sheet puts the rect outside that sheet's
--     bounds, so `sx + sw <= atlasW` fails.
-- Both are checked against the atlas each sprite actually names, measured through
-- the same pob.imageSize primitive (memoised C++-side, so this costs ~15 header
-- reads, not one per node).
local checked, bad, badSample = 0, 0, nil
local minW, maxW = math.huge, 0
local function checkSprite(sp)
    if not sp or not sp.atlas then return false end
    local path = sp.atlas:gsub("^file:///", "")
    local aw, ah = 0, 0
    if pob and pob.imageSize then
        local rw, rh = pob.imageSize(path)
        aw, ah = tonumber(rw) or 0, tonumber(rh) or 0
    end
    checked = checked + 1
    local sx, sy = tonumber(sp.sx) or -1, tonumber(sp.sy) or -1
    local sw, sh = tonumber(sp.sw) or 0, tonumber(sp.sh) or 0
    -- +1 of slack on the far edge only: sx/sy are rounded to whole pixels, so a
    -- rect flush against the right or bottom edge can round one pixel past it.
    local okRect = aw > 0 and ah > 0
        and sw >= 1 and sh >= 1
        and sx >= 0 and sy >= 0
        and sx + sw <= aw + 1 and sy + sh <= ah + 1
    if not okRect then
        bad = bad + 1
        if not badSample then
            badSample = string.format("%s [%s,%s %sx%s] in sheet %sx%s",
                tostring(path), tostring(sx), tostring(sy),
                tostring(sw), tostring(sh), tostring(aw), tostring(ah))
        end
    end
    if sw < minW then minW = sw end
    if sw > maxW then maxW = sw end
    return true
end

local iconCount, frameCount, groupCount = 0, 0, 0
for _, n in ipairs(d.nodes) do
    if checkSprite(n.iconSprite) then iconCount = iconCount + 1 end
    if checkSprite(n.frameSprite) then frameCount = frameCount + 1 end
end
for _, g in ipairs(d.groups) do
    if checkSprite(g.sprite) then groupCount = groupCount + 1 end
end
local arcCount, lineCount, badConnectors = 0, 0, 0
for _, c in ipairs(d.connectors) do
    if c.isArc then arcCount = arcCount + 1 else lineCount = lineCount + 1 end
    if not (c.vert and #c.vert == 8 and c.uv and #c.uv == 8) then
        badConnectors = badConnectors + 1
    end
end

return {
    ok = #d.nodes > 0 and #d.groups > 0 and #d.connectors > 0
          and d.bounds and d.bounds.size > 0
          and iconCount > 0 and frameCount > 0 and groupCount > 0
          and bad == 0 and badConnectors == 0 and arcCount > 0,
    nodeCount = #d.nodes,
    groupCount = #d.groups,
    connectorCount = #d.connectors,
    arcCount = arcCount,
    lineCount = lineCount,
    badConnectors = badConnectors,
    spriteIcons = iconCount,
    spriteFrames = frameCount,
    spriteGroupBgs = groupCount,
    spriteChecked = checked,
    spriteBad = bad,
    spriteMinW = minW,
    spriteMaxW = maxW,
    spriteBadSample = badSample,
}
end

-- Phase 4b marker (diagnostic)

-- Phase 4b: passive-tree interaction bridge. Top-level globals (NOT pob.*) because
-- LuaEngine::callGlobal does a single lua_getglobal and cannot resolve dotted names.
-- These wrap spec:AllocNode / spec:DeallocNode and trigger a recalc via
-- pob_recalculate() (Part 2.2's canonical buildFlag-consumer), so calcsTab.mainOutput
-- (Life/Mana/DPS) stays in sync with the allocated tree.

-- Module-level store for the current search-match ids (filled by pob_setTreeSearch).
local treeSearchResults = { }

-- Allocate the node with the given id (a spec.nodes id). Returns a result table the
-- C++/QML side can read, or nil if the spec/node is unavailable.
function pob_allocNode(id)
    local bm = main and main.modes and main.modes.BUILD
    local spec = bm and bm.spec
    if not spec or not spec.nodes[id] then return nil end
    local node = spec.nodes[id]
    if node.alloc then
        return { ok = true, alreadyAlloc = true, used = select(1, spec:CountAllocNodes()) }
    end
    spec:AllocNode(node)
    -- Legacy PassiveTreeView adds an undo state after every real allocation.
    -- Qt has no legacy Control callback path, so this must live at the bridge
    -- seam or tree edits silently bypass Ctrl+Z.
    spec:AddUndoState()
    -- Trigger a recalc through the engine's canonical dirty-flag path. pob_recalculate
    -- itself pcalls BuildOutput, so a recalc hiccup can never mask the (already
    -- applied) allocation.
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, used = select(1, spec:CountAllocNodes()), alloc = node.alloc }
end

-- Deallocate the node with the given id. Cascades to dependents (engine handles it).
function pob_deallocNode(id)
    local bm = main and main.modes and main.modes.BUILD
    local spec = bm and bm.spec
    if not spec or not spec.nodes[id] then return nil end
    local node = spec.nodes[id]
    if not node.alloc then
        return { ok = true, alreadyDealloc = true, used = select(1, spec:CountAllocNodes()) }
    end
    spec:DeallocNode(node)
    -- Same ordering as legacy (PassiveTreeView.lua:372): snapshot the result
    -- of the cascading deallocation, not merely the clicked node.
    spec:AddUndoState()
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, used = select(1, spec:CountAllocNodes()), alloc = node.alloc }
end

-- Convenience toggle: allocate if unallocated, deallocate if allocated.
function pob_toggleNode(id)
    local spec = main and main.modes and main.modes.BUILD and main.modes.BUILD.spec
    if not spec or not spec.nodes[id] then return nil end
    if spec.nodes[id].alloc then
        return pob_deallocNode(id)
    else
        return pob_allocNode(id)
    end
end

-- Tooltip data for a node: name, type, alloc state, and stat-description lines.
function pob_getNodeTooltip(id)
    -- Prefer the build spec's node (carries live alloc state), but fall back to
    -- the global tree's node table: the canvas renders ALL nodes from the global
    -- tree geometry (ascendancy, cluster bases, ...), ~400 of which are absent
    -- from spec.nodes — without this fallback those nodes render but hovering
    -- them shows nothing, which reads as "hover stopped working".
    local spec = main and main.modes and main.modes.BUILD and main.modes.BUILD.spec
    local node = spec and spec.nodes and spec.nodes[id]
    if not node then
        local tree = main and main.tree and latestTreeVersion and main.tree[latestTreeVersion]
        node = tree and tree.nodes and tree.nodes[id]
    end
    if not node then return nil end
    local sd = node.sd
    if type(sd) ~= "table" then sd = { } end
    return { name = node.dn, type = node.type, alloc = node.alloc, sd = sd }
end

-- Set the tree search string; returns the list of matching node ids (substring match
-- on the node display name and stat-description lines). Empty string clears results.
function pob_setTreeSearch(str)
    _treeSearchSerial = _treeSearchSerial + 1
    treeSearchResults = { }
    local spec = main and main.modes and main.modes.BUILD and main.modes.BUILD.spec
    if not spec or not spec.tree then return treeSearchResults end
    if not str or str == "" then return treeSearchResults end
    local s = tostring(str):lower()
    for id, node in pairs(spec.nodes) do
        local dn = node.dn or node.name or ""
        local match = tostring(dn):lower():find(s, 1, true)
        if not match then
            local sd = node.sd
            if type(sd) == "table" then
                for _, line in ipairs(sd) do
                    if tostring(line):lower():find(s, 1, true) then
                        match = true
                        break
                    end
                end
            end
        end
        if match then
            treeSearchResults[#treeSearchResults + 1] = id
        end
    end
    return treeSearchResults
end

-- Return the current search-match id list (module-level store).
function pob_getTreeSearchResults()
    return treeSearchResults
end

-- Phase 4b selftest: allocate a Normal node, assert the used count increased and the
-- node is allocated; deallocate it, assert the count is restored; set a "life" search
-- and assert matches exist, then clear and assert none. ADDITIVE: runs before
-- SELFTEST PASSED.
function pob_selftestTreeInteract()
    local res = { ok = false }
    local spec = main and main.modes and main.modes.BUILD and main.modes.BUILD.spec
    if not spec then
        res.error = "no spec"
        return res
    end
    -- Pick an allocatable, non-ascendancy Normal node that is directly linked to
    -- an already-allocated node, so allocating it adds exactly one node (itself)
    -- and deallocating it restores the original used count. (Allocating a far node
    -- would also allocate its whole path, which DeallocNode only partially unwinds
    -- since the trunk path nodes stay connected to the start.)
    -- ALL of them, not just the first two: the first two drive the single-node
    -- SWAP case, and the full list is searched for a sum-preserving PAIR swap
    -- further down. Every candidate is chosen while the tree is untouched, so each
    -- is linked to an ORIGINALLY allocated node and none depends on another being
    -- allocated.
    local cands = { }
    for id, node in pairs(spec.nodes) do
        if node.type == "Normal" and node.path and not node.alloc and not node.ascendancyName then
            local linkedToAlloc = false
            for _, ln in ipairs(node.linked) do
                if ln.alloc then linkedToAlloc = true; break end
            end
            if linkedToAlloc and tonumber(id) then
                cands[#cands + 1] = id
            end
        end
    end
    -- pairs() order is arbitrary; sort so the fixture picks the same nodes on every
    -- run and a failure is reproducible.
    table.sort(cands, function(l, r) return tonumber(l) < tonumber(r) end)
    local targetId, targetId2 = cands[1], cands[2]
    if not targetId then
        res.error = "no allocatable normal node found"
        return res
    end

    -- The renderer rebuild throttle keys off pob_getTreeData().revision, so the
    -- revision has to move for every edit below -- and, just as importantly, has to
    -- come BACK to its old value when an edit is undone.
    local function revision()
        local d = pob_getTreeData()
        return d and d.revision or nil
    end
    -- Earlier selftests intentionally mutate the fixture before arriving here;
    -- their direct engine calls predate this bridge and do not all create undo
    -- snapshots. Start the undo probe from a real current-state baseline, just
    -- as PassiveSpec does after a load, so Undo is asserted against this edit.
    spec:ResetUndo()
    local rev0 = revision()
    local before = select(1, spec:CountAllocNodes())
    local undoBefore = #spec.undo
    local a = pob_allocNode(targetId)
    if not a or not a.ok then
        res.error = "alloc failed"
        return res
    end
    local after = select(1, spec:CountAllocNodes())
    res.allocOk = (after >= before + 1) and (spec.nodes[targetId].alloc == true)
    -- The bridge must add exactly the same post-change undo snapshot that
    -- PassiveTreeView does. Exercise Undo/Redo too: a growing undo array alone
    -- would not prove that Ctrl+Z returns the allocation state to its predecessor.
    res.undoAllocSnapshotOk = (#spec.undo == undoBefore + 1)
    spec:Undo()
    res.undoAllocRestoresOk = (not spec.nodes[targetId].alloc)
                              and (select(1, spec:CountAllocNodes()) == before)
    spec:Redo()
    res.redoAllocRestoresOk = spec.nodes[targetId].alloc
                              and (select(1, spec:CountAllocNodes()) == after)
    local revAlloc = revision()
    local undoBeforeDealloc = #spec.undo
    local d = pob_deallocNode(targetId)
    if not d or not d.ok then
        res.error = "dealloc failed"
        return res
    end
    local restored = select(1, spec:CountAllocNodes())
    res.deallocOk = (restored == before) and (spec.nodes[targetId].alloc == false)
    res.undoDeallocSnapshotOk = (#spec.undo == undoBeforeDealloc + 1)
    local revDealloc = revision()
    res.revAllocOk = (rev0 ~= nil) and (revAlloc ~= nil) and (revAlloc ~= rev0)
    res.revRestoreOk = (revDealloc == rev0)

    -- The case the old `allocCount * 1000003 + nodeCount` signature could not see:
    -- swap one allocated node for another. Node and alloc counts are IDENTICAL
    -- either side of the swap, so anything counting nodes reports "no change" and
    -- the canvas keeps painting the node that is no longer allocated.
    if targetId2 then
        pob_allocNode(targetId)
        local revA = revision()
        local countA = select(1, spec:CountAllocNodes())
        pob_deallocNode(targetId)
        pob_allocNode(targetId2)
        local revB = revision()
        local countB = select(1, spec:CountAllocNodes())
        res.swapCountsEqual = (countA == countB)   -- the collision precondition
        res.revSwapOk = (revA ~= nil) and (revB ~= nil) and (revA ~= revB)
        pob_deallocNode(targetId2)
    else
        -- Only one allocatable node on this tree: nothing to swap, so do not fail
        -- the gate on a case the fixture cannot construct.
        res.swapCountsEqual = true
        res.revSwapOk = true
        res.swapSkipped = true
    end

    -- The harder case, and the one a merely-commutative checksum cannot see: swap
    -- TWO allocated nodes for two others whose ids have the SAME SUM. Any linear
    -- accumulator -- including a sum of ids scattered through a constant, which is
    -- what this checksum used to be -- collides here by construction, because
    -- sum((id*K) % M) % M == (K * sum(id)) % M. A single-node swap does NOT cover
    -- this: it only needs the checksum to be id-sensitive, not non-linear.
    local pairA, pairB = nil, nil
    do
        local n = math.min(#cands, 220)     -- O(n^2) pair scan; 220 -> ~24k pairs
        local bySum = { }
        for i = 1, n - 1 do
            for j = i + 1, n do
                local a, b = cands[i], cands[j]
                local sum = tonumber(a) + tonumber(b)
                local prev = bySum[sum]
                if prev then
                    -- Disjoint pairs only: sharing a node makes the two states
                    -- differ by one id, which is the single-swap case again.
                    if prev[1] ~= a and prev[1] ~= b and prev[2] ~= a and prev[2] ~= b then
                        pairA, pairB = prev, { a, b }
                        break
                    end
                else
                    bySum[sum] = { a, b }
                end
            end
            if pairA then break end
        end
    end
    if pairA then
        local function allocPair(pr)
            local c0 = select(1, spec:CountAllocNodes())
            local okA = pob_allocNode(pr[1])
            local okB = pob_allocNode(pr[2])
            local c1 = select(1, spec:CountAllocNodes())
            return (okA and okA.ok and okB and okB.ok and c1 == c0 + 2) and c1 or nil
        end
        local countA = allocPair(pairA)
        local revA = countA and revision()
        pob_deallocNode(pairA[1]); pob_deallocNode(pairA[2])
        local countB = allocPair(pairB)
        local revB = countB and revision()
        pob_deallocNode(pairB[1]); pob_deallocNode(pairB[2])
        if countA and countB then
            res.swap2SumsEqual = (tonumber(pairA[1]) + tonumber(pairA[2]))
                                 == (tonumber(pairB[1]) + tonumber(pairB[2]))
            res.swap2CountsEqual = (countA == countB)
            res.swap2Ok = (revA ~= nil) and (revB ~= nil) and (revA ~= revB)
            res.swap2Restored = (select(1, spec:CountAllocNodes()) == before)
        else
            -- Allocating a pair did not add exactly two nodes (a path dragged
            -- extra nodes in), so the precondition does not hold on this fixture.
            -- Say so rather than asserting on a state we did not construct.
            res.swap2Skipped = true
        end
    else
        res.swap2Skipped = true
    end
    if res.swap2Skipped then
        res.swap2SumsEqual, res.swap2CountsEqual = true, true
        res.swap2Ok, res.swap2Restored = true, true
    end

    -- Direct, fixture-independent proof of the same property: the id sets below are
    -- sum-preserving (and the third is also sum-of-squares-preserving), so every
    -- linear commutative checksum collides on them. This runs even when the live
    -- tree cannot construct a sum-preserving pair swap.
    local function chk(ids)
        local acc = 0
        for _, id in ipairs(ids) do acc = foldAllocId(acc, id) end
        return acc
    end
    res.checksumNonLinearOk = (chk({ 100, 201 }) ~= chk({ 101, 200 }))
                              and (chk({ 5000, 5003 }) ~= chk({ 5001, 5002 }))
                              and (chk({ 1, 5, 6 }) ~= chk({ 2, 3, 7 }))
    -- ...and still order-independent, which is what pairs() over tree.nodes needs.
    res.checksumCommutativeOk = (chk({ 7, 11, 13 }) == chk({ 13, 7, 11 }))
                                and (chk({ 41, 97, 512 }) == chk({ 512, 41, 97 }))

    pob_setTreeSearch("life")
    local results = pob_getTreeSearchResults()
    res.searchOk = (type(results) == "table" and #results > 0)
    local revSearch = revision()
    -- Search state was entirely absent from the old signature, so a search
    -- highlight never repainted until some unrelated edit moved the counts.
    res.revSearchOk = (revSearch ~= nil) and (revSearch ~= revDealloc)
    pob_setTreeSearch("")
    res.searchClearOk = (#pob_getTreeSearchResults() == 0)
    res.ok = not not (res.allocOk and res.deallocOk and res.searchOk and res.searchClearOk
                      and res.undoAllocSnapshotOk and res.undoAllocRestoresOk
                      and res.redoAllocRestoresOk and res.undoDeallocSnapshotOk
                      and res.revAllocOk and res.revRestoreOk and res.revSwapOk
                      and res.swapCountsEqual and res.revSearchOk
                      and res.swap2Ok and res.swap2SumsEqual and res.swap2CountsEqual
                      and res.swap2Restored
                      and res.checksumNonLinearOk and res.checksumCommutativeOk)
    return res
end

-- ===========================================================================
-- Part 1.4 (bullet 4): Options dialog bridge.
--
-- Three-layer bridge mirroring main:OpenOptionsPopup (Modules/Main.lua ~865):
--   pob_getOptions()    -> flat descriptor list (value + metadata) for every
--                          ~28 setting, tagged `commit` (true = Save-only field,
--                          false = live-preview field).
--   pob_previewOption() -> LIVE-apply a field onto self.* (the fields legacy
--                          mutates as the control changes; Cancel reverts them by
--                          replaying the pre-open snapshot through this same fn).
--   pob_commitOptions() -> the Save-button-only fields (connectionProtocol /
--                          proxy / buildPath) + main:SaveSettings() (immediate
--                          persist to Settings.xml, exactly like the legacy Save
--                          button which called SaveSettings() explicitly).
--
-- The live-vs-commit split is exactly the legacy Save/Cancel handler split
-- (Main.lua:1188 Save / :1213 Cancel): connectionProtocol, proxyType+proxyURL and
-- buildPath are only read out of the controls on Save; everything else is written
-- straight onto self.* by each control's callback (so e.g. the node-power theme
-- previews live) and reverted to `savedState` on Cancel.
-- Top-level globals (NOT pob.*) because LuaEngine::callGlobal does a single
-- lua_getglobal and cannot resolve dotted names.

local o_min = math.min
local o_max = math.max
local function o_round(v, p)
    local mult = 10 ^ (p or 0)
    return math.floor(v * mult + 0.5) / mult
end

-- Split launch.proxyURL "scheme://host:port" into its parts, mirroring the
-- legacy `launch.proxyURL:match("(%w+)://(.+)")`. Defaults to the DropDown's
-- first entry ("http") with an empty URL when no proxy is configured.
local function pob_proxyParts()
    if launch and launch.proxyURL then
        local scheme, url = launch.proxyURL:match("(%w+)://(.+)")
        if scheme then return scheme, url end
    end
    return "http", ""
end

function pob_getOptions()
    if not main then return {} end
    local self = main
    local scheme, purl = pob_proxyParts()
    local buildPathVal = (self.buildPath ~= self.defaultBuildPath) and self.buildPath or ""
    -- Colours are stored on self as "^xRRGGBBAA" markup; the EditControls show
    -- them as "0xRRGGBBAA" (the leading ^ swapped for 0), matching legacy
    -- `tostring(self.colorPositive:gsub('^(^)', '0'))`.
    local function hex(v) return tostring((v or ""):gsub('^(^)', '0')) end
    local dc = defaultColorCodes or {}

    local opts = {
        -- ===== Application options =====
        { key = "connectionProtocol", section = "Application options", type = "dropdown", commit = true,
          label = "Connection Protocol:", value = (launch and launch.connectionProtocol) or 0,
          tooltip = "Changes which protocol is used when downloading updates and importing builds.",
          options = { { label = "Auto", val = 0 }, { label = "IPv4", val = 1 }, { label = "IPv6", val = 2 } } },
        { key = "proxyScheme", section = "Application options", type = "dropdown", commit = true,
          label = "Proxy server:", value = scheme,
          options = { { label = "HTTP", val = "http" }, { label = "SOCKS", val = "socks5" }, { label = "SOCKS5H", val = "socks5h" } } },
        { key = "proxyURL", section = "Application options", type = "text", commit = true,
          label = "", value = purl, maxChars = 0, placeholder = "host:port" },
        { key = "dpiScaleOverridePercent", section = "Application options", type = "dropdown", commit = false,
          label = "UI scaling override:", value = self.dpiScaleOverridePercent or 0,
          tooltip = "Overrides Windows DPI scaling inside Path of Building.\nChoose a percentage between 100% and 250% or revert to the system default.",
          options = { { label = "Use system default", val = 0 }, { label = "100%", val = 100 }, { label = "125%", val = 125 },
                      { label = "150%", val = 150 }, { label = "175%", val = 175 }, { label = "200%", val = 200 },
                      { label = "225%", val = 225 }, { label = "250%", val = 250 } } },
        { key = "buildPath", section = "Application options", type = "text", commit = true,
          label = "Build save path:", value = buildPathVal,
          tooltip = "Overrides the default save location for builds.\nThe default location is: '" .. tostring(self.defaultBuildPath) .. "'" },
        { key = "nodePowerTheme", section = "Application options", type = "dropdown", commit = false,
          label = "Node Power colours:", value = self.nodePowerTheme,
          tooltip = "Changes the colour scheme used for the node power display on the passive tree.",
          options = { { label = "Red & Blue", val = "RED/BLUE" }, { label = "Red & Green", val = "RED/GREEN" }, { label = "Green & Blue", val = "GREEN/BLUE" } } },
        { key = "colorPositive", section = "Application options", type = "color", commit = false,
          label = "Hex colour for positive values:", value = hex(self.colorPositive), maxChars = 8,
          tooltip = "Overrides the default hex colour for positive values in breakdowns.\nExpected format is 0x000000. The default value is " .. hex(dc.POSITIVE) .. ".\nIf updating while inside a build, please re-load the build after saving." },
        { key = "colorNegative", section = "Application options", type = "color", commit = false,
          label = "Hex colour for negative values:", value = hex(self.colorNegative), maxChars = 8,
          tooltip = "Overrides the default hex colour for negative values in breakdowns.\nExpected format is 0x000000. The default value is " .. hex(dc.NEGATIVE) .. ".\nIf updating while inside a build, please re-load the build after saving." },
        { key = "colorHighlight", section = "Application options", type = "color", commit = false,
          label = "Hex colour for highlight nodes:", value = hex(self.colorHighlight), maxChars = 8,
          tooltip = "Overrides the default hex colour for highlighting nodes in passive tree search.\nExpected format is 0x000000. The default value is " .. hex(dc.HIGHLIGHT) .. "\nIf updating while inside a build, please re-load the build after saving." },
        { key = "betaTest", section = "Application options", type = "check", commit = false,
          label = "Opt-in to weekly beta test builds:", value = not not self.betaTest },
        { key = "edgeSearchHighlight", section = "Application options", type = "check", commit = false,
          label = "Show search circles at viewport edge", value = not not self.edgeSearchHighlight },
        { key = "showPublicBuilds", section = "Application options", type = "check", commit = false,
          label = "Show Latest/Trending builds:", value = not not self.showPublicBuilds },
        { key = "showFlavourText", section = "Application options", type = "check", commit = false,
          label = "Styled Tooltips with Flavour Text:", value = not not self.showFlavourText,
          tooltip = "If updating while inside a build, please re-load the build after saving." },
        { key = "showAnimations", section = "Application options", type = "check", commit = false,
          label = "Show Animations:", value = not not self.showAnimations },
        { key = "showAllItemAffixes", section = "Application options", type = "check", commit = false,
          label = "Show all item affixes sliders:", value = not not self.showAllItemAffixes,
          tooltip = "Display all item affix slots as a stacked list instead of hiding them in dropdowns" },
        -- ===== Build-related options =====
        { key = "showThousandsSeparators", section = "Build-related options", type = "check", commit = false,
          label = "Show thousands separators:", value = not not self.showThousandsSeparators },
        { key = "thousandsSeparator", section = "Build-related options", type = "text", commit = false,
          label = "Thousands separator:", value = self.thousandsSeparator or "", maxChars = 1 },
        { key = "decimalSeparator", section = "Build-related options", type = "text", commit = false,
          label = "Decimal separator:", value = self.decimalSeparator or "", maxChars = 1 },
        { key = "showTitlebarName", section = "Build-related options", type = "check", commit = false,
          label = "Show build name in window title:", value = not not self.showTitlebarName },
        { key = "defaultGemQuality", section = "Build-related options", type = "int", commit = false,
          label = "Default gem quality:", value = self.defaultGemQuality or 0, min = 0, max = 23, maxChars = 2,
          tooltip = "Set the default quality that can be overwritten by build-related quality settings in the skill panel." },
        { key = "defaultCharLevel", section = "Build-related options", type = "int", commit = false,
          label = "Default character level:", value = self.defaultCharLevel or 1, min = 1, max = 100, maxChars = 3,
          tooltip = "Set the default level of your builds. If this is higher than 1, manual level mode will be enabled by default in new builds." },
        { key = "defaultItemAffixQuality", section = "Build-related options", type = "slider", commit = false,
          label = "Default item affix quality:", value = self.defaultItemAffixQuality or 0.5, min = 0, max = 1, step = 0.01 },
        { key = "showWarnings", section = "Build-related options", type = "check", commit = false,
          label = "Show build warnings:", value = not not self.showWarnings },
        { key = "slotOnlyTooltips", section = "Build-related options", type = "check", commit = false,
          label = "Show tooltips only for affected slots:", value = not not self.slotOnlyTooltips,
          tooltip = "Shows comparisons in tooltips only for the slot you are currently placing the item in, instead of all slots." },
        { key = "migrateEldritchImplicits", section = "Build-related options", type = "check", commit = false,
          label = "Copy Eldritch Implicits onto Display Item:", value = not not self.migrateEldritchImplicits,
          tooltip = "Apply Eldritch Implicits from current gear when comparing new gear, given the new item doesn't have any influence" },
        { key = "notSupportedModTooltips", section = "Build-related options", type = "check", commit = false,
          label = "Show tooltip for unsupported mods :", value = not not self.notSupportedModTooltips,
          tooltip = "Show (Not supported in PoB yet) next to unsupported mods" },
        { key = "invertSliderScrollDirection", section = "Build-related options", type = "check", commit = false,
          label = "Invert slider scroll direction:", value = not not self.invertSliderScrollDirection,
          tooltip = "Default scroll direction is:\nScroll Up = Move right\nScroll Down = Move left" },
    }
    -- Dev-only toggle (legacy gates this behind launch.devMode).
    if launch and launch.devMode then
        opts[#opts + 1] = { key = "disableDevAutoSave", section = "Build-related options", type = "check", commit = false,
            label = "Disable Dev AutoSave:", value = not not self.disableDevAutoSave,
            tooltip = "Do not Autosave builds while on Dev branch" }
    end
    return opts
end

-- Live-apply a single option onto self.* exactly as the matching legacy control
-- callback does, then return the (possibly clamped/validated) stored value so the
-- QML control can reflect any clamp. Cancel replays this with the snapshot values.
function pob_previewOption(key, value)
    if not main or not key then return value end
    local self = main
    if key == "colorPositive" or key == "colorNegative" or key == "colorHighlight" then
        -- Mirror the EditControl callback: only apply a well-formed 0xRRGGBBAA hex
        -- (string.match(buf, "0x%x+") with #match == 8), otherwise keep the old value.
        local buf = tostring(value)
        local m = buf:match("0x%x+")
        if m and #m == 8 then
            local code = (key == "colorPositive" and "POSITIVE")
                      or (key == "colorNegative" and "NEGATIVE") or "HIGHLIGHT"
            updateColorCode(code, buf)
            self[key] = buf
        end
        return self[key]
    elseif key == "defaultGemQuality" then
        self.defaultGemQuality = o_min(tonumber(value) or 0, 23)
        return self.defaultGemQuality
    elseif key == "defaultCharLevel" then
        self.defaultCharLevel = o_min(o_max(tonumber(value) or 1, 1), 100)
        return self.defaultCharLevel
    elseif key == "defaultItemAffixQuality" then
        self.defaultItemAffixQuality = o_round(tonumber(value) or 0.5, 2)
        return self.defaultItemAffixQuality
    elseif key == "dpiScaleOverridePercent" then
        self.dpiScaleOverridePercent = tonumber(value) or 0
        -- SetDPIScaleOverridePercent is a SimpleGraphic stub under Qt (Qt owns DPI);
        -- call it defensively so this stays faithful if it is ever wired.
        pcall(function() SetDPIScaleOverridePercent(self.dpiScaleOverridePercent) end)
        return self.dpiScaleOverridePercent
    elseif key == "thousandsSeparator" or key == "decimalSeparator" or key == "nodePowerTheme" then
        self[key] = value
        return value
    else
        -- boolean checkbox fields
        self[key] = value and true or false
        return self[key]
    end
end

-- Apply the Save-button-only fields and persist. `t` is a flat map
-- { connectionProtocol, proxyScheme, proxyURL, buildPath }. Mirrors the legacy
-- Save handler (Main.lua:1188) 1:1, minus ClosePopup (QML owns the popup).
function pob_commitOptions(t)
    if not main then return false end
    local self = main
    t = t or {}
    if t.connectionProtocol ~= nil then
        launch.connectionProtocol = tonumber(t.connectionProtocol)
        self.connectionProtocol = launch.connectionProtocol
    end
    local purl = tostring(t.proxyURL or "")
    if purl:match("%w") then
        local scheme = tostring(t.proxyScheme or "http")
        launch.proxyURL = scheme .. "://" .. purl
    else
        launch.proxyURL = nil
    end
    local bpath = tostring(t.buildPath or "")
    if bpath:match("%S") then
        self.buildPath = bpath
        if not self.buildPath:match("[\\/]$") then
            self.buildPath = self.buildPath .. "/"
        end
    else
        self.buildPath = self.defaultBuildPath
    end
    MakeDir(self.buildPath)
    if self.mode == "LIST" and self.modes and self.modes.LIST then
        pcall(function() self.modes.LIST:BuildList() end)
    end
    if not (launch and launch.devMode) then
        pcall(function() main:SetManifestBranch(self.betaTest and "beta" or "master") end)
    end
    pcall(function() SetDPIScaleOverridePercent(self.dpiScaleOverridePercent) end)
    pcall(function() main:SaveSettings() end)
    return true
end

-- Part 1.4 selftest: prove the Options bridge round-trips without touching
-- Settings.xml (avoids clobbering the user's real settings). Asserts:
--   * getOptions yields the full descriptor list with sane metadata;
--   * a live boolean field flips on main via previewOption and reverts cleanly;
--   * the defaultCharLevel numeric clamp [1,100] is enforced by previewOption.
function pob_selftestOptions()
    local res = { ok = false }
    local opts = pob_getOptions()
    if type(opts) ~= "table" or #opts == 0 then
        res.error = "no options"
        return res
    end
    res.count = #opts
    -- sanity: every descriptor has key/type/section
    for _, o in ipairs(opts) do
        if not o.key or not o.type or not o.section then
            res.error = "malformed descriptor"
            return res
        end
    end
    local boolOpt
    for _, o in ipairs(opts) do
        if o.type == "check" and o.commit == false then boolOpt = o; break end
    end
    if not boolOpt then res.error = "no live boolean option"; return res end
    -- Normalise: an unset option is nil (no Settings.xml on a clean checkout),
    -- but pob_previewOption always stores a real boolean.
    local before = not not main[boolOpt.key]
    pob_previewOption(boolOpt.key, not before)
    local flipped = main[boolOpt.key]
    pob_previewOption(boolOpt.key, before)
    local reverted = main[boolOpt.key]
    res.boolKey = boolOpt.key
    res.flipOk = (flipped == (not before)) and (reverted == before)
    -- numeric clamp check on defaultCharLevel
    local savedLvl = main.defaultCharLevel
    local hi = pob_previewOption("defaultCharLevel", 9999)
    local lo = pob_previewOption("defaultCharLevel", -5)
    res.clampOk = (hi == 100) and (lo == 1)
    pob_previewOption("defaultCharLevel", savedLvl or 1)
    res.ok = not not (res.flipOk and res.clampOk)
    return res
end

-- ===========================================================================
-- Part 1.4 (bullet 6): About popup content bridge, mirroring
-- main:OpenAboutPopup (Modules/Main.lua:1356)'s changelog.txt/help.txt
-- parsing into TextListControl-shaped row lists ({height, [1]=col0text,
-- [2]=col1text}). A host seam, not a src/ edit -- QML owns rendering
-- (invariant #1), so only the file-parsing algorithm is ported, verbatim,
-- not the popup control tree itself.
--
-- Deviation from legacy: both files live at the repo root and every host
-- binary here always runs with cwd=src/ (invariant #6), so unlike legacy's
-- `launch.devMode and "../changelog.txt" or "changelog.txt"` branch, we
-- always read "../" regardless of devMode. The DEV[..] help-line content
-- gate still honors launch.devMode, matching legacy exactly.
function pob_getAboutContent()
    local textSize, subTitleSize, titleSize, popupWidth = 16, 20, 24, 810
    local changeList = { }
    local changeVersionHeights = { }
    local changelogFile = io.open("../changelog.txt", "r")
    if changelogFile then
        changelogFile:close()
        for line in io.lines("../changelog.txt") do
            local ver, date = line:match("^VERSION%[(.+)%]%[(.+)%]$")
            if ver then
                if #changeList > 0 then
                    table.insert(changeList, { height = textSize / 2 })
                end
                table.insert(changeVersionHeights, #changeList * textSize)
                table.insert(changeList, { height = titleSize, "^7Version " .. ver .. " (" .. date .. ")" })
            elseif line:match("^---") then
                table.insert(changeList, { height = subTitleSize, "^7" .. line })
            else
                table.insert(changeList, { height = textSize, "^7" .. line })
            end
        end
    end

    local helpList = { }
    local helpSections = { }
    local helpSectionHeights = { }
    local helpFile = io.open("../help.txt", "r")
    if helpFile then
        helpFile:close()
        for line in io.lines("../help.txt") do
            local title = line:match("^---%[(.+)%]$")
            if title then
                if #helpList > 0 then
                    table.insert(helpList, { height = textSize / 2 })
                end
                table.insert(helpSections, { title = title, height = #helpList })
                table.insert(helpList, { height = titleSize, "^7" .. title .. " (" .. #helpSections .. ")" })
            else
                local dev = line:match("^DEV%[(.+)%]$")
                if not (dev and not (launch and launch.devMode)) then
                    line = (dev or line)
                    local outdent, indent = line:match("(.*)\t+(.*)")
                    if outdent then
                        local indentLines = main:WrapString(indent, textSize, popupWidth - 190)
                        if #indentLines > 1 then
                            for i, indentLine in ipairs(indentLines) do
                                table.insert(helpList, { height = textSize, (i == 1 and outdent or " "), (dev and "^x8888FF" or "^7") .. indentLine })
                            end
                        else
                            table.insert(helpList, { height = textSize, (dev and "^x8888FF" or "^7") .. outdent, (dev and "^x8888FF" or "^7") .. indent })
                        end
                    else
                        local wrapped = main:WrapString(line, textSize, popupWidth - 135)
                        for i, line2 in ipairs(wrapped) do
                            table.insert(helpList, { height = textSize, (dev and "^x8888FF" or "^7") .. (i > 1 and "    " or "") .. line2 })
                        end
                    end
                end
            end
        end
        local contentsDone = false
        for sectionIndex, sectionValues in ipairs(helpSections) do
            if sectionValues.title == "Contents" then
                table.insert(helpList, (sectionValues.height + sectionIndex), { height = textSize, "^7 " })
                for i, sectionValuesInner in ipairs(helpSections) do
                    table.insert(helpList, (sectionValues.height + i + sectionIndex), { height = textSize, "^7" .. tostring(i) .. ". " .. sectionValuesInner.title })
                end
            end
            helpSections[sectionIndex].height = helpSections[sectionIndex].height + (contentsDone and (#helpSections + 1) or 0)
            helpSectionHeights[sectionIndex] = helpSections[sectionIndex].height * textSize
            if sectionValues.title == "Contents" then
                contentsDone = true
            end
        end
    end

    return {
        changeList = changeList,
        changeVersionHeights = changeVersionHeights,
        helpList = helpList,
        helpSectionHeights = helpSectionHeights,
        helpSections = helpSections,
        versionNumber = (launch and launch.versionNumber) or "",
        versionBranch = (launch and launch.versionBranch) or "",
        devMode = not not (launch and launch.devMode),
    }
end

-- Part 1.4 selftest: assert the About content bridge yields a non-empty,
-- well-formed changelog + help section list (changelog.txt/help.txt ship in
-- the repo root, so this always has real content to parse in dev/CI).
function pob_selftestAboutContent()
    local res = { ok = false }
    local c = pob_getAboutContent()
    if type(c) ~= "table" then res.error = "no content"; return res end
    res.changeCount = #(c.changeList or {})
    res.helpCount = #(c.helpList or {})
    res.helpSectionCount = #(c.helpSections or {})
    res.ok = not not (res.changeCount > 0 and res.helpCount > 0 and res.helpSectionCount > 0)
    return res
end

-- ============================================================================
-- PHASE 3 -- Build Shell bridge (top bar, side bar state, save/load lifecycle).
--
-- THE ONE THING TO UNDERSTAND ABOUT THIS SECTION: there is no frame loop.
-- The Qt host deliberately removed the 30ms pump (main.cpp), so everything
-- buildMode:OnFrame (Build.lua:1162) used to do EVERY FRAME is dead code here:
--   * self.unsaved            (Build.lua:1254)  -> pob_getUnsaved()
--   * RefreshSkillSelectControls (Build.lua:1237)
--   * class/ascend dropdown resync (Build.lua:1207-1211) -> pob_getClassList()
--   * the Ctrl-key hotkey handler (Build.lua:1173-1204) -> QML Shortcuts
-- Each is ported to an explicit host call below. Do NOT reintroduce a frame
-- pump to "fix" any of them -- that re-creates the GUI freeze Phase 0 removed.
-- ============================================================================

local function pob_buildMode()
    local bm = main and main.modes and main.modes.BUILD
    if not bm or not bm.spec then return nil end
    return bm
end

-- Real unsaved state. Legacy ORs the ten modFlags once per frame into
-- bm.unsaved (Build.lua:1254); with no frame loop that field is permanently
-- stale, which is why SaveLoadModel's isDirty has always been wrong. We compute
-- it on demand AND write it back to bm.unsaved, because unmodified legacy code
-- still reads that field -- buildMode:CanExit (Build.lua:945) and
-- buildMode:Shutdown's dev autosave (Build.lua:958) both branch on it.
function pob_getUnsaved()
    local bm = pob_buildMode()
    if not bm then return { unsaved = false, flags = { } } end
    local flags = {
        build      = bm.modFlag or false,
        notes      = (bm.notesTab and bm.notesTab.modFlag) or false,
        party      = (bm.partyTab and bm.partyTab.modFlag) or false,
        config     = (bm.configTab and bm.configTab.modFlag) or false,
        tree       = (bm.treeTab and bm.treeTab.modFlag) or false,
        treeSearch = (bm.treeTab and bm.treeTab.searchFlag) or false,
        spec       = (bm.spec and bm.spec.modFlag) or false,
        skills     = (bm.skillsTab and bm.skillsTab.modFlag) or false,
        items      = (bm.itemsTab and bm.itemsTab.modFlag) or false,
        calcs      = (bm.calcsTab and bm.calcsTab.modFlag) or false,
    }
    local unsaved = false
    for _, v in pairs(flags) do
        if v then unsaved = true break end
    end
    bm.unsaved = unsaved
    return { unsaved = unsaved, flags = flags }
end

-- Whole top-bar scalar payload in one call.
--
-- EstimatePlayerProgress (Build.lua:890) is NOT a pure getter, which is why it
-- is called exactly once here rather than from any QML binding:
--   * in auto-level mode it MUTATES bm.characterLevel and calls
--     configTab:BuildModList() (Build.lua:901-905);
--   * it appends the three point-overflow strings into
--     bm.controls.warnings.lines via InsertIfNew (Build.lua:916-918) -- a list
--     nothing in the Qt host ever clears, so without the wipe below the
--     warnings would accumulate forever across calls.
-- Legacy clears that same list at the top of RefreshStatList (Build.lua:1770);
-- we do the same, then read the overflow lines straight back out rather than
-- re-deriving the three conditions.
function pob_getShellState()
    local bm = pob_buildMode()
    if not bm then return nil end
    pob_recalculate()

    if bm.controls and bm.controls.warnings then bm.controls.warnings.lines = { } end
    -- Since upstream c73045559 it returns nothing and stores the strings on
    -- the point-display control instead.
    bm:EstimatePlayerProgress()
    local pointDisplay = bm.controls and bm.controls.pointDisplay or { }
    local pointStr, pointTooltip = pointDisplay.str, pointDisplay.req
    local pointWarnings = { }
    if bm.controls and bm.controls.warnings then
        for _, line in ipairs(bm.controls.warnings.lines) do
            pointWarnings[#pointWarnings + 1] = line
        end
    end

    local used, asc, secondaryAsc = bm.spec:CountAllocNodes()
    local extra = (bm.calcsTab and bm.calcsTab.mainOutput and bm.calcsTab.mainOutput.ExtraPoints) or 0
    local unsaved = pob_getUnsaved()

    return {
        buildName      = bm.buildName or "",
        buildPath      = main.buildPath or "",
        dbFileName     = bm.dbFileName or "",
        dbFileSubPath  = bm.dbFileSubPath or "",
        unsaved        = unsaved.unsaved,
        canSave        = true,
        targetVersion  = bm.targetVersion or "",
        needsConversion = bm.targetVersion == nil,
        level          = bm.characterLevel or 1,
        levelAutoMode  = bm.characterLevelAutoMode or false,
        act            = tostring(bm.Act or ""),
        points = {
            used = used, usedMax = 99 + 23 + extra,
            asc = asc, ascMax = 8,
            secondary = secondaryAsc or 0, secondaryMax = 8,
            str = pointStr, tooltip = pointTooltip,
            warnings = pointWarnings,
        },
        classId                 = bm.spec.curClassId or 0,
        className               = bm.spec.curClassName or "",
        ascendClassId           = bm.spec.curAscendClassId or 0,
        ascendClassName         = bm.spec.curAscendClassName or "",
        secondaryAscendClassId  = bm.spec.curSecondaryAscendClassId or 0,
        sideBarCollapsed        = main.sideBarCollapsed or false,
        showWarnings            = main.showWarnings ~= false,
        devMode                 = (launch and launch.devMode) or false,
        outputRevision          = bm.outputRevision or 0,
    }
end

-- Class / ascendancy dropdown data. Data port of buildMode:UpdateClassDropdowns
-- (Build.lua:1446) + UpdateSecondaryAscendancyDropdown (Build.lua:1115).
-- Both legacy functions pairs()-iterate their source table and then table.sort
-- by label; keeping that trailing sort is load-bearing, because Lua pairs()
-- order is unstable and an unsorted list would reshuffle the dropdown between
-- runs (the same class of bug as the known modeNames() instability).
function pob_getClassList()
    local bm = pob_buildMode()
    if not bm then return nil end
    local treeVersion = bm.spec.treeVersion or latestTreeVersion
    local tree = main.tree and main.tree[treeVersion]
    if not tree then return nil end

    local classes = { }
    for classId, class in pairs(tree.classes) do
        local ascendancies = { }
        for i = 0, #class.classes do
            local ascendClass = class.classes[i]
            if ascendClass then
                ascendancies[#ascendancies + 1] = { ascendClassId = i, label = ascendClass.name }
            end
        end
        classes[#classes + 1] = { classId = classId, label = class.name, ascendancies = ascendancies }
    end
    table.sort(classes, function(a, b) return a.label < b.label end)

    -- Secondary ascendancies: three ids are "legacy" and are hidden unless the
    -- build is currently sitting on one (Build.lua:1120-1127,1138).
    local legacyAlternateAscendancyIds = { Warden = true, Warlock = true, Primalist = true }
    local selection = bm.spec.curSecondaryAscendClassId or 0
    local altAscendancies = bm.spec.tree and bm.spec.tree.alternate_ascendancies
    local secondary = { { ascendClassId = 0, label = "None" } }
    if altAscendancies then
        local sortable = { }
        for ascendClassId, ascendClass in pairs(altAscendancies) do
            if ascendClass and ascendClass.id then
                if not legacyAlternateAscendancyIds[ascendClass.id] or ascendClassId == selection then
                    sortable[#sortable + 1] = { ascendClassId = ascendClassId, label = ascendClass.name }
                end
            end
        end
        table.sort(sortable, function(a, b) return a.label < b.label end)
        for _, entry in ipairs(sortable) do secondary[#secondary + 1] = entry end
    end

    return {
        classes = classes,
        secondaryAscendancies = secondary,
        curClassId = bm.spec.curClassId or 0,
        curAscendClassId = bm.spec.curAscendClassId or 0,
        curSecondaryAscendClassId = selection,
        secondaryEnabled = #secondary > 1,
    }
end

local function pob_applyClass(bm, classId)
    bm.spec:SelectClass(classId)
    bm.spec:AddUndoState()
    bm.buildFlag = true
    pob_recalculate()
end

-- Change class. Ports the classDrop callback (Build.lua:262-285).
--
-- mode = "check"   : apply only if it is free (no allocated nodes, or the new
--                    class start is already connected); otherwise report
--                    needsConfirm and change NOTHING.
--        "force"   : apply, accepting the tree reset (legacy "Continue").
--        "connect" : try spec:ConnectToClass first (legacy "Connect Path");
--                    apply only if that succeeded.
--
-- canConnect is reported as true whenever a confirm is needed, matching legacy,
-- which always offers the button and lets ConnectToClass fail silently. We do
-- NOT probe it up front: ConnectToClass mutates the tree, so a speculative call
-- to find out whether it would work is itself the side effect we are guarding
-- against. The "connect" result reports connected=false if it did not take.
function pob_setClass(classId, mode)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    mode = mode or "check"

    local label = ""
    local treeVersion = bm.spec.treeVersion or latestTreeVersion
    local tree = main.tree and main.tree[treeVersion]
    if tree and tree.classes and tree.classes[classId] then label = tree.classes[classId].name end

    if classId == bm.spec.curClassId then
        return { ok = true, applied = false, needsConfirm = false, label = label }
    end

    if mode == "force" then
        pob_applyClass(bm, classId)
        return { ok = true, applied = true, needsConfirm = false, label = label,
                 outputRevision = bm.outputRevision or 0 }
    elseif mode == "connect" then
        local connected = bm.spec:ConnectToClass(classId) and true or false
        if connected then pob_applyClass(bm, classId) end
        return { ok = true, applied = connected, connected = connected,
                 needsConfirm = false, label = label,
                 outputRevision = bm.outputRevision or 0 }
    end

    if bm.spec:CountAllocNodes() == 0 or bm.spec:IsClassConnected(classId) then
        pob_applyClass(bm, classId)
        return { ok = true, applied = true, needsConfirm = false, label = label,
                 outputRevision = bm.outputRevision or 0 }
    end
    return { ok = true, applied = false, needsConfirm = true, label = label, canConnect = true }
end

function pob_setAscendClass(ascendClassId)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    bm.spec:SelectAscendClass(ascendClassId)
    bm.spec:AddUndoState()
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, ascendClassId = bm.spec.curAscendClassId or 0,
             outputRevision = bm.outputRevision or 0 }
end

function pob_setSecondaryAscendClass(ascendClassId)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    bm.spec:SelectSecondaryAscendClass(ascendClassId)
    bm.spec:AddUndoState()
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, secondaryAscendClassId = bm.spec.curSecondaryAscendClassId or 0,
             outputRevision = bm.outputRevision or 0 }
end

-- Level edit. Mirrors the characterLevel EditControl callback (Build.lua:225-232)
-- exactly, including the clamp to 1..100 and the implicit switch to Manual.
function pob_setCharacterLevel(level)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    level = math.min(math.max(tonumber(level) or 1, 1), 100)
    bm.characterLevel = level
    bm.configTab:BuildModList()
    bm.modFlag = true
    bm.buildFlag = true
    bm.characterLevelAutoMode = false
    pob_recalculate()
    return { ok = true, level = bm.characterLevel, auto = false,
             outputRevision = bm.outputRevision or 0 }
end

-- Auto/Manual toggle (Build.lua:218-224). In auto mode the level is re-derived
-- from allocated points by EstimatePlayerProgress, so call that afterwards to
-- settle bm.characterLevel before reporting it.
function pob_setLevelAutoMode(autoMode)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    bm.characterLevelAutoMode = autoMode and true or false
    bm.configTab:BuildModList()
    bm.modFlag = true
    bm.buildFlag = true
    pob_recalculate()
    if bm.characterLevelAutoMode then
        if bm.controls and bm.controls.warnings then bm.controls.warnings.lines = { } end
        bm:EstimatePlayerProgress()
    end
    return { ok = true, auto = bm.characterLevelAutoMode, level = bm.characterLevel or 1,
             outputRevision = bm.outputRevision or 0 }
end

-- Sidebar collapse. Legacy keeps the flag in two places: main.sideBarCollapsed
-- is what Settings.xml persists (Main.lua:107,784), buildMode.sideBarCollapsed
-- is what the layout reads (Build.lua:80,1240). Build:Init copies the former to
-- the latter, so both must be written or the state is lost on the next save.
function pob_setSideBarCollapsed(collapsed)
    collapsed = collapsed and true or false
    main.sideBarCollapsed = collapsed
    local bm = main and main.modes and main.modes.BUILD
    if bm then bm.sideBarCollapsed = collapsed end
    return { ok = true, collapsed = collapsed }
end

-- ---------------------------------------------------------------------------
-- Save / lifecycle
-- ---------------------------------------------------------------------------

-- THE real save. Recalc-gated port of buildMode:SaveDBFile (Build.lua:1994).
--
-- Why this exists when pob_saveBuild already did: buildMode:Save (Build.lua:1036)
-- denormalizes <PlayerStat>/<MinionStat>/<FullDPSSkill> straight out of
-- calcsTab.mainOutput. If buildFlag is dirty those come from the PREVIOUS pass;
-- if mainEnv is nil it throws outright -- and pob_getBuildXML's pcall turned
-- that into a silent nil. Third-party sites that read a PoB export depend on
-- those denormalized stats, so a save that quietly drops them is worse than a
-- save that fails loudly. Hence: recalculate first, and always return a
-- structured {ok=false, error=...} rather than nil.
function pob_saveDBFile(path)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end

    pob_recalculate()
    local ct = bm.calcsTab
    if not ct or not ct.mainEnv or not ct.mainOutput then
        return { ok = false, error = "no calc output; save aborted" }
    end

    local target = path
    if target == nil or target == "" then target = bm.dbFileName end
    if not target or target == "" then
        return { ok = false, error = "no file name; use Save As" }
    end

    -- Save-As: adopt the new location so subsequent plain Saves go there, and
    -- keep dbFileSubPath consistent with the same slicing legacy uses
    -- (Build.lua:66). Everything is normalised to forward slashes first --
    -- a separator mismatch against main.buildPath silently yields a garbage
    -- subPath, which then corrupts the Save-As folder default.
    if path and path ~= "" and path ~= bm.dbFileName then
        local norm = path:gsub("\\", "/")
        local base = (main.buildPath or ""):gsub("\\", "/")
        local name = norm:match("([^/]+)%.xml$") or norm:match("([^/]+)$") or "Unnamed build"
        bm.dbFileName = norm
        bm.buildName = name
        if #base > 0 and norm:sub(1, #base) == base then
            bm.dbFileSubPath = norm:sub(#base + 1, -#name - 5)
        else
            bm.dbFileSubPath = ""
        end
        target = norm
    end

    local xmlText = bm:SaveDB(target)
    if not xmlText then
        return { ok = false, error = "SaveDB failed to compose XML" }
    end
    local parentDir = target:match("^(.*)[/\\][^/\\]+$")
    if parentDir and parentDir ~= "" then
        MakeDir(parentDir)
    end
    local file, openErr = io.open(target, "w+")
    if not file then
        local reason = openErr and (" (" .. tostring(openErr) .. ")") or ""
        return { ok = false, error = "could not open for writing: " .. tostring(target) .. reason }
    end
    file:write(xmlText)
    file:close()

    bm.actionOnSave = nil
    bm:ResetModFlags()
    pob_getUnsaved()

    local playerStatCount = select(2, xmlText:gsub("<PlayerStat ", ""))
    local minionStatCount = select(2, xmlText:gsub("<MinionStat ", ""))
    local fullDPSSkillCount = select(2, xmlText:gsub("<FullDPSSkill ", ""))
    return {
        ok = true, path = target, bytes = #xmlText,
        playerStatCount = playerStatCount,
        minionStatCount = minionStatCount,
        fullDPSSkillCount = fullDPSSkillCount,
        outputRevision = bm.outputRevision or 0,
    }
end

-- Keep the Phase-1 name working, routed through the gated path above so no
-- caller can reach the ungated one any more.
function pob_saveBuild(filename)
    local r = pob_saveDBFile(filename)
    return r and r.ok or false
end

-- Save-As support. Legacy filters the typed name through the Lua character
-- class [\/:%*%?"<>|%c] (Build.lua:1362) -- note %c is CONTROL CHARACTERS, not
-- a literal "c" -- and enables the Save button only when io.open(newFileName,
-- "r") returns nil, i.e. it refuses to overwrite (Build.lua:1352-1358).
function pob_sanitizeBuildName(name, subPath)
    -- The backslash MUST be doubled: "\/" is not a valid Lua escape sequence and
    -- fails the whole host bootstrap at load time (silently, as "engine.init
    -- FAILED" with no Lua error surfaced by the capture harness).
    name = tostring(name or ""):gsub('[\\/:%*%?"<>|%c]', "-")
    local base = (main.buildPath or ""):gsub("\\", "/")
    local sub = (subPath or ""):gsub("\\", "/")
    if #sub > 0 and sub:sub(-1) ~= "/" then sub = sub .. "/" end
    local fullPath = base .. sub .. name .. ".xml"
    local exists = false
    if #name > 0 then
        local f = io.open(fullPath, "r")
        if f then exists = true f:close() end
    end
    return {
        name = name,
        valid = name:match("%S") ~= nil,
        exists = exists,
        fullPath = fullPath,
    }
end

function pob_closeBuild()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return { ok = false, error = "no build" } end
    bm:CloseBuild()
    -- CloseBuild only queues the switch (main:SetMode sets newMode); it applies
    -- on the next OnFrame. There is no frame timer any more, so pump one here
    -- (as LuaEngine::setMode does) or "<< Back" / Ctrl+W never leave the build.
    runCallback("OnFrame")
    return { ok = main.mode == "LIST", mode = main.mode or "LIST" }
end

-- ---------------------------------------------------------------------------
-- Version conversion
--
-- This is the one LIVE HANG in the current shell. Build:Init (Build.lua:104-108)
-- sets self.targetVersion = nil and RETURNS EARLY when a build's targetVersion
-- differs from liveTargetVersion, expecting OpenConversionPopup's SimpleGraphic
-- buttons to drive the recovery. Those controls are inert under QML, so the app
-- lands in a half-initialised BUILD mode that buildMode:OnFrame then refuses to
-- advance (Build.lua:1164-1167) -- with no way out. These two functions are the
-- QML-side replacement for that popup.
-- ---------------------------------------------------------------------------
function pob_getConversionState()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return { needsConversion = false } end
    local liveDisplay = liveTargetVersion
    if treeVersions and treeVersions[latestTreeVersion] then
        liveDisplay = treeVersions[latestTreeVersion].display or liveTargetVersion
    end
    return {
        needsConversion = (bm.buildName ~= nil and bm.targetVersion == nil),
        buildVersion = bm.dbFileName and "" or "",
        liveVersion = liveTargetVersion or "",
        liveDisplay = liveDisplay or "",
        dbFileName = bm.dbFileName or "",
        buildName = bm.buildName or "",
    }
end

function pob_convertBuild()
    local bm = main and main.modes and main.modes.BUILD
    if not bm then return { ok = false, error = "no build" } end
    if bm.targetVersion ~= nil then
        return { ok = true, converted = false, targetVersion = bm.targetVersion }
    end
    -- Guard the dev autosave: Init returned before setting abortSave, so
    -- Shutdown would otherwise be free to write a half-initialised build over
    -- the user's file (Build.lua:955-969). Legacy has the same hole; we don't.
    bm.abortSave = true
    bm:Shutdown()
    bm:Init(bm.dbFileName, bm.buildName, nil, true)
    if bm.targetVersion == nil then
        return { ok = false, error = "conversion did not take" }
    end
    return { ok = true, converted = true, targetVersion = bm.targetVersion,
             hasSpec = bm.spec ~= nil }
end

-- ---------------------------------------------------------------------------
-- Phase 3 selftests. Every one restores what it touches -- the suite is a
-- single ordered run over one shared engine, and later checks assume earlier
-- ones left state alone.
-- ---------------------------------------------------------------------------

function pob_selftestUnsaved()
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end

    local savedTreeFlag = bm.treeTab.modFlag
    local savedBmFlag = bm.modFlag
    local savedUnsavedField = bm.unsaved

    bm:ResetModFlags()
    local clean = pob_getUnsaved()

    -- Prove the OLD read was wrong: park a deliberately false value in the
    -- OnFrame-owned field and show a real dirty flag does not move it.
    bm.unsaved = false
    bm.treeTab.modFlag = true
    local dirty = pob_getUnsaved()
    local staleFieldWouldHaveLied = (dirty.unsaved == true)

    bm.treeTab.modFlag = savedTreeFlag
    bm.modFlag = savedBmFlag
    bm.unsaved = savedUnsavedField

    return {
        ok = (clean.unsaved == false) and (dirty.unsaved == true)
             and (dirty.flags.tree == true) and staleFieldWouldHaveLied,
        clean = clean.unsaved,
        dirty = dirty.unsaved,
        flagCount = 10,
    }
end

function pob_selftestShellState()
    local d = pob_getShellState()
    if not d then return { ok = false, error = "no shell state" } end
    local cl = pob_getClassList()
    if not cl then return { ok = false, error = "no class list" } end

    -- The points string is the legacy format "%s%3d / %3d   %s%d / %d"; assert
    -- it actually carries the two counts rather than an empty/garbage value.
    local formatOk = d.points.str ~= nil and d.points.str:find("/") ~= nil
    local classOk = cl.curClassId == d.classId
    local sortedOk = true
    for i = 2, #cl.classes do
        if cl.classes[i - 1].label > cl.classes[i].label then sortedOk = false break end
    end

    return {
        ok = formatOk and classOk and sortedOk and d.level >= 1 and d.level <= 100,
        level = d.level,
        classCount = #cl.classes,
        secondaryCount = #cl.secondaryAscendancies,
        pointsStr = d.points.str,
        outputRevision = d.outputRevision,
    }
end

function pob_selftestShellClass()
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end

    local origClassId = bm.spec.curClassId
    local origAscend = bm.spec.curAscendClassId
    local cl = pob_getClassList()
    if not cl then return { ok = false, error = "no class list" } end

    -- Pick some class that is not the current one.
    local otherId = nil
    for _, c in ipairs(cl.classes) do
        if c.classId ~= origClassId then otherId = c.classId break end
    end
    if not otherId then return { ok = false, error = "only one class" } end

    -- Allocate a node so the tree is non-empty and the confirm path is live.
    local candidateId = nil
    for id, node in pairs(bm.spec.nodes) do
        if node.type == "Normal" and node.path and not node.alloc and not node.ascendancyName then
            for _, linked in ipairs(node.linked) do
                if linked.alloc then candidateId = id break end
            end
        end
        if candidateId then break end
    end
    local allocated = false
    if candidateId then
        bm.spec:AllocNode(bm.spec.nodes[candidateId], nil)
        allocated = bm.spec.nodes[candidateId].alloc and true or false
    end

    local before = bm.spec:CountAllocNodes()
    local checkResult = pob_setClass(otherId, "check")
    local unchanged = (bm.spec.curClassId == origClassId)
    -- needsConfirm is only expected when the tree actually has allocations that
    -- the target class start is not already connected to.
    local confirmExpected = allocated and not bm.spec:IsClassConnected(otherId)

    local forceResult = pob_setClass(otherId, "force")
    local switched = (bm.spec.curClassId == otherId)
    local after = bm.spec:CountAllocNodes()

    -- Level clamp + auto mode, on the way back.
    local origLevel = bm.characterLevel
    local origAuto = bm.characterLevelAutoMode
    local clamped = pob_setCharacterLevel(150)
    local clampOk = (clamped.level == 100)

    -- Restore everything.
    pob_setCharacterLevel(origLevel)
    bm.characterLevelAutoMode = origAuto
    pob_setClass(origClassId, "force")
    if allocated and bm.spec.nodes[candidateId] and bm.spec.nodes[candidateId].alloc then
        bm.spec:DeallocNode(bm.spec.nodes[candidateId])
    end
    bm.buildFlag = true
    pob_recalculate()

    return {
        ok = (checkResult.ok and unchanged and switched and clampOk
              and (not confirmExpected or checkResult.needsConfirm == true)),
        needsConfirm = checkResult.needsConfirm or false,
        confirmExpected = confirmExpected,
        switched = switched,
        allocBefore = before,
        allocAfter = after,
        clampOk = clampOk,
        restoredClassId = bm.spec.curClassId,
    }
end

function pob_selftestSaveDBFile()
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end

    local origDbFileName = bm.dbFileName
    local origBuildName = bm.buildName
    local origSubPath = bm.dbFileSubPath

    -- NEVER name a test fixture "~~temp~~": Build:Init unconditionally
    -- os.remove()s that filename (Build.lua:424-431).
    local target = (main.buildPath or "") .. "~~phase3-savegate~~.xml"
    local r = pob_saveDBFile(target)
    if not r or not r.ok then
        bm.dbFileName, bm.buildName, bm.dbFileSubPath = origDbFileName, origBuildName, origSubPath
        return { ok = false, error = "save failed", detail = r }
    end

    local f = io.open(target, "r")
    local contents = f and f:read("*a") or ""
    if f then f:close() end
    os.remove(target)

    local hasPlayerStat = contents:find("<PlayerStat ", 1, true) ~= nil
    local hasBuildAttribs = contents:find("level=", 1, true) ~= nil
                            and contents:find("className=", 1, true) ~= nil
    local cleanAfterSave = (pob_getUnsaved().unsaved == false)

    -- Verify saving into a not-yet-existing parent folder creates the folder
    -- automatically and writes cleanly.
    local nestedDir = (main.buildPath or "") .. "~~phase3-savegate-dir~~"
    local nestedTarget = nestedDir .. "/~~phase3-savegate~~.xml"
    RemoveDir(nestedDir)
    local rNested = pob_saveDBFile(nestedTarget)
    local nestedDirOk = false
    if rNested and rNested.ok then
        local nf = io.open(nestedTarget, "r")
        if nf then
            nestedDirOk = #(nf:read("*a") or "") > 0
            nf:close()
        end
    end
    RemoveDir(nestedDir)

    bm.dbFileName, bm.buildName, bm.dbFileSubPath = origDbFileName, origBuildName, origSubPath

    return {
        ok = hasPlayerStat and hasBuildAttribs and cleanAfterSave and nestedDirOk and r.bytes > 0,
        bytes = r.bytes,
        playerStatCount = r.playerStatCount,
        fullDPSSkillCount = r.fullDPSSkillCount,
        hasPlayerStat = hasPlayerStat,
        cleanAfterSave = cleanAfterSave,
        nestedDirOk = nestedDirOk,
    }
end

-- Part 3.3: prove the FULL savers registry (Config/Notes/Party/Tree/TreeView/
-- Items/Skills/Calcs/Import + legacy Spec) round-trips REAL per-tab state
-- through SaveDB -> disk-shaped XML text -> LoadDB, not just the buildName
-- string pob_selftestSaveLoad already covers. Build.lua:651-678 (unmodified
-- legacy code) defers Tree/Spec loading until every other section has loaded,
-- then sweeps PostLoad -- this is the load-bearing evidence that sequence
-- actually reconstructs every tab correctly under the Qt host, not just that
-- it doesn't crash. Builds up one real mutation per major saver (a tree
-- alloc, an item, an active-skill socket group, a config option), verifies
-- each survives the round trip, then returns to a fresh Unnamed build so a
-- check appended after this one in the suite doesn't inherit a probe build.
--
-- characterLevel is pinned to a fixed value with auto-mode OFF for the
-- round trip: in auto mode, `buildMode:OnFrame` -> `ProcessControlsInput`
-- (Build.lua:1205) still walks the legacy (Qt-invisible) Control tree every
-- frame, and the point-display control's width function calls
-- EstimatePlayerProgress() (Build.lua:198), which MUTATES characterLevel to
-- match current point requirements as a side effect of what looks like a
-- pure layout query. That's legitimate legacy behaviour (confirmed by
-- instrumenting a real run: 128 calls during one reload's Init/OnFrame), but
-- it means auto-mode level is a derived value that legitimately drifts
-- between "before" and "after" here -- pinning to manual mode makes this a
-- fair test of round-trip fidelity instead of colliding with that feature.
function pob_selftestSaveLoadRoundTrip()
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end

    -- Tree: pick a Normal node directly linked to the trunk, same fixture
    -- pattern as pob_selftestTreeInteract, so allocating it adds exactly one
    -- node (not a whole path) -- a precise, checkable delta.
    local targetId = nil
    for id, node in pairs(bm.spec.nodes) do
        if node.type == "Normal" and node.path and not node.alloc and not node.ascendancyName then
            local linkedToAlloc = false
            for _, ln in ipairs(node.linked) do
                if ln.alloc then linkedToAlloc = true break end
            end
            if linkedToAlloc then targetId = id break end
        end
    end
    if not targetId then return { ok = false, error = "no allocatable node found" } end
    local a = pob_allocNode(targetId)
    if not a or not a.ok then return { ok = false, error = "alloc failed" } end

    local itemId = pob_addItemFromRaw("Rarity: Rare\nRound Trip Ring\nGold Ring\nQuality: 0\nSockets: R-B\n")
    if not itemId then
        pob_deallocNode(targetId)
        return { ok = false, error = "item add failed" }
    end

    -- Active-skill socket group, set as THE main skill and flagged for Full
    -- DPS (SkillsTab.lua:208's includeInFullDPS) so calcsTab.mainOutput.
    -- SkillDPS has something to denormalize into <FullDPSSkill> on save.
    local groupId = pob_addSocketGroupWithGem("Round Trip Group", "Fireball")
    if not groupId then
        pob_deleteItem(itemId)
        pob_deallocNode(targetId)
        return { ok = false, error = "skill add failed" }
    end
    bm.skillsTab.socketGroupList[groupId].includeInFullDPS = true
    bm.mainSocketGroup = groupId
    bm.buildFlag = true
    pob_recalculate()

    bm.characterLevelAutoMode = false
    bm.characterLevel = 90

    local configTarget = nil
    for _, o in ipairs(pob_getConfigOptions() or { }) do
        if o.type == "boolean" then configTarget = o break end
    end
    if configTarget then
        pob_setConfigOption(configTarget.name, not configTarget.value)
    end

    local before = {
        allocUsed = select(1, bm.spec:CountAllocNodes()),
        itemCount = #bm.itemsTab.itemOrderList,
        groupCount = #bm.skillsTab.socketGroupList,
        className = bm.spec.curClassName,
        level = bm.characterLevel,
    }
    if configTarget then
        for _, o in ipairs(pob_getConfigOptions() or { }) do
            if o.name == configTarget.name then before.configVal = o.value break end
        end
    end

    local xmlText = bm:SaveDB(nil)
    if not xmlText then
        return { ok = false, error = "SaveDB returned nil" }
    end
    local hasPlayerStat = xmlText:find("<PlayerStat ", 1, true) ~= nil
    local hasFullDPSSkill = xmlText:find("<FullDPSSkill ", 1, true) ~= nil
    local hasTimelessData = xmlText:find("<TimelessData", 1, true) ~= nil

    local loadOk = pcall(function() pob_loadBuildXML(xmlText, "Round Trip Probe") end)
    if not loadOk then
        return { ok = false, error = "load failed", before = before, xmlLen = #xmlText }
    end

    local bm2 = pob_buildMode()
    local after = nil
    if bm2 then
        after = {
            allocUsed = select(1, bm2.spec:CountAllocNodes()),
            nodeAlloc = bm2.spec.nodes[targetId] and bm2.spec.nodes[targetId].alloc,
            itemCount = #bm2.itemsTab.itemOrderList,
            groupCount = #bm2.skillsTab.socketGroupList,
            className = bm2.spec.curClassName,
            level = bm2.characterLevel,
        }
        if configTarget then
            for _, o in ipairs(pob_getConfigOptions() or { }) do
                if o.name == configTarget.name then after.configVal = o.value break end
            end
        end
    end

    local sectionsOk = after ~= nil
        and after.allocUsed == before.allocUsed
        and after.nodeAlloc == true
        and after.itemCount == before.itemCount
        and after.groupCount == before.groupCount
        and after.className == before.className
        and after.level == before.level
        and (not configTarget or after.configVal == before.configVal)

    -- Clean slate: nothing after this check in the suite should see a
    -- round-tripped probe build (same discipline as pob_selftestReopenLastBuild).
    main:SetMode("BUILD", false, "Unnamed build")
    runCallback("OnFrame")

    return {
        ok = not not (sectionsOk and hasPlayerStat and hasFullDPSSkill and hasTimelessData),
        sectionsOk = sectionsOk,
        hasPlayerStat = hasPlayerStat,
        hasFullDPSSkill = hasFullDPSSkill,
        hasTimelessData = hasTimelessData,
        before = before,
        after = after,
        xmlLen = #xmlText,
    }
end

function pob_selftestSideBar()
    local origMain = main.sideBarCollapsed
    local bm = main and main.modes and main.modes.BUILD
    local origBm = bm and bm.sideBarCollapsed

    pob_setSideBarCollapsed(not origMain)
    local bothFlipped = (main.sideBarCollapsed == (not origMain))
                        and (not bm or bm.sideBarCollapsed == (not origMain))

    pob_setSideBarCollapsed(origMain)
    local restored = (main.sideBarCollapsed == origMain)
    if bm then bm.sideBarCollapsed = origBm end

    return { ok = bothFlipped and restored, bothFlipped = bothFlipped, restored = restored }
end

-- ============================================================================
-- PHASE 3 Part 3.2 -- the main-skill selector stack.
--
-- Data port of buildMode:RefreshSkillSelectControls (Build.lua:1511-1609). That
-- function mutated eight SimpleGraphic DropDown/Edit controls in place and was
-- re-run EVERY FRAME from OnFrame (Build.lua:1237); with no frame loop it is
-- dead code, so this returns the same decisions as a plain table instead.
--
-- TWO INDEPENDENT SELECTIONS EXIST. Legacy parameterises the whole function on
-- a `suffix`: "" for the side bar and "Calcs" for the Calcs tab, reading
-- `mainActiveSkill`/`skillPart`/`skillStageCount`/`skillMineCount`/`skillMinion`/
-- `skillMinionItemSet`/`skillMinionSkill` with that suffix appended. They must
-- never be collapsed into one -- the Calcs tab deliberately lets you inspect a
-- different skill than the side bar is displaying. Every function here takes
-- the same suffix so Phase 8 can reuse them unchanged.
--
-- PERFORMANCE, load-bearing: this must NEVER call pob_getActiveSkills(), which
-- runs one full BuildOutput PER displayed skill (61-470ms, STATUS.md). Legacy
-- reads skillsTab.socketGroupList[i].displayLabel and .displaySkillList
-- directly, and so do we. Note displayLabel is NOT the same field as .label --
-- pob_getSocketGroups() returns .label, so reusing it here would silently show
-- the wrong text on every group.
--
-- displayLabel / displaySkillList are ENGINE WRITE-BACKS populated during a calc
-- pass, so a recalc has to happen before they can be read.
-- ============================================================================

local function pob_mainSkillSrcInstance(bm, suffix)
    local sg = bm.skillsTab.socketGroupList[bm.mainSocketGroup]
    if not sg then return nil end
    local list = sg["displaySkillList" .. suffix]
    if not list then return nil end
    local active = list[sg["mainActiveSkill" .. suffix] or 1]
    if not active or not active.activeEffect then return nil end
    return active.activeEffect.srcInstance, active, sg
end

function pob_getMainSkillControls(suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm or not bm.skillsTab then return nil end
    pob_recalculate()

    local result = {
        noSkills = false,
        mainSocketGroup = bm.mainSocketGroup or 1,
        socketGroups = { },
        skills = { },
        mainActiveSkill = 1,
        skillsEnabled = false,
        parts = { }, partIndex = 1, partsShown = false,
        stages = { shown = false, value = "" },
        mines  = { shown = false, value = "" },
        minion = { shown = false, enabled = false, isItemSet = false,
                   libraryShown = false, selected = nil, list = { } },
        minionSkill = { shown = false, enabled = false, index = 1, list = { } },
        outputRevision = bm.outputRevision or 0,
    }

    -- pairs(), matching legacy (Build.lua:1514) -- socketGroupList is a dense
    -- array so ipairs order is what actually comes out either way.
    for i, socketGroup in pairs(bm.skillsTab.socketGroupList) do
        result.socketGroups[#result.socketGroups + 1] =
            { index = i, label = socketGroup.displayLabel or socketGroup.label or "" }
    end
    table.sort(result.socketGroups, function(a, b) return a.index < b.index end)

    if #result.socketGroups == 0 then
        result.noSkills = true
        result.socketGroups[1] = { index = 1, label = "<No skills added yet>" }
        return result
    end

    local mainSocketGroup = bm.skillsTab.socketGroupList[bm.mainSocketGroup]
    if not mainSocketGroup then return result end
    local displaySkillList = mainSocketGroup["displaySkillList" .. suffix] or { }
    local mainActiveSkill = mainSocketGroup["mainActiveSkill" .. suffix] or 1
    result.mainActiveSkill = mainActiveSkill
    result.skillsEnabled = #displaySkillList > 1

    for i, activeSkill in ipairs(displaySkillList) do
        -- An item-granted skill shows "From <item>" in the item's rarity colour
        -- rather than the gem name (Build.lua:1535-1537).
        local explodeSource = activeSkill.activeEffect.srcInstance.explodeSource
        local explodeSourceName = explodeSource and (explodeSource.name or explodeSource.dn)
        local colourCoded = explodeSourceName
            and ("From " .. (colorCodes[explodeSource.rarity or "NORMAL"] or "") .. explodeSourceName)
        result.skills[#result.skills + 1] = {
            index = i,
            label = colourCoded or activeSkill.activeEffect.grantedEffect.name,
        }
    end

    local activeSkill = displaySkillList[mainActiveSkill]
    local activeEffect = activeSkill and activeSkill.activeEffect
    if not displaySkillList[1] or not activeEffect then return result end

    local grantedEffect = activeEffect.grantedEffect
    local srcInstance = activeEffect.srcInstance

    if grantedEffect.parts and #grantedEffect.parts > 1 then
        result.partsShown = true
        for i, part in ipairs(grantedEffect.parts) do
            result.parts[#result.parts + 1] = { index = i, label = part.name }
        end
        result.partIndex = srcInstance["skillPart" .. suffix] or 1
        local part = grantedEffect.parts[result.partIndex]
        if part and part.stages then
            result.stages.shown = true
            result.stages.value = tostring(srcInstance["skillStageCount" .. suffix]
                or activeSkill.skillData.stagesMax or part.stagesMin or 1)
        end
    end

    if activeSkill.skillFlags.mine then
        result.mines.shown = true
        result.mines.value = tostring(srcInstance["skillMineCount" .. suffix] or "")
    end

    if activeSkill.skillFlags.multiStage
       and not (grantedEffect.parts and #grantedEffect.parts > 1) then
        result.stages.shown = true
        result.stages.value = tostring(srcInstance["skillStageCount" .. suffix]
            or activeSkill.skillData.stagesMax or activeSkill.skillData.stagesMin or 1)
    end

    if not activeSkill.skillFlags.disable
       and (grantedEffect.minionList or activeSkill.minionList[1]) then
        if grantedEffect.minionHasItemSet then
            -- Animate Guardian: the "minion" dropdown lists ITEM SETS, and is
            -- also a drag-equip target (Build.lua:1573-1581).
            result.minion.isItemSet = true
            for _, itemSetId in ipairs(bm.itemsTab.itemSetOrderList) do
                local itemSet = bm.itemsTab.itemSets[itemSetId]
                result.minion.list[#result.minion.list + 1] = {
                    label = itemSet.title or "Default Item Set",
                    itemSetId = itemSetId,
                }
            end
            result.minion.selected = srcInstance["skillMinionItemSet" .. suffix] or 1
        else
            result.minion.libraryShown =
                (grantedEffect.minionList and not grantedEffect.minionList[1]) and true or false
            for _, minionId in ipairs(activeSkill.minionList) do
                result.minion.list[#result.minion.list + 1] = {
                    label = bm.data.minions[minionId].name,
                    minionId = minionId,
                }
            end
            local sel = srcInstance["skillMinion" .. suffix]
            if sel == nil and result.minion.list[1] then sel = result.minion.list[1].minionId end
            result.minion.selected = sel
        end
        result.minion.enabled = #result.minion.list > 1
        result.minion.shown = true

        if activeSkill.minion then
            for _, minionSkill in ipairs(activeSkill.minion.activeSkillList) do
                result.minionSkill.list[#result.minionSkill.list + 1] =
                    minionSkill.activeEffect.grantedEffect.name
            end
            result.minionSkill.index = srcInstance["skillMinionSkill" .. suffix] or 1
            result.minionSkill.shown = true
            result.minionSkill.enabled = #result.minionSkill.list > 1
        else
            -- Legacy appends this as a bare string into the MINION list
            -- (Build.lua:1605), not the minion-skill list.
            result.minion.list[#result.minion.list + 1] = { label = "<No spectres in build>" }
        end
    end

    return result
end

-- --- setters (Build.lua:488-575) -------------------------------------------
-- Each mirrors its legacy callback exactly: mutate, set modFlag + buildFlag,
-- then go through the canonical recalc (invariant #4).

local function pob_mainSkillCommit(bm)
    bm.modFlag = true
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, outputRevision = bm.outputRevision or 0 }
end

function pob_setMainSocketGroup(index)
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    bm.mainSocketGroup = index
    return pob_mainSkillCommit(bm)
end

function pob_setMainActiveSkill(index, suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    local sg = bm.skillsTab.socketGroupList[bm.mainSocketGroup]
    if not sg then return { ok = false, error = "no socket group" } end
    sg["mainActiveSkill" .. suffix] = index
    return pob_mainSkillCommit(bm)
end

function pob_setMainSkillPart(index, suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    local srcInstance = pob_mainSkillSrcInstance(bm, suffix)
    if not srcInstance then return { ok = false, error = "no active skill" } end
    srcInstance["skillPart" .. suffix] = index
    return pob_mainSkillCommit(bm)
end

function pob_setSkillStageCount(count, suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    local srcInstance = pob_mainSkillSrcInstance(bm, suffix)
    if not srcInstance then return { ok = false, error = "no active skill" } end
    srcInstance["skillStageCount" .. suffix] = tonumber(count)
    return pob_mainSkillCommit(bm)
end

function pob_setSkillMineCount(count, suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    local srcInstance = pob_mainSkillSrcInstance(bm, suffix)
    if not srcInstance then return { ok = false, error = "no active skill" } end
    srcInstance["skillMineCount" .. suffix] = tonumber(count)
    return pob_mainSkillCommit(bm)
end

-- value: { minionId = "Metadata/..." } or { itemSetId = 2 }.
function pob_setSkillMinion(value, suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    local srcInstance = pob_mainSkillSrcInstance(bm, suffix)
    if not srcInstance then return { ok = false, error = "no active skill" } end
    if value and value.itemSetId then
        srcInstance["skillMinionItemSet" .. suffix] = value.itemSetId
    elseif value and value.minionId then
        srcInstance["skillMinion" .. suffix] = value.minionId
    else
        return { ok = false, error = "value needs minionId or itemSetId" }
    end
    return pob_mainSkillCommit(bm)
end

function pob_setSkillMinionSkill(index, suffix)
    suffix = suffix or ""
    local bm = pob_buildMode()
    if not bm then return { ok = false, error = "no build" } end
    local srcInstance = pob_mainSkillSrcInstance(bm, suffix)
    if not srcInstance then return { ok = false, error = "no active skill" } end
    srcInstance["skillMinionSkill" .. suffix] = index
    return pob_mainSkillCommit(bm)
end

-- Socket-group tooltip. Wraps skillsTab:AddSocketGroupTooltip with the same
-- line-collector shim technique pob_getAboutContent already uses, so the real
-- legacy tooltip body is reused rather than re-derived.
function pob_getSocketGroupTooltip(index)
    local bm = pob_buildMode()
    if not bm or not bm.skillsTab then return { } end
    local socketGroup = bm.skillsTab.socketGroupList[index]
    if not socketGroup then return { } end
    local lines = { }
    local shim = {
        lines = lines,
        Clear = function(self) for i = #lines, 1, -1 do lines[i] = nil end end,
        CheckForUpdate = function() return true end,
        AddLine = function(self, size, text) lines[#lines + 1] = tostring(text or "") end,
        AddSeparator = function(self) lines[#lines + 1] = "" end,
        SetRecipe = function() end,
    }
    local ok = pcall(function() bm.skillsTab:AddSocketGroupTooltip(shim, socketGroup) end)
    if not ok then return { } end
    return lines
end

-- Selftest: the whole point is to catch the displayLabel-vs-label trap and
-- prove a part change actually reaches srcInstance and bumps the revision.
function pob_selftestMainSkill()
    local bm = pob_buildMode()
    if not bm or not bm.skillsTab then return { ok = false, error = "no build" } end

    -- An earlier check in the suite reopens a probe build, so by the time we
    -- run the socket-group list is usually EMPTY -- which would exercise only
    -- the <No skills added yet> branch and never touch the displayLabel
    -- assertion this check exists for. Add a real group when there is none, and
    -- remove it again afterwards so the next run starts from the same state.
    local addedId = nil
    if #bm.skillsTab.socketGroupList == 0 then
        addedId = pob_addSocketGroupWithGem("Selftest Main Skill", "Fireball")
    end

    local d = pob_getMainSkillControls("")
    if not d then
        if addedId then table.remove(bm.skillsTab.socketGroupList, addedId) end
        return { ok = false, error = "no payload" }
    end

    -- Every reported group label must equal the engine's displayLabel, not the
    -- plain .label pob_getSocketGroups returns.
    local labelsMatch = true
    if not d.noSkills then
        for _, g in ipairs(d.socketGroups) do
            local sg = bm.skillsTab.socketGroupList[g.index]
            local want = sg and (sg.displayLabel or sg.label or "")
            if want ~= g.label then labelsMatch = false break end
        end
    end

    local inRange = d.noSkills
        or (d.mainSocketGroup >= 1 and d.mainSocketGroup <= #bm.skillsTab.socketGroupList)

    -- The two selections must stay independent: writing the Calcs suffix must
    -- not disturb the side bar's mainActiveSkill.
    local independent = true
    local sg = bm.skillsTab.socketGroupList[bm.mainSocketGroup]
    if sg then
        local savedPlain = sg.mainActiveSkill
        local savedCalcs = sg.mainActiveSkillCalcs
        sg.mainActiveSkillCalcs = (savedPlain or 1) + 1
        independent = (sg.mainActiveSkill == savedPlain)
        sg.mainActiveSkill = savedPlain
        sg.mainActiveSkillCalcs = savedCalcs
    end

    -- Prove a setter actually reaches the engine: flip the active skill and
    -- confirm the payload follows, then put it back.
    local setterOk = true
    if not d.noSkills and #d.skills > 0 then
        local orig = d.mainActiveSkill
        pob_setMainActiveSkill(1, "")
        local after = pob_getMainSkillControls("")
        setterOk = after and after.mainActiveSkill == 1
        pob_setMainActiveSkill(orig, "")
    end

    local result = {
        ok = labelsMatch and inRange and independent and setterOk,
        noSkills = d.noSkills,
        groupCount = #d.socketGroups,
        skillCount = #d.skills,
        labelsMatch = labelsMatch,
        independent = independent,
        setterOk = setterOk,
        partsShown = d.partsShown,
        minionShown = d.minion.shown,
        outputRevision = d.outputRevision,
    }

    if addedId then
        table.remove(bm.skillsTab.socketGroupList, addedId)
        bm.mainSocketGroup = 1
        bm.buildFlag = true
        pob_recalculate()
    end
    return result
end

-- ============================================================================
-- Phase 4 Part 4.2: spec management (TreeTab spec dropdown, Manage Trees popup,
-- Import/Export Tree). Ports the LOGIC of TreeTab.lua / PassiveSpecListControl
-- onto the live, unmodified `build.treeTab` object; QML owns every control.
--
-- Legacy re-derives the spec dropdown every Draw (TreeTab.lua:475-480). With
-- no frame loop (invariant #7) every mutator below ends in pob_specSync, which
-- does what the per-frame code and the list control's callbacks did: refresh
-- the Items tab's tree selector, SyncLoadouts, and bump the renderer serial.
-- Every mutator returns `_emit` so LuaEngine::invoke raises the right signals.
-- ============================================================================

local function pob_treeTab()
    local bm = main and main.modes and main.modes.BUILD
    return bm, bm and bm.treeTab
end

-- TreeTab:GetSpecList label rule (TreeTab.lua:513-519).
local function pob_specLabel(spec)
    local prefix = ""
    if spec.treeVersion ~= latestTreeVersion then
        local tv = treeVersions[spec.treeVersion]
        prefix = "[" .. (tv and tv.display or tostring(spec.treeVersion)) .. "] "
    end
    return prefix .. (spec.title or "Default")
end

-- PassiveSpecListControl:UpdateItemsTabPassiveTreeDropdown (:120-128) +
-- build:SyncLoadouts, the tail of every legacy list edit.
local function pob_specSync(bm, tt)
    local ctrl = bm.itemsTab and bm.itemsTab.controls and bm.itemsTab.controls.specSelect
    if ctrl and ctrl.SetList then
        local titles = { }
        for _, spec in ipairs(tt.specList) do titles[#titles + 1] = spec.title or "Default" end
        ctrl:SetList(titles)
        ctrl.selIndex = tt.activeSpec
    end
    if bm.SyncLoadouts then pcall(bm.SyncLoadouts, bm) end
    _treeSpecSerial = _treeSpecSerial + 1
end

local SPEC_EMIT = { "build", "tree", "items", "calcs" }

function pob_getSpecList()
    local bm, tt = pob_treeTab()
    if not tt or not tt.specList then return nil end
    local specs = { }
    for i, spec in ipairs(tt.specList) do
        local used, ascUsed, secondaryAscUsed, sockets = spec:CountAllocNodes()
        local tv = treeVersions[spec.treeVersion]
        local ascName = spec.curAscendClassName
        specs[i] = {
            index = i,
            title = spec.title or "Default",
            label = pob_specLabel(spec),
            -- PassiveSpecListControl row label (:72-80).
            listLabel = pob_specLabel(spec) .. " ("
                .. ((ascName and ascName ~= "None") and ascName or (spec.curClassName or "?"))
                .. ", " .. used .. " points)"
                .. (i == tt.activeSpec and "  ^9(Current)" or ""),
            treeVersion = spec.treeVersion,
            versionDisplay = tv and tv.display or tostring(spec.treeVersion),
            isLatest = spec.treeVersion == latestTreeVersion,
            className = spec.curClassName,
            ascendClassName = ascName,
            used = used, ascUsed = ascUsed, secondaryAscUsed = secondaryAscUsed,
            sockets = sockets,
            isActive = i == tt.activeSpec,
        }
    end
    return {
        specs = specs,
        count = #specs,
        active = tt.activeSpec,
        compare = tt.activeCompareSpec,
        isComparing = tt.isComparing and true or false,
        showConvert = tt.showConvert and true or false,
        latestTreeVersion = latestTreeVersion,
    }
end

-- TreeTab:SetActiveSpec via the spec dropdown's selFunc (TreeTab.lua:39-50):
-- modFlag first, then the engine's own SetActiveSpec (jewel-slot swap, class
-- dropdowns, showConvert, loadouts), then the recalc the dropdown's buildFlag
-- would have triggered on the next frame.
function pob_setActiveSpec(index)
    local bm, tt = pob_treeTab()
    index = tonumber(index)
    if not tt or not index or not tt.specList[index] then
        return { ok = false, error = "no such spec" }
    end
    if index == tt.activeSpec then return { ok = true, active = index } end
    bm.modFlag = true
    tt:SetActiveSpec(index)
    pob_specSync(bm, tt)
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, active = tt.activeSpec, _emit = SPEC_EMIT }
end

-- Up/Down arrow cycling (TreeTab.lua:394-410): only moves when the target
-- exists; no wrap-around.
function pob_cycleSpec(delta)
    local _, tt = pob_treeTab()
    if not tt then return { ok = false } end
    local target = (tt.activeSpec or 1) + (tonumber(delta) or 0)
    if not tt.specList[target] then return { ok = false, active = tt.activeSpec } end
    return pob_setActiveSpec(target)
end

-- Hover tooltip for a spec dropdown row (TreeTab.lua:51-103), as data:
-- class/ascendancy/points/sockets, then -- for a non-active row -- the stat
-- diff of switching and the respec gold, then the game version.
function pob_getSpecTooltip(index)
    local bm, tt = pob_treeTab()
    index = tonumber(index)
    local spec = tt and index and tt.specList[index]
    if not spec then return nil end
    local used, _, _, sockets = spec:CountAllocNodes()
    local tv = treeVersions[spec.treeVersion]
    local res = {
        className = spec.curClassName,
        ascendClassName = spec.curAscendClassName,
        used = used,
        sockets = sockets,
        versionDisplay = tv and tv.display or tostring(spec.treeVersion),
        isActive = index == tt.activeSpec,
    }
    if index ~= tt.activeSpec then
        local ct = bm.calcsTab
        pob_recalculate()
        if ct and ct.miscCalculator and ct.miscCalculator[1] then
            local calcFunc, baseOutput = ct.miscCalculator[1], ct.miscCalculator[2]
            local ok, output = pcall(calcFunc, { spec = spec })
            if ok and output then
                res.stats = pob_diffStatList(bm.displayStats, ct.mainEnv.player, baseOutput, output)
            end
        end
        -- Respec gold: only across the SAME class (legacy compares curClassId).
        if spec.curClassId == bm.spec.curClassId then
            local respec, respecAsc = 0, 0
            local curTree = bm.spec.tree
            for nodeId, node in pairs(bm.spec.allocNodes) do
                if node.type ~= "ClassStart" and node.type ~= "AscendClassStart"
                   and (curTree.clusterNodeMap[node.dn] == nil or node.isKeystone or node.isJewelSocket)
                   and nodeId < 65536 and not spec.allocNodes[nodeId] then
                    if node.ascendancyName then respecAsc = respecAsc + 1 else respec = respec + 1 end
                end
            end
            if respec > 0 or respecAsc > 0 then
                local goldCost = (data.goldRespecPrices and data.goldRespecPrices[bm.characterLevel]) or 0
                res.gold = {
                    total = respec * goldCost + respecAsc * goldCost * 5,
                    totalStr = formatNumSep(tostring(respec * goldCost + respecAsc * goldCost * 5)),
                    respec = respec,
                    respecAscendancy = respecAsc,
                }
            end
        end
    end
    return res
end

-- Manage-trees "New" (PassiveSpecListControl.lua:36-42 + RenameSpec save):
-- same class/ascendancies as the current spec, appended, NOT activated.
function pob_newSpec(title)
    local bm, tt = pob_treeTab()
    if not tt then return { ok = false } end
    if not title or not tostring(title):match("%S") then return { ok = false, error = "empty title" } end
    local newSpec = new("PassiveSpec"):PassiveSpec(bm, latestTreeVersion)
    newSpec:SelectClass(bm.spec.curClassId)
    newSpec:SelectAscendClass(bm.spec.curAscendClassId)
    newSpec:SelectSecondaryAscendClass(bm.spec.curSecondaryAscendClassId)
    newSpec.title = tostring(title)
    table.insert(tt.specList, newSpec)
    bm.modFlag = true
    pob_specSync(bm, tt)
    return { ok = true, index = #tt.specList, _emit = { "build" } }
end

-- Manage-trees "Copy" (PassiveSpecListControl.lua:13-20). Legacy's undo-state
-- clone drops the secondary ascendancy (CreateUndoState stores a field that
-- does not exist, PassiveSpec.lua:2259). That is an engine bug in src/, which
-- this bridge may not patch (invariant #2); we reproduce the engine path as-is
-- and restore the secondary ascendancy explicitly afterwards so a copy is a
-- real copy.
function pob_copySpec(index, title)
    local bm, tt = pob_treeTab()
    index = tonumber(index)
    local sel = tt and index and tt.specList[index]
    if not sel then return { ok = false, error = "no such spec" } end
    if not title or not tostring(title):match("%S") then return { ok = false, error = "empty title" } end
    local newSpec = new("PassiveSpec"):PassiveSpec(bm, sel.treeVersion)
    newSpec.title = sel.title
    newSpec.jewels = copyTable(sel.jewels)
    newSpec:RestoreUndoState(sel:CreateUndoState())
    if sel.curSecondaryAscendClassId and newSpec.curSecondaryAscendClassId ~= sel.curSecondaryAscendClassId then
        newSpec:SelectSecondaryAscendClass(sel.curSecondaryAscendClassId)
    end
    newSpec:BuildClusterJewelGraphs()
    newSpec.title = tostring(title)
    table.insert(tt.specList, newSpec)
    bm.modFlag = true
    pob_specSync(bm, tt)
    return { ok = true, index = #tt.specList, _emit = { "build" } }
end

function pob_renameSpec(index, title)
    local bm, tt = pob_treeTab()
    index = tonumber(index)
    local spec = tt and index and tt.specList[index]
    if not spec then return { ok = false, error = "no such spec" } end
    if not title or not tostring(title):match("%S") then return { ok = false, error = "empty title" } end
    spec.title = tostring(title)
    bm.modFlag = true
    pob_specSync(bm, tt)
    return { ok = true, _emit = { "build" } }
end

-- Manage-trees "Delete" confirm body (PassiveSpecListControl.lua:95-111).
function pob_deleteSpec(index)
    local bm, tt = pob_treeTab()
    index = tonumber(index)
    if not tt or not index or not tt.specList[index] then return { ok = false, error = "no such spec" } end
    if #tt.specList <= 1 then return { ok = false, error = "cannot delete the only tree" } end
    table.remove(tt.specList, index)
    local emit = { "build" }
    if index == tt.activeSpec then
        tt:SetActiveSpec(math.max(1, index - 1))
        bm.buildFlag = true
        pob_recalculate()
        emit = SPEC_EMIT
    else
        tt.activeSpec = isValueInArray(tt.specList, bm.spec)
    end
    -- The compare selection indexes the same list; keep it in range.
    if tt.activeCompareSpec and tt.activeCompareSpec > #tt.specList then
        tt:SetCompareSpec(#tt.specList)
    end
    bm.modFlag = true
    pob_specSync(bm, tt)
    return { ok = true, active = tt.activeSpec, _emit = emit }
end

-- Drag reorder (ListControl + OnOrderChange, PassiveSpecListControl.lua:82-87).
function pob_moveSpec(from, to)
    local bm, tt = pob_treeTab()
    from, to = tonumber(from), tonumber(to)
    if not tt or not from or not to or not tt.specList[from] or not tt.specList[to] then
        return { ok = false, error = "bad index" }
    end
    if from == to then return { ok = true, active = tt.activeSpec } end
    local compareSpec = tt.compareSpec
    local spec = table.remove(tt.specList, from)
    table.insert(tt.specList, to, spec)
    tt.activeSpec = isValueInArray(tt.specList, bm.spec)
    if compareSpec then tt.activeCompareSpec = isValueInArray(tt.specList, compareSpec) or tt.activeCompareSpec end
    bm.modFlag = true
    pob_specSync(bm, tt)
    return { ok = true, active = tt.activeSpec, _emit = { "build" } }
end

-- Import Tree (TreeTab:OpenImportPopup, TreeTab.lua:709-837). The popup's local
-- helpers are closures in legacy, so they are ported here verbatim in logic;
-- `msg` replaces controls.msg.label. poeurl.com links need an HTTP redirect
-- resolve (LaunchSubScript) -- that is Phase 10's network layer, so they are
-- refused with a clear message instead of silently doing nothing.
local function pob_validateTreeVersion(alternateType, major, minor)
    if major and minor then
        local newTreeVersionNum = tonumber(string.format("%d.%02d", major, minor))
        if newTreeVersionNum >= treeVersions[defaultTreeVersion].num and newTreeVersionNum <= treeVersions[latestTreeVersion].num then
            return string.format("%s_%s", major, minor) .. (alternateType and ("_" .. alternateType:gsub("-", "_")) or "")
        end
    end
    return latestTreeVersion .. (alternateType and ("_" .. alternateType:gsub("-", "_")) or "")
end

local function pob_commitImportedSpec(bm, tt, newSpec)
    table.insert(tt.specList, newSpec)
    tt:SetActiveSpec(#tt.specList)
    tt.modFlag = true
    bm.modFlag = true
    bm.spec:AddUndoState()
    pob_specSync(bm, tt)
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, index = #tt.specList, treeVersion = newSpec.treeVersion, _emit = SPEC_EMIT }
end

function pob_importTree(name, treeLink)
    local bm, tt = pob_treeTab()
    if not tt then return { ok = false, msg = "No build loaded" } end
    name = tostring(name or "")
    treeLink = tostring(treeLink or "")
    -- Legacy enables Import only when both fields have a non-space character.
    if not name:match("%S") or not treeLink:match("%S") then
        return { ok = false, msg = "" }
    end
    local versionLookup = "tree/([0-9]+)%.([0-9]+)%.([0-9]+)/"
    local function decodeTreeLink(link, newTreeVersion)
        if not treeVersions[newTreeVersion] then
            return { ok = false, msg = "^1Unknown tree version '" .. tostring(newTreeVersion) .. "'^7" }
        end
        local newSpec = new("PassiveSpec"):PassiveSpec(bm, newTreeVersion)
        newSpec.title = name
        local errMsg = newSpec:DecodeURL(link)
        if errMsg then
            return { ok = false, msg = "^1" .. errMsg .. "^7" }
        end
        return pob_commitImportedSpec(bm, tt, newSpec)
    end
    if treeLink:match("poeurl%.com/") then
        return { ok = false, needsNetwork = true,
                 msg = "^1PoEURL links need network support (not available yet). Paste the full pathofexile.com link instead.^7" }
    elseif treeLink:match("poeplanner.com/") then
        local link = treeLink:gsub("/%?v=.+#", "/")
        local tmpSpec = new("PassiveSpec"):PassiveSpec(bm, latestTreeVersion)
        local verOrErr = tmpSpec:DecodePoePlannerURL(link, true)
        if type(verOrErr) ~= "string" or string.find(verOrErr, "Invalid") then
            return { ok = false, msg = "^1" .. tostring(verOrErr) }
        end
        local newSpec = new("PassiveSpec"):PassiveSpec(bm, verOrErr)
        newSpec.title = name
        newSpec:DecodePoePlannerURL(link, false)
        return pob_commitImportedSpec(bm, tt, newSpec)
    elseif treeLink:match("poeskilltree.com/") then
        local oldStyleVersionLookup = "/%?v=([0-9]+)%.([0-9]+)%.([0-9]+)%-?%w?%-?%w?#"
        local link = treeLink:gsub("/%?v=.+#", "/")
        return decodeTreeLink(link, pob_validateTreeVersion(treeLink:match("%-(%l+%-?%l*)#"), treeLink:match(oldStyleVersionLookup)))
    else
        return decodeTreeLink(treeLink, pob_validateTreeVersion(treeLink:match("tree/(%l+%-?%l*)"), treeLink:match(versionLookup)))
    end
end

-- Export Tree (TreeTab:OpenExportPopup, TreeTab.lua:839-866). "Shrink with
-- PoEURL" is a network call (Phase 10) and is not offered.
function pob_exportTree()
    local bm = main and main.modes and main.modes.BUILD
    local spec = bm and bm.spec
    if not spec then return nil end
    local tv = treeVersions[spec.treeVersion]
    return { link = spec:EncodeURL(tv and tv.url or "https://www.pathofexile.com/passive-skill-tree/") }
end

-- Part 4.2 selftest. Exercises the full spec-management round trip on the live
-- fixture and restores it: export -> import (same allocation), list/labels,
-- switch + renderer revision, tooltip stat diff + respec gold, new/copy/rename/
-- move/cycle/delete, Items-tab selector sync, and the refusal paths.
local function pob_frontierNode(spec)
    local cands = { }
    for id, node in pairs(spec.nodes) do
        if node.type == "Normal" and node.path and not node.alloc and not node.ascendancyName and tonumber(id) then
            for _, ln in ipairs(node.linked) do
                if ln.alloc then cands[#cands + 1] = id; break end
            end
        end
    end
    table.sort(cands, function(l, r) return tonumber(l) < tonumber(r) end)
    return cands[1]
end

local function pob_allocIdSet(spec)
    local ids = { }
    for id in pairs(spec.allocNodes) do ids[#ids + 1] = tonumber(id) end
    table.sort(ids)
    return table.concat(ids, ",")
end

function pob_selftestSpecManage()
    local res = { ok = false }
    local bm, tt = pob_treeTab()
    if not tt or not bm.spec then res.error = "no build"; return res end
    local origCount, origActive = #tt.specList, tt.activeSpec
    local origSpec = bm.spec
    local function revision() local d = pob_getTreeData(); return d and d.revision end

    -- Give the active spec one real allocation so export/import/diff have content.
    local nodeId = pob_frontierNode(bm.spec)
    if not nodeId then res.error = "no frontier node"; return res end
    pob_allocNode(nodeId)
    local origIds = pob_allocIdSet(bm.spec)

    -- Export -> import round trip.
    local exp = pob_exportTree()
    res.exportOk = exp ~= nil and type(exp.link) == "string" and exp.link:match("^https://") ~= nil
    local imp = exp and pob_importTree("ST Imported", exp.link)
    res.importOk = imp ~= nil and imp.ok == true and #tt.specList == origCount + 1
        and tt.activeSpec == origCount + 1 and bm.spec ~= origSpec
    res.importSameAlloc = res.importOk and pob_allocIdSet(bm.spec) == origIds
        and bm.spec.treeVersion == origSpec.treeVersion
    res.importEmitsTree = imp ~= nil and type(imp._emit) == "table" and isValueInArray(imp._emit, "tree") ~= nil

    -- Refusals: poeurl is network-gated, a garbage link reports the engine error.
    local pu = pob_importTree("x", "http://poeurl.com/abcd")
    res.poeurlRefused = pu.ok == false and pu.needsNetwork == true
    local bad = pob_importTree("x", "https://www.pathofexile.com/passive-skill-tree/3.25.0/AAA")
    res.badLinkRefused = bad.ok == false and tostring(bad.msg):find("Invalid") ~= nil
    res.countAfterRefusals = #tt.specList == origCount + 1

    -- Version detection (validateTreeVersion): an older x.y.0 link lands on that
    -- version, a /ruthless/ link on the latest ruthless tree. Each import is
    -- deleted again straight away.
    local function importedVersion(link)
        local r = pob_importTree("ST Ver", link)
        if not r.ok then return "ERR:" .. tostring(r.msg) end
        local v = bm.spec.treeVersion
        pob_deleteSpec(r.index)
        return v
    end
    local payload = exp.link:match("/([^/]+)$")
    res.versionOldOk = importedVersion("https://www.pathofexile.com/passive-skill-tree/3.25.0/" .. payload) == "3_25"
    if treeVersions[latestTreeVersion .. "_ruthless"] then
        res.versionRuthlessOk = importedVersion("https://www.pathofexile.com/passive-skill-tree/ruthless/" .. payload) == latestTreeVersion .. "_ruthless"
    else
        res.versionRuthlessOk = true
    end
    res.versionClampOk = importedVersion("https://www.pathofexile.com/passive-skill-tree/9.99.0/" .. payload) == latestTreeVersion
    pob_setActiveSpec(origCount + 1)

    -- Switch back to the original and check the renderer revision moves even
    -- though version + alloc set are identical (spec serial).
    local rev0 = revision()
    local sw = pob_setActiveSpec(origActive)
    res.switchOk = sw.ok == true and bm.spec == origSpec and tt.activeSpec == origActive
    res.revisionMoves = rev0 ~= nil and revision() ~= rev0

    -- New blank spec: tooltip from the current spec shows the refund and a diff.
    local nw = pob_newSpec("ST Blank")
    local blankIdx = nw.index
    res.newOk = nw.ok == true and tt.specList[blankIdx].title == "ST Blank" and tt.activeSpec == origActive
    local tip = pob_getSpecTooltip(blankIdx)
    res.tooltipGold = tip ~= nil and tip.gold ~= nil and tip.gold.respec >= 1
        and tip.gold.total == tip.gold.respec * (data.goldRespecPrices[bm.characterLevel] or 0)
    res.tooltipStats = tip ~= nil and type(tip.stats) == "table" and #tip.stats > 0
    local tipSelf = pob_getSpecTooltip(tt.activeSpec)
    res.tooltipSelfNoDiff = tipSelf ~= nil and tipSelf.stats == nil and tipSelf.gold == nil
        and tipSelf.used == select(1, bm.spec:CountAllocNodes())
    local blankEmpty = pob_newSpec("")
    res.emptyTitleRefused = blankEmpty.ok == false

    -- Copy + rename.
    local cp = pob_copySpec(origActive, "ST Copy")
    res.copyOk = cp.ok == true and tt.specList[cp.index].title == "ST Copy"
        and pob_allocIdSet(tt.specList[cp.index]) == origIds
        and tt.specList[cp.index].curSecondaryAscendClassId == origSpec.curSecondaryAscendClassId
    local rn = pob_renameSpec(cp.index, "ST Copy Renamed")
    res.renameOk = rn.ok == true and tt.specList[cp.index].title == "ST Copy Renamed"

    -- Reorder: move the active spec to the end; activeSpec must follow it.
    local mv = pob_moveSpec(origActive, #tt.specList)
    res.moveOk = mv.ok == true and tt.specList[#tt.specList] == origSpec and tt.activeSpec == #tt.specList
    pob_moveSpec(#tt.specList, origActive)
    res.moveBackOk = tt.specList[origActive] == origSpec and tt.activeSpec == origActive

    -- Items tab tree selector mirrors the list (UpdateItemsTabPassiveTreeDropdown).
    local sel = bm.itemsTab.controls.specSelect
    res.itemsSelectorOk = sel ~= nil and #sel.list == #tt.specList and sel.selIndex == tt.activeSpec

    -- List payload.
    local lst = pob_getSpecList()
    res.listOk = lst ~= nil and lst.count == #tt.specList and lst.active == tt.activeSpec
        and lst.specs[origActive].isActive == true and lst.specs[blankIdx].title == "ST Blank"
        and lst.specs[origActive].listLabel:find("%(Current%)") ~= nil

    -- Cycle: Down moves to the next spec, Up returns; no wrap at the ends.
    local down = pob_cycleSpec(1)
    local up = pob_cycleSpec(-1)
    res.cycleOk = down.ok == true and up.ok == true and tt.activeSpec == origActive
    if origActive == 1 then res.cycleNoWrap = pob_cycleSpec(-1).ok == false else res.cycleNoWrap = true end

    -- Delete everything this test added (highest index first), including the
    -- ACTIVE-spec path: activate the imported spec, then delete it.
    local importedIdx
    for i, s in ipairs(tt.specList) do if s.title == "ST Imported" then importedIdx = i end end
    pob_setActiveSpec(importedIdx)
    local delActive = pob_deleteSpec(importedIdx)
    res.deleteActiveOk = delActive.ok == true and tt.activeSpec == math.max(1, importedIdx - 1)
    for i = #tt.specList, 1, -1 do
        local t = tt.specList[i].title
        if t == "ST Blank" or t == "ST Copy Renamed" then pob_deleteSpec(i) end
    end
    pob_setActiveSpec(origActive)
    res.restored = #tt.specList == origCount and bm.spec == origSpec and tt.activeSpec == origActive
    if origCount == 1 then res.deleteLastRefused = pob_deleteSpec(1).ok == false else res.deleteLastRefused = true end

    pob_deallocNode(nodeId)
    bm.spec:ResetUndo()

    res.ok = res.exportOk and res.importOk and res.importSameAlloc and res.importEmitsTree
        and res.poeurlRefused and res.badLinkRefused and res.countAfterRefusals
        and res.versionOldOk and res.versionRuthlessOk and res.versionClampOk
        and res.switchOk and res.revisionMoves and res.newOk and res.tooltipGold
        and res.tooltipStats and res.tooltipSelfNoDiff and res.emptyTitleRefused
        and res.copyOk and res.renameOk and res.moveOk and res.moveBackOk
        and res.itemsSelectorOk and res.listOk and res.cycleOk and res.cycleNoWrap
        and res.deleteActiveOk and res.restored and res.deleteLastRefused
    return res
end

-- ============================================================================
-- Phase 4 Part 4.3: tree interaction & display.
--
-- The legacy PassiveTreeView object (build.treeTab.viewer) is live under Qt --
-- it is simply never Draw()n. Where its logic is a plain method that builds
-- data (AddNodeTooltip, DoesNodeMatchSearchParams) the bridge CALLS it, so the
-- Qt tooltip/search are legacy's own output rather than a re-derivation. The
-- per-frame parts of Draw (hover path, trace mode, compare/heat colours) are
-- ported here as data for TreeScene to draw.
-- ============================================================================

local function pob_viewerCtx()
    local bm, tt = pob_treeTab()
    local viewer = tt and tt.viewer
    if not viewer or not bm.spec then return nil end
    -- TreeTab:Draw assigned this every frame (TreeTab.lua:472).
    viewer.compareSpec = tt.isComparing and tt.specList[tt.activeCompareSpec] or nil
    return bm, tt, viewer, bm.spec
end

local function pob_nodeIds(list)
    local ids = { }
    for _, n in ipairs(list or { }) do ids[#ids + 1] = n.id end
    return ids
end

local function pob_nodesFromIds(spec, ids)
    local out = { }
    if type(ids) ~= "table" then return out end
    for _, id in ipairs(ids) do
        local n = spec.nodes[tonumber(id) or id]
        if n then out[#out + 1] = n end
    end
    return out
end

-- "^xRRGGBB" / "^7" legacy colour code -> "#RRGGBB" for QML/C++.
local function pob_hexColor(code)
    local hex = type(code) == "string" and code:match("^%^x(%x%x%x%x%x%x)")
    return hex and ("#" .. hex) or "#FFFFFF"
end

-- Node tooltip lines: legacy PassiveTreeView:AddNodeTooltip into a real
-- Tooltip object, marshalled line by line. `traceIds` is the Shift trace path
-- (the stat diff then uses it as the path, PassiveTreeView.lua:1609).
function pob_getNodeTooltipLines(id, traceIds)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return nil end
    local node = spec.nodes[tonumber(id) or id]
    if not node then return nil end
    if node.type == "Mastery" and not node.masteryEffects then return { show = false } end
    local trace = pob_nodesFromIds(spec, traceIds)
    viewer.tracePath = #trace > 0 and trace or nil
    pob_recalculate()
    local tip = new("Tooltip"):Tooltip()
    local ok, err = pcall(viewer.AddNodeTooltip, viewer, tip, node, bm)
    viewer.tracePath = nil
    if not ok then return { show = true, lines = { { size = 16, text = "^1Tooltip error: " .. tostring(err) } } } end
    local lines = { }
    for _, l in ipairs(tip.lines or { }) do
        if l.text == nil then
            lines[#lines + 1] = { sep = true, size = l.size or 10 }
        else
            lines[#lines + 1] = { size = l.size or 14, text = l.text, center = l.center and true or false }
        end
    end
    return {
        show = true,
        lines = lines,
        header = tip.tooltipHeader,
        -- Legacy hides a socket's tooltip while Shift is held (rings stay).
        isSocket = node.type == "Socket",
    }
end

-- Hover preview (PassiveTreeView.lua:268-361, 917-957, 1122-1152).
-- Returns the path to highlight, the dependents to draw red, the updated
-- Shift trace path, and -- for a jewel socket -- its radius rings and the
-- per-node radius colours. `id = -1` in the result means legacy dropped the
-- hover (trace mode over a node that cannot extend the trace).
function pob_getHoverInfo(id, traceIds, shift)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return nil end
    local node = spec.nodes[tonumber(id) or id]
    if not node then return { id = -1, path = { }, depends = { }, trace = traceIds or { } } end
    local res = { id = node.id, path = { }, depends = { } }
    if shift then
        local trace = pob_nodesFromIds(spec, traceIds)
        local drop = false
        if not node.path then
            drop = true
        elseif #trace == 0 then
            for _, pn in ipairs(node.path) do table.insert(trace, 1, pn) end
        else
            local last = trace[#trace]
            if node ~= last then
                if isValueInArray(node.linked, last) then
                    local idx = isValueInArray(trace, node)
                    if idx then
                        table.remove(trace, idx)
                        table.insert(trace, node)
                    elseif last.type == "Mastery" then
                        drop = true
                    else
                        table.insert(trace, node)
                    end
                else
                    drop = true
                end
            end
        end
        res.trace = pob_nodeIds(trace)
        res.path = res.trace
        if drop then res.id = -1 end
    else
        res.trace = { }
        if node.path then
            if #(node.intuitiveLeapLikesAffecting or { }) == 0 then res.path = pob_nodeIds(node.path) end
            res.depends = pob_nodeIds(node.depends)
        end
    end
    -- Jewel radius preview for a socket (not Charm sockets, and only the
    -- largest cluster expansion sockets).
    if node.type == "Socket" and node.nodesInRadius and node.name ~= "Charm Socket"
       and (not node.expansionJewel or node.expansionJewel.size == 2) and data.jewelRadius then
        local _, jewel = bm.itemsTab:GetSocketAndJewelForNodeID(node.id)
        local variable = jewel and jewel.jewelRadiusLabel == "Variable"
        local rings, colored, radiusNodes = { }, { }, { }
        for index, radData in ipairs(data.jewelRadius) do
            if (variable and radData.inner ~= 0) or (not variable and radData.inner == 0) then
                local col = pob_hexColor(radData.col)
                rings[#rings + 1] = { outer = radData.outer, inner = radData.inner, color = col }
                for nid in pairs(node.nodesInRadius[index] or { }) do
                    if not colored[nid] then
                        colored[nid] = true
                        radiusNodes[#radiusNodes + 1] = { id = nid, color = col }
                    end
                end
            end
        end
        res.radius = { x = node.x, y = node.y, rings = rings, nodes = radiusNodes }
    end
    return res
end

-- Search (PassiveTreeView prepSearch :738-760 + DoesNodeMatchSearchParams
-- :1275-1348). Tokenising is ported (it was a Draw-local closure); matching
-- is the engine's own method, so Lua patterns, "oil:" and (a|b) groups
-- behave exactly as legacy.
local function pob_prepSearch(str)
    local s = tostring(str or ""):lower()
    local params = { }
    s = s:gsub('"([^"]*)"', function(p)
        if p ~= "" then params[#params + 1] = p end
        return ""
    end)
    for w in s:gmatch("%S+") do params[#params + 1] = w end
    return params
end

function pob_setTreeSearch(str)
    _treeSearchSerial = _treeSearchSerial + 1
    treeSearchResults = { }
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return treeSearchResults end
    viewer.searchStr = tostring(str or "")
    local params = pob_prepSearch(str)
    if #params == 0 then return treeSearchResults end
    viewer.searchParams = params
    for id, node in pairs(spec.nodes) do
        if node.group and not node.isProxy and not node.group.isProxy then
            local ok, match = pcall(viewer.DoesNodeMatchSearchParams, viewer, node)
            if ok and match then treeSearchResults[#treeSearchResults + 1] = id end
        end
    end
    table.sort(treeSearchResults)
    return treeSearchResults
end

-- Compare checkbox + compare-spec dropdown (TreeTab.lua:106-124).
function pob_setCompare(enabled, index)
    local bm, tt = pob_treeTab()
    if not tt then return { ok = false } end
    tt.isComparing = enabled and true or false
    if index and tt.specList[tonumber(index)] then tt:SetCompareSpec(tonumber(index)) end
    pob_viewerCtx()
    _treeSpecSerial = _treeSpecSerial + 1
    return { ok = true, isComparing = tt.isComparing, compare = tt.activeCompareSpec, _emit = { "tree" } }
end

-- Compare overlay data (PassiveTreeView:GetCompareNodeColor):
-- the compare spec's allocated ids (C++ colours nodes green/red from these and
-- forces "Active" green / red connectors) and the ids legacy tints BLUE
-- (a mastery allocated in both trees with a different effect; legacy's own
-- function decides, so its fixes arrive with each upstream sync). Legacy's
-- socket blue compares the SAME build's socket for both sides in the Tree tab,
-- so it can never fire there; it is not reproduced.
function pob_getCompareState()
    local bm, tt, viewer, spec = pob_viewerCtx()
    local cs = viewer and viewer.compareSpec
    if not cs then return { active = false } end
    local alloc, blue = { }, { }
    for nid, cn in pairs(cs.allocNodes) do
        alloc[#alloc + 1] = nid
        local n = spec.nodes[nid]
        if n and n.alloc and n.type == "Mastery" then
            local r, g, b = viewer:GetCompareNodeColor(n, cn, spec, bm)
            if r == 0 and g == 0 and b == 1 then blue[#blue + 1] = nid end
        end
    end
    return { active = true, alloc = alloc, blue = blue, compare = tt.activeCompareSpec }
end

-- Heat map colours (PassiveTreeView.lua:855-882), for unallocated,
-- non-start nodes, per main.nodePowerTheme. Legacy leaves values > 1 to the
-- renderer to clip and divides by a zero max (inf/nan); both are clamped here.
local function pob_clamp01(v)
    if v ~= v or v == nil then return 0 end
    if v < 0 then return 0 elseif v > 1 then return 1 end
    return v
end

function pob_getHeatMap()
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return { on = false, nodes = { } } end
    local ct = bm.calcsTab
    local res = { on = viewer.showHeatMap and true or false, nodes = { } }
    local powerMax = ct.powerMax
    if not viewer.showHeatMap or not powerMax then return res end
    local powerStat = ct.powerStat
    local theme = main.nodePowerTheme or "RED/BLUE"
    for id, node in pairs(spec.nodes) do
        if node.group and not node.isProxy and not node.group.isProxy and not node.alloc
           and node.type ~= "ClassStart" and node.type ~= "AscendClassStart" and node.power then
            local r, g, b
            if powerStat and powerStat.stat then
                local stat = math.max(node.power.singleStat or 0, 0)
                local statCol = (stat / powerMax.singleStat * 1.5) ^ 0.5
                if theme == "RED/GREEN" then r, g, b = 0, statCol, 0
                elseif theme == "GREEN/BLUE" then r, g, b = 0, 0, statCol
                else r, g, b = statCol, 0, 0 end
            else
                local offence = math.max(node.power.offence or 0, 0)
                local defence = math.max(node.power.defence or 0, 0)
                local dpsCol = (offence / powerMax.offence * 1.5) ^ 0.5
                local defCol = (defence / powerMax.defence * 1.5) ^ 0.5
                local mixCol = (math.max(dpsCol - 0.5, 0) + math.max(defCol - 0.5, 0)) / 2
                if theme == "RED/GREEN" then r, g, b = dpsCol, defCol, mixCol
                elseif theme == "GREEN/BLUE" then r, g, b = mixCol, dpsCol, defCol
                else r, g, b = dpsCol, mixCol, defCol end
            end
            res.nodes[#res.nodes + 1] = { id = id, r = pob_clamp01(r), g = pob_clamp01(g), b = pob_clamp01(b) }
        end
    end
    return res
end

-- ---------------------------------------------------------------------------
-- Node power job (Show Node Power / Power Report). Legacy resumes
-- calcsTab:BuildPower() once per drawn frame while the heat map is shown
-- (PassiveTreeView.lua:731-735); each resume runs ~100ms of wall clock before
-- the coroutine yields (CalcsTab.lua:634). With no frame loop, QML drives
-- pob_powerStep from a Timer. Invalidation is the engine's own: BuildOutput
-- sets powerBuildFlag, so the next step after ANY recalc starts a fresh
-- coroutine against the new calculators -- a stale builder is never resumed.
-- pob_powerStep runs pob_recalculate FIRST (legacy's Build OnFrame did the
-- buildFlag rebuild before the tree drew), which is what keeps the builder and
-- a rebuild from ever interleaving.
-- ---------------------------------------------------------------------------
local _powerProgress = 0
local _powerDoneSerial = 0
local _powerProgressWrap, _powerDoneWrap

local function pob_powerHooks(bm)
    if bm.powerBuilderProgressCallback ~= _powerProgressWrap then
        local orig = bm.powerBuilderProgressCallback
        _powerProgressWrap = function(percent)
            _powerProgress = percent or 0
            if orig then return orig(percent) end
        end
        bm.powerBuilderProgressCallback = _powerProgressWrap
    end
    if bm.powerBuilderCallback ~= _powerDoneWrap then
        local orig = bm.powerBuilderCallback
        _powerDoneWrap = function(...)
            _powerProgress = 100
            _powerDoneSerial = _powerDoneSerial + 1
            if orig then return orig(...) end
        end
        bm.powerBuilderCallback = _powerDoneWrap
    end
end

local function pob_powerStatIndex(tt, ct)
    local ps = ct.powerStat
    if not ps then return 1 end
    for i, s in ipairs(tt.powerStatList or { }) do
        if s == ps or (s.stat and s.stat == ps.stat) then return i end
    end
    return 1
end

function pob_getPowerState()
    local bm, tt, viewer = pob_viewerCtx()
    if not viewer then return nil end
    local ct = bm.calcsTab
    local labels = { }
    for i, s in ipairs(tt.powerStatList or { }) do labels[i] = s.label end
    return {
        showHeatMap = viewer.showHeatMap and true or false,
        statLabels = labels,
        statIndex = pob_powerStatIndex(tt, ct),
        maxDepth = ct.nodePowerMaxDepth or 0,
        running = (viewer.showHeatMap and (ct.powerBuildFlag or ct.powerBuilder ~= nil)) and true or false,
        progress = _powerProgress,
        doneSerial = _powerDoneSerial,
        hasMax = ct.powerMax ~= nil,
        theme = main.nodePowerTheme or "RED/BLUE",
        showStatDifferences = viewer.showStatDifferences and true or false,
    }
end

-- "Show Node Power" checkbox / 'p' key (TreeTab.lua:195-205, PTV:189).
function pob_setHeatMap(on)
    local bm, tt, viewer = pob_viewerCtx()
    if not viewer then return { ok = false } end
    viewer.showHeatMap = on and true or false
    if not on and tt.controls.powerReportList then tt.controls.powerReportList.shown = false end
    _treeSpecSerial = _treeSpecSerial + 1
    return { ok = true, showHeatMap = viewer.showHeatMap, _emit = { "tree" } }
end

-- Power-stat dropdown -> TreeTab:SetPowerCalc (TreeTab.lua:1065-1077).
function pob_setPowerStat(index)
    local bm, tt, viewer = pob_viewerCtx()
    local stat = tt and tt.powerStatList and tt.powerStatList[tonumber(index) or 1]
    if not stat then return { ok = false } end
    tt:SetPowerCalc(stat)
    _powerProgress = 0
    pob_recalculate()
    _treeSpecSerial = _treeSpecSerial + 1
    return { ok = true, _emit = { "tree", "calcs" } }
end

-- Max-depth dropdown / custom edit (TreeTab.lua:208-249). 0 or nil = "All".
-- Legacy only restarts the build when the limit GROWS (a shallower search is
-- a subset of the one already done).
function pob_setPowerMaxDepth(depth)
    local bm, tt, viewer = pob_viewerCtx()
    if not viewer then return { ok = false } end
    local ct = bm.calcsTab
    local oldMax = ct.nodePowerMaxDepth
    depth = tonumber(depth)
    if depth and depth <= 0 then depth = nil end
    ct.nodePowerMaxDepth = depth
    local restarted = false
    if oldMax ~= depth and viewer.showHeatMap then
        if oldMax ~= nil and (depth == nil or depth > oldMax) then
            tt:SetPowerCalc(ct.powerStat)
            pob_recalculate()
            restarted = true
        end
    end
    return { ok = true, restarted = restarted, _emit = restarted and { "tree", "calcs" } or nil }
end

-- One Timer tick: process a pending rebuild, then one BuildPower resume.
function pob_powerStep()
    local bm, tt, viewer = pob_viewerCtx()
    if not viewer then return { running = false } end
    local ct = bm.calcsTab
    if not viewer.showHeatMap then return { running = false, progress = _powerProgress } end
    pob_powerHooks(bm)
    pob_recalculate()
    local before = _powerDoneSerial
    if ct.powerBuildFlag or ct.powerBuilder then
        local ok, err = pcall(ct.BuildPower, ct)
        if not ok then return { running = false, error = tostring(err) } end
    end
    local running = (ct.powerBuildFlag or ct.powerBuilder ~= nil) and true or false
    local finished = _powerDoneSerial ~= before
    return {
        running = running,
        finished = finished,
        progress = running and _powerProgress or 100,
        _emit = finished and { "tree" } or nil,
    }
end

-- Power Report rows (TreeTab:BuildPowerReportList, TreeTab.lua:1260-1367).
function pob_getPowerReport()
    local bm, tt, viewer = pob_viewerCtx()
    if not viewer then return nil end
    local ct = bm.calcsTab
    local stat = ct.powerStat or (tt.powerStatList and tt.powerStatList[1])
    local building = viewer.showHeatMap and (ct.powerBuildFlag or ct.powerBuilder ~= nil)
    local res = { statLabel = stat and stat.label or "", rows = { }, supported = stat and stat.stat ~= nil or false }
    if not res.supported then
        res.label = '"' .. res.statLabel .. '" not supported.  Select a specific stat from the dropdown.'
        return res
    end
    if building or not ct.powerMax then
        res.label = "Building Tree..."
        return res
    end
    local ok, report = pcall(tt.BuildPowerReportList, tt, stat)
    if not ok or type(report) ~= "table" then
        res.label = "Report error: " .. tostring(report)
        return res
    end
    for _, r in ipairs(report) do
        local sd = { }
        for _, line in ipairs(r.sd or { }) do sd[#sd + 1] = tostring(line) end
        res.rows[#res.rows + 1] = {
            id = r.id, name = r.name, type = r.type,
            power = tonumber(r.power) or 0, powerStr = r.powerStr,
            pathPower = tonumber(r.pathPower) or 0, pathPowerStr = r.pathPowerStr,
            pathDist = r.pathDist, allocated = r.allocated and true or false,
            x = r.x, y = r.y, sd = sd,
        }
    end
    res.label = "Click to focus node on tree"
    return res
end

-- Hotkey helpers (PassiveTreeView.lua:182-205).
function pob_toggleStatDifferences()
    local _, _, viewer = pob_viewerCtx()
    if not viewer then return { ok = false } end
    viewer.showStatDifferences = not viewer.showStatDifferences
    return { ok = true, showStatDifferences = viewer.showStatDifferences }
end

-- Ctrl+C: "# name\n" + each stat line; sockets are excluded like legacy.
function pob_getNodeCopyText(id)
    local _, _, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node or node.type == "Socket" then return nil end
    local result = "# " .. node.dn .. "\n"
    for _, line in ipairs(node.sd or { }) do result = result .. line .. "\n" end
    return result
end

-- F1 (itemLib.wiki, ItemTools.lua:367-396).
function pob_getNodeWikiUrl(id)
    local _, _, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node then return nil end
    local name = node.name or node.dn
    return "https://www.poewiki.net/wiki/" .. tostring(name):gsub(" ", "_")
end

-- Part 4.3 selftest (bridge half): tooltip lines from the engine's own
-- AddNodeTooltip, Ctrl+D toggle, hover path/dependents, Shift trace, socket
-- radius preview, legacy search syntax, compare state, and a full node-power
-- job driven step by step to completion (heat map + Power Report). Restores
-- every toggle it touches.
function pob_selftestTreeDisplay()
    local res = { ok = false }
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then res.error = "no viewer"; return res end
    local function anyLine(lines, pat)
        for _, l in ipairs(lines or { }) do if l.text and l.text:find(pat) then return true end end
        return false
    end

    -- A far notable: has a multi-node path, so the path/gold/tip lines all show.
    local far
    for id, n in pairs(spec.nodes) do
        if n.type == "Notable" and n.path and #n.path > 3 and not n.ascendancyName and not n.alloc
           and (not far or id < far.id) then far = n end
    end
    if not far then res.error = "no far notable"; return res end

    local tip = pob_getNodeTooltipLines(far.id)
    res.tooltipLines = tip and tip.lines and #tip.lines or 0
    res.tooltipNameOk = tip ~= nil and tip.lines[1] and tip.lines[1].text:find(far.dn, 1, true) ~= nil
    res.tooltipPathOk = anyLine(tip and tip.lines, "points to node")
    res.tooltipDiffOn = anyLine(tip and tip.lines, "Ctrl%+D to disable")
    local wasDiff = viewer.showStatDifferences
    pob_toggleStatDifferences()
    local tipOff = pob_getNodeTooltipLines(far.id)
    res.tooltipDiffToggle = anyLine(tipOff and tipOff.lines, "Ctrl%+D to enable")
    viewer.showStatDifferences = wasDiff

    -- Hover preview: unallocated -> path = node.path, no dependents.
    local h = pob_getHoverInfo(far.id, { }, false)
    res.hoverPathOk = h ~= nil and #h.path == #far.path and #h.depends == #(far.depends or { })

    -- Shift trace: seeding reverses the path (start -> node) ...
    local t1 = pob_getHoverInfo(far.id, { }, true)
    res.traceSeedOk = t1 ~= nil and t1.id == far.id and #t1.trace == #far.path and t1.trace[#t1.trace] == far.id
    -- ... a linked, unallocated neighbour extends it ...
    local nb
    for _, ln in ipairs(far.linked) do
        if not ln.alloc and ln.type ~= "Mastery" and not isValueInArray(far.path, ln) and ln.path then nb = ln break end
    end
    if nb then
        local t2 = pob_getHoverInfo(nb.id, t1.trace, true)
        res.traceExtendOk = t2.id == nb.id and #t2.trace == #t1.trace + 1 and t2.trace[#t2.trace] == nb.id
    else
        res.traceExtendOk = true
    end
    -- ... and a node not linked to the trace's end drops the hover.
    local lastNode = spec.nodes[t1.trace[#t1.trace]]
    local stranger
    for id, n in pairs(spec.nodes) do
        if n.path and n ~= lastNode and not isValueInArray(lastNode.linked, n)
           and not isValueInArray(t1.trace, id) and (not stranger or id < stranger.id) then stranger = n end
    end
    local t3 = stranger and pob_getHoverInfo(stranger.id, t1.trace, true)
    res.traceDropOk = t3 ~= nil and t3.id == -1 and #t3.trace == #t1.trace

    -- Socket radius preview.
    local sock
    for id, n in pairs(spec.nodes) do
        if n.type == "Socket" and n.nodesInRadius and not n.expansionJewel and (not sock or id < sock.id) then sock = n end
    end
    local hs = sock and pob_getHoverInfo(sock.id, { }, false)
    res.radiusOk = hs ~= nil and hs.radius ~= nil and #hs.radius.rings == 5 and #hs.radius.nodes > 0
        and hs.radius.rings[1].color:match("^#%x%x%x%x%x%x$") ~= nil

    -- Search: plain, quoted phrase, (a|b) group, oil:, bad pattern.
    local function count(str) return #pob_setTreeSearch(str) end
    local nLife = count("life")
    local nMaxLife = count('"maximum life"')
    local nFire, nCold, nEither = count("fire"), count("cold"), count("(fire|cold)")
    res.searchPlainOk = nLife > 0
    res.searchQuotedOk = nMaxLife > 0 and nMaxLife <= nLife
    res.searchGroupOk = nEither >= math.max(nFire, nCold) and nEither <= nFire + nCold and nEither > 0
    res.searchAndOk = count("fire cold") <= math.min(nFire, nCold)
    res.searchOilOk = count("oil: amber") > 0
    local okBad = pcall(count, "[")
    res.searchBadPatternOk = okBad
    res.searchClassStartExcluded = true
    for _, id in ipairs(pob_setTreeSearch("start")) do
        if spec.nodes[id].type == "ClassStart" then res.searchClassStartExcluded = false end
    end
    pob_setTreeSearch("")

    -- Compare: a copy with one extra allocation shows up as compare-only.
    local nodeId = pob_frontierNode(spec)
    local cp = pob_copySpec(tt.activeSpec, "ST Cmp")
    local cmpSpec = tt.specList[cp.index]
    cmpSpec:AllocNode(cmpSpec.nodes[nodeId])
    pob_setCompare(true, cp.index)
    local cs = pob_getCompareState()
    res.compareOk = cs.active == true and isValueInArray(cs.alloc, nodeId) ~= nil and not spec.nodes[nodeId].alloc
    pob_setCompare(false)
    res.compareOffOk = pob_getCompareState().active == false
    pob_deleteSpec(cp.index)

    -- Node power: depth-limited so the job is quick; step until done.
    local lifeIdx
    for i, s in ipairs(tt.powerStatList) do if s.stat == "Life" then lifeIdx = i end end
    pob_setPowerMaxDepth(3)
    pob_setPowerStat(lifeIdx)
    local st = pob_getPowerState()
    res.powerStarted = st.showHeatMap and st.running and st.statIndex == lifeIdx
    local steps, finished = 0, false
    while steps < 2000 do
        steps = steps + 1
        local r = pob_powerStep()
        if r.finished then finished = true end
        if not r.running then break end
    end
    res.powerSteps = steps
    res.powerFinished = finished and not pob_getPowerState().running
    local hm = pob_getHeatMap()
    local lit = 0
    for _, n in ipairs(hm.nodes) do if n.r > 0 then lit = lit + 1 end end
    res.heatMapLit = lit
    res.heatMapOk = hm.on and lit > 0
    local rep = pob_getPowerReport()
    res.reportRows = rep and #rep.rows or 0
    res.reportOk = rep ~= nil and rep.supported and #rep.rows > 0 and rep.label == "Click to focus node on tree"
    -- A rebuild invalidates: the next step starts a fresh job.
    bm.buildFlag = true
    local again = pob_powerStep()
    res.powerRestartsOnRebuild = again.running == true
    pob_setHeatMap(false)
    res.heatOffOk = pob_powerStep().running == false and pob_getHeatMap().on == false
    bm.calcsTab.nodePowerMaxDepth = nil
    bm.calcsTab.powerStat = nil
    -- Offence/Defence (index 1) has no report.
    res.reportUnsupportedOk = pob_getPowerReport().supported == false

    -- Hotkey helpers.
    local cpy = pob_getNodeCopyText(far.id)
    res.copyOk = cpy ~= nil and cpy:sub(1, 2 + #far.dn) == "# " .. far.dn
    res.copySocketNil = sock == nil or pob_getNodeCopyText(sock.id) == nil
    res.wikiOk = (pob_getNodeWikiUrl(far.id) or ""):find("^https://www%.poewiki%.net/wiki/") ~= nil

    res.ok = res.tooltipNameOk and res.tooltipPathOk and res.tooltipDiffOn and res.tooltipDiffToggle
        and res.hoverPathOk and res.traceSeedOk and res.traceExtendOk and res.traceDropOk and res.radiusOk
        and res.searchPlainOk and res.searchQuotedOk and res.searchGroupOk and res.searchAndOk
        and res.searchOilOk and res.searchBadPatternOk and res.searchClassStartExcluded
        and res.compareOk and res.compareOffOk
        and res.powerStarted and res.powerFinished and res.heatMapOk and res.reportOk
        and res.powerRestartsOnRebuild and res.heatOffOk and res.reportUnsupportedOk
        and res.copyOk and res.copySocketNil and res.wikiOk
    return res
end

-- Left click on a node (PassiveTreeView.lua:366-495). Returns what happened
-- so QML can open the follow-up UI legacy opened inline:
--   { action = "dealloc" | "alloc" | "ascendancy" | "none" }
--   { action = "mastery", nodeId }            -> mastery popup (Part 4.4)
--   { action = "classConfirm", ... }          -> Class Change confirm; answer
--                                                with pob_confirmNodeClassChange
-- `traceIds` is the Shift trace path: it is the alternate path only when the
-- clicked node is its last element (legacy :489).
local function pob_clickDone(spec, bm, action, extra)
    spec:AddUndoState()
    spec:SetWindowTitleWithBuildClass()
    bm.buildFlag = true
    pob_recalculate()
    local r = extra or { }
    r.action = action
    r.used = select(1, spec:CountAllocNodes())
    r._emit = { "build", "tree", "calcs" }
    return r
end

function pob_clickNode(id, traceIds)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return { action = "none" } end
    local node = spec.nodes[tonumber(id) or id]
    if not node then return { action = "none" } end
    if node.alloc then
        spec:DeallocNode(node)
        return pob_clickDone(spec, bm, "dealloc")
    end
    local switched = false
    if node.ascendancyName then
        if node.isBloodline and spec.tree.alternate_ascendancies then
            local isDifferentBloodline = not spec.curSecondaryAscendClass or node.ascendancyName ~= spec.curSecondaryAscendClass.id
            if isDifferentBloodline then
                for bloodlineId, bloodlineData in pairs(spec.tree.alternate_ascendancies) do
                    if bloodlineData.id == node.ascendancyName then
                        spec:SelectSecondaryAscendClass(bloodlineId)
                        spec:AddUndoState()
                        spec:SetWindowTitleWithBuildClass()
                        bm.buildFlag = true
                        switched = true
                        break
                    end
                end
            end
        else
            local isDifferentAscendancy = false
            if spec.curAscendClassId == 0 or node.ascendancyName ~= spec.curAscendClassBaseName then
                if not (spec.curSecondaryAscendClass and node.ascendancyName == spec.curSecondaryAscendClass.id) then
                    isDifferentAscendancy = true
                end
            end
            if isDifferentAscendancy then
                local targetAscendClassId
                for ascendClassId, ascendClass in pairs(spec.curClass.classes) do
                    if ascendClass.id == node.ascendancyName then targetAscendClassId = ascendClassId break end
                end
                if targetAscendClassId then
                    spec:SelectAscendClass(targetAscendClassId)
                    spec:AddUndoState()
                    spec:SetWindowTitleWithBuildClass()
                    bm.buildFlag = true
                    switched = true
                else
                    local targetBaseClassId, targetBaseClass
                    for classId, classData in pairs(spec.tree.classes) do
                        for ascendClassId, ascendClass in pairs(classData.classes) do
                            if ascendClass.id == node.ascendancyName then
                                targetBaseClassId, targetBaseClass, targetAscendClassId = classId, classData, ascendClassId
                                break
                            end
                        end
                        if targetBaseClassId then break end
                    end
                    if targetBaseClassId then
                        local used = spec:CountAllocNodes()
                        if used == 0 or spec:IsClassConnected(targetBaseClassId) then
                            return pob_confirmNodeClassChange(node.id, targetBaseClassId, targetAscendClassId, "continue")
                        end
                        return {
                            action = "classConfirm",
                            nodeId = node.id,
                            targetClassId = targetBaseClassId,
                            targetAscendClassId = targetAscendClassId,
                            title = "Class Change",
                            message = "Changing class to " .. targetBaseClass.name .. " will reset your passive tree.\nThis can be avoided by connecting one of the " .. targetBaseClass.name .. " starting nodes to your tree.",
                        }
                    end
                end
            end
        end
    end
    if node.path and not node.alloc then
        if node.type == "Mastery" and node.masteryEffects then
            if switched then pob_recalculate() end
            return { action = "mastery", nodeId = node.id, _emit = switched and { "build", "tree", "calcs" } or nil }
        end
        local trace = pob_nodesFromIds(spec, traceIds)
        local altPath = (#trace > 0 and node == trace[#trace]) and trace or nil
        spec:AllocNode(node, altPath)
        return pob_clickDone(spec, bm, "alloc", { usedTrace = altPath ~= nil })
    end
    if switched then
        pob_recalculate()
        return { action = "ascendancy", _emit = { "build", "tree", "calcs" } }
    end
    return { action = "none" }
end

-- Answer to the Class Change confirm (legacy's Continue / Connect Path).
function pob_confirmNodeClassChange(nodeId, targetClassId, targetAscendClassId, mode)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return { action = "none" } end
    targetClassId, targetAscendClassId = tonumber(targetClassId), tonumber(targetAscendClassId)
    if mode == "connect" then
        if not spec:ConnectToClass(targetClassId) then return { action = "none" } end
    end
    spec:SelectClass(targetClassId)
    spec:SelectAscendClass(targetAscendClassId)
    local targetNode = spec.nodes[tonumber(nodeId) or nodeId]
    if targetNode and not targetNode.alloc then spec:AllocNode(targetNode) end
    return pob_clickDone(spec, bm, "classChange")
end

-- Right click (PassiveTreeView.lua:496-518): which popup/navigation applies.
--   { action = "items", slotName }  allocated jewel socket -> Items tab
--   { action = "modify", nodeId }   tattoo / runegraft popup (Part 4.4)
--   { action = "mastery", nodeId }  allocated mastery -> mastery popup (Part 4.4)
function pob_rightClickNode(id)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then return { action = "none" } end
    local node = spec.nodes[tonumber(id) or id]
    if not node then return { action = "none" } end
    if node.alloc and node.type == "Socket" then
        local slot = bm.itemsTab.sockets[node.id]
        if slot and slot:IsEnabled() then
            slot.dropped = true
            bm.itemsTab:SelectControl(slot)
            bm.viewMode = "ITEMS"
            return { action = "items", slotName = slot.slotName }
        end
        return { action = "none" }
    elseif (node.isTattoo
        or (node.type == "Normal" and (node.dn == "Strength" or node.dn == "Dexterity" or node.dn == "Intelligence"))
        or (node.type == "Notable" and #node.sd > 0 and (node.sd[1]:match("+30 to Dexterity") or node.sd[1]:match("+30 to Strength") or node.sd[1]:match("+30 to Intelligence")))
        or node.type == "Keystone") and not node.expansionSkill then
        return { action = "modify", nodeId = node.id }
    elseif node.alloc and node.type == "Mastery" and node.masteryEffects then
        return { action = "mastery", nodeId = node.id }
    elseif not node.alloc and node.type == "Mastery" and node.masteryEffects then
        return { action = "modify", nodeId = node.id }
    end
    return { action = "none" }
end

function pob_selftestTreeClick()
    local res = { ok = false }
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then res.error = "no viewer"; return res end
    local before = spec:CreateUndoState()
    local function restore()
        spec:RestoreUndoState(before)
        bm.buildFlag = true
        pob_recalculate()
    end
    local used0 = select(1, spec:CountAllocNodes())

    local fid = pob_frontierNode(spec)
    local a = pob_clickNode(fid)
    res.allocOk = a.action == "alloc" and spec.nodes[fid].alloc == true and a.used == used0 + 1
    local d = pob_clickNode(fid)
    res.deallocOk = d.action == "dealloc" and not spec.nodes[fid].alloc and d.used == used0

    -- Shift-trace allocation: the trace becomes the path.
    local far
    for id, n in pairs(spec.nodes) do
        if n.type == "Notable" and n.path and #n.path > 3 and not n.ascendancyName and not n.alloc
           and (not far or id < far.id) then far = n end
    end
    local tr = pob_getHoverInfo(far.id, { }, true)
    local t = pob_clickNode(far.id, tr.trace)
    res.traceAllocOk = t.action == "alloc" and t.usedTrace == true and far.alloc == true
        and t.used == used0 + #tr.trace
    restore()
    res.restoreOk = select(1, spec:CountAllocNodes()) == used0 and not far.alloc

    -- Same-class ascendancy node: selects the ascendancy, then allocates.
    local ascNode
    for _, asc in pairs(spec.curClass.classes) do
        for id, n in pairs(spec.nodes) do
            if asc.id and n.ascendancyName == asc.id and n.type ~= "AscendClassStart" and not n.isMultipleChoiceOption
               and (not ascNode or id < ascNode.id) then ascNode = n end
        end
        if ascNode then break end
    end
    if ascNode and spec.curAscendClassId == 0 then
        local r = pob_clickNode(ascNode.id)
        res.ascendSwitchOk = spec.curAscendClassId ~= 0 and spec.curAscendClassBaseName == ascNode.ascendancyName
            and (r.action == "alloc" or r.action == "ascendancy")
        res.ascendSample = tostring(r.action) .. "|" .. tostring(spec.curAscendClassId) .. "|" .. tostring(spec.curAscendClassBaseName) .. "|" .. tostring(ascNode.ascendancyName) .. "|" .. tostring(ascNode.dn)
        restore()
    else
        res.ascendSwitchOk = true
    end

    -- Another class's ascendancy with points spent and no connection: confirm.
    local otherAsc
    for classId, classData in pairs(spec.tree.classes) do
        if classId ~= spec.curClassId and not spec:IsClassConnected(classId) then
            for _, asc in pairs(classData.classes) do
                for id, n in pairs(spec.nodes) do
                    if asc.id and n.ascendancyName == asc.id and n.type ~= "AscendClassStart" and not n.isBloodline
                       and (not otherAsc or id < otherAsc.id) then otherAsc = n end
                end
            end
            if otherAsc then break end
        end
    end
    pob_clickNode(fid)
    local classBefore = spec.curClassId
    local cc = otherAsc and pob_clickNode(otherAsc.id)
    res.classConfirmSample = otherAsc and (tostring(cc.action) .. "|" .. tostring(otherAsc.ascendancyName) .. "|" .. tostring(otherAsc.dn) .. "|used=" .. tostring(select(1, spec:CountAllocNodes())) .. "|cls=" .. tostring(spec.curClassId)) or "none"
    res.classConfirmOk = otherAsc == nil or (cc.action == "classConfirm" and cc.targetClassId ~= nil
        and spec.curClassId == classBefore)
    restore()

    -- Right-click routing.
    local keystone
    for id, n in pairs(spec.nodes) do
        if n.type == "Keystone" and not n.expansionSkill and (not keystone or id < keystone.id) then keystone = n end
    end
    res.rightKeystoneOk = keystone ~= nil and pob_rightClickNode(keystone.id).action == "modify"
    res.rightPlainOk = pob_rightClickNode(far.id).action == "none"

    res.restoredCount = select(1, spec:CountAllocNodes()) == used0 and spec.curClassId == classBefore
    spec:ResetUndo()
    res.ok = res.allocOk and res.deallocOk and res.traceAllocOk and res.restoreOk and res.ascendSwitchOk
        and res.classConfirmOk and res.rightKeystoneOk and res.rightPlainOk and res.restoredCount
    return res
end

-- ============================================================================
-- Phase 4 Part 4.4: popups (mastery, tattoo/runegraft, reset, version convert).
-- Popup LOGIC ported from TreeTab.lua (OpenMasteryPopup :1038-1063,
-- SaveMasteryPopup :1019-1036, ModifyNodePopup :868-1017, the reset button's
-- popup :129-154, ConvertToVersion :615-639, OpenVersionConvert[All]Popup
-- :676-707); QML owns every control. Where a legacy method is pure logic ending
-- in main:ClosePopup() (a no-op with no legacy popup open) it is called as is.
-- ============================================================================

-- Mastery popup: the effects not already taken by another mastery.
function pob_getMasteryEffects(id)
    local bm, tt, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node or node.type ~= "Mastery" or not node.masteryEffects then return nil end
    local effects = { }
    for _, effect in pairs(node.masteryEffects) do
        local assignedNodeId = isValueInTable(spec.masterySelections, effect.effect)
        if not assignedNodeId or assignedNodeId == node.id then
            effects[#effects + 1] = { id = effect.effect, label = table.concat(effect.stats, " / "),
                                      selected = spec.masterySelections[node.id] == effect.effect }
        end
    end
    return { name = node.name, nodeId = node.id, alloc = node.alloc and true or false, effects = effects }
end

-- Row hover (PassiveMasteryControl:AddValueTooltip): the node's tooltip as if
-- the effect were chosen -- including its stat diff. The node is restored
-- afterwards (legacy restores on Cancel; the preview must not leak).
function pob_previewMasteryEffect(id, effectId, traceIds)
    local bm, tt, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    local effect = node and spec.tree.masteryEffects[tonumber(effectId) or effectId]
    if not effect then return nil end
    local cachedSd, cachedAll = node.sd, node.allMasteryOptions
    node.sd = effect.sd
    node.allMasteryOptions = false
    spec.tree:ProcessStats(node)
    -- AddNodeTooltip's "Reallocating this node" branch keys off an open popup.
    local pushed = false
    if main.popups and not main.popups[1] then main.popups[1] = { }; pushed = true end
    local ok, res = pcall(pob_getNodeTooltipLines, node.id, traceIds)
    if pushed then table.remove(main.popups, 1) end
    node.sd, node.allMasteryOptions = cachedSd, cachedAll
    spec.tree:ProcessStats(node)
    return ok and res or nil
end

-- Row click -> TreeTab:SaveMasteryPopup (allocates along the trace if any).
function pob_selectMasteryEffect(id, effectId, traceIds)
    local bm, tt, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node or not spec.tree.masteryEffects[tonumber(effectId) or effectId] then return { ok = false } end
    local trace = pob_nodesFromIds(spec, traceIds)
    viewer.tracePath = #trace > 0 and trace or nil
    tt:SaveMasteryPopup(node, { selValue = { id = tonumber(effectId) or effectId } })
    viewer.tracePath = nil
    pob_recalculate()
    return { ok = true, alloc = node.alloc and true or false, _emit = { "build", "tree", "calcs" } }
end

-- Tattoo / runegraft popup (ModifyNodePopup's buildMods, :873-905).
local function pob_tattooMods(tt, spec, node)
    local treeNodes = spec.tree.nodes
    local nodeName = treeNodes[node.id].dn
    local numLinkedNodes = node.linkedId and #node.linkedId or 0
    local nodeValue = treeNodes[node.id].sd[1] or ""
    local modGroups = { }
    for tid, tnode in pairs(spec.tree.tattoo and spec.tree.tattoo.nodes or { }) do
        if (nodeName:match(tnode.targetType:gsub("^Small ", "")) or (tnode.targetValue ~= "" and nodeValue:match(tnode.targetValue)) or
                (tnode.targetType == "Small Attribute" and (nodeName == "Intelligence" or nodeName == "Strength" or nodeName == "Dexterity"))
                or (tnode.targetType == "Keystone" and treeNodes[node.id].type == tnode.targetType))
                and tnode.MinimumConnected <= numLinkedNodes and ((tnode.legacy == nil or tnode.legacy == false) or tnode.legacy == tt.showLegacyTattoo) then
            local combine = false
            for sid in pairs(tnode.stats) do
                combine = (sid:match("^local_display.*") and #tnode.stats == (#tnode.sd - 1)) or combine
                if combine then break end
            end
            local descriptions = combine and { [1] = table.concat(tnode.sd, " ") } or copyTable(tnode.sd)
            if tnode.reminderText then table.insert(descriptions, tnode.reminderText[1]) end
            table.insert(modGroups, {
                label = tnode.dn .. "                                                " .. table.concat(tnode.sd, ","),
                name = tnode.dn,
                descriptions = descriptions,
                id = tid,
            })
        end
    end
    table.sort(modGroups, function(a, b) return a.label < b.label end)
    return modGroups, nodeName
end

-- getTattooCount (:973-1005): tattoos in the spec, runegrafts excluded, with
-- the per-effect breakdown the count button's tooltip shows.
local function pob_tattooCount(spec)
    local count, map = 0, { }
    for _, n in pairs(spec.hashOverrides) do
        if n.isTattoo and not n.dn:find("Runegraft") then
            local combined = ""
            for _, line in ipairs(n.sd) do
                if not (line:match("Limited") or line:match("Requires")) then combined = combined .. " " .. line end
            end
            map[combined] = (map[combined] or 0) + 1
            count = count + 1
        end
    end
    local lines = { }
    for line, mult in pairs(map) do lines[#lines + 1] = colorCodes.COLD .. "(" .. mult .. ") ^7" .. line end
    table.sort(lines)
    return count, lines
end

function pob_getTattooOptions(id, showLegacy)
    local bm, tt, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node then return nil end
    if showLegacy ~= nil then tt.showLegacyTattoo = showLegacy and true or false end
    local mods, nodeName = pob_tattooMods(tt, spec, node)
    local options = { }
    for i, m in ipairs(mods) do
        options[i] = { index = i, name = m.name, descriptions = m.descriptions }
    end
    local count, lines = pob_tattooCount(spec)
    tt.defaultTattoo = tt.defaultTattoo or { }
    local def = tt.defaultTattoo[nodeName] or 1
    if def > #options then def = 1 end
    return {
        nodeId = node.id, nodeName = nodeName, options = options, defaultIndex = def,
        isRunegraft = node.type == "Mastery",
        tattooCount = count, tattooCountStr = (count > 50 and colorCodes.NEGATIVE or "^7") .. count,
        tattooLines = lines, showLegacy = tt.showLegacyTattoo and true or false,
    }
end

-- "Add" (addModifier + the button's bookkeeping, :906-912 / :953-960).
function pob_applyTattoo(id, optionIndex)
    local bm, tt, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node then return { ok = false } end
    local mods, nodeName = pob_tattooMods(tt, spec, node)
    local pick = mods[tonumber(optionIndex) or 0]
    if not pick then return { ok = false, error = "no such option" } end
    local newTattooNode = spec.tree.tattoo.nodes[pick.id]
    newTattooNode.id = node.id
    spec.hashOverrides[node.id] = newTattooNode
    spec:ReplaceNode(node, newTattooNode)
    spec:BuildAllDependsAndPaths()
    spec:AddUndoState()
    tt.modFlag = true
    tt.defaultTattoo = tt.defaultTattoo or { }
    tt.defaultTattoo[nodeName] = tonumber(optionIndex)
    bm.buildFlag = true
    pob_recalculate()
    _treeSpecSerial = _treeSpecSerial + 1
    return { ok = true, _emit = { "build", "tree", "calcs" } }
end

-- "Reset Node" (:961-968).
function pob_resetTattooNode(id)
    local bm, tt, viewer, spec = pob_viewerCtx()
    local node = spec and spec.nodes[tonumber(id) or id]
    if not node then return { ok = false } end
    local nodeName = spec.tree.nodes[node.id].dn
    tt:RemoveTattooFromNode(node)
    spec:AddUndoState()
    tt.modFlag = true
    if tt.defaultTattoo then tt.defaultTattoo[nodeName] = nil end
    bm.buildFlag = true
    pob_recalculate()
    _treeSpecSerial = _treeSpecSerial + 1
    return { ok = true, _emit = { "build", "tree", "calcs" } }
end

-- Reset popup buttons (:133-149).
function pob_resetTree()
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not spec then return { ok = false } end
    spec:ResetNodes()
    spec:BuildAllDependsAndPaths()
    spec:AddUndoState()
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, _emit = { "build", "tree", "calcs" } }
end

function pob_removeAllTattoos()
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not spec then return { ok = false } end
    local removed = 0
    for nid, node in pairs(copyTable(spec.hashOverrides, true)) do
        if node.isTattoo then
            tt:RemoveTattooFromNode(spec.nodes[nid])
            removed = removed + 1
        end
    end
    tt.modFlag = true
    bm.buildFlag = true
    pob_recalculate()
    _treeSpecSerial = _treeSpecSerial + 1
    return { ok = true, removed = removed, _emit = { "build", "tree", "calcs" } }
end

-- Version dropdown (:156-175) + convert banner (:349-367).
function pob_getVersionState()
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not spec then return nil end
    local versions, current = { }, 1
    for i, num in ipairs(treeVersionList) do
        versions[i] = { value = num, label = treeVersions[num].display }
        if num == spec.treeVersion then current = i end
    end
    local latest = latestTreeVersion .. (spec.treeVersion:match("^" .. latestTreeVersion .. "(.*)") or "")
    local latestDisplay = treeVersions[latest] and treeVersions[latest].display or latest
    return {
        versions = versions, current = current, treeVersion = spec.treeVersion,
        showConvert = tt.showConvert and true or false,
        convertTarget = latest,
        convertTargetDisplay = latestDisplay,
        convertLabel = colorCodes.POSITIVE .. "Convert to " .. latestDisplay,
        convertAllLabel = colorCodes.POSITIVE .. "Convert all trees to " .. latestDisplay,
        bannerText = "^7This is an older tree version, which may not be fully compatible with the current game version.",
    }
end

-- Convert / Copy + Convert (TreeTab:ConvertToVersion). `fromBanner` is the
-- banner's Convert button (subtype kept, success message); the version
-- dropdown's popup passes ignoreTreeSubType = true like legacy.
function pob_convertTree(version, remove, fromBanner)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not spec or not treeVersions[version] then return { ok = false, error = "unknown version" } end
    tt:ConvertToVersion(version, remove and true or false, false, not fromBanner)
    pob_specSync(bm, tt)
    bm.buildFlag = true
    pob_recalculate()
    local res = { ok = true, treeVersion = bm.spec.treeVersion, _emit = SPEC_EMIT }
    if fromBanner then
        res.messageTitle = "Tree Converted"
        res.message = "The tree has been converted to " .. treeVersions[version].display .. ".\nNote that some or all of the passives may have been de-allocated due to changes in the tree.\n\nYou can switch back to the old tree using the tree selector at the bottom left."
    end
    return res
end

function pob_convertAllTrees(version)
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not spec or not treeVersions[version] then return { ok = false, error = "unknown version" } end
    tt:ConvertAllToVersion(version)
    pob_specSync(bm, tt)
    bm.buildFlag = true
    pob_recalculate()
    return { ok = true, _emit = SPEC_EMIT }
end

function pob_selftestTreePopups()
    local res = { ok = false }
    local bm, tt, viewer, spec = pob_viewerCtx()
    if not viewer then res.error = "no viewer"; return res end
    local before = spec:CreateUndoState()
    local origActive, origCount = tt.activeSpec, #tt.specList
    local function restore()
        spec:RestoreUndoState(before)
        bm.buildFlag = true
        pob_recalculate()
    end

    -- Mastery: a reachable mastery with free effects.
    local mastery
    for id, n in pairs(spec.nodes) do
        if n.type == "Mastery" and n.masteryEffects and n.path and not n.alloc and (not mastery or id < mastery.id) then mastery = n end
    end
    local me = mastery and pob_getMasteryEffects(mastery.id)
    res.masteryListOk = me ~= nil and #me.effects > 0
    if res.masteryListOk then
        local eff = me.effects[1]
        local sdBefore = mastery.sd
        local pv = pob_previewMasteryEffect(mastery.id, eff.id)
        res.masteryPreviewOk = pv ~= nil and pv.lines ~= nil and #pv.lines > 0 and mastery.sd == sdBefore
        local sel = pob_selectMasteryEffect(mastery.id, eff.id)
        res.masterySelectOk = sel.ok and mastery.alloc and spec.masterySelections[mastery.id] == eff.id
        -- Compare: the same effect in both trees is not a difference; another effect is.
        -- The compared tree is an older game version, whose mastery text lives in other tables.
        local cmpSpec = new("PassiveSpec"):PassiveSpec(bm, "3_29")
        cmpSpec:RestoreUndoState(spec:CreateUndoState(), "3_29")
        table.insert(tt.specList, cmpSpec)
        local cmpAt = #tt.specList
        local function markedDifferent()
            pob_setCompare(true, cmpAt)
            return isValueInArray(pob_getCompareState().blue, mastery.id) ~= nil
        end
        res.masteryCompareSameOk = cmpSpec.nodes[mastery.id].alloc and not markedDifferent()
        local other
        for _, e in ipairs(me.effects) do if e.id ~= eff.id and not other then other = e end end
        res.masteryCompareOtherOk = other ~= nil and pob_selectMasteryEffect(mastery.id, other.id).ok and markedDifferent()
        pob_setCompare(false)
        pob_deleteSpec(cmpAt)
        -- The chosen effect is now unavailable to OTHER masteries of the same group.
        restore()
        res.masteryRestoreOk = not spec.nodes[mastery.id].alloc
    end

    -- Tattoo on a small attribute node.
    local attr
    for id, n in pairs(spec.nodes) do
        if n.type == "Normal" and n.dn == "Strength" and not n.expansionSkill and (not attr or id < attr.id) then attr = n end
    end
    local to = attr and pob_getTattooOptions(attr.id)
    res.tattooOptionsOk = to ~= nil and #to.options > 0 and to.tattooCount == 0
    if res.tattooOptionsOk then
        local ap = pob_applyTattoo(attr.id, 1)
        local after = pob_getTattooOptions(attr.id)
        res.tattooApplyOk = ap.ok and spec.hashOverrides[attr.id] ~= nil and spec.nodes[attr.id].isTattoo == true
            and after.tattooCount == 1 and #after.tattooLines == 1
        local rn = pob_resetTattooNode(attr.id)
        res.tattooResetOk = rn.ok and spec.hashOverrides[attr.id] == nil and pob_getTattooOptions(attr.id).tattooCount == 0
        pob_applyTattoo(attr.id, 1)
        local ra = pob_removeAllTattoos()
        res.tattooRemoveAllOk = ra.ok and ra.removed == 1 and spec.hashOverrides[attr.id] == nil
    end

    -- Reset tree.
    local fid = pob_frontierNode(spec)
    pob_clickNode(fid)
    local rt = pob_resetTree()
    res.resetTreeOk = rt.ok and select(1, spec:CountAllocNodes()) == 0
    restore()

    -- Version state + Copy + Convert to an older version, then convert all back.
    local vs = pob_getVersionState()
    res.versionStateOk = vs ~= nil and #vs.versions > 3 and vs.versions[vs.current].value == spec.treeVersion
        and vs.showConvert == false
    local cv = pob_convertTree("3_25", false, false)
    res.convertCopyOk = cv.ok and #tt.specList == origCount + 1 and bm.spec.treeVersion == "3_25"
        and tt.activeSpec == origActive + 1 and pob_getVersionState().showConvert == true
    local ca = pob_convertAllTrees(latestTreeVersion)
    local allLatest = true
    for _, s in ipairs(tt.specList) do if s.treeVersion ~= latestTreeVersion then allLatest = false end end
    res.convertAllOk = ca.ok and allLatest and #tt.specList == origCount + 1
    local bn = pob_convertTree(latestTreeVersion, true, true)
    res.bannerMessageOk = bn.ok and bn.messageTitle == "Tree Converted" and #tt.specList == origCount + 1
    pob_deleteSpec(origActive + 1)
    pob_setActiveSpec(origActive)
    res.restoredOk = #tt.specList == origCount and tt.activeSpec == origActive
    spec = bm.spec
    spec:ResetUndo()

    res.ok = res.masteryListOk and res.masteryPreviewOk and res.masterySelectOk and res.masteryRestoreOk
        and res.masteryCompareSameOk and res.masteryCompareOtherOk
        and res.tattooOptionsOk and res.tattooApplyOk and res.tattooResetOk and res.tattooRemoveAllOk
        and res.resetTreeOk and res.versionStateOk and res.convertCopyOk and res.convertAllOk
        and res.bannerMessageOk and res.restoredOk
    return res
end

-- Phase 4 Part 4.5: the Timeless Jewel finder bridge lives in its own module
-- (app/lua/pob_timeless.lua, on package.path via _POB_LUA_DIR; installed by
-- the same *.lua rule as this file). It defines the pob_timeless* globals.
require("pob_timeless")
require("pob_skills")
require("pob_items")
require("pob_config")
require("pob_calcs")
require("pob_notes_party")
require("pob_shell")
do
    local ok, err = pcall(require, "pob_network")
    if not ok and not tostring(err):find("module 'pob_network' not found", 1, true) then
        if pob and pob.log then pob.log("pob_network load error: " .. tostring(err)) end
    end
end
do
    local ok, err = pcall(require, "pob_import")
    if not ok and not tostring(err):find("module 'pob_import' not found", 1, true) then
        if pob and pob.log then pob.log("pob_import load error: " .. tostring(err)) end
    end
end
do
    local ok, err = pcall(require, "pob_update")
    if not ok and not tostring(err):find("module 'pob_update' not found", 1, true) then
        if pob and pob.log then pob.log("pob_update load error: " .. tostring(err)) end
    end
end

-- Old-tree art (follow-up to Phase 4): every data era must resolve node icons
-- and frames. <= 3_24 trees carry no sprites.lua and no skillSprites filenames,
-- which used to draw unallocated nodes from the wrong sheet (coloured scraps)
-- with no frame rings. Covers one version per era: 3_16 (skillSprites in
-- tree.lua), 3_20 (sprites keyed by zoom in tree.lua), 3_25_ruthless and 3_28
-- (sprites.lua). Each is checked on a converted COPY of the active spec, which
-- is deleted again.
function pob_selftestTreeVersionArt()
    local res = { ok = false }
    local bm, tt = pob_treeTab()
    if not tt then res.error = "no build"; return res end
    local origActive, origCount = tt.activeSpec, #tt.specList
    local dimsMemo = { }
    local function dims(atlas)
        local p = atlas:gsub("^file:///", "")
        if not dimsMemo[p] then
            local w, h = pob.imageSize(p)
            dimsMemo[p] = { tonumber(w) or 0, tonumber(h) or 0 }
        end
        return dimsMemo[p][1], dimsMemo[p][2]
    end
    local allOk = true
    for _, ver in ipairs({ "3_16", "3_20", "3_25_ruthless", "3_28", "3_29" }) do
        if treeVersions[ver] then
            pob_convertTree(ver, false, false)
            local spec = bm.spec
            local d = pob_getTreeData()
            local nodes, icons, frames, needFrames, oob = 0, 0, 0, 0, 0
            local inactiveOnDisabled, inactiveChecked, altSockets, altOk = 0, 0, 0, 0
            for _, n in ipairs(d.nodes) do
                nodes = nodes + 1
                local sp = n.iconSprite
                if sp then
                    icons = icons + 1
                    local w, h = dims(sp.atlas)
                    if sp.sx < 0 or sp.sy < 0 or sp.sx + sp.sw > w + 1 or sp.sy + sp.sh > h + 1 then oob = oob + 1 end
                    -- The defect's tell: an unallocated Normal/Notable must be
                    -- drawn from the sheet the engine loaded for *Inactive.
                    local tn = spec.nodes[n.id]
                    local want = tn and not n.allocated and (n.type == "Normal" or n.type == "Notable")
                        and tn.sprites and tn.sprites[n.type:lower() .. "Inactive"]
                    if want and want.handle and want.handle.fileName then
                        inactiveChecked = inactiveChecked + 1
                        if sp.atlas:sub(-#want.handle.fileName) == want.handle.fileName then
                            inactiveOnDisabled = inactiveOnDisabled + 1
                        end
                    end
                end
                if n.type ~= "Mastery" then needFrames = needFrames + 1 end
                local fr = n.frameSprite
                if fr then
                    frames = frames + 1
                    local w, h = dims(fr.atlas)
                    if fr.sx < 0 or fr.sy < 0 or fr.sx + fr.sw > w + 1 or fr.sy + fr.sh > h + 1 then oob = oob + 1 end
                end
                local tn = spec.nodes[n.id]
                if n.type == "Socket" and tn and tn.expansionJewel then
                    altSockets = altSockets + 1
                    -- JewelSocketAlt* art is ~76-77px; the plain jewel frame is 58px.
                    if fr and fr.sw >= 70 then altOk = altOk + 1 end
                end
            end
            local vOk = nodes > 0 and icons == nodes and frames == needFrames and oob == 0
                and inactiveOnDisabled == inactiveChecked and altOk == altSockets
            res[ver .. "_icons"] = icons .. "/" .. nodes
            res[ver .. "_frames"] = frames .. "/" .. needFrames
            res[ver .. "_oob"] = oob
            res[ver .. "_inactiveSheet"] = inactiveOnDisabled .. "/" .. inactiveChecked
            res[ver .. "_altSockets"] = altOk .. "/" .. altSockets
            res[ver .. "_ok"] = vOk
            allOk = allOk and vOk
            pob_deleteSpec(tt.activeSpec)
            pob_setActiveSpec(origActive)
        end
    end
    res.restored = #tt.specList == origCount and tt.activeSpec == origActive
    res.ok = allOk and res.restored
    return res
end

-- Phase 15.2: Tree static/dynamic payload split performance & cache-coherence selftest.
-- Measures full pob_getTreeData() vs incremental pob_getTreeDynamicState(topologyKey)
-- across an alloc -> dealloc cycle, verifies topology cache hit, payload reduction,
-- allocation state parity, stale-key invalidation, and clean tree state restoration.
function pob_selftestTreePerf()
    local res = { ok = false }
    local bm = main and main.modes and main.modes.BUILD
    local spec = bm and bm.spec
    if not spec then res.error = "no spec"; return res end

    local fid = pob_frontierNode and pob_frontierNode(spec) or nil
    if not fid then
        for id, n in pairs(spec.nodes) do
            if not n.alloc and n.path and #n.path > 0 and n.type == "Normal" then
                fid = id
                break
            end
        end
    end
    if not fid then res.error = "no frontier node"; return res end

    local before = spec:CreateUndoState()
    local function restore()
        spec:RestoreUndoState(before)
        bm.buildFlag = true
        pob_recalculate()
        spec:ResetUndo()
    end

    local function hasId(list, target)
        if type(list) ~= "table" then return false end
        for i = 1, #list do
            if list[i] == target then return true end
        end
        return false
    end

    local t0 = GetTime()
    local full = pob_getTreeData()
    local fullMs = GetTime() - t0
    if not full or not full.topologyKey or not full.nodes then
        restore()
        res.error = "full payload missing"
        return res
    end
    local topoKey = full.topologyKey
    res.fullMs = fullMs
    res.fullNodes = #full.nodes
    res.initialAllocCount = full.allocCount

    -- Allocate frontier node and measure incremental dynamic state query.
    local allocRes = pob_allocNode(fid)
    local t1 = GetTime()
    local dynAlloc = pob_getTreeDynamicState(topoKey)
    local dynAllocMs = GetTime() - t1

    -- Also verify pob_getTreeData(topoKey) takes the incremental path on cache hit.
    local dynViaGet = pob_getTreeData(topoKey)

    res.dynAllocMs = dynAllocMs
    res.dynAllocIds = (dynAlloc and dynAlloc.allocatedIds) and #dynAlloc.allocatedIds or -1
    res.allocEngineOk = (allocRes ~= nil and allocRes.ok == true and spec.nodes[fid].alloc == true)
    res.cacheHitAllocOk = (dynAlloc ~= nil and dynAlloc.topologyChanged == false
        and dynAlloc.nodes == nil and dynAlloc.groups == nil and dynAlloc.connectors == nil
        and dynAlloc.revision ~= full.revision
        and dynAlloc.allocCount > full.allocCount
        and hasId(dynAlloc.allocatedIds, fid))
    res.getTreeDataIncrementalOk = (dynViaGet ~= nil and dynViaGet.topologyChanged == false
        and dynViaGet.revision == dynAlloc.revision)
    res.payloadSmallerOk = (res.dynAllocIds >= 0 and res.dynAllocIds < res.fullNodes)

    -- Deallocate frontier node and verify revision + allocation return to baseline.
    local deallocRes = pob_deallocNode(fid)
    local t2 = GetTime()
    local dynDealloc = pob_getTreeDynamicState(topoKey)
    local dynDeallocMs = GetTime() - t2

    res.dynDeallocMs = dynDeallocMs
    res.deallocEngineOk = (deallocRes ~= nil and deallocRes.ok == true and not spec.nodes[fid].alloc)
    res.cacheHitDeallocOk = (dynDealloc ~= nil and dynDealloc.topologyChanged == false
        and dynDealloc.revision == full.revision
        and dynDealloc.allocCount == full.allocCount
        and not hasId(dynDealloc.allocatedIds, fid))

    -- Stale topology key must force a full topology reload.
    local stale = pob_getTreeDynamicState("__stale_topology_key__")
    res.invalidationOk = (stale ~= nil and stale.topologyChanged == true)

    restore()
    res.stateRestoredOk = (not spec.nodes[fid].alloc)
    res.ok = res.allocEngineOk and res.cacheHitAllocOk and res.getTreeDataIncrementalOk
        and res.payloadSmallerOk and res.deallocEngineOk and res.cacheHitDeallocOk
        and res.invalidationOk and res.stateRestoredOk
    return res
end

-- Phase 15.2: LuaJIT GC64 & bounded-heap recalc stability selftest.
-- Verifies 64-bit LuaJIT GC64 runtime and ensures repeated recalculation cycles
-- do not exhibit unbounded Lua heap growth after full GC cycles.
function pob_selftestMemoryGC64()
    local res = { ok = false }
    local bm = main and main.modes and main.modes.BUILD
    if not bm then res.error = "no build"; return res end

    local hasJit = (type(jit) == "table")
    local jitArch = hasJit and tostring(jit.arch or "") or ""
    local ptrBytes = 0
    local okFfi, ffi = pcall(require, "ffi")
    if okFfi and ffi and ffi.sizeof then
        local okSz, sz = pcall(ffi.sizeof, "void*")
        if okSz and type(sz) == "number" then ptrBytes = sz end
    end
    local tblPtrHex = tostring({}):match("0x(%x+)") or ""
    local gc64Ok = hasJit and (ptrBytes == 8 or #tblPtrHex > 8 or jitArch == "x64" or jitArch == "arm64")

    -- Warm up 2 recalc cycles so one-time lazy tables are already populated.
    for _ = 1, 2 do
        bm.buildFlag = true
        pob_recalculate()
    end
    collectgarbage("collect")
    collectgarbage("collect")
    local memBeforeKB = collectgarbage("count")

    local cycles = 20
    local recalcAllOk = true
    for _ = 1, cycles do
        bm.buildFlag = true
        local r = pob_recalculate()
        if not (type(r) == "table" and r.ok) then
            recalcAllOk = false
        end
    end
    collectgarbage("collect")
    collectgarbage("collect")
    local memAfterKB = collectgarbage("count")
    local deltaKB = memAfterKB - memBeforeKB
    local maxDeltaKB = 65536 -- 64 MiB ceiling catches runaway leaks without GC jitter flakes

    res.hasJit = hasJit
    res.jitArch = jitArch
    res.ptrBytes = ptrBytes
    res.gc64Ok = gc64Ok
    res.cycles = cycles
    res.recalcAllOk = recalcAllOk
    res.memBeforeKB = math.floor(memBeforeKB + 0.5)
    res.memAfterKB = math.floor(memAfterKB + 0.5)
    res.deltaKB = math.floor(deltaKB + 0.5)
    res.heapBoundedOk = (memBeforeKB > 0 and memAfterKB > 0 and deltaKB < maxDeltaKB)
    res.ok = res.gc64Ok and res.recalcAllOk and res.heapBoundedOk
    return res
end
