-- Path of Building (Qt port)
--
-- Module: pob_items.lua  —  Items tab bridge
-- Phase 6 (Items Tab).
--
-- WHAT THIS IS
--   The Items tab (src/Classes/ItemsTab.lua, ItemSlotControl.lua, ...)
--   re-authored in QML over the LIVE legacy objects, same recipe as
--   pob_skills.lua: legacy callbacks stay reachable as plain closures/methods,
--   code is LIFTED (with a `-- File.lua:NNN` pointer) only where legacy reads
--   the cursor / keyboard (IsKeyDown, GetCursorPos are stubs in the host) or
--   draws, or lives in a popup that Qt re-authors.
--
--   Every mutation ends like legacy's OnFrame would after `buildFlag`: one
--   pob_recalculate(), then `_emit` so LuaEngine::invoke raises the signals.
--
--   NEVER marshal an Item / slot control / Tooltip raw: they reference the
--   calc env and `luaToVariant` runs to gigabytes. Everything returned here is
--   a plain table of primitives. Item and set tables are REPLACED on undo, so
--   QML addresses everything by slot name / 1-based index / item id and
--   re-reads the state after each call.

local t_insert = table.insert
local t_remove = table.remove

local EMIT = { "build", "items", "calcs" }
local EMIT_TREE = { "build", "items", "tree", "calcs" }

local function ctx()
    local bm = main and main.modes and main.modes.BUILD
    return bm, bm and bm.itemsTab
end

local function done(extra, emit)
    pob_recalculate()
    local r = extra or { }
    if r.ok == nil then r.ok = true end
    r._emit = emit or EMIT
    return r
end

local function fail(msg)
    return { ok = false, error = msg }
end

local function syncLoadouts(bm)
    pcall(function() bm:SyncLoadouts() end)
end

-- Tooltip header art & influence badge paths (Tooltip.lua:45-76).
local HEADER_INFLUENCE = {
    Fractured = "Assets/fracturedicon.png",
    Veiled = "Assets/veiledicon.png",
    Shaper = "Assets/shapericon.png",
    Elder = "Assets/eldericon.png",
    Redeemer = "Assets/redeemericon.png",
    Hunter = "Assets/huntericon.png",
    Crusader = "Assets/crusadericon.png",
    Warlord = "Assets/warlordicon.png",
    Eater = "Assets/eatericon.png",
    Exarch = "Assets/exarchicon.png",
    Synthesis = "Assets/synthesisicon.png",
    Experimented = "Assets/experimentedicon.png",
    Foulborn = "Assets/breachicon.png",
    Memory = "Assets/memoryicon.png",
    Vestigial = "Assets/vestigialicon.png",
}

local HEADER_ART = {
    RELIC  = { left = "Assets/itemsheaderfoilleft.png",   middle = "Assets/itemsheaderfoilmiddle.png",   right = "Assets/itemsheaderfoilright.png",   height = 54, sideWidth = 47, allowInfluence = true },
    UNIQUE = { left = "Assets/itemsheaderuniqueleft.png", middle = "Assets/itemsheaderuniquemiddle.png", right = "Assets/itemsheaderuniqueright.png", height = 54, sideWidth = 47, allowInfluence = true },
    RARE   = { left = "Assets/itemsheaderrareleft.png",   middle = "Assets/itemsheaderraremiddle.png",   right = "Assets/itemsheaderrareright.png",   height = 54, sideWidth = 47, allowInfluence = true },
    MAGIC  = { left = "Assets/itemsheadermagicleft.png",  middle = "Assets/itemsheadermagicmiddle.png",  right = "Assets/itemsheadermagicright.png",  height = 38, sideWidth = 32, allowInfluence = true },
    NORMAL = { left = "Assets/itemsheaderwhiteleft.png",  middle = "Assets/itemsheaderwhitemiddle.png",  right = "Assets/itemsheaderwhiteright.png",  height = 38, sideWidth = 32, allowInfluence = true },
    GEM    = { left = "Assets/itemsheadergemleft.png",    middle = "Assets/itemsheadergemmiddle.png",    right = "Assets/itemsheadergemright.png",    height = 38, sideWidth = 33, allowInfluence = false },
    VISCERA = { left = "Assets/itemsheadervisceraleft.png", middle = "Assets/itemsheadervisceramiddle.png", right = "Assets/itemsheadervisceraright.png", height = 38, sideWidth = 38, allowInfluence = false },
}

local POB_DIGIT_CSS = {
    ["0"] = "#000000", ["1"] = "#FF0000", ["2"] = "#00FF00", ["3"] = "#0000FF", ["4"] = "#FFFF00",
    ["5"] = "#FF00FF", ["6"] = "#00FFFF", ["7"] = "#FFFFFF", ["8"] = "#888888", ["9"] = "#CCCCCC",
}

local function pobColorToCss(c)
    if type(c) == "string" then
        local hex = c:match("^%^x(%x%x%x%x%x%x)")
        if hex then return "#" .. hex end
        local d = c:match("^%^(%d)")
        if d then return POB_DIGIT_CSS[d] or "" end
    elseif type(c) == "table" and #c >= 3 then
        local function ch(v) return math.max(0, math.min(255, math.floor((tonumber(v) or 0) * 255 + 0.5))) end
        return string.format("#%02X%02X%02X", ch(c[1]), ch(c[2]), ch(c[3]))
    end
    return ""
end

-- Marshal a real Tooltip into a plain table: lines (preserving per-line /
-- tooltip-level centering), rarity header art + influence badge paths, border
-- colour, foilType, and any non-empty granted-skill childTooltips.
local function marshalTooltip(tip)
    local lines = { }
    for _, l in ipairs(tip.lines or { }) do
        if l.text == nil then
            lines[#lines + 1] = { sep = true, size = l.size or 10 }
        else
            local centered
            if l.center ~= nil then
                centered = l.center and true or false
            else
                centered = tip.center and true or false
            end
            lines[#lines + 1] = { size = l.size or 14, text = l.text, center = centered }
        end
    end
    local header = type(tip.tooltipHeader) == "string" and tip.tooltipHeader:upper() or ""
    local art = HEADER_ART[header]
    local inf1 = (art and art.allowInfluence and tip.influenceHeader1) or ""
    local inf2 = (art and art.allowInfluence and tip.influenceHeader2) or ""
    local icon1 = (inf1 ~= "" and HEADER_INFLUENCE[inf1]) and (_SRC_DIR .. "/" .. HEADER_INFLUENCE[inf1]) or ""
    local icon2 = (inf2 ~= "" and HEADER_INFLUENCE[inf2]) and (_SRC_DIR .. "/" .. HEADER_INFLUENCE[inf2]) or ""
    local children = { }
    for _, ct in ipairs(tip.childTooltips or { }) do
        if ct and ct.lines and #ct.lines > 0 then
            children[#children + 1] = marshalTooltip(ct)
        end
    end
    return {
        lines = lines,
        header = header,
        showHeaderArt = (art ~= nil and (main.showFlavourText ~= false) and #lines > 0) and true or false,
        headerLeft = art and (_SRC_DIR .. "/" .. art.left) or "",
        headerMiddle = art and (_SRC_DIR .. "/" .. art.middle) or "",
        headerRight = art and (_SRC_DIR .. "/" .. art.right) or "",
        headerHeight = art and art.height or 0,
        headerSideWidth = art and art.sideWidth or 0,
        foilType = tip.foilType or "",
        color = pobColorToCss(tip.color),
        influenceHeader1 = inf1,
        influenceHeader2 = inf2,
        influenceIcon1 = icon1,
        influenceIcon2 = icon2,
        children = children,
    }
end

local function tipData(fn)
    local tip = new("Tooltip"):Tooltip()
    local ok, err = pcall(fn, tip)
    if not ok then
        return { lines = { { size = 16, text = "^1Tooltip error: " .. tostring(err) } }, children = { } }
    end
    return marshalTooltip(tip)
end

-- A real Tooltip filled by `fn`, marshalled as {size,text,center}|{sep,size}
-- (same shape as pob_skills.lua tipLines).
local function tipLines(fn)
    return tipData(fn).lines
end

-- Run `fn` with IsKeyDown reporting `held[key]` (legacy click / equip code
-- reads SHIFT/CTRL through IsKeyDown; the host has no keyboard state).
local function withKeys(held, fn, ...)
    local saved = IsKeyDown
    IsKeyDown = function(key) return held[key] and true or false end
    local ok, a, b = pcall(fn, ...)
    IsKeyDown = saved
    if not ok then error(a, 0) end
    return a, b
end

---------------------------------------------------------------------------
-- Slots
---------------------------------------------------------------------------

local function slotKind(slot)
    if slot.nodeId then return "jewel" end
    if slot.parentSlot then return "abyssal" end
    if slot.slotName:match("^Flask") then return "flask" end
    if slot.slotName:match("^Graft") then return "graft" end
    return "base"
end

-- Legacy `slot.shown()` closures reach into calc state (Ring 3 reads
-- mainEnv.modDB) and can raise before a first calc; treat that as hidden.
local function slotShown(slot)
    local ok, shown = pcall(function() return slot:IsShown() end)
    return ok and shown and true or false
end

-- Ids worn in any active slot (ItemSlotControl:UpdateEquippedDetails).
local function equippedIds(it)
    local worn = { }
    for _, slot in ipairs(it.orderedSlots) do
        if not slot.inactive then worn[slot.selItemId or 0] = true end
    end
    return worn
end

-- Candidate rows for one slot, in ALL-ITEMS-LIST order. ItemSlotControl:
-- Populate builds `items`/`list` from pairs(items), whose order is not stable.
-- `detail` is shown in the open list only (hideSelDetail).
local function slotOptions(it, slot, worn)
    local out = { { id = 0, label = "None", detail = "" } }
    for _, id in ipairs(it.itemOrderList) do
        local item = it.items[id]
        if item and it:IsItemValidForSlot(item, slot.slotName) then
            out[#out + 1] = { id = id, label = (colorCodes[item.rarity] or "^7") .. item.name,
                              detail = worn[id] and "^8(equipped)" or "" }
        end
    end
    return out
end

local function slotRecord(it, slot, worn)
    local item = it.items[slot.selItemId or 0]
    local rec = {
        slotName = slot.slotName,
        label = slot.label or slot.slotName,
        nodeId = slot.nodeId or 0,
        kind = slotKind(slot),
        selItemId = slot.selItemId or 0,
        itemName = item and item.name or "",
        itemLabel = item and ((colorCodes[item.rarity] or "^7") .. item.name) or "",
        rarity = item and item.rarity or "",
        weaponSet = slot.weaponSet or 0,
        parent = slot.parentSlot and slot.parentSlot.slotName or "",
        inactive = slot.inactive and true or false,
        shown = slotShown(slot),
        isFlask = slot.controls and slot.controls.activate ~= nil or false,
        flaskActive = slot.active and true or false,
        options = slotOptions(it, slot, worn),
    }
    return rec
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local function setList(it)
    local sets = { }
    for i, id in ipairs(it.itemSetOrderList) do
        local s = it.itemSets[id]
        -- ItemSetListControl.lua:? row label / ItemsTab.lua:1331 dropdown label
        sets[i] = {
            title = s.title or "Default",
            rawTitle = s.title or "",
            listLabel = (s.title or "Default") .. (id == it.activeItemSetId and "  ^9(Current)" or ""),
            isActive = id == it.activeItemSetId,
        }
    end
    return sets
end

function pob_itemsGetState()
    local bm, it = ctx()
    if not it then return nil end
    -- ItemsTab:UpdateSockets is only run from Draw / AddItemTooltip, so call
    -- it here or socket `inactive` / "Socket #n" labels stay stale.
    it:UpdateSockets()
    local slots = { }
    local worn = equippedIds(it)
    for _, slot in ipairs(it.orderedSlots) do
        slots[#slots + 1] = slotRecord(it, slot, worn)
    end
    local activeIdx = 1
    for i, id in ipairs(it.itemSetOrderList) do
        if id == it.activeItemSetId then activeIdx = i end
    end
    local specs = { }
    local tt = bm.treeTab
    for i, label in ipairs(tt:GetSpecList()) do specs[i] = label end
    return {
        sets = setList(it),
        activeSet = activeIdx,
        useSecondWeaponSet = it.activeItemSet and it.activeItemSet.useSecondWeaponSet and true or false,
        showStatDifferences = it.showStatDifferences and true or false,
        slots = slots,
        specs = specs,
        activeSpec = tt.activeSpec,
    }
end

---------------------------------------------------------------------------
-- 6.1 Item sets (ItemsTab setSelect + ItemSetListControl)
---------------------------------------------------------------------------

function pob_itemsGetSetList()
    local bm, it = ctx()
    if not it then return nil end
    return { sets = setList(it) }
end

-- ItemsTab.lua:97-110 (setSelect selFunc) / ItemSetListControl.lua:112-117.
function pob_itemsSetActiveSet(index)
    local bm, it = ctx()
    local id = it and it.itemSetOrderList[tonumber(index) or -1]
    if not id then return fail("no such set") end
    if id ~= it.activeItemSetId then
        it:SetActiveItemSet(id)
        it:AddUndoState()
    end
    return done()
end

-- ItemSetListControl.lua:37-41 + RenameSet(addOnName) Save 53-68.
-- Upstream PR #9647: NewItemSet now appends to itemSetOrderList and sets modFlag.
function pob_itemsNewSet(title)
    local bm, it = ctx()
    if not it then return fail("no build") end
    local set = it:NewItemSet(nil, title)
    it:AddUndoState()
    syncLoadouts(bm)
    return done({ index = #it.itemSetOrderList })
end

-- ItemSetListControl.lua:14-22 (Copy; lifted, there is no CopyItemSet).
function pob_itemsCopySet(index, title)
    local bm, it = ctx()
    local srcId = it and it.itemSetOrderList[tonumber(index) or -1]
    if not srcId then return fail("no such set") end
    local newSet = copyTable(it.itemSets[srcId])
    newSet.id = 1
    while it.itemSets[newSet.id] do newSet.id = newSet.id + 1 end
    it.itemSets[newSet.id] = newSet
    newSet.title = title
    it.modFlag = true
    t_insert(it.itemSetOrderList, newSet.id)
    it:AddUndoState()
    syncLoadouts(bm)
    return done({ index = #it.itemSetOrderList })
end

-- ItemSetListControl.lua:53-68 (RenameSet Save, addOnName = false).
function pob_itemsRenameSet(index, title)
    local bm, it = ctx()
    local id = it and it.itemSetOrderList[tonumber(index) or -1]
    if not id or not tostring(title or ""):match("%S") then return fail("bad rename") end
    it.itemSets[id].title = title
    it.modFlag = true
    it:AddUndoState()
    syncLoadouts(bm)
    return done()
end

-- ItemSetListControl.lua:119-134 (OnSelDelete). Items are NOT deleted.
function pob_itemsDeleteSet(index)
    local bm, it = ctx()
    index = tonumber(index) or -1
    local id = it and it.itemSetOrderList[index]
    if not id or #it.itemSetOrderList <= 1 then return fail("cannot delete") end
    t_remove(it.itemSetOrderList, index)
    it.itemSets[id] = nil
    if id == it.activeItemSetId then
        it:SetActiveItemSet(it.itemSetOrderList[math.max(1, index - 1)])
    end
    it:AddUndoState()
    syncLoadouts(bm)
    return done()
end

-- ItemSetListControl OnOrderChange (:108) sets modFlag only.
function pob_itemsMoveSet(from, to)
    local bm, it = ctx()
    local list = it and it.itemSetOrderList
    from, to = tonumber(from) or -1, tonumber(to) or -1
    if not list or not list[from] or to < 1 or to > #list then return fail("bad move") end
    if from ~= to then
        t_insert(list, to, t_remove(list, from))
        it.modFlag = true
    end
    return done()
end

-- ItemsTab.lua:3753 AddItemSetTooltip (row tooltip of the set dropdown).
function pob_itemsSetTooltip(index)
    local bm, it = ctx()
    local id = it and it.itemSetOrderList[tonumber(index) or -1]
    if not id then return { lines = { } } end
    return { lines = tipLines(function(tip) it:AddItemSetTooltip(tip, it.itemSets[id]) end) }
end

-- ItemsTab.lua:222-262 (weaponSwap1 / weaponSwap2 onClick), lifted verbatim
-- for both directions. `n` is 1 (set I) or 2 (set II). The main socket group
-- follows the weapon set when it sat on the other one.
function pob_itemsSetWeaponSet(n)
    local bm, it = ctx()
    if not it then return fail("no build") end
    local second = tonumber(n) == 2
    if (it.activeItemSet.useSecondWeaponSet and true or false) == second then
        return done()                              -- locked (already this set)
    end
    it.activeItemSet.useSecondWeaponSet = second
    it:AddUndoState()
    bm.buildFlag = true
    local from, to = second and 1 or 2, second and 2 or 1
    local sgl = bm.skillsTab.socketGroupList
    local main = sgl[bm.mainSocketGroup]
    if main and main.slot and it.slots[main.slot] and it.slots[main.slot].weaponSet == from then
        for index, sg in ipairs(sgl) do
            if sg.slot and it.slots[sg.slot] and it.slots[sg.slot].weaponSet == to then
                bm.mainSocketGroup = index
                break
            end
        end
    end
    return done(nil, { "build", "items", "skills", "calcs" })
end

---------------------------------------------------------------------------
-- 6.1 Slot panel (ItemSlotControl)
---------------------------------------------------------------------------

-- ItemSlotControl selFunc (ItemSlotControl.lua:11-17). `itemId` 0 = None.
-- The item must be in the slot's own valid list (IsItemValidForSlot).
function pob_itemsEquip(slotName, itemId)
    local bm, it = ctx()
    if it then it:UpdateSockets() end
    local slot = it and it.slots[slotName]
    itemId = tonumber(itemId) or 0
    if not slot then return fail("no such slot") end
    if itemId ~= 0 then
        local item = it.items[itemId]
        if not item or not it:IsItemValidForSlot(item, slotName) then
            return fail("item not valid for slot")
        end
    end
    if itemId ~= slot.selItemId then
        slot:SetSelItemId(itemId)
        it:PopulateSlots()
        it:AddUndoState()
        bm.buildFlag = true
    end
    return done(nil, EMIT_TREE)
end

-- Flask activate checkbox (ItemSlotControl.lua:32-38).
function pob_itemsSetFlaskActive(slotName, state)
    local bm, it = ctx()
    local slot = it and it.slots[slotName]
    if not slot or not slot.controls.activate then return fail("not a flask slot") end
    slot.active = state and true or false
    it.activeItemSet[slotName].active = slot.active
    it:AddUndoState()
    bm.buildFlag = true
    return done()
end

-- ItemSlotControl tooltipFunc (ItemSlotControl.lua:47-56): the item tooltip
-- with its comparison against what the slot holds now. `itemId` is the row
-- hovered in the dropdown, or the slot's own item when 0/nil is passed.
-- Honours main.slotOnlyTooltips (via `slot`) and SHIFT (granted skills).
function pob_itemsSlotTooltip(slotName, itemId, shift)
    local bm, it = ctx()
    if not it then return { lines = { }, children = { } } end
    it:UpdateSockets()
    local slot = it.slots[slotName]
    local resolvedId = tonumber(itemId)
    if (not resolvedId or resolvedId == 0) and slot then resolvedId = slot.selItemId or 0 end
    local item = slot and it.items[resolvedId or 0]
    if not item then return { lines = { }, children = { } } end
    return withKeys({ SHIFT = shift and true or false }, tipData, function(tip)
        it:AddItemTooltip(tip, item, slot)
    end)
end

-- EquipItemInSet (ItemsTab.lua:1412): used by the Build loadout dropdown.
-- Shift = redirect to the second slot when valid; legacy reads IsKeyDown.
function pob_itemsEquipInSet(itemId, setIndex, shift)
    local bm, it = ctx()
    local item = it and it.items[tonumber(itemId) or -1]
    local setId = it and it.itemSetOrderList[tonumber(setIndex) or -1]
    if not item or not setId then return fail("no such item or set") end
    withKeys({ SHIFT = shift and true or false }, function()
        it:EquipItemInSet(item, setId)
    end)
    return done(nil, EMIT_TREE)
end

---------------------------------------------------------------------------
-- Undo / redo (ItemsTab.lua:1285-1290)
---------------------------------------------------------------------------

function pob_itemsUndo()
    local bm, it = ctx()
    if not it then return fail("no build") end
    it:Undo()
    bm.buildFlag = true
    return done(nil, EMIT_TREE)
end

function pob_itemsRedo()
    local bm, it = ctx()
    if not it then return fail("no build") end
    it:Redo()
    bm.buildFlag = true
    return done(nil, EMIT_TREE)
end

---------------------------------------------------------------------------
-- 6.2 Lists: all items (ItemListControl), Uniques / Rare Templates / Viscera DB
-- (ItemDBControl), shared items + shared item sets (SharedItemListControl,
-- SharedItemSetListControl). Drag-drop payloads are { kind, key }:
--   "item"   key = item id (itemsTab.items)
--   "unique" key = item name (main.uniqueDB.list is keyed by name)
--   "rare"   key = item name (main.rareDB.list)
--   "viscera" key = item name (main.visceraDB.list)
--   "shared" key = 1-based index into main.sharedItemList
-- DB and shared items are never mutated: every path that adds one to the
-- build copies it with new("Item"):Item(raw) first, as legacy does.
---------------------------------------------------------------------------

-- Item database kinds. The name is both main.<name> (the data) and
-- itemsTab.controls.<name> (its live legacy list, ItemsTab.lua:323-341).
local DB_NAMES = { unique = "uniqueDB", rare = "rareDB", viscera = "visceraDB" }

local function resolve(it, kind, key)
    if kind == "display" then return it.displayItem end
    if kind == "item" then return it.items[tonumber(key) or -1] end
    if DB_NAMES[kind] then return main[DB_NAMES[kind]].list[key] end
    if kind == "shared" then return main.sharedItemList[tonumber(key) or -1] end
end

-- Row icon by item type (ItemsTab:GetItemIcon) as a file path; "" = none.
local function itemIcon(it, item)
    local image = it:GetItemIcon(item)
    return image and image.fileName and (_SRC_DIR .. "/" .. image.fileName) or ""
end

-- All-items rows: ItemListControl:GetRowValue adds "(Unused)" / "(Used in ..)".
local function itemRows(it)
    local ilc = it.controls.itemList
    local rows = { }
    for i, id in ipairs(it.itemOrderList) do
        local item = it.items[id]
        if item then
            rows[#rows + 1] = { key = id, label = ilc:GetRowValue(1, i, id), name = item.name, icon = itemIcon(it, item) }
        end
    end
    return rows
end

local function sharedRows()
    local rows = { }
    for i, item in ipairs(main.sharedItemList) do
        -- SharedItemListControl.lua:24-28
        rows[i] = { key = i, label = (colorCodes[item.rarity] or "^7") .. item.name, name = item.name }
    end
    return rows
end

-- The display item's tooltip is the LIVE `displayItemTooltip`, which every
-- legacy edit path refreshes itself (UpdateDisplayItemTooltip). It is only
-- regenerated here when the display item changed identity or a recalc
-- happened since (legacy never refreshes it on recalc; that is a stale-compare
-- bug not worth copying). AddItemTooltip runs compare calcs per slot, so it
-- must not run on every view refresh.
local dispKey = { }

-- The open craft popup session (Part 6.3 item 2); see the craft block below.
local craft

local function markDisplayFresh(it)
    dispKey.item = it.displayItem
    dispKey.rev = it.build.outputRevision
    dispKey.showDiff = it.showStatDifferences and true or false
    dispKey.showFlavour = main.showFlavourText ~= false
end

-- Run CreateDisplayItemFromRaw and break the enchantModLines/implicitModLines
-- aliasing that CopyAnointsAndEldritchImplicits can leave (ItemsTab.lua:2047,
-- 2063, 2070; notably the early return at :2056 on influenced amulets skips
-- BuildAndParseRaw). Re-parsing via BuildRaw guarantees fresh tables while
-- preserving migrated anoints/implicits/enchants and optional item id.
local function createDisplayItemSafe(it, raw, normalise, preserveId)
    local prev = it.displayItem
    it:CreateDisplayItemFromRaw(raw, normalise)
    local d = it.displayItem
    if not (d and d ~= prev) then return false end
    local id = preserveId ~= nil and preserveId or d.id
    local fresh = new("Item"):Item(d:BuildRaw())
    fresh.id = id
    it:SetDisplayItem(fresh)
    return true
end

-- Bumps whenever the display item is a different object, so the QML side can
-- drop half-typed edit text that belonged to the previous item.
local dispStamp = { item = nil, n = 0 }

local VARIANT_CONTROLS = { "displayItemVariant", "displayItemAltVariant", "displayItemAltVariant2",
    "displayItemAltVariant3", "displayItemAltVariant4", "displayItemAltVariant5" }

-- Crafted affix rows (ItemsTab.lua:731 maxModCount) and stacked range rows
-- (ItemsTab.lua:1097).
local AFFIX_MAX, STACKED_MAX = 9, 20

local function shownCtl(ctl)
    if not ctl then return false end
    local ok, shown = pcall(ctl.IsShown, ctl)
    return ok and shown and true or false
end

local function dropLabels(list)
    local out = { }
    for i, v in ipairs(list or { }) do out[i] = type(v) == "table" and (v.label or "") or tostring(v) end
    return out
end

-- Generic live-control record / setter (Part 6.3 item 2). The same helpers
-- serve the editor sections and the captured craft-popup controls.
local function ctlKind(ctl)
    local cls = ctl and ctl._className
    if cls == "DropDownControl" then return "drop" end
    if cls == "CheckBoxControl" then return "check" end
    if cls == "EditControl" then return "edit" end
    if cls == "SliderControl" then return "slider" end
    if cls == "ButtonControl" then return "button" end
    if cls == "LabelControl" then return "label" end
    if cls == "NotableDBControl" or (cls and cls:find("ListControl")) then return "list" end
end

local function ctlRecord(ctl)
    local kind = ctlKind(ctl)
    local rec = { type = kind, shown = shownCtl(ctl) }
    local ok, enabled = pcall(ctl.IsEnabled, ctl)
    rec.enabled = ok and enabled and true or false
    if kind == "drop" then
        rec.list, rec.sel = dropLabels(ctl.list), ctl.selIndex or 1
    elseif kind == "check" then
        rec.state, rec.label = ctl.state and true or false, tostring(ctl.label or "")
    elseif kind == "edit" then
        rec.text = ctl.buf or ""
    elseif kind == "slider" then
        rec.val, rec.divCount = ctl.val or 0, ctl.divCount
    elseif kind == "button" or kind == "label" then
        local lok, label = pcall(ctl.GetProperty, ctl, "label")
        rec.label = lok and tostring(label or "") or ""
    elseif kind == "list" then
        -- NotableDBControl: rows only once its coroutine list build has finished.
        local it = ctl.itemsTab
        rec.building = (ctl.listBuilder ~= nil or ctl.listBuildFlag
            or (it ~= nil and it.build.outputRevision ~= ctl.listOutputRevision)) and true or false
        rec.text = ctl.defaultText or ""
        -- The list is rebuilt on every filter / sort change but selIndex is not
        -- (ListControl keeps selValue), so report where selValue now sits, or nil.
        for i, row in ipairs(ctl.list) do
            if row == ctl.selValue then rec.sel = i break end
        end
        rec.rows = { }
        if not rec.building then
            for i, row in ipairs(ctl.list) do rec.rows[i] = { label = ctl:GetRowValue(1, i, row) } end
        end
        rec.sub = { }
        for name, sub in pairs(ctl.controls or { }) do
            if type(name) == "string" and type(sub) == "table" and sub._className then rec.sub[name] = ctlRecord(sub) end
        end
    end
    return rec
end

local function labelOf(ctl)
    if not ctl then return "" end
    local ok, label = pcall(ctl.GetProperty, ctl, "label")
    return ok and tostring(label or "") or ""
end

-- Crafted affixes (ItemsTab.lua:720-984): the "Modifier sorting:" dropdown and
-- one row per shown displayItemAffixN, read back from the LIVE controls that
-- UpdateAffixControls (ItemsTab.lua:2197-2427) fills. Rows are tier series;
-- the roll slider spans every tier of the picked series.
local function affixRecord(it)
    local c = it.controls
    local rows = { }
    for i = 1, AFFIX_MAX do
        local drop, slider = c["displayItemAffix" .. i], c["displayItemAffixRange" .. i]
        if shownCtl(drop) then
            local wok, width = pcall(slider.GetProperty, slider, "width")
            rows[#rows + 1] = {
                n = i,
                label = labelOf(c["displayItemAffixLabel" .. i]),
                list = dropLabels(drop.list),
                sel = drop.selIndex or 1,
                sliderShown = shownCtl(slider),
                val = slider.val or 0,
                divCount = slider.divCount or 0,
                -- 300 wide over tiers, 100 for a single tier (ItemsTab.lua:943-945)
                sliderWidth = wok and tonumber(width) or 100,
                rollLabel = labelOf(c["displayItemAffixRangeLabel" .. i]),
            }
        end
    end
    local sortCtl = c.craftingSorting
    return {
        sortShown = shownCtl(sortCtl),
        sortList = dropLabels(sortCtl and sortCtl.list),
        sortSel = sortCtl and sortCtl.selIndex or 1,
        rows = rows,
    }
end

-- Custom / crafted / crucible modifier rows with their Remove buttons
-- (ItemsTab.lua:986-1010; UpdateCustomControls :2430-2477 builds the rows and
-- truncates each label with DrawStringCursorIndex).
local function customRecord(it)
    local c, d = it.controls, it.displayItem
    local rows = { }
    for i = 1, d.customCount or 0 do
        rows[i] = {
            kind = labelOf(c["displayItemCustomModifierLabel" .. i]),
            text = labelOf(c["displayItemCustomModifier" .. i]),
        }
    end
    return {
        addShown = shownCtl(c.displayItemAddCustom),
        crucibleShown = shownCtl(c.displayItemAddCrucible),
        rows = rows,
    }
end

-- Modifier ranges (ItemsTab.lua:1012-1179): a line dropdown + Foulborn box +
-- slider, or, with the "Show all item affixes sliders" option on a unique, up
-- to 20 stacked rows. The legacy shown() closures also copy the line's
-- mutated flag / range into the box / slider, so they run before those reads.
local function rangeRecord(it)
    local c = it.controls
    local box, slider = c.displayItemMutatedCheckbox, c.displayItemRangeSlider
    local rline = c.displayItemRangeLine
    local rec = {
        shown = shownCtl(rline),
        list = dropLabels(rline and rline.list),
        sel = rline and rline.selIndex or 1,
        mutateShown = shownCtl(box),
        sliderShown = shownCtl(slider),
        -- drawn left of each Foulborn box (ItemsTab.lua:1029-1030, 1050-1056)
        icon = _SRC_DIR .. "/Assets/breachicon.png",
        stacked = { },
    }
    rec.mutate = (box and box.state) and true or false
    rec.val = (slider and slider.val) or 0
    for i = 1, STACKED_MAX do
        local sbox, sslider = c["displayItemStackedMutatedCheckbox" .. i], c["displayItemStackedRangeSlider" .. i]
        local boxShown, sliderShown = shownCtl(sbox), shownCtl(sslider)
        if boxShown or sliderShown then
            -- One colour code, then main:WrapString lines joined by "\n"
            -- (ItemsTab.lua:1165-1175); each display line keeps the colour.
            local text = labelOf(c["displayItemStackedRangeLine" .. i])
            local colour, body = text:match("^(%^x%x%x%x%x%x%x)(.*)$")
            if not colour then colour, body = text:match("^(%^%d)(.*)$") end
            colour, body = colour or "", body or text
            local lines = { }
            for line in (body .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = colour .. line end
            rec.stacked[#rec.stacked + 1] = {
                i = i,
                mutateShown = boxShown,
                mutate = (sbox and sbox.state) and true or false,
                sliderShown = sliderShown,
                val = sslider.val or 0,
                lines = lines,
            }
        end
    end
    return rec
end

-- Editor sections read back from the LIVE controls SetDisplayItem synced
-- (ItemsTab.lua:1671-1747): variants (:351-421), sockets / links (:423-472).
local function editorRecord(it)
    local d, c = it.displayItem, it.controls
    local variants = { }
    for n, name in ipairs(VARIANT_CONTROLS) do
        local ctl = c[name]
        if shownCtl(ctl) then
            variants[#variants + 1] = { n = n, list = dropLabels(ctl.list), sel = ctl.selIndex or 1 }
        end
    end
    local sockets = { }
    for i = 1, 6 do
        local drop, link = c["displayItemSocket" .. i], c["displayItemLink" .. i]
        sockets[i] = {
            shown = shownCtl(drop),
            sel = drop.selIndex or 1,
            linkShown = link ~= nil and shownCtl(link),
            link = link ~= nil and link.state and true or false,
        }
    end
    return {
        variants = variants,
        sockets = sockets,
        socketList = dropLabels(c.displayItemSocket1.list),
        socketSection = d.selectableSocketCount > 0,
        -- the "+" sits right of the last colour socket (ItemsTab.lua:457)
        addSocketShown = shownCtl(c.displayItemAddSocket),
        addSocketAt = #d.sockets - d.abyssalSocketCount,
        craftButtons = {
            enchant1 = shownCtl(c.displayItemEnchant), enchant2 = shownCtl(c.displayItemEnchant2),
            anoint1 = shownCtl(c.displayItemAnoint), anoint2 = shownCtl(c.displayItemAnoint2),
            anoint3 = shownCtl(c.displayItemAnoint3), anoint4 = shownCtl(c.displayItemAnoint4),
            corrupt = shownCtl(c.displayItemCorrupt), addImplicit = shownCtl(c.displayItemAddImplicit),
        },
        influence = {
            shown = shownCtl(c.displayItemInfluence),
            list = dropLabels(c.displayItemInfluence.list),
            sel1 = c.displayItemInfluence.selIndex or 1,
            sel2 = c.displayItemInfluence2.selIndex or 1,
        },
        quality = { shown = shownCtl(c.displayItemQualityEdit), text = c.displayItemQualityEdit.buf or "" },
        catalyst = {
            shown = shownCtl(c.displayItemCatalyst),
            list = dropLabels(c.displayItemCatalyst.list),
            sel = c.displayItemCatalyst.selIndex or 1,
            qualityShown = shownCtl(c.displayItemCatalystQualityEdit),
            qualityText = c.displayItemCatalystQualityEdit.buf or "",
        },
        cluster = {
            shown = shownCtl(c.displayItemClusterJewelSkill),
            list = dropLabels(c.displayItemClusterJewelSkill.list),
            sel = c.displayItemClusterJewelSkill.selIndex or 1,
            val = c.displayItemClusterJewelNodeCount.val or 0,
            divCount = c.displayItemClusterJewelNodeCount.divCount,
            count = d.clusterJewelNodeCount,
            minNodes = d.clusterJewel and d.clusterJewel.minNodes,
            maxNodes = d.clusterJewel and d.clusterJewel.maxNodes,
        },
        affix = affixRecord(it),
        custom = customRecord(it),
        range = rangeRecord(it),
    }
end

-- The display item (the Part 6.3 editor).
local function linkTooltipModLines(it)
    local d = it and it.displayItem
    local tt = it and it.displayItemTooltip
    if not (d and tt and tt.lines) then return end
    local allMods = { }
    for _, modList in ipairs{ d.enchantModLines, d.scourgeModLines, d.implicitModLines, d.explicitModLines, d.crucibleModLines } do
        if modList then
            for _, ml in ipairs(modList) do
                if not d.CheckModLineVariant or d:CheckModLineVariant(ml) then
                    local f = itemLib.formatModLine(ml)
                    allMods[#allMods + 1] = { modLine = ml, formatted = f, plain = StripEscapes(f) }
                end
            end
        end
    end
    for _, line in ipairs(tt.lines) do
        if line.text then
            local p = StripEscapes(line.text)
            for _, m in ipairs(allMods) do
                if not m.matched and (line.text == m.formatted or p == m.plain) then
                    line.modLine = m.modLine
                    m.matched = true
                    break
                end
            end
        end
    end
end
local function displayRecord(it)
    local d = it.displayItem
    if not d then return { shown = false } end
    local curDiff = it.showStatDifferences and true or false
    local curFlavour = main.showFlavourText ~= false
    if dispKey.item ~= d or dispKey.rev ~= it.build.outputRevision
            or dispKey.showDiff ~= curDiff or dispKey.showFlavour ~= curFlavour then
        it:UpdateDisplayItemTooltip()
        markDisplayFresh(it)
    end
    linkTooltipModLines(it)
    local tt = it.displayItemTooltip
    local meta = marshalTooltip(tt)
    for i, l in ipairs(tt.lines or { }) do
        if l.text ~= nil and meta.lines[i] then
            -- A modifier line: a click disables / re-enables it (ItemsTab.lua:1529-1548),
            -- a disabled one is struck through (Tooltip.lua:302).
            meta.lines[i].toggle = l.modLine ~= nil
            meta.lines[i].strike = (l.modLine and l.modLine.disabled) and true or false
        end
    end
    if dispStamp.item ~= d then dispStamp.item, dispStamp.n = d, dispStamp.n + 1 end
    meta.shown = true
    meta.key = dispStamp.n
    meta.name = d.name or ""
    -- ItemsTab.lua:327-329 addDisplayItem label
    meta.addLabel = (d.id and it.items[d.id]) and "Save" or "Add to build"
    meta.showStatDifferences = curDiff
    meta.editor = editorRecord(it)
    return meta
end

-- Shift = second slot: the redirect ItemListControl / ItemDBControl OnSelClick
-- apply before equipping (ItemListControl.lua:164-176).
local function primarySlotFor(it, item, shift)
    local slotName = item:GetPrimarySlot()
    if not (slotName and it.slots[slotName]) then return nil end
    if it.slots[slotName].weaponSet == 1 and it.activeItemSet.useSecondWeaponSet then
        slotName = slotName .. " Swap"
    end
    if shift then
        local altSlot = slotName:gsub("1", "2")
        if it:IsItemValidForSlot(item, altSlot) then slotName = altSlot end
    end
    return slotName
end

function pob_itemsGetLists()
    local bm, it = ctx()
    if not it then return nil end
    return {
        items = itemRows(it),
        shared = sharedRows(),
        display = displayRecord(it),
    }
end

-- Item tooltip for any list row. AddItemTooltip reads SHIFT (slot number of
-- the compare + granted-skill child tooltips), so the caller passes it explicitly.
-- Never calls CreateDisplayItemFromRaw / CopyAnointsAndEldritchImplicits.
function pob_itemsTooltip(kind, key, shift)
    local bm, it = ctx()
    local item = it and resolve(it, kind, key)
    if not item then return { lines = { }, children = { } } end
    local dbMode = DB_NAMES[kind] and true or nil
    return withKeys({ SHIFT = shift and true or false }, tipData, function(tip)
        it:AddItemTooltip(tip, item, nil, dbMode)
    end)
end

-- Ctrl+click. All items: ItemListControl.lua:161-185 (toggle in the primary
-- slot). DB: ItemDBControl.lua:320-346 (copy into the build, then equip).
-- Lifted because legacy reads IsKeyDown("CTRL"/"SHIFT").
function pob_itemsCtrlClick(kind, key, shift)
    local bm, it = ctx()
    local item = it and resolve(it, kind, key)
    if not item then return fail("no such item") end
    if kind == "item" then
        local slotName = primarySlotFor(it, item, shift)
        if not slotName then return fail("item has no slot") end
        local slot = it.slots[slotName]
        slot:SetSelItemId(slot.selItemId == item.id and 0 or item.id)
        it:PopulateSlots()
        it:AddUndoState()
        bm.buildFlag = true
        return done({ slotName = slotName }, EMIT_TREE)
    elseif DB_NAMES[kind] then
        local newItem = new("Item"):Item(item.raw)
        newItem:NormaliseQuality()
        it:AddItem(newItem, true)
        local slotName = primarySlotFor(it, newItem, shift)
        if slotName then it.slots[slotName]:SetSelItemId(newItem.id) end
        it:PopulateSlots()
        it:AddUndoState()
        bm.buildFlag = true
        return done({ slotName = slotName or "", itemId = newItem.id }, EMIT_TREE)
    end
    return fail("ctrl+click does nothing on this list")   -- SharedItemListControl.lua:55
end

-- Double-click: open the item as the display item (the 6.3 editor).
-- All items: a COPY holding the same id, so Save replaces in place
-- (ItemListControl.lua:186-189). DB / shared: CreateDisplayItemFromRaw
-- with normalise (ItemDBControl.lua:348, SharedItemListControl.lua:57).
function pob_itemsOpenForEdit(kind, key)
    local bm, it = ctx()
    local item = it and resolve(it, kind, key)
    if not item then return fail("no such item") end
    craft = nil
    if kind == "item" then
        local newItem = new("Item"):Item(item:BuildRaw())
        newItem.id = item.id
        it:SetDisplayItem(newItem)
    else
        createDisplayItemSafe(it, item.raw, true)
    end
    markDisplayFresh(it)                  -- SetDisplayItem built the tooltip
    return { ok = it.displayItem ~= nil, _emit = { "items" } }
end

function pob_itemsCloseDisplayItem()
    local bm, it = ctx()
    if not it then return fail("no build") end
    craft = nil
    it:SetDisplayItem()
    return { ok = true, _emit = { "items" } }
end

-- Ctrl+C on a row (OnSelCopy): build / shared rows copy BuildRaw, DB rows
-- their raw text; CRLF like legacy.
function pob_itemsCopy(kind, key)
    local bm, it = ctx()
    local item = it and resolve(it, kind, key)
    if not item then return fail("no such item") end
    local raw = DB_NAMES[kind] and item.raw or item:BuildRaw()
    Copy((raw:gsub("\n", "\r\n")))
    return { ok = true }
end

-- The confirm question ItemListControl:OnSelDelete asks (ItemListControl.lua:
-- 198-232); "" = delete without asking.
function pob_itemsDeleteQuery(itemId)
    local bm, it = ctx()
    local item = it and it.items[tonumber(itemId) or -1]
    if not item then return fail("no such item") end
    local ilc = it.controls.itemList
    local equipSlot, equipSet = it:GetEquippedSlotForItem(item)
    local msg = ""
    if equipSlot then
        local inSet = equipSet and (" in set '" .. (equipSet.title or "Default") .. "'") or ""
        msg = item.name .. " is currently equipped in " .. equipSlot.label .. inSet .. ".\nAre you sure you want to delete it?"
    else
        local abyssSet = ilc:FindEquippedAbyssJewel(item.id, true)
        if abyssSet then
            msg = item.name .. " is currently equipped in an Abyssal Socket in set '" .. abyssSet .. "'.\nAre you sure you want to delete it?"
        else
            local equipTree = ilc:FindSocketedJewel(item.id, true)
            if equipTree then
                msg = item.name .. " is currently equipped in passive tree '" .. equipTree .. "'.\nAre you sure you want to delete it?"
            end
        end
    end
    return { ok = true, message = msg }
end

-- ItemsTab:DeleteItem (clears it from every slot, set and spec, then
-- PopulateSlots + AddUndoState).
function pob_itemsDeleteItem(itemId)
    local bm, it = ctx()
    local item = it and it.items[tonumber(itemId) or -1]
    if not item then return fail("no such item") end
    it:DeleteItem(item)
    return done(nil, EMIT_TREE)
end

-- "Delete All" (ItemListControl.lua:22-39; the confirm is asked in QML).
function pob_itemsDeleteAll()
    local bm, it = ctx()
    if not it then return fail("no build") end
    for _, slot in pairs(it.slots) do
        slot:SetSelItemId(0)
    end
    for _, spec in pairs(bm.treeTab.specList) do
        for nodeId in pairs(spec.jewels) do
            spec.jewels[nodeId] = 0
        end
    end
    wipeTable(it.itemOrderList)
    wipeTable(it.items)
    it:PopulateSlots()
    it:AddUndoState()
    bm.buildFlag = true
    return done(nil, EMIT_TREE)
end

-- "Delete Unused" (ItemListControl.lua:43-61).
function pob_itemsDeleteUnused()
    local bm, it = ctx()
    if not it then return fail("no build") end
    local ilc = it.controls.itemList
    local delList = { }
    for _, itemId in pairs(it.itemOrderList) do
        if not it:GetEquippedSlotForItem(it.items[itemId]) and not ilc:FindEquippedAbyssJewel(itemId, false)
                and not ilc:FindSocketedJewel(itemId, false) then
            t_insert(delList, itemId)
        end
    end
    for i = #delList, 1, -1 do
        it:DeleteItem(it.items[delList[i]], true)
    end
    for _, spec in pairs(bm.treeTab.specList) do
        spec:BuildClusterJewelGraphs()
    end
    it:PopulateSlots()
    it:AddUndoState()
    bm.buildFlag = true
    return done({ deleted = #delList }, EMIT_TREE)
end

-- "Sort" (ItemsTab:SortItemList; adds its own undo state).
function pob_itemsSortList()
    local bm, it = ctx()
    if not it then return fail("no build") end
    it:SortItemList()
    return { ok = true, _emit = { "items" } }
end

-- Drag-reorder inside the all-items list: ListControl moves the entry, then
-- ItemListControl:OnOrderChange adds an undo state (ItemListControl.lua:157).
function pob_itemsMoveItem(from, to)
    local bm, it = ctx()
    local list = it and it.itemOrderList
    from, to = tonumber(from), tonumber(to)
    if not list or not list[from] or not to or to < 1 or to > #list then return fail("bad index") end
    t_insert(list, to, t_remove(list, from))
    it:AddUndoState()
    return { ok = true, _emit = { "items" } }
end

-- Drop from the DB / shared list onto the all-items list at `index`
-- (ItemListControl:ReceiveDrag, ItemListControl.lua:147-155).
function pob_itemsDropOnList(kind, key, index)
    local bm, it = ctx()
    local value = it and resolve(it, kind, key)
    if not value or kind == "item" then return fail("not a droppable item") end
    local newItem = new("Item"):Item(value.raw)
    newItem:NormaliseQuality()
    index = tonumber(index)
    if index and (index < 1 or index > #it.itemOrderList + 1) then index = nil end
    it:AddItem(newItem, true, index)
    it:PopulateSlots()
    it:AddUndoState()
    return { ok = true, itemId = newItem.id, _emit = { "items" } }
end

-- ItemSlotControl:CanReceiveDrag / ReceiveDrag (ItemSlotControl.lua:114-130).
function pob_itemsCanDropOnSlot(slotName, kind, key)
    local bm, it = ctx()
    if it then it:UpdateSockets() end
    local value = it and resolve(it, kind, key)
    return value ~= nil and it.slots[slotName] ~= nil and it:IsItemValidForSlot(value, slotName) and true or false
end

function pob_itemsDropOnSlot(slotName, kind, key)
    local bm, it = ctx()
    if it then it:UpdateSockets() end
    local value = it and resolve(it, kind, key)
    local slot = it and it.slots[slotName]
    if not value or not slot then return fail("no such item or slot") end
    if not it:IsItemValidForSlot(value, slotName) then return fail("item does not fit " .. slotName) end
    if value.id and it.items[value.id] == value then
        slot:SetSelItemId(value.id)
    else
        local newItem = new("Item"):Item(value.raw)
        newItem:NormaliseQuality()
        it:AddItem(newItem, true)
        slot:SetSelItemId(newItem.id)
    end
    it:PopulateSlots()
    it:AddUndoState()
    bm.buildFlag = true
    return done(nil, EMIT_TREE)
end

-- Sidebar minion dropdown (Animate Guardian's item sets) as a drop target
-- (Build.lua:548-557): accepts an item whose primary slot the minion uses,
-- then EquipItemInSet into the set the dropdown shows. EquipItemInSet copies
-- items that are not in the build (DB / shared) itself.
function pob_itemsCanDropOnMinion(kind, key)
    local bm, it = ctx()
    local value = it and resolve(it, kind, key)
    if not value then return false end
    local ok, uses = pcall(function()
        local sg = bm.skillsTab.socketGroupList[bm.mainSocketGroup]
        local minionUses = sg.displaySkillList[sg.mainActiveSkill].activeEffect.grantedEffect.minionUses
        return minionUses and minionUses[value:GetPrimarySlot()]
    end)
    return ok and uses and true or false
end

function pob_itemsDropOnMinion(kind, key, itemSetId, shift)
    local bm, it = ctx()
    local value = it and resolve(it, kind, key)
    itemSetId = tonumber(itemSetId)
    if not value or not (itemSetId and it.itemSets[itemSetId]) then return fail("no such item or set") end
    withKeys({ SHIFT = shift and true or false }, function()
        it:EquipItemInSet(value, itemSetId)
    end)
    return done(nil, EMIT_TREE)
end

-- Shared items (SharedItemListControl). Drop from the build / DB list:
-- ReceiveDrag (SharedItemListControl.lua:44-53) copies via BuildRaw and
-- normalises quality only for items that are not in a build. Legacy inserts
-- at `selDragIndex or #list` (BEFORE the last row when dropped below the
-- list); here a drop past the end appends.
function pob_itemsDropOnShared(kind, key, index)
    local bm, it = ctx()
    local value = it and resolve(it, kind, key)
    if not value or kind == "shared" then return fail("not a droppable item") end
    local newItem = new("Item"):Item(value:BuildRaw())
    if not value.id then newItem:NormaliseQuality() end
    local list = main.sharedItemList
    index = tonumber(index)
    if not index or index < 1 or index > #list + 1 then index = #list + 1 end
    t_insert(list, index, newItem)
    return { ok = true, index = index, _emit = { "items" } }
end

-- Drag-reorder inside the shared list (plain ListControl move).
function pob_itemsMoveShared(from, to)
    local list = main.sharedItemList
    from, to = tonumber(from), tonumber(to)
    if not list[from] or not to or to < 1 or to > #list then return fail("bad index") end
    t_insert(list, to, t_remove(list, from))
    return { ok = true, _emit = { "items" } }
end

function pob_itemsDeleteShared(index)
    local list = main.sharedItemList
    index = tonumber(index)
    if not list[index] then return fail("bad index") end
    t_remove(list, index)                   -- SharedItemListControl.lua:68
    return { ok = true, _emit = { "items" } }
end

-- Shared item sets (SharedItemSetListControl), shown in Manage Item Sets.
function pob_itemsGetSharedSets()
    local sets = { }
    for i, s in ipairs(main.sharedItemSetList) do
        sets[i] = { title = s.title or "Default", rawTitle = s.title or "", listLabel = s.title or "Default" }
    end
    return { sets = sets }
end

-- SharedItemSetListControl:AddValueTooltip (SharedItemSetListControl.lua:53-64).
function pob_itemsSharedSetTooltip(index)
    local bm, it = ctx()
    local s = main.sharedItemSetList[tonumber(index) or -1]
    if not (it and s) then return { lines = { } } end
    return { lines = tipLines(function(tip)
        for _, slot in ipairs(it.orderedSlots) do
            if not slot.nodeId then
                local item = s.slots[slot.slotName]
                if item then
                    tip:AddLine(16, string.format("^7%s: %s%s", it.slots[slot.slotName].label, colorCodes[item.rarity], item.name))
                end
            end
        end
    end) }
end

-- Drag a build set onto the shared list (SharedItemSetListControl.lua:74-95).
function pob_itemsShareSet(setIndex, at)
    local bm, it = ctx()
    local value = it and it.itemSets[it.itemSetOrderList[tonumber(setIndex) or -1] or -1]
    if not value then return fail("no such set") end
    local shared = { title = value.title, slots = { } }
    for slotName, slot in pairs(it.slots) do
        if not slot.nodeId then
            if value ~= it.activeItemSet then slot = value[slotName] end
            if slot.selItemId ~= 0 then
                local item = it.items[slot.selItemId]
                local newItem = new("Item"):Item(item:BuildRaw())
                if not value.id then newItem:NormaliseQuality() end
                shared.slots[slotName] = newItem
            end
        end
    end
    local list = main.sharedItemSetList
    at = tonumber(at)
    if not at or at < 1 or at > #list + 1 then at = #list + 1 end
    t_insert(list, at, shared)
    return { ok = true, index = at }
end

-- Drag a shared set onto the build's set list (ItemSetListControl.lua:93-106).
-- Legacy skips PopulateSlots / SyncLoadouts here; both are added.
function pob_itemsImportSharedSet(sharedIndex, at)
    local bm, it = ctx()
    local value = it and main.sharedItemSetList[tonumber(sharedIndex) or -1]
    if not value then return fail("no such shared set") end
    local itemSet = it:CreateItemSet(nil, value.title)
    for slotName, item in pairs(value.slots) do
        local newItem = new("Item"):Item(item.raw)
        newItem:NormaliseQuality()
        it:AddItem(newItem, true)
        itemSet[slotName].selItemId = newItem.id
    end
    local list = it.itemSetOrderList
    at = tonumber(at)
    if not at or at < 1 or at > #list + 1 then at = #list + 1 end
    t_insert(list, at, itemSet.id)
    it:PopulateSlots()
    it:AddUndoState()
    syncLoadouts(bm)
    return { ok = true, index = at, _emit = { "build", "items" } }
end

function pob_itemsRenameSharedSet(index, title)
    local bm, it = ctx()
    local s = main.sharedItemSetList[tonumber(index) or -1]
    if not s or not tostring(title or ""):match("%S") then return fail("bad index or empty title") end
    s.title = tostring(title)
    if it then it.modFlag = true end        -- SharedItemSetListControl.lua:36-37
    return { ok = true }
end

function pob_itemsDeleteSharedSet(index)
    index = tonumber(index)
    if not main.sharedItemSetList[index] then return fail("bad index") end
    t_remove(main.sharedItemSetList, index)
    return { ok = true }
end

-- Uniques / Rare Templates / Viscera DB (ItemDBControl). Filters are the LIVE legacy
-- controls (selIndex / search.buf); the list is legacy's ListBuilder
-- coroutine, pumped by pob_itemsDBStep because its only driver,
-- ItemDBControl:Draw, never runs in the host.
local DB_FILTERS = { "slot", "type", "sort", "league", "requirement", "obtainable", "searchMode" }

local function dbCtl(which)
    local bm, it = ctx()
    if not it then return nil end
    return it.controls[DB_NAMES[which] or DB_NAMES.unique], it, bm
end

local function dbBuilding(db, it)
    return (db.listBuilder ~= nil or db.listBuildFlag or it.build.outputRevision ~= db.listOutputRevision) and true or false
end

function pob_itemsDBState(which)
    local db, it = dbCtl(which)
    if not db then return nil end
    local res = {
        which = which,
        selectDB = it.controls.selectDB.selIndex,
        loading = db.db.loading and true or false,
        search = db.controls.search.buf,
        filters = { },
        rows = { },
    }
    res.building = res.loading or dbBuilding(db, it)
    res.text = res.loading and "^7Loading..." or db.defaultText or ""
    for _, name in ipairs(DB_FILTERS) do
        local c = db.controls[name]
        if c then
            local labels = { }
            for i, v in ipairs(c.list) do labels[i] = type(v) == "table" and (v.label or "") or tostring(v) end
            res.filters[name] = { list = labels, sel = c.selIndex }
        end
    end
    if not res.building then
        for i, item in ipairs(db.list) do
            res.rows[i] = { key = item.name, label = db:GetRowValue(1, i, item), name = item.name, icon = itemIcon(it, item) }
        end
    end
    return res
end

-- Set one filter. `name` is a DB_FILTERS dropdown (1-based index), "search"
-- (text) or "selectDB" (the Uniques / Rare Templates / Viscera switch, 1-3). Each
-- mirrors the control's own callback: listBuildFlag, or SetSortMode.
function pob_itemsDBSetFilter(which, name, value)
    local db, it = dbCtl(which)
    if not db then return fail("no build") end
    if name == "selectDB" then
        local sel = tonumber(value)
        it.controls.selectDB.selIndex = it.controls.selectDB.list[sel or 0] and sel or 1
        return { ok = true }
    elseif name == "search" then
        db.controls.search.buf = tostring(value or "")
        db.listBuildFlag = true
        return { ok = true }
    end
    local c = db.controls[name]
    local idx = tonumber(value)
    if not c or not isValueInArray(DB_FILTERS, name) or not idx or not c.list[idx] then
        return fail("bad filter " .. tostring(name))
    end
    c.selIndex = idx
    c.selFunc(idx, c.list[idx])
    return { ok = true }
end

-- The list-build half of a slice (ItemDBControl.lua:274-296 / NotableDBControl.lua
-- :189-207, both only driven by their Draw, which never runs in the host):
-- restart on outputRevision / listBuildFlag, resume ListBuilder once (it
-- yields every 50 ms on the stat-sort path with defaultText "^7Sorting... (N%)").
local function stepListBuilder(ctl, it)
    if it.build.outputRevision ~= ctl.listOutputRevision then ctl.listBuildFlag = true end
    if ctl.listBuildFlag then
        ctl.listBuildFlag = false
        wipeTable(ctl.list)
        ctl.listBuilder = coroutine.create(ctl.ListBuilder)
        ctl.listOutputRevision = it.build.outputRevision
    end
    local finished = false
    if ctl.listBuilder then
        local ok, err = coroutine.resume(ctl.listBuilder, ctl)
        if not ok then
            ctl.listBuilder = nil
            return { running = false, error = tostring(err) }
        end
        if coroutine.status(ctl.listBuilder) == "dead" then
            ctl.listBuilder = nil
            finished = true
        end
    end
    return { running = ctl.listBuilder ~= nil, finished = finished, text = ctl.defaultText or "" }
end

-- One slice of work: the Main.lua LoadItems coroutine while the DB is
-- loading (pairsYield: ~20 ms), then the list build. Driven by a job-scoped
-- QML Timer.
function pob_itemsDBStep(which)
    local db, it = dbCtl(which)
    if not db then return { running = false } end
    if db.db.loading then
        local loader = main.onFrameFuncs and main.onFrameFuncs.LoadItems
        if not loader then return { running = false, error = "item DB loader missing" } end
        local ok, err = pcall(loader)
        if not ok then return { running = false, error = tostring(err) } end
        return { running = true, loading = true, text = "^7Loading..." }
    end
    if not db.leaguesAndTypesLoaded then db:LoadLeaguesAndTypes() end
    return stepListBuilder(db, it)
end

---------------------------------------------------------------------------
-- 6.3 Display-item editor. The LIVE legacy controls stay the single source
-- of truth: set the control's state, then call its own closure (selFunc /
-- changeFunc / onClick), which edits itemsTab.displayItem, rebuilds it and
-- refreshes displayItemTooltip. Edits are not undo steps and do not recalc
-- (the display item is not in the build) until Save / Add to build.
---------------------------------------------------------------------------

local function displayEdited(it)
    markDisplayFresh(it)
    return { ok = true, _emit = { "items" } }
end

-- Variant dropdown `n` (1 = Variant, 2..6 = Alt variants; ItemsTab.lua:362-421).
function pob_itemsDisplaySetVariant(n, index)
    local bm, it = ctx()
    local ctl = it and it.displayItem and it.controls[VARIANT_CONTROLS[tonumber(n) or 0] or ""]
    index = tonumber(index)
    if not ctl or not index or not ctl.list[index] then return fail("bad variant") end
    ctl.selIndex = index
    ctl.selFunc(index, ctl.list[index])
    return displayEdited(it)
end

-- Socket colour dropdown i (ItemsTab.lua:423-431); colourIndex into socketDropList.
function pob_itemsDisplaySetSocket(i, colourIndex)
    local bm, it = ctx()
    local drop = it and it.displayItem and it.controls["displayItemSocket" .. (tonumber(i) or 0)]
    colourIndex = tonumber(colourIndex)
    if not drop or not shownCtl(drop) or not colourIndex or not drop.list[colourIndex] then return fail("bad socket") end
    drop.selIndex = colourIndex
    drop.selFunc(colourIndex, drop.list[colourIndex])
    return displayEdited(it)
end

-- Link checkbox between socket i and i+1 (ItemsTab.lua:436-452).
function pob_itemsDisplaySetLink(i, state)
    local bm, it = ctx()
    local link = it and it.displayItem and it.controls["displayItemLink" .. (tonumber(i) or 0)]
    if not link or not shownCtl(link) then return fail("bad link") end
    link.state = state and true or false
    link.changeFunc(link.state)
    return displayEdited(it)
end

-- "+" (ItemsTab.lua:457-472).
function pob_itemsDisplayAddSocket()
    local bm, it = ctx()
    local btn = it and it.displayItem and it.controls.displayItemAddSocket
    if not btn or not shownCtl(btn) then return fail("no socket to add") end
    btn.onClick()
    return displayEdited(it)
end

-- Flips range if it will form discontinuous values across adjacent tier series (ItemsTab.lua:694-733)
local function verifyRange(range, index, drop, item)
    index = tonumber(index) or 1
    range = tonumber(range) or 0.5
    item = item or (drop and drop.itemsTab and drop.itemsTab.displayItem)
    if not item then
        local _, it = ctx()
        item = it and it.displayItem
    end
    local dropList = drop and drop.list and drop.list[drop.selIndex]
    local modList = dropList and dropList.modList
    if not (modList and item and item.affixes) then return range end

    local priorMod = index - 1 > 0 and item.affixes[modList[index - 1]] or nil
    local nextMod = index + 1 < #modList and item.affixes[modList[index + 1]] or nil
    local function flipRange(modA, modB) -- assumes all pairs are ordered the same
        local function getMinMax(mod) -- gets first valid range from a mod
            for _, line in ipairs(mod) do
                local min, max = line:match("%((%d[%d%.]*)%-(%d[%d%.]*)%)")
                if min and max then return tonumber(min), tonumber(max) end
            end
        end

        local minA, maxA = getMinMax(modA)
        local minB, maxB = getMinMax(modB)

        if not minA or not minB or not maxA or not maxB then
            return false
        end

        local allInts = minA == math.floor(minA) and maxA == math.floor(maxA) and minB == math.floor(minB) and maxB == math.floor(maxB) -- if the mod goes in steps that aren't 1, then the code below this doesn't work
        if (minA and minB and maxA and maxB and allInts) then
            if (minA < minB) then -- ascending
                return minA + 1 == maxB
            else -- descending
                return minA - 1 == maxB
            end
        end
        return false
    end

    if priorMod then
        if flipRange(priorMod, item.affixes[modList[index]]) then
            range = 1 - range
        end
    elseif nextMod then
        if flipRange(item.affixes[modList[index]], nextMod) then
            range = 1 - range
        end
    end
    return range
end

function pob_verifyRange(range, index, drop, item)
    return verifyRange(range, index, drop, item)
end

-- Set a live control's state, then run its own closure (selFunc / changeFunc),
-- which is what a user click / keystroke does. Returns ok, err.
local function setCtl(ctl, value)
    local kind = ctlKind(ctl)
    if kind == "drop" then
        local i = tonumber(value)
        if not i or not ctl.list[i] then return false, "bad value" end
        -- Like DropDownControl:SetSel (DropDownControl.lua:157): re-picking the
        -- current row is a no-op, selFunc only runs when the index changes.
        if i ~= ctl.selIndex then
            ctl.selIndex = i
            if ctl.selFunc then ctl.selFunc(i, ctl.list[i]) end
        end
    elseif kind == "check" then
        -- A click always flips the box (CheckBoxControl:OnKeyUp), so a value
        -- equal to the current state is a stale request, not a click. Legacy
        -- Foulborn boxes toggle the line whatever state they are handed.
        local state = value and true or false
        if state ~= (ctl.state and true or false) then
            ctl.state = state
            if ctl.changeFunc then ctl.changeFunc(ctl.state) end
        end
    elseif kind == "edit" then
        local buf = tostring(value or "")
        -- EditControl:Insert (EditControl.lua:165-171): characters matching
        -- filterPattern are dropped, and input stops growing at `limit`.
        if ctl.filterPattern then buf = buf:gsub(ctl.filterPattern, "") end
        if ctl.limit then buf = buf:sub(1, ctl.limit) end
        -- An empty numeric box would make legacy store quality=nil and hide the
        -- field mid-edit; keep it and read it as 0 (documented difference).
        if ctl.filter == "%D" and buf == "" then buf = "0" end
        ctl.buf = buf
        if ctl.changeFunc then ctl.changeFunc(buf) end
    elseif kind == "slider" then
        local v = tonumber(value)
        if not v then return false, "bad value" end
        -- SliderControl:SetVal (SliderControl.lua): clamp, and changeFunc runs.
        v = math.max(0, math.min(1, v))
        ctl.val = v
        if ctl.changeFunc then ctl.changeFunc(ctl.val) end
    elseif kind == "list" then
        local i = tonumber(value)
        if not i or not ctl.list[i] then return false, "bad value" end
        ctl.selIndex = i
        ctl:SelectIndex(i)
    else
        return false, "bad value"
    end
    return true
end

local SECTION_CONTROLS = { "displayItemInfluence", "displayItemInfluence2", "displayItemQualityEdit",
    "displayItemCatalyst", "displayItemCatalystQualityEdit", "displayItemClusterJewelSkill",
    "displayItemClusterJewelNodeCount",
    -- Part 6.3 item 3: modifier sorting, affixes + rolls, range lines (incl. Foulborn).
    "craftingSorting", "displayItemRangeLine", "displayItemMutatedCheckbox", "displayItemRangeSlider" }
for i = 1, AFFIX_MAX do
    t_insert(SECTION_CONTROLS, "displayItemAffix" .. i)
    t_insert(SECTION_CONTROLS, "displayItemAffixRange" .. i)
end
for i = 1, STACKED_MAX do
    t_insert(SECTION_CONTROLS, "displayItemStackedMutatedCheckbox" .. i)
    t_insert(SECTION_CONTROLS, "displayItemStackedRangeSlider" .. i)
end

-- Editor controls of the display item (ItemsTab.lua:581-1179): influence /
-- quality / catalyst / cluster jewel, modifier sorting, the affix dropdowns and
-- their roll sliders, the range line dropdown / Foulborn checkbox / slider and
-- the stacked range rows. `value` is a 1-based index, a check state, text, or a
-- 0..1 slider value.
function pob_itemsDisplaySetControl(name, value)
    local bm, it = ctx()
    if not (it and it.displayItem) then return fail("no display item") end
    if not isValueInArray(SECTION_CONTROLS, name) then return fail("bad control " .. tostring(name)) end
    local ctl = it.controls[name]
    if not (ctl and shownCtl(ctl)) then return fail("control hidden") end
    local ok, err = setCtl(ctl, value)
    if not ok then return fail(err) end
    local affixRangeIdx = name:match("^displayItemAffixRange(%d+)$")
    if affixRangeIdx then
        local drop = it.controls["displayItemAffix" .. affixRangeIdx]
        if drop and drop.outputTable and drop.outputIndex and drop.list and drop.list[drop.selIndex] then
            local affix = it.displayItem[drop.outputTable][drop.outputIndex]
            if affix and ctl.GetDivVal then
                local idx, r = ctl:GetDivVal(ctl.val)
                affix.range = verifyRange(r, idx, drop, it.displayItem)
                it.displayItem:Craft()
                it:UpdateDisplayItemTooltip()
            end
        end
    end
    return displayEdited(it)
end

-- Hover text of an editor control: an affix dropdown row (`index`; tiers,
-- level, tags, cluster notable or "Adding this mod will give:") or a roll
-- slider at `val` (the value under the cursor, or the live value while
-- dragging, as SliderControl:Draw passes it). The legacy tooltipFuncs clear
-- themselves while another control holds the selection, so it is lifted for
-- the call.
function pob_itemsDisplayTooltip(name, index, val)
    local bm, it = ctx()
    if not (it and it.displayItem and isValueInArray(SECTION_CONTROLS, name)) then return { lines = { } } end
    local ctl = it.controls[name]
    if not (ctl and ctl.tooltipFunc and shownCtl(ctl)) then return { lines = { } } end
    local kind = ctlKind(ctl)
    index = tonumber(index)
    local savedSel = it.selControl
    it.selControl = nil
    local lines = tipLines(function(tip)
        if kind == "drop" and index and ctl.list[index] then
            ctl.tooltipFunc(tip, "HOVER", index, ctl.list[index])
        elseif kind == "slider" then
            ctl.tooltipFunc(tip, math.max(0, math.min(1, tonumber(val) or ctl.val or 0)))
        end
    end)
    it.selControl = savedSel
    return { lines = lines }
end

-- "Remove" on custom modifier row i (UpdateCustomControls' onClick,
-- ItemsTab.lua:2456-2466): legacy re-creates the display item from its raw
-- text, keeping the id.
function pob_itemsDisplayRemoveCustom(i)
    local bm, it = ctx()
    local d = it and it.displayItem
    i = tonumber(i)
    if not (d and i and i >= 1 and i <= (d.customCount or 0)) then return fail("bad row") end
    local btn = it.controls["displayItemCustomModifierRemove" .. i]
    if not (btn and btn.onClick) then return fail("bad row") end
    btn.onClick()
    return displayEdited(it)
end

-- A click on a modifier line of the display tooltip disables / re-enables it
-- (ItemsTab:Draw "Toggle mods", ItemsTab.lua:1529-1548). `i` indexes the
-- tooltip lines pob_itemsGetLists returned. ToggleDisplayItemModLine sets
-- buildFlag, so this recalcs like legacy's next frame would.
function pob_itemsDisplayToggleLine(i)
    local bm, it = ctx()
    local line = it and it.displayItem and it.displayItemTooltip.lines[tonumber(i) or 0]
    if not (line and line.modLine) then return fail("not a modifier line") end
    if it.ToggleDisplayItemModLine then
        it:ToggleDisplayItemModLine(line.modLine)
    else
        line.modLine.disabled = not line.modLine.disabled
        it:UpdateDisplayItemTooltip()
        it.build.buildFlag = true
    end
    markDisplayFresh(it)
    return done(nil, EMIT)
end

---------------------------------------------------------------------------
-- Craft popups (Part 6.3 item 2). Legacy builds each popup as a local
-- `controls` table handed to main:OpenPopup. The bridge CAPTURES that table by
-- swapping main.OpenPopup for the duration of the opener call, keeps it as one
-- module-local "craft session", and drives the live controls by name (their
-- own selFunc / onClick / tooltipFunc closures); QML only renders the state.
---------------------------------------------------------------------------

local CRAFT_OPENERS = { enchant = "EnchantDisplayItem", anoint = "AnointDisplayItem",
    corrupt = "CorruptDisplayItem", implicit = "AddImplicitToDisplayItem",
    custom = "AddCustomModifierToDisplayItem", crucible = "AddCrucibleModifierToDisplayItem" }

-- The session is only valid for the display item it was opened on: cancel,
-- replace, undo or a new paste all drop it.
local function craftLive(it)
    if craft ~= nil and it and it.displayItem ~= nil and craft.item == it.displayItem then return true end
    craft = nil
    return false
end

-- "a" -> controls.a ; "a.b" -> controls.a.controls.b (NotableDB's sub-controls).
local function craftCtl(name)
    if not craft or type(name) ~= "string" then return nil end
    local a, b = name:match("^([^.]+)%.([^.]+)$")
    if a then
        local parent = craft.controls[a]
        return parent and parent.controls and parent.controls[b]
    end
    return craft.controls[name]
end

-- Legacy callbacks write main.popups[1].height and AddValueTooltip checks its
-- title, so the frame is on the popup stack for the call. Returns ok, closed,
-- err; closed = legacy's main:ClosePopup() removed the frame.
local function withFrame(fn)
    local popups = main.popups
    t_insert(popups, 1, craft.frame)
    local ok, err = pcall(fn)
    local closed = popups[1] ~= craft.frame
    if not closed then t_remove(popups, 1) end
    return ok, closed, err
end

local function craftRecord()
    local rec = { open = true, kind = craft.kind, slot = craft.slot, title = craft.frame.title,
        width = craft.frame.width, height = craft.frame.height, controls = { } }
    for name, ctl in pairs(craft.controls) do
        if type(name) == "string" and type(ctl) == "table" and ctl._className then
            rec.controls[name] = ctlRecord(ctl)
        end
    end
    return rec
end

local function craftFail(msg)
    return { open = false, ok = false, error = msg }
end

-- The editor button that gates each popup (the same shown() legacy uses).
local function craftButtonName(kind, slot)
    if kind == "enchant" then return "displayItemEnchant" .. (slot == 2 and "2" or "") end
    if kind == "anoint" then return "displayItemAnoint" .. (slot == 1 and "" or tostring(slot)) end
    if kind == "corrupt" then return "displayItemCorrupt" end
    if kind == "implicit" then return "displayItemAddImplicit" end
    if kind == "custom" then return "displayItemAddCustom" end
    if kind == "crucible" then return "displayItemAddCrucible" end
end

function pob_itemsCraftOpen(kind, slot)
    local bm, it = ctx()
    if not (it and it.displayItem) then return craftFail("no display item") end
    local opener = CRAFT_OPENERS[kind]
    slot = tonumber(slot) or 1
    -- A real slot only: enchant 1-2, anoint 1-4 (others take no slot).
    local maxSlot = (kind == "enchant" and 2) or (kind == "anoint" and 4) or 1
    if slot < 1 or slot > maxSlot or slot % 1 ~= 0 then return craftFail("bad slot") end
    local btn = opener and it.controls[craftButtonName(kind, slot) or ""]
    if not (btn and shownCtl(btn)) then return craftFail("not available for this item") end
    local captured
    local saved = main.OpenPopup
    main.OpenPopup = function(_, width, height, title, controls)
        captured = { title = title, width = width, height = height, controls = controls }
        return captured
    end
    local arg = (kind == "enchant" or kind == "anoint") and slot or (kind == "corrupt" and "Corrupted" or nil)
    local ok, err
    if kind == "implicit" then
        -- Upstream 9e9d5a992 moved this popup out of ItemsTab into its own module.
        ok, err = pcall(require("Modules.AddImplicitPopup").AddImplicitToDisplayItem, it, it.displayItem)
    else
        ok, err = pcall(it[opener], it, arg)
    end
    main.OpenPopup = saved
    if not ok then craft = nil; return craftFail(tostring(err)) end
    if not captured then craft = nil; return craftFail("popup did not open") end
    craft = { kind = kind, slot = slot, item = it.displayItem, controls = captured.controls, frame = captured }
    return craftRecord()
end

function pob_itemsCraftState()
    local bm, it = ctx()
    if not craftLive(it) then return { open = false } end
    return craftRecord()
end

function pob_itemsCraftSet(name, value)
    local bm, it = ctx()
    if not craftLive(it) then return craftFail("no craft session") end
    local ctl = craftCtl(name)
    if not ctl then return craftFail("bad control " .. tostring(name)) end
    local setOk, setErr
    local ok, closed, err = withFrame(function() setOk, setErr = setCtl(ctl, value) end)
    if not ok then return craftFail(tostring(err)) end
    if closed then craft = nil; return { open = false, ok = true } end
    local st = craftRecord()
    st.ok = setOk and true or false
    if not setOk then st.error = setErr end
    return st
end

function pob_itemsCraftClick(name)
    local bm, it = ctx()
    if not craftLive(it) then return fail("no craft session") end
    local ctl = craftCtl(name)
    if not (ctl and ctl.onClick) then return fail("bad control " .. tostring(name)) end
    local ok, closed, err = withFrame(ctl.onClick)
    if not ok then return fail(tostring(err)) end
    if closed then craft = nil end
    return { ok = true, closed = closed, _emit = closed and { "items" } or nil }
end

-- Hover text for a dropdown row (index), a button, or a list row (index).
function pob_itemsCraftTooltip(name, index)
    local bm, it = ctx()
    if not craftLive(it) then return { lines = { } } end
    local ctl = craftCtl(name)
    if not ctl then return { lines = { } } end
    index = tonumber(index)
    local kind, lines = ctlKind(ctl), { }
    withFrame(function()
        lines = tipLines(function(tip)
            if kind == "drop" and ctl.tooltipFunc and index then
                ctl.tooltipFunc(tip, "HOVER", index, ctl.list[index])
            elseif kind == "button" and ctl.tooltipFunc then
                ctl.tooltipFunc(tip)
            elseif kind == "list" and index and ctl.list[index] then
                ctl:AddValueTooltip(tip, index, ctl.list[index])
            end
        end)
    end)
    return { lines = lines }
end

-- Legacy Cancel only closes; so does this.
function pob_itemsCraftClose()
    craft = nil
    return { ok = true }
end

-- One slice of the Anoint popup's notable list build (NotableDBControl:Draw's
-- list part). Driven by a job-scoped QML Timer until `running` is false.
function pob_itemsCraftStep()
    local bm, it = ctx()
    if not craftLive(it) or craft.kind ~= "anoint" then return { running = false } end
    local ctl = craft.controls.notableDB
    local res
    local ok, _, err = withFrame(function() res = stepListBuilder(ctl, it) end)
    if not ok then return { running = false, error = tostring(err) } end
    return res
end

-- "Add to build" / "Save" (ItemsTab:AddDisplayItem, ItemsTab.lua:1519-1527):
-- a new item auto-equips into the first empty valid slot; an existing id
-- replaces the item in place.
function pob_itemsAddDisplayItem()
    local bm, it = ctx()
    if not (it and it.displayItem) then return fail("no display item") end
    craft = nil
    it:AddDisplayItem()
    return done(nil, EMIT_TREE)
end

-- Edit-text popup (ItemsTab:EditDisplayItemText, ItemsTab.lua:2225-2273).
-- Mirrors ItemsTab.lua:20-26 `rarityDropList` (file-local in legacy).
local RARITIES = { "NORMAL", "MAGIC", "RARE", "UNIQUE", "RELIC" }

local function editTextRaw(text, rarityIndex)
    -- buildRaw (ItemsTab.lua:2227-2234)
    text = tostring(text or "")
    if text:match("^Item Class: .*\nRarity: ") or text:match("^Rarity: ") then return text end
    return "Rarity: " .. (RARITIES[tonumber(rarityIndex) or 3] or "RARE") .. "\n" .. text
end

local function rarityLabels()
    local labels = { }
    for i, r in ipairs(RARITIES) do labels[i] = (colorCodes[r] or "^7") .. r:sub(1, 1) .. r:sub(2):lower() end
    return labels
end

function pob_itemsEditTextInit()
    local bm, it = ctx()
    if not it then return nil end
    local d = it.displayItem
    local sel = 3
    if d then sel = isValueInArray(RARITIES, d.rarity) or 3 end
    return {
        isEdit = d ~= nil,
        title = d and "Edit Item Text" or "Create Custom Item from Text",
        saveLabel = d and "Save" or "Create",
        text = d and (d:BuildRaw():gsub("Rarity: %w+\n", "")) or "",
        rarities = rarityLabels(),
        raritySel = sel,
    }
end

-- Live validity + the Save button tooltip (ItemsTab.lua:2250-2267).
function pob_itemsEditTextCheck(text, rarityIndex)
    local bm, it = ctx()
    if not it then return { valid = false, lines = { }, children = { } } end
    local item = new("Item"):Item(editTextRaw(text, rarityIndex))
    if item.base then
        local td = tipData(function(tip) it:AddItemTooltip(tip, item, nil, true) end)
        td.valid = true
        return td
    end
    return { valid = false, children = { }, lines = tipLines(function(tip)
        tip:AddLine(14, "The item is invalid.")
        tip:AddLine(14, "Check that the item's title and base name are in the correct format.")
        tip:AddLine(14, "For Rare and Unique items, the first 2 lines must be the title and base name. E.g.:")
        tip:AddLine(14, "Abberath's Horn")
        tip:AddLine(14, "Goat's Horn")
        tip:AddLine(14, "For Normal and Magic items, the base name must be somewhere in the first line. E.g.:")
        tip:AddLine(14, "Scholar's Platinum Kris of Joy")
    end) }
end

-- Save / Create (ItemsTab.lua:2244-2251): re-create the display item from the
-- text, keeping its id so Save still replaces in place. Uses createDisplayItemSafe
-- to break any CopyAnointsAndEldritchImplicits mod-line table aliasing.
function pob_itemsEditTextSave(text, rarityIndex, alsoAdd)
    local bm, it = ctx()
    if not it then return fail("no build") end
    local raw = editTextRaw(text, rarityIndex)
    if not new("Item"):Item(raw).base then return fail("The item is invalid.") end
    local id = it.displayItem and it.displayItem.id
    craft = nil
    createDisplayItemSafe(it, raw, not it.displayItem, id)
    if alsoAdd then
        it:AddDisplayItem()
        return done(nil, EMIT_TREE)
    end
    return displayEdited(it)
end

-- Craft-item popup (ItemsTab:CraftItem, ItemsTab.lua:2774-2858).
-- Lifted from legacy because CraftItem creates a modal popup with local
-- `makeItem` and `controls`; remembers `lastCraftRaritySel`/`TypeSel`/`BaseSel`
-- on `itemsTab` identically to legacy.
local function craftBaseList(it, typeIdx)
    local typeList = it.build.data.itemBaseTypeList
    local typeName = typeList and typeList[typeIdx]
    if not typeName then return nil end
    return it.build.data.itemBaseLists[typeName], typeName
end

local function makeCraftItem(it, rarityIdx, title, typeIdx, baseIdx)
    rarityIdx = tonumber(rarityIdx)
    typeIdx = tonumber(typeIdx)
    baseIdx = tonumber(baseIdx)
    if not (rarityIdx and rarityIdx >= 1 and rarityIdx <= #RARITIES and rarityIdx % 1 == 0) then
        return nil, "bad rarity"
    end
    local baseList = typeIdx and craftBaseList(it, typeIdx)
    local base = baseList and baseIdx and baseList[baseIdx]
    if not base then return nil, "bad base" end
    local item = new("Item"):Item()
    item.name = base.name
    item.base = base.base
    item.baseName = base.name
    item.buffModLines = { }
    item.enchantModLines = { }
    item.classRequirementModLines = { }
    item.scourgeModLines = { }
    item.implicitModLines = { }
    item.explicitModLines = { }
    item.crucibleModLines = { }
    if base.base.type == "Amulet" or base.base.type == "Belt" or base.base.type == "Jewel"
            or base.base.type == "Quiver" or base.base.type == "Ring" or base.base.type == "Graft" then
        item.quality = nil
    else
        item.quality = 0
    end
    local raritySel = rarityIdx
    if base.base.flask
            or (base.base.type == "Jewel" and base.base.subType == "Charm")
            or base.base.type == "Tincture" then
        if raritySel == 3 then
            raritySel = 2
        end
    end
    if base.base.type == "Viscera" then
        raritySel = 1
    end
    if raritySel == 2 or raritySel == 3 then
        item.crafted = true
    end
    item.rarity = RARITIES[raritySel]
    if raritySel >= 3 then
        local t = tostring(title or "")
        item.title = t:match("%S") and t or "New Item"
    end
    if base.base.implicit then
        local implicitIndex = 1
        for line in base.base.implicit:gmatch("[^\n]+") do
            local modList, extra = modLib.parseMod(line)
            t_insert(item.implicitModLines, {
                line = line,
                extra = extra,
                modList = modList or { },
                modTags = base.base.implicitModTypes and base.base.implicitModTypes[implicitIndex] or { },
            })
            implicitIndex = implicitIndex + 1
        end
    end
    item:NormaliseQuality()
    item:BuildAndParseRaw()
    return item
end

function pob_itemsCraftNewInit(typeIdx)
    local bm, it = ctx()
    if not it then return nil end
    local typeList = bm.data.itemBaseTypeList or { }
    local types = { }
    for i, t in ipairs(typeList) do types[i] = t end
    local raritySel = it.lastCraftRaritySel or 3
    if raritySel < 1 or raritySel > #RARITIES then raritySel = 3 end
    local typeSel, baseList, baseSel
    if typeIdx ~= nil then
        typeSel = tonumber(typeIdx)
        baseList = typeSel and craftBaseList(it, typeSel)
        if not baseList then return fail("bad type") end
        baseSel = 1
    else
        typeSel = it.lastCraftTypeSel or 1
        if typeSel < 1 or typeSel > #typeList then typeSel = 1 end
        baseList = craftBaseList(it, typeSel) or { }
        baseSel = it.lastCraftBaseSel or 1
        if baseSel < 1 or baseSel > #baseList then baseSel = 1 end
    end
    return {
        ok = true,
        rarities = rarityLabels(),
        raritySel = raritySel,
        types = types,
        typeSel = typeSel,
        bases = dropLabels(baseList),
        baseSel = baseSel,
    }
end

function pob_itemsCraftNewTooltip(rarityIdx, title, typeIdx, baseIdx)
    local bm, it = ctx()
    if not it then return { lines = { }, children = { } } end
    local item = makeCraftItem(it, rarityIdx, title, typeIdx, baseIdx)
    if not item then return { lines = { }, children = { } } end
    return tipData(function(tip) it:AddItemTooltip(tip, item, nil, true) end)
end

function pob_itemsCraftNewCreate(rarityIdx, title, typeIdx, baseIdx)
    local bm, it = ctx()
    if not it then return fail("no build") end
    local item, err = makeCraftItem(it, rarityIdx, title, typeIdx, baseIdx)
    if not item then return fail(err) end
    craft = nil
    it:SetDisplayItem(item)
    markDisplayFresh(it)
    it.lastCraftRaritySel = tonumber(rarityIdx)
    it.lastCraftTypeSel = tonumber(typeIdx)
    it.lastCraftBaseSel = tonumber(baseIdx)
    local openEditText = (not item.crafted and item.rarity ~= "NORMAL") and true or false
    return { ok = true, openEditText = openEditText, _emit = { "items" } }
end

---------------------------------------------------------------------------
-- 6.4 Comparison rules & keyboard shortcut helpers
---------------------------------------------------------------------------

-- Ctrl+V paste item from game clipboard (ItemsTab.lua:1548-1552). Optional
-- `text` bypasses Paste() for selftests (QClipboard is unsafe under --headless).
-- Uses createDisplayItemSafe to break CopyAnointsAndEldritchImplicits aliasing.
function pob_itemsPaste(text)
    local bm, it = ctx()
    if not it then return fail("no build") end
    local raw = text
    if raw == nil then
        raw = Paste and Paste() or nil
    end
    if type(raw) ~= "string" or not raw:match("%S") then
        return fail("empty clipboard")
    end
    raw = raw:gsub("\r\n", "\n"):gsub("\r", "\n")
    if sanitiseText then raw = sanitiseText(raw) end
    if not new("Item"):Item(raw).base then
        return fail("invalid item text")
    end
    craft = nil
    local ok = createDisplayItemSafe(it, raw, true)
    if not ok then return fail("invalid item text") end
    markDisplayFresh(it)
    return { ok = true, name = it.displayItem.name or "", _emit = { "items" } }
end

-- Ctrl+D toggle stat differences in item tooltips (ItemsTab.lua:1575-1578).
function pob_itemsToggleStatDiff()
    local bm, it = ctx()
    if not it then return fail("no build") end
    it.showStatDifferences = not it.showStatDifferences
    dispKey.item, dispKey.rev, dispKey.showDiff = nil, nil, nil
    if it.displayItem then
        it:UpdateDisplayItemTooltip()
        markDisplayFresh(it)
    end
    bm.buildFlag = true
    return done({ showStatDifferences = it.showStatDifferences and true or false }, EMIT)
end

-- Rules: GetComparisonSlotNameForItem (ItemsTab.lua:2685-2702) and
-- IsItemValidForSlot (ItemsTab.lua:2705-2758), always after UpdateSockets().
function pob_itemsCompareSlot(kind, key, activeOnly)
    local bm, it = ctx()
    if not it then return "" end
    it:UpdateSockets()
    local item = resolve(it, kind, key)
    if not item then return "" end
    return it:GetComparisonSlotNameForItem(item, activeOnly and true or false) or ""
end

function pob_itemsIsValidForSlot(kind, key, slotName)
    local bm, it = ctx()
    if not it then return false end
    it:UpdateSockets()
    local item = resolve(it, kind, key)
    return (item ~= nil and it.slots[slotName] ~= nil and it:IsItemValidForSlot(item, slotName)) and true or false
end

---------------------------------------------------------------------------
-- Selftests
---------------------------------------------------------------------------

local function itSnapshot(bm, it)
    return {
        state = it:CreateUndoState(),
        undo = copyTable(it.undo, true), redo = copyTable(it.redo, true),
        modFlag = it.modFlag,
        useSecond = it.activeItemSet.useSecondWeaponSet,
        main = bm.mainSocketGroup,
        active = { },
    }
end

local function itRestore(bm, it, snap)
    it:RestoreUndoState(snap.state)
    it.undo, it.redo, it.modFlag = snap.undo, snap.redo, snap.modFlag
    it.activeItemSet.useSecondWeaponSet = snap.useSecond
    bm.mainSocketGroup = snap.main
    -- SetActiveItemSet writes live slot state back into the set it leaves.
    for slotName, slot in pairs(it.slots) do
        local e = it.activeItemSet[slotName]
        if not slot.nodeId and e then slot.active = e.active end
    end
    it:SetActiveItemSet(snap.state.activeItemSetId)
    bm.buildFlag = true
    pob_recalculate()
end

local function slotOf(s, name)
    for _, r in ipairs(s.slots) do
        if r.slotName == name then return r end
    end
end

local function finish(res, ok, err)
    res.ok = ok
    if not ok then res.error = tostring(err) end
    for k, v in pairs(res) do
        if type(v) == "boolean" and not v then res.ok = false end
    end
    res.restored = true
    return res
end

-- Part 6.1: item sets, weapon sets, slot panel state, equip rules, flasks.
function pob_selftestItemsSlots()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local res = { }
    local ok, err = pcall(function()
        -- Fixtures: a ring, a helmet, a one-hand sword, a flask.
        local function add(raw)
            local item = new("Item"):Item(raw)
            if not item.base then error("fixture base missing: " .. raw:match("\n(.-)\n")) end
            item:NormaliseQuality()
            it:AddItem(item, true)
            return item
        end
        local ring = add("Rarity: Rare\nST Ring\nGold Ring\n")
        local sword = add("Rarity: Rare\nST Sword\nRusted Sword\n")
        it:PopulateSlots()
        it:AddUndoState()           -- AddDisplayItem does this after AddItem

        local s = pob_itemsGetState()
        local r1, r2, r3 = slotOf(s, "Ring 1"), slotOf(s, "Ring 2"), slotOf(s, "Ring 3")
        res.slotsListed = #s.slots == #it.orderedSlots
        res.ring3Hidden = r3 ~= nil and r3.shown == (it.slots["Ring 3"]:IsShown() and true or false)
        res.flaskSlots = slotOf(s, "Flask 1") ~= nil and slotOf(s, "Flask 1").isFlask
            and slotOf(s, "Flask 5") ~= nil
        res.abyssalListed = slotOf(s, "Helmet Abyssal Socket 6") ~= nil
            and slotOf(s, "Weapon 1 Swap Abyssal Socket 1") ~= nil
        res.abyssalInactive = slotOf(s, "Helmet Abyssal Socket 1").inactive == true
            and slotOf(s, "Helmet Abyssal Socket 1").shown == false

        -- Options obey IsItemValidForSlot and follow the all-items order.
        local function hasOpt(rec, id)
            for _, o in ipairs(rec.options) do if o.id == id then return true end end
            return false
        end
        res.optionsValid = hasOpt(r1, ring.id) and not hasOpt(r1, sword.id)
            and hasOpt(slotOf(s, "Weapon 1"), sword.id) and r1.options[1].id == 0

        -- Equip: ring in Ring 1, rejected in Helmet, undo/redo round trip.
        local e = pob_itemsEquip("Ring 1", ring.id)
        res.equipOk = e.ok and it.activeItemSet["Ring 1"].selItemId == ring.id
            and slotOf(pob_itemsGetState(), "Ring 1").selItemId == ring.id
        res.equipInvalidRefused = not pob_itemsEquip("Helmet", ring.id).ok
            and it.activeItemSet["Helmet"].selItemId == 0
        pob_itemsUndo()
        res.undoUnequips = it.slots["Ring 1"].selItemId == 0 and it.items[ring.id] ~= nil
        pob_itemsRedo()
        res.redoEquips = it.slots["Ring 1"].selItemId == ring.id

        -- Same item cannot sit in both rings via EquipItemInSet + shift.
        pob_itemsEquip("Ring 1", 0)
        pob_itemsEquipInSet(ring.id, s.activeSet, true)
        res.shiftSecondSlot = it.slots["Ring 2"].selItemId == ring.id and it.slots["Ring 1"].selItemId == 0
        pob_itemsEquipInSet(ring.id, s.activeSet, false)
        res.noShiftFirstSlot = it.slots["Ring 1"].selItemId == ring.id
        res.keysRestored = IsKeyDown("SHIFT") == false

        -- Weapon sets: I / II flip useSecondWeaponSet; the weapon lives in the
        -- swap slot of set II only; main socket group follows.
        pob_itemsEquip("Weapon 1", sword.id)
        local sg = bm.skillsTab.socketGroupList
        local savedSlot = sg[1] and sg[1].slot
        if sg[1] then sg[1].slot = "Weapon 1" end
        bm.mainSocketGroup = 1
        pob_itemsSetWeaponSet(2)
        local s2 = pob_itemsGetState()
        res.setII = s2.useSecondWeaponSet == true
            and slotOf(s2, "Weapon 1").shown == false and slotOf(s2, "Weapon 1 Swap").shown == true
        res.setIILocked = pob_itemsSetWeaponSet(2).ok and it.activeItemSet.useSecondWeaponSet == true
        pob_itemsEquip("Weapon 1 Swap", sword.id)
        res.swapEquipOk = it.activeItemSet["Weapon 1 Swap"].selItemId == sword.id
        pob_itemsSetWeaponSet(1)
        res.setI = pob_itemsGetState().useSecondWeaponSet == false
        if sg[1] then sg[1].slot = savedSlot end

        -- Flask active checkbox persists into the set.
        local flask = add("Rarity: Magic\nLife Flask\nSmall Life Flask\n")
        it:PopulateSlots()
        pob_itemsEquip("Flask 1", flask.id)
        pob_itemsSetFlaskActive("Flask 1", true)
        res.flaskActive = it.activeItemSet["Flask 1"].active == true
            and slotOf(pob_itemsGetState(), "Flask 1").flaskActive == true
        res.flaskNotForRing = not pob_itemsSetFlaskActive("Ring 1", true).ok

        -- Item sets: new / select / copy / rename / move / delete.
        local nSets = #it.itemSetOrderList
        local firstId = it.itemSetOrderList[1]
        local n = pob_itemsNewSet("ST Set")
        res.newSetOk = n.ok and #it.itemSetOrderList == nSets + 1
            and it.itemSets[it.itemSetOrderList[n.index]].title == "ST Set"
        pob_itemsSetActiveSet(n.index)
        res.selectSetOk = it.activeItemSetId == it.itemSetOrderList[n.index]
            and it.slots["Ring 1"].selItemId == 0
        pob_itemsSetActiveSet(1)
        res.switchBackOk = it.slots["Ring 1"].selItemId == ring.id and it.slots["Flask 1"].active == true
        local cp = pob_itemsCopySet(1, "ST Copy")
        local cpSet = it.itemSets[it.itemSetOrderList[cp.index]]
        res.copySetOk = cp.ok and cpSet.id ~= firstId and cpSet["Ring 1"].selItemId == ring.id
            and cpSet["Ring 1"] ~= it.itemSets[firstId]["Ring 1"]
        pob_itemsRenameSet(cp.index, "ST Renamed")
        res.renameSetOk = cpSet.title == "ST Renamed" and not pob_itemsRenameSet(cp.index, "  ").ok
        local movedId = it.itemSetOrderList[cp.index]
        pob_itemsMoveSet(cp.index, 1)
        res.moveSetOk = it.itemSetOrderList[1] == movedId
        local tip = pob_itemsSetTooltip(1)
        local tipText = ""
        for _, l in ipairs(tip.lines) do tipText = tipText .. (l.text or "") end
        res.setTooltipOk = tipText:find("ST Ring", 1, true) ~= nil
        local activeId = it.activeItemSetId
        pob_itemsDeleteSet(isValueInArray(it.itemSetOrderList, activeId))
        res.deleteActiveSetOk = it.itemSets[activeId] == nil and it.itemSets[it.activeItemSetId] ~= nil
            and it.items[ring.id] ~= nil
        res.setListOk = #pob_itemsGetSetList().sets == #it.itemSetOrderList
        res.lastSetRefused = (function()
            while #it.itemSetOrderList > 1 do pob_itemsDeleteSet(1) end
            return not pob_itemsDeleteSet(1).ok
        end)()
    end)
    itRestore(bm, it, snap)
    -- restoring the undo state re-creates items; drop the fixtures we added.
    return finish(res, ok, err)
end

local function linesText(lines)
    local t = { }
    for _, l in ipairs(lines or { }) do t[#t + 1] = l.text or "" end
    return table.concat(t, "\n")
end

local function dbSnapshot(db)
    local s = { search = db.controls.search.buf, sortMode = db.sortMode }
    for _, name in ipairs(DB_FILTERS) do
        if db.controls[name] then s[name] = db.controls[name].selIndex end
    end
    return s
end

local function dbRestore(db, s)
    db.controls.search.buf = s.search
    for _, name in ipairs(DB_FILTERS) do
        if db.controls[name] and name ~= "sort" then db.controls[name].selIndex = s[name] end
    end
    db:SetSortMode(s.sortMode)      -- rebuilds sortOrder, re-selects the sort row
    db.listBuildFlag = true
end

local function dbRun(which, maxSteps)
    local r, steps = nil, 0
    repeat
        r = pob_itemsDBStep(which)
        steps = steps + 1
    until not r.running or steps >= maxSteps
    return r, steps
end

-- Part 6.2: all-items list, Uniques / Rare Templates DB (pumped loader +
-- list builder, filters, stat sort), shared items and shared item sets, and
-- the drop targets (list, slot, shared, minion dropdown).
function pob_selftestItemsLists()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local uniq, rare = it.controls.uniqueDB, it.controls.rareDB
    local uSnap, rSnap = dbSnapshot(uniq), dbSnapshot(rare)
    local selectDB = it.controls.selectDB.selIndex
    -- Shared lists persist through main:SaveSettings: restore both in place
    -- (the list controls hold these exact tables). Never call SaveSettings.
    local sharedItems = copyTable(main.sharedItemList, true)
    local sharedSets = copyTable(main.sharedItemSetList, true)
    local savedCopy = Copy
    local res = { }
    local ok, err = pcall(function()
        local copied
        Copy = function(text) copied = text end   -- the real Copy() crashes pob-qt --headless
        local function add(raw)
            local item = new("Item"):Item(raw)
            if not item.base then error("fixture base missing: " .. raw:match("\n(.-)\n")) end
            item:NormaliseQuality()
            it:AddItem(item, true)
            return item
        end
        local ring = add("Rarity: Rare\nLT Ring\nGold Ring\n")
        local ring2 = add("Rarity: Rare\nLT Other Ring\nIron Ring\n")
        it:PopulateSlots()
        it:AddUndoState()
        local function row(id)
            for _, r in ipairs(pob_itemsGetLists().items) do if r.key == id then return r end end
            return { label = "" }
        end
        local function pos(id) return isValueInArray(it.itemOrderList, id) or 0 end
        res.rowUnused = row(ring.id).label:find("(Unused)", 1, true) ~= nil
        res.rowsListed = #pob_itemsGetLists().items == #it.itemOrderList

        -- Ctrl+click toggles the primary slot; Shift targets the second slot.
        pob_itemsCtrlClick("item", ring.id, false)
        res.ctrlEquips = it.slots["Ring 1"].selItemId == ring.id
            and row(ring.id).label:find("(Unused)", 1, true) == nil
        pob_itemsCtrlClick("item", ring.id, false)
        res.ctrlToggles = it.slots["Ring 1"].selItemId == 0
        pob_itemsCtrlClick("item", ring.id, true)
        res.shiftSecondSlot = it.slots["Ring 2"].selItemId == ring.id and it.slots["Ring 1"].selItemId == 0

        -- Delete asks only for a used item (ItemListControl:OnSelDelete).
        res.deleteAsks = pob_itemsDeleteQuery(ring.id).message:find("equipped in Ring 2", 1, true) ~= nil
        res.deleteNoAsk = pob_itemsDeleteQuery(ring2.id).message == ""

        -- Tooltip with an explicit SHIFT, then IsKeyDown is back; Copy is CRLF.
        res.tooltipOk = linesText(pob_itemsTooltip("item", ring.id, true).lines):find("LT Ring", 1, true) ~= nil
        res.keysRestored = IsKeyDown("SHIFT") == false
        pob_itemsCopy("item", ring.id)
        res.copyCRLF = copied ~= nil and copied:find("LT Ring\r\n", 1, true) ~= nil

        -- Reorder (+ undo), then Sort puts the equipped ring first.
        local n = #it.itemOrderList
        pob_itemsMoveItem(pos(ring2.id), 1)
        res.moveOk = it.itemOrderList[1] == ring2.id
        pob_itemsUndo()
        res.moveUndo = it.itemOrderList[n] == ring2.id
        pob_itemsMoveItem(pos(ring2.id), 1)
        pob_itemsSortList()
        res.sortOk = #it.itemOrderList == n and pos(ring.id) < pos(ring2.id)

        -- Double-click opens an editable COPY with the same id.
        pob_itemsOpenForEdit("item", ring.id)
        res.editCopy = it.displayItem ~= nil and it.displayItem.id == ring.id and it.displayItem ~= it.items[ring.id]
        local d = pob_itemsGetLists().display
        res.displayShown = d.shown == true and d.addLabel == "Save" and #d.lines > 0
        pob_itemsCloseDisplayItem()
        res.editClosed = it.displayItem == nil and pob_itemsGetLists().display.shown == false

        -- Delete Unused keeps the equipped ring; Delete All; undo.
        pob_itemsDeleteUnused()
        res.deleteUnusedOk = it.items[ring2.id] == nil and it.items[ring.id] ~= nil
        pob_itemsDeleteAll()
        res.deleteAllOk = next(it.items) == nil and #it.itemOrderList == 0 and it.slots["Ring 2"].selItemId == 0
        pob_itemsUndo()
        res.deleteAllUndo = it.items[ring.id] ~= nil and it.itemSets[it.activeItemSetId]["Ring 2"].selItemId == ring.id

        -- Uniques DB: loader and list builder run only when pumped.
        local r = dbRun("unique", 20000)
        res.dbLoaded = not main.uniqueDB.loading and not r.running and r.error == nil
        res.leaguesLoaded = uniq.leaguesAndTypesLoaded == true and #uniq.typeList > 5
        local all = #pob_itemsDBState("unique").rows
        pob_itemsDBSetFilter("unique", "slot", isValueInArray(uniq.slotList, "Belt"))
        dbRun("unique", 100)
        local belts = pob_itemsDBState("unique").rows
        local allBelts = #belts > 1
        for _, b in ipairs(belts) do
            if main.uniqueDB.list[b.key]:GetPrimarySlot() ~= "Belt" then allBelts = false end
        end
        res.dbSlotFilter = allBelts and #belts < all
        res.dbCounts = all .. "/" .. #belts
        pob_itemsDBSetFilter("unique", "searchMode", 2)
        pob_itemsDBSetFilter("unique", "search", "headhunter")
        dbRun("unique", 100)
        local hh = pob_itemsDBState("unique").rows
        res.dbSearch = #hh >= 1 and hh[1].name:find("Headhunter", 1, true) ~= nil
        pob_itemsDBSetFilter("unique", "search", "")

        -- Stat sort over the belt subset: calcFunc per item x slot, sliced.
        local sortIdx
        for i, v in ipairs(uniq.controls.sort.list) do if v.stat == "Life" then sortIdx = i end end
        res.sortSet = pob_itemsDBSetFilter("unique", "sort", sortIdx).ok and uniq.sortDetail.stat == "Life"
        local sr, steps = dbRun("unique", 20000)
        local sorted = pob_itemsDBState("unique").rows
        local desc = #sorted == #belts
        for i = 2, #sorted do
            local a = main.uniqueDB.list[sorted[i - 1].key].measuredPower
            local b = main.uniqueDB.list[sorted[i].key].measuredPower
            if not (type(a) == "number" and type(b) == "number" and a >= b) then desc = false end
        end
        res.statSortDone = sr.error == nil and not sr.running
        res.statSortOrdered = desc
        res.statSortSteps = steps

        -- Ctrl+click a DB row copies it into the build and equips it.
        local beltName = sorted[1].key
        local dbItem = main.uniqueDB.list[beltName]
        local before = #it.itemOrderList
        local c = pob_itemsCtrlClick("unique", beltName, false)
        res.dbCtrlEquips = c.ok and #it.itemOrderList == before + 1 and it.slots["Belt"].selItemId == c.itemId
            and it.items[c.itemId] ~= dbItem and dbItem.id == nil

        -- Drop targets: the list (at an index), a slot (valid only).
        local d1 = pob_itemsDropOnList("unique", beltName, 1)
        res.dropOnListOk = d1.ok and it.itemOrderList[1] == d1.itemId and dbItem.id == nil
        res.canDropSlot = pob_itemsCanDropOnSlot("Belt", "unique", beltName)
            and not pob_itemsCanDropOnSlot("Helmet", "unique", beltName)
        res.dropOnSlotOk = pob_itemsDropOnSlot("Belt", "item", d1.itemId).ok and it.slots["Belt"].selItemId == d1.itemId
            and not pob_itemsDropOnSlot("Helmet", "item", d1.itemId).ok

        -- Rare Templates DB (no league / sort filters).
        local rr = dbRun("rare", 20000)
        local rst = pob_itemsDBState("rare")
        res.rareDBOk = rr.error == nil and not rst.loading and #rst.rows > 0 and rst.filters.league == nil

        -- Viscera DB (3.30 Wickerman items): same filters as Rare Templates.
        -- dbKindsMatch fails if the official selector ever gains another list.
        res.dbKindsMatch = #it.controls.selectDB.list == 3
        local vr = dbRun("viscera", 20000)
        local vst = pob_itemsDBState("viscera")
        res.visceraDBOk = vr.error == nil and not vst.loading and #vst.rows > 0 and vst.filters.league == nil
            and main.visceraDB.list[vst.rows[1].key] ~= nil
        res.visceraSelectOk = pob_itemsDBSetFilter("viscera", "selectDB", 3).ok and it.controls.selectDB.selIndex == 3
            and pob_itemsDBSetFilter("viscera", "selectDB", 9).ok and it.controls.selectDB.selIndex == 1
        local eyeKey
        for name in pairs(main.visceraDB.list) do
            if name:find("Greater Chimeral Eye", 1, true) then eyeKey = name end
        end
        local eyeTip = pob_itemsTooltip("viscera", eyeKey, false)
        res.visceraSkillOk = linesText(eyeTip.lines):find("Petrification Statue", 1, true) ~= nil
        res.visceraHeaderOk = eyeTip.header == "VISCERA" and eyeTip.showHeaderArt == true
        for _, side in ipairs({ "Left", "Middle", "Right" }) do
            local img = NewImageHandle()
            img:Load(eyeTip["header" .. side] or "")
            if img:ImageSize() == 0 then res.visceraHeaderOk = false end
        end
        local vc = pob_itemsCtrlClick("viscera", eyeKey, false)
        res.visceraCopyOk = vc.ok and it.items[vc.itemId] ~= nil and it.items[vc.itemId].type == "Viscera"
            and it.items[vc.itemId] ~= main.visceraDB.list[eyeKey] and main.visceraDB.list[eyeKey].id == nil
        copied = nil
        pob_itemsCopy("viscera", eyeKey)
        res.visceraCopyRaw = copied ~= nil and copied:find("Greater Chimeral Eye", 1, true) ~= nil

        -- Item type icons (ItemsTab:GetItemIcon): build and DB rows; no icon for a type without one.
        res.rowIconOk = (row(ring.id).icon or ""):match("Assets/icon_ring%.png$") ~= nil
        res.dbIconOk = (sorted[1].icon or ""):match("Assets/icon_belt%.png$") ~= nil
        res.noIconOk = vst.rows[1].icon == ""

        -- "(equipped)": the ring worn in Ring 2 is marked in Ring 1's choices, the spare one is not.
        local spare = add("Rarity: Rare\nLT Spare Ring\nGold Ring\n")
        it.slots["Ring 2"]:SetSelItemId(ring.id)
        it:PopulateSlots()
        local worn, unworn
        for _, s in ipairs(pob_itemsGetState().slots) do
            if s.slotName == "Ring 1" then
                for _, o in ipairs(s.options) do
                    if o.id == ring.id then worn = o.detail elseif o.id == spare.id then unworn = o.detail end
                end
            end
        end
        res.equippedDetailOk = worn == "^8(equipped)" and unworn == ""

        -- Minion dropdown drop: a DB item is copied into the given set.
        local ns = pob_itemsNewSet("LT Minion")
        local setId = it.itemSetOrderList[ns.index]
        pob_itemsDropOnMinion("unique", beltName, setId, false)
        local mId = it.itemSets[setId]["Belt"].selItemId
        res.minionDropOk = mId ~= 0 and it.items[mId] ~= nil and it.items[mId] ~= dbItem
        res.minionCanDropBool = type(pob_itemsCanDropOnMinion("unique", beltName)) == "boolean"

        -- Shared items: drop appends / inserts, copy back to the build, delete.
        local ringName = it.items[ring.id].name       -- rares: "LT Ring, Gold Ring"
        local nShared = #main.sharedItemList
        local s1 = pob_itemsDropOnShared("item", ring.id, nil)
        res.shareAppends = s1.ok and s1.index == nShared + 1 and main.sharedItemList[s1.index].name == ringName
        pob_itemsDropOnShared("unique", beltName, s1.index)
        res.shareInsertAt = main.sharedItemList[s1.index].name == dbItem.name
            and main.sharedItemList[s1.index + 1].name == ringName
        local fromShared = pob_itemsDropOnList("shared", s1.index + 1, nil)
        res.sharedToList = fromShared.ok and it.items[fromShared.itemId].name == ringName
            and it.items[fromShared.itemId] ~= main.sharedItemList[s1.index + 1]
        res.sharedRows = #pob_itemsGetLists().shared == #main.sharedItemList
        pob_itemsDeleteShared(s1.index)
        res.sharedDelete = #main.sharedItemList == nShared + 1 and main.sharedItemList[s1.index].name == ringName
        res.sharedNoCtrl = not pob_itemsCtrlClick("shared", s1.index, false).ok

        -- Shared item sets: share the active set, rename, import, delete.
        local nSets = #main.sharedItemSetList
        local sh = pob_itemsShareSet(isValueInArray(it.itemSetOrderList, it.activeItemSetId), nil)
        local shared = main.sharedItemSetList[sh.index]
        res.shareSetOk = sh.ok and #main.sharedItemSetList == nSets + 1
            and shared.slots["Ring 2"] ~= nil and shared.slots["Ring 2"].name == ringName
        pob_itemsRenameSharedSet(sh.index, "LT Shared")
        res.sharedSetRename = shared.title == "LT Shared" and not pob_itemsRenameSharedSet(sh.index, " ").ok
        res.sharedSetTooltip = linesText(pob_itemsSharedSetTooltip(sh.index).lines):find("LT Ring", 1, true) ~= nil
        local nOrder = #it.itemSetOrderList
        local imp = pob_itemsImportSharedSet(sh.index, 1)
        local newSet = it.itemSets[it.itemSetOrderList[1]]
        res.importSetOk = imp.ok and #it.itemSetOrderList == nOrder + 1 and newSet.title == "LT Shared"
            and newSet["Ring 2"].selItemId ~= 0 and it.items[newSet["Ring 2"].selItemId].name == ringName
        pob_itemsDeleteSharedSet(sh.index)
        res.sharedSetDelete = #main.sharedItemSetList == nSets
    end)
    Copy = savedCopy
    pcall(function()
        wipeTable(main.sharedItemList)
        for i, v in ipairs(sharedItems) do main.sharedItemList[i] = v end
        wipeTable(main.sharedItemSetList)
        for i, v in ipairs(sharedSets) do main.sharedItemSetList[i] = v end
    end)
    pcall(dbRestore, uniq, uSnap)
    pcall(dbRestore, rare, rSnap)
    it.controls.selectDB.selIndex = selectDB
    pcall(function() it:SetDisplayItem() end)
    itRestore(bm, it, snap)
    return finish(res, ok, err)
end

-- Part 6.3: display-item editor (panel buttons, variants, sockets / links,
-- edit-text popup) and the pob_addItemFromRaw invalid-text fix.
function pob_selftestItemsEditor()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local res = { }
    local ok, err = pcall(function()
        -- Create from text with no display item: the rarity is prepended.
        it:SetDisplayItem()
        local init = pob_itemsEditTextInit()
        res.createInit = init.isEdit == false and init.saveLabel == "Create" and init.raritySel == 3 and #init.rarities == 5
        local vText = "ET Variant\nLeather Belt\nVariant: One\nVariant: Two\nSelected Variant: 1\n"
            .. "{variant:1}+10 to maximum Life\n{variant:2}+20 to maximum Life\n"
        res.checkValid = pob_itemsEditTextCheck(vText, 4).valid == true
        local bad = pob_itemsEditTextCheck("Nothing Here\nNot A Base\n", 3)
        res.checkInvalid = bad.valid == false and linesText(bad.lines):find("The item is invalid.", 1, true) ~= nil
        res.saveInvalidRefused = not pob_itemsEditTextSave("Nothing Here\nNot A Base\n", 3, false).ok and it.displayItem == nil
        pob_itemsEditTextSave(vText, 4, false)
        res.createdUnique = it.displayItem ~= nil and it.displayItem.rarity == "UNIQUE" and it.displayItem.id == nil

        -- Variants: the live dropdown's selFunc rebuilds the item + tooltip.
        local ed = pob_itemsGetLists().display
        res.variantsListed = ed.shown == true and #ed.editor.variants == 1
            and #ed.editor.variants[1].list == 2 and ed.editor.variants[1].sel == 1
        pob_itemsDisplaySetVariant(1, 2)
        res.variantSet = it.displayItem.variant == 2
            and linesText(pob_itemsGetLists().display.lines):find("+20 to maximum Life", 1, true) ~= nil
        res.badVariantRefused = not pob_itemsDisplaySetVariant(1, 9).ok
        res.noSocketsOnBelt = pob_itemsGetLists().display.editor.socketSection == false

        -- Add to build: a new item auto-equips into an empty valid slot.
        local beltWasEmpty = it.slots["Belt"].selItemId == 0
        local n = #it.itemOrderList
        pob_itemsAddDisplayItem()
        local beltId = it.itemOrderList[#it.itemOrderList]
        res.added = #it.itemOrderList == n + 1 and it.displayItem == nil and it.items[beltId].variant == 2
        res.addAutoEquips = not beltWasEmpty or it.slots["Belt"].selItemId == beltId

        -- Sockets and links (text starting "Rarity:" is used as-is).
        pob_itemsEditTextSave("Rarity: Rare\nET Chest\nPlate Vest\nSockets: R-R G\n", 1, false)
        local e = pob_itemsGetLists().display.editor
        res.socketsListed = e.socketSection == true and e.sockets[1].shown and e.sockets[3].shown
            and not e.sockets[4].shown and e.sockets[1].link == true and e.sockets[2].link == false
            and e.addSocketShown == true and e.addSocketAt == 3 and #e.socketList == 4
        pob_itemsDisplaySetSocket(3, 3)
        res.socketColour = it.displayItem.sockets[3].color == "B"
        pob_itemsDisplaySetLink(2, true)
        res.linkOn = it.displayItem.sockets[3].group == it.displayItem.sockets[2].group
            and pob_itemsGetLists().display.editor.sockets[2].link == true
        pob_itemsDisplayAddSocket()
        res.socketAdded = #it.displayItem.sockets == 4 and pob_itemsGetLists().display.editor.sockets[4].shown == true
        res.rawSockets = it.displayItem:BuildRaw():find("Sockets: R-R-B ", 1, true) ~= nil
        res.hiddenSocketRefused = not pob_itemsDisplaySetSocket(6, 1).ok
        pob_itemsAddDisplayItem()
        local chestId = it.itemOrderList[#it.itemOrderList]

        -- Edit in place: a same-id copy; Save replaces, the list keeps its size.
        pob_itemsOpenForEdit("item", chestId)
        res.saveLabel = pob_itemsGetLists().display.addLabel == "Save"
        local nItems = #it.itemOrderList
        pob_itemsDisplaySetSocket(1, 2)
        res.editIsCopy = it.items[chestId].sockets[1].color == "R"
        pob_itemsAddDisplayItem()
        res.saveReplaces = #it.itemOrderList == nItems and it.items[chestId].sockets[1].color == "G"

        -- Edit text on an existing item keeps its id; "and add" saves it.
        pob_itemsOpenForEdit("item", chestId)
        local ti = pob_itemsEditTextInit()
        res.editInit = ti.isEdit == true and ti.saveLabel == "Save" and ti.raritySel == 3
            and ti.text:find("^Rarity:") == nil and ti.text:find("ET Chest", 1, true) ~= nil
        pob_itemsEditTextSave((ti.text:gsub("ET Chest", "ET Chest Two")), 3, true)
        res.editTextKeepsId = it.items[chestId] ~= nil and it.items[chestId].title == "ET Chest Two"
            and #it.itemOrderList == nItems and it.displayItem == nil

        pob_itemsOpenForEdit("item", chestId)
        pob_itemsCloseDisplayItem()
        res.cancelOk = it.displayItem == nil

        -- pob_addItemFromRaw: text with no base used to re-add the stale
        -- display item and report success.
        pob_itemsOpenForEdit("item", chestId)
        local stale = it.displayItem
        local n2 = #it.itemOrderList
        res.rawInvalidRefused = pob_addItemFromRaw("Nothing Here\nNot A Base\n") == nil and #it.itemOrderList == n2
        local rid = pob_addItemFromRaw("Rarity: Rare\nET Raw Ring\nGold Ring\n")
        res.rawValidAdds = rid ~= nil and it.items[rid] ~= nil and it.items[rid] ~= stale and it.displayItem == stale
        pob_itemsCloseDisplayItem()
    end)
    pcall(function() it:SetDisplayItem() end)
    itRestore(bm, it, snap)
    return finish(res, ok, err)
end

-- Part 6.3 item 2: craft controls (influence / quality / catalyst / cluster
-- sections and the Enchant / Anoint / Corrupt / Add Implicit popups).
function pob_selftestItemsCraft()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local res = { }
    local ok, err = pcall(function()
        it:SetDisplayItem()
        -- Influence (armour gets the eldritch list).
        pob_itemsEditTextSave("Rarity: Rare\nCF Helm\nIron Hat\n", 3, false)
        local e = pob_itemsGetLists().display.editor
        res.influenceShown = e.influence.shown == true and #e.influence.list == 1 + #itemLib.influenceInfo.all
        local shaperIdx, elderIdx
        for i, label in ipairs(e.influence.list) do
            if label == "Shaper" then shaperIdx = i elseif label == "Elder" then elderIdx = i end
        end
        res.influenceSet = pob_itemsDisplaySetControl("displayItemInfluence", shaperIdx).ok
            and pob_itemsDisplaySetControl("displayItemInfluence2", elderIdx).ok
            and it.displayItem.shaper == true and it.displayItem.elder == true
            and it.displayItem:BuildRaw():find("Shaper Item", 1, true) ~= nil
        -- Quality, incl. the empty box (Review Focus 2).
        pob_itemsDisplaySetControl("displayItemQualityEdit", "15")
        res.qualitySet = it.displayItem.quality == 15
        pob_itemsDisplaySetControl("displayItemQualityEdit", "")
        res.qualityEmptyIsZero = it.displayItem.quality == 0
            and pob_itemsGetLists().display.editor.quality.shown == true
        -- EditControl filter ("%D") and limit (2): "1a" -> 1, "150" -> 15.
        pob_itemsDisplaySetControl("displayItemQualityEdit", "1a")
        local q1 = it.displayItem.quality
        pob_itemsDisplaySetControl("displayItemQualityEdit", "150")
        res.editFilterLimit = q1 == 1 and it.displayItem.quality == 15
            and pob_itemsGetLists().display.editor.quality.text == "15"
        -- A ring is not influence-list "all"; a unique is not influenceable.
        pob_itemsEditTextSave("Rarity: Rare\nCF Ring\nGold Ring\nCrafted: true\n", 3, false)
        e = pob_itemsGetLists().display.editor
        res.ringDefaultInfluence = #e.influence.list == 1 + #itemLib.influenceInfo.default
        -- Catalyst on a crafted ring.
        res.catalystShown = e.catalyst.shown == true and e.catalyst.qualityShown == false and #e.catalyst.list == 13
        pob_itemsDisplaySetControl("displayItemCatalyst", 2)
        e = pob_itemsGetLists().display.editor
        res.catalystSet = it.displayItem.catalyst == 1 and it.displayItem.catalystQuality == 20
            and e.catalyst.qualityShown == true and e.catalyst.qualityText == "20"
        pob_itemsDisplaySetControl("displayItemCatalystQualityEdit", "10")
        res.catalystQuality = it.displayItem.catalystQuality == 10
        -- Cluster jewel (crafted Large).
        pob_itemsEditTextSave("Rarity: Rare\nCF Cluster\nLarge Cluster Jewel\nCrafted: true\n", 3, false)
        e = pob_itemsGetLists().display.editor
        local cj = it.displayItem.clusterJewel
        res.clusterShown = e.cluster.shown == true and #e.cluster.list > 1 and e.cluster.count == cj.minNodes
        pob_itemsDisplaySetControl("displayItemClusterJewelSkill", 2)
        local skillId = it.controls.displayItemClusterJewelSkill.list[2].skillId
        res.clusterSkill = it.displayItem.clusterJewelSkill == skillId
            and it.displayItem.enchantModLines[#it.displayItem.enchantModLines].line == table.concat(cj.skills[skillId].enchant, "\n")
        pob_itemsDisplaySetControl("displayItemClusterJewelNodeCount", 1)
        res.clusterNodes = it.displayItem.clusterJewelNodeCount == cj.maxNodes
            and it.displayItem.enchantModLines[1].line == "Adds " .. cj.maxNodes .. " Passive Skills"
        -- Guard rails.
        res.unknownControlRefused = not pob_itemsDisplaySetControl("displayItemBogus", 1).ok
        -- canBeInfluenced follows the BASE (Item.lua:792), not the rarity: a jewel has none.
        pob_itemsEditTextSave("Rarity: Unique\nCF Unique\nCobalt Jewel\n", 4, false)
        res.noInfluenceOnJewel = pob_itemsGetLists().display.editor.influence.shown == false

        -- Apply Enchantment through the captured legacy popup.
        pob_itemsEditTextSave("Rarity: Rare\nCF Enchant\nIron Hat\n", 3, false)
        res.enchantButton = pob_itemsGetLists().display.editor.craftButtons.enchant1 == true
        local st = pob_itemsCraftOpen("enchant", 1)
        res.enchantOpened = st.open == true and st.title == "Enchant Item"
            and st.controls.enchantment.type == "drop" and #st.controls.enchantment.list > 0
            and st.controls.save.label == "Enchant"
        local label = st.controls.enchantment.list[1]
        res.enchantTooltip = linesText(pob_itemsCraftTooltip("enchantment", 1).lines):find((label:match("^([^/]+)/") or label), 1, true) ~= nil
        pob_itemsCraftSet("enchantment", 1)
        local click = pob_itemsCraftClick("save")
        res.enchantApplied = click.ok and click.closed and pob_itemsCraftState().open == false
            and it.displayItem.enchantModLines[1].line == (label:match("^([^/]+)/") or label)
        pob_itemsCraftOpen("enchant", 1)
        pob_itemsCraftClick("remove")
        res.enchantRemoved = #it.displayItem.enchantModLines == 0
        -- Stale session (Review Focus 1).
        pob_itemsCraftOpen("enchant", 1)
        pob_itemsCloseDisplayItem()
        res.staleRefused = not pob_itemsCraftClick("save").ok and it.displayItem == nil
            and pob_itemsCraftState().open == false
        -- A replaced display item (paste / edit-text save) leaves the session
        -- non-nil; only craftLive's identity check can refuse the stale Save.
        pob_itemsEditTextSave("Rarity: Rare\nCF Replace\nIron Hat\n", 3, false)
        pob_itemsCraftOpen("enchant", 1)
        pob_itemsCraftSet("enchantment", 1)
        pob_itemsEditTextSave("Rarity: Rare\nCF Replacement\nIron Hat\n", 3, false)
        res.staleReplacedRefused = not pob_itemsCraftClick("save").ok
            and #it.displayItem.enchantModLines == 0 and pob_itemsCraftState().open == false
        -- With a display item open, only the unknown kind can refuse.
        res.badKindRefused = it.displayItem ~= nil and pob_itemsCraftOpen("nope", 1).open == false
        -- Slot must be a real slot of its popup (review fix).
        pob_itemsEditTextSave("Rarity: Rare\nCF Slot\nIron Hat\n", 3, false)
        res.badSlotRefused = pob_itemsCraftOpen("enchant", 3).open == false
            and pob_itemsCraftOpen("anoint", 9).open == false
            and pob_itemsCraftOpen("enchant", 1.5).open == false

        -- Anoint through the live NotableDB list (pumped like the item DB).
        local function pump(max)
            for _ = 1, max do if not pob_itemsCraftStep().running then return true end end
            return false
        end
        pob_itemsEditTextSave("Rarity: Rare\nCF Amulet\nGold Amulet\n", 3, false)
        st = pob_itemsCraftOpen("anoint", 1)
        res.anointOpened = st.open == true and st.title == "Anoint Item" and st.controls.notableDB.type == "list"
        res.anointListed = pump(5000) and #pob_itemsCraftState().controls.notableDB.rows > 0
        local node = craft.controls.notableDB.list[1]
        pob_itemsCraftSet("notableDB", 1)
        res.anointLabel = pob_itemsCraftState().controls.save.label == "Anoint " .. node.dn
        res.anointTooltip = linesText(pob_itemsCraftTooltip("notableDB", 1).lines):find(node.dn, 1, true) ~= nil
        pob_itemsCraftClick("save")
        res.anointApplied = it.displayItem.enchantModLines[1].line == "Allocates " .. node.dn
        -- Re-open with no selection: "Remove <name>" (Review Focus 3).
        pob_itemsCraftOpen("anoint", 1); pump(5000)
        res.anointRemove = pob_itemsCraftState().controls.save.label == "Remove " .. node.dn
        pob_itemsCraftClick("save")
        res.anointRemove = res.anointRemove and #it.displayItem.enchantModLines == 0
        -- Search filter narrows the list.
        pob_itemsCraftOpen("anoint", 1); pump(5000)
        local allRows = #pob_itemsCraftState().controls.notableDB.rows
        pob_itemsCraftSet("notableDB.search", node.dn); pump(5000)
        local rows = pob_itemsCraftState().controls.notableDB.rows
        res.anointSearch = #rows >= 1 and #rows < allRows
        pob_itemsCraftClose()
        -- The selection follows the node, not the row number, across a rebuild.
        pob_itemsCraftOpen("anoint", 1); pump(5000)
        local ndb = craft.controls.notableDB
        local selNode, otherNode = ndb.list[1], ndb.list[2]
        pob_itemsCraftSet("notableDB", 1)
        pob_itemsCraftSet("notableDB.search", otherNode.dn); pump(5000)
        local rec = pob_itemsCraftState().controls.notableDB
        res.notableSelFollowsNode = ndb.list[1] ~= selNode
            and (rec.sel == nil or ndb.list[rec.sel] == selNode)
            and pob_itemsCraftState().controls.save.label == "Anoint " .. selNode.dn
        pob_itemsCraftClose()
        res.anointHiddenOnBelt = (function()
            pob_itemsEditTextSave("Rarity: Rare\nCF Belt2\nLeather Belt\n", 3, false)
            return pob_itemsCraftOpen("anoint", 1).open == false
        end)()
        -- Corrupt a rare belt.
        pob_itemsEditTextSave("Rarity: Rare\nCF Belt\nLeather Belt\n", 3, false)
        st = pob_itemsCraftOpen("corrupt", nil)
        res.corruptOpened = st.open and st.title == "Corrupt Item" and st.controls.implicit1.shown
            and st.controls.implicit2.shown and not st.controls.implicit3.shown and not st.controls.implicits.shown
        pob_itemsCraftSet("implicit1", 2)
        local g = craft.controls.implicit1.list[2].mod.group
        local clash = false
        for _, row in ipairs(craft.controls.implicit2.list) do if row.mod and row.mod.group == g then clash = true end end
        res.corruptExcludesGroup = not clash                                   -- Review Focus 5
        local modLine = craft.controls.implicit1.list[2].mod[1]
        pob_itemsCraftClick("save")
        res.corruptApplied = it.displayItem.corrupted == true
            and it.displayItem.implicitModLines[1].line:find(modLine, 1, true) ~= nil
        -- Scourge: 3 dropdowns for a non-unique, popup grows (writes main.popups[1].height).
        pob_itemsEditTextSave("Rarity: Rare\nCF Belt3\nLeather Belt\n", 3, false)
        pob_itemsCraftOpen("corrupt", nil)
        st = pob_itemsCraftSet("source", 2)
        res.scourgeSource = st.ok and st.controls.implicit3.shown and not st.controls.implicit4.shown
            and st.height == 103 + 20 * 3
        pob_itemsCraftClose()
        -- Re-picking the current row is a no-op (DropDownControl:SetSel);
        -- changing it resets the implicit pickers.
        pob_itemsEditTextSave("Rarity: Rare\nCF Belt4\nLeather Belt\n", 3, false)
        pob_itemsCraftOpen("corrupt", nil)
        pob_itemsCraftSet("implicit1", 2)
        pob_itemsCraftSet("implicit2", 2)
        local pick1, pick2 = craft.controls.implicit1.selIndex, craft.controls.implicit2.selIndex
        pob_itemsCraftSet("source", craft.controls.source.selIndex)
        res.dropRepickKeeps = pick1 == 2 and craft.controls.implicit1.selIndex == pick1
            and craft.controls.implicit2.selIndex == pick2
        pob_itemsCraftSet("source", 2)
        res.dropChangeResets = craft.controls.implicit1.selIndex == 1
        pob_itemsCraftClose()
        -- Unique Roll Ranges.
        pob_itemsEditTextSave("Rarity: Unique\nCF Roll\nLeather Belt\nImplicits: 1\n+(25-40) to maximum Life\n+(40-50) to maximum Life\n", 4, false)
        st = pob_itemsCraftOpen("corrupt", nil)
        res.rollButtons = st.controls.implicits.shown and st.controls.rolls.shown
        pob_itemsCraftClick("rolls")
        pob_itemsCraftSet("rollRangeSlider1", 1)
        res.rollLabel = pob_itemsCraftState().controls.rollRangeValue1.label == "^71.22"
        pob_itemsCraftClick("save")
        res.rollApplied = it.displayItem.corrupted == true
            and math.abs((it.displayItem.explicitModLines[1].corruptedRange or 0) - 1.22) < 1e-9  -- 0.78 + 0.44 is not exactly 1.22 in floating point
        -- Add Implicit: Exarch replaces (Review Focus 4), Custom appends, blank adds nothing.
        pob_itemsEditTextSave("Rarity: Rare\nCF Helm2\nIron Hat\nSearing Exarch Item\n", 3, false)
        st = pob_itemsCraftOpen("implicit", nil)
        res.implicitSources = table.concat(st.controls.source.list, ",") == "Searing Exarch,Custom"
        local function exarchCount()
            local n = 0
            for _, l in ipairs(it.displayItem.implicitModLines) do if l.exarch then n = n + 1 end end
            return n
        end
        pob_itemsCraftClick("save")
        local n1 = exarchCount()
        pob_itemsCraftOpen("implicit", nil); pob_itemsCraftClick("save")
        res.eldritchReplaces = n1 > 0 and exarchCount() == n1
        pob_itemsCraftOpen("implicit", nil)
        pob_itemsCraftSet("source", #craft.controls.source.list); pob_itemsCraftSet("custom", "+10 to Strength")
        local before = #it.displayItem.implicitModLines
        pob_itemsCraftClick("save")
        local last = it.displayItem.implicitModLines[#it.displayItem.implicitModLines]
        res.customImplicit = #it.displayItem.implicitModLines == before + 1 and last.line == "+10 to Strength" and last.custom == true
        pob_itemsCraftOpen("implicit", nil)
        pob_itemsCraftSet("source", #craft.controls.source.list); pob_itemsCraftSet("custom", "   ")
        before = #it.displayItem.implicitModLines
        pob_itemsCraftClick("save")
        res.blankCustomIgnored = #it.displayItem.implicitModLines == before
    end)
    pcall(function() it:SetDisplayItem() end)
    itRestore(bm, it, snap)
    return finish(res, ok, err)
end

-- Phase 6 Part 6.3 item 3: affix dropdowns, custom/crucible popups, range sliders, line toggling.
function pob_selftestItemsAffix()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local res = { }
    local ok, err = pcall(function()
        it:SetDisplayItem()

        -- 1. verifyRange verbatim & boundary test
        res.verifyRangeIdentity = pob_verifyRange(0.25, 1, nil, nil) == 0.25
        local fakeItem = { affixes = {
            mod1 = { "(1-2) to Foo", statOrder = { 1 }, level = 1 },
            mod2 = { "(3-2) to Foo", statOrder = { 1 }, level = 2 },
        } }
        local fakeDrop = { selIndex = 1, list = { { modList = { "mod1", "mod2" } } } }
        local rFlipped = pob_verifyRange(0.3, 2, fakeDrop, fakeItem)
        res.verifyRangeFlipped = math.abs(rFlipped - 0.7) < 1e-9

        -- 2. Affix dropdown & roll slider on crafted rare belt
        pob_itemsEditTextSave("Rarity: Rare\nCF Affix Belt\nLeather Belt\nCrafted: true\n", 3, false)
        local aff = pob_itemsGetLists().display.editor.affix
        res.affixRowsCount = #aff.rows == 6
        local d1 = it.controls.displayItemAffix1
        res.affixListPopulated = d1 and d1.list and #d1.list > 1
        pob_itemsDisplaySetControl("displayItemAffix1", 2)
        res.affixPickApplied = it.displayItem.prefixes[1] ~= nil and it.displayItem.prefixes[1].modId ~= "None"
            and #it.displayItem.explicitModLines > 0
        local tip1 = pob_itemsDisplayTooltip("displayItemAffix1", 2)
        res.affixDropTooltip = tip1 and tip1.lines and #tip1.lines > 0
        local tipSlider = pob_itemsDisplayTooltip("displayItemAffixRange1", 0, 0.5)
        res.affixSliderTooltip = tipSlider and tipSlider.lines and #tipSlider.lines > 0
        pob_itemsDisplaySetControl("displayItemAffixRange1", 1.0)
        local rollMax = it.displayItem.prefixes[1].range
        pob_itemsDisplaySetControl("displayItemAffixRange1", 0.0)
        local rollMin = it.displayItem.prefixes[1].range
        res.affixSliderMutates = rollMax ~= rollMin

        -- 3. Custom modifier popup
        pob_itemsEditTextSave("Rarity: Rare\nCF Custom Belt\nLeather Belt\n", 3, false)
        local e = pob_itemsGetLists().display.editor
        res.customAddShown = e.custom.addShown == true
        local stCustom = pob_itemsCraftOpen("custom", 1)
        res.customPopupOpened = stCustom.open == true and stCustom.title == "Add Modifier to Item"
        local customSrcIdx = 1
        for idx, srcLabel in ipairs(stCustom.controls.source.list) do
            if srcLabel == "Custom" then customSrcIdx = idx break end
        end
        pob_itemsCraftSet("source", customSrcIdx)
        res.customFieldShown = pob_itemsCraftState().controls.custom.shown == true
        pob_itemsCraftSet("custom", "+55 to Maximum Mana")
        pob_itemsCraftClick("save")
        res.customModAdded = it.displayItem.customCount == 1
            and it.displayItem.explicitModLines[#it.displayItem.explicitModLines].line == "+55 to Maximum Mana"
        local cRows = pob_itemsGetLists().display.editor.custom.rows
        res.customRowListed = #cRows == 1 and cRows[1].text:find("+55 to Maximum Mana", 1, true) ~= nil
        pob_itemsDisplayRemoveCustom(1)
        res.customModRemoved = it.displayItem.customCount == 0
            and #pob_itemsGetLists().display.editor.custom.rows == 0

        -- 4. Crucible modifier popup
        pob_itemsEditTextSave("Rarity: Rare\nCF Sword\nCorsair Sword\n", 3, false)
        local eSword = pob_itemsGetLists().display.editor
        res.crucibleAddShown = eSword.custom.crucibleShown == true
        local stCrucible = pob_itemsCraftOpen("crucible", 1)
        res.cruciblePopupOpened = stCrucible.open == true and stCrucible.title == "Add Crucible Modifier to Item"
            and stCrucible.controls.modSelectNode1.shown == true
        pob_itemsCraftSet("modSelectNode1", 2)
        local pickedNode = craft.controls.modSelectNode1.list[2]
        local nodeLine = pickedNode.mod and pickedNode.mod[1]
        pob_itemsCraftClick("save")
        res.crucibleModAdded = it.displayItem.crucibleModLines ~= nil and #it.displayItem.crucibleModLines > 0
            and (not nodeLine or it.displayItem.crucibleModLines[1].line:find(nodeLine, 1, true) ~= nil)
        local cRowsCrucible = pob_itemsGetLists().display.editor.custom.rows
        res.crucibleRowListed = #cRowsCrucible > 0 and cRowsCrucible[1].kind:find("Crucible", 1, true) ~= nil
        pob_itemsDisplayRemoveCustom(1)
        res.crucibleModRemoved = #it.displayItem.crucibleModLines == 0

        -- 5. Range slider & stacked unique range sliders
        pob_itemsEditTextSave("Rarity: Rare\nCF Range Belt\nLeather Belt\n{range:0.5}+(25-40) to maximum Life\n", 3, false)
        local eRange = pob_itemsGetLists().display.editor
        res.rangeShown = eRange.range.shown == true and eRange.range.sliderShown == true
        pob_itemsDisplaySetControl("displayItemRangeSlider", 1.0)
        local r1 = it.displayItem.rangeLineList[1].range
        pob_itemsDisplaySetControl("displayItemRangeSlider", 0.0)
        local r0 = it.displayItem.rangeLineList[1].range
        res.rangeSliderMutatesRoll = r1 == 1.0 and r0 == 0.0

        local oldShowAll = main.showAllItemAffixes
        main.showAllItemAffixes = true
        pob_itemsEditTextSave("Rarity: Unique\nCF Stacked Belt\nLeather Belt\nImplicits: 1\n{range:0.5}+(25-40) to maximum Life\n{range:0.5}+(30-50) to Strength\n", 4, false)
        local eStacked = pob_itemsGetLists().display.editor
        res.stackedRowsShown = eStacked.range.shown == false and #eStacked.range.stacked >= 2
        pob_itemsDisplaySetControl("displayItemStackedRangeSlider2", 1.0)
        res.stackedSliderMutatesRoll = it.displayItem.rangeLineList[2] ~= nil and it.displayItem.rangeLineList[2].range == 1.0
        main.showAllItemAffixes = oldShowAll

        -- 6. Interactive mod line disabling / toggle
        pob_itemsEditTextSave("Rarity: Rare\nCF Toggle Belt\nLeather Belt\n+(25-40) to maximum Life\n", 3, false)
        local dLists = pob_itemsGetLists().display
        local toggleIdx
        for i, line in ipairs(dLists.lines) do
            if line.toggle == true then toggleIdx = i break end
        end
        res.toggleLineFound = toggleIdx ~= nil and dLists.lines[toggleIdx].strike == false
        pob_itemsDisplayToggleLine(toggleIdx)
        local dListsToggled = pob_itemsGetLists().display
        res.toggleLineStruck = dListsToggled.lines[toggleIdx].strike == true
        pob_itemsDisplayToggleLine(toggleIdx)
        local dListsUntoggled = pob_itemsGetLists().display
        res.toggleLineRestored = dListsUntoggled.lines[toggleIdx].strike == false
    end)
    pcall(function() it:SetDisplayItem() end)
    itRestore(bm, it, snap)
    return finish(res, ok, err)
end

-- Phase 6 Part 6.3 item 4: Craft-item popup (rarity/title/type/base, live base
-- tooltip, flask/charm/tincture RARE->MAGIC clamp, quality=nil rules,
-- NormaliseQuality, BuildAndParseRaw, SetDisplayItem, edit-text trigger,
-- lastCraft*Sel preservation).
function pob_selftestItemsCraftNew()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local savedRarity, savedType, savedBase = it.lastCraftRaritySel, it.lastCraftTypeSel, it.lastCraftBaseSel
    local res = { }
    local ok, err = pcall(function()
        it:SetDisplayItem()
        it.lastCraftRaritySel, it.lastCraftTypeSel, it.lastCraftBaseSel = nil, nil, nil

        local init = pob_itemsCraftNewInit()
        res.initDefaults = init ~= nil and init.ok == true
            and init.raritySel == 3 and init.typeSel == 1 and init.baseSel == 1
            and #init.rarities == 5 and #init.types > 10 and #init.bases > 0

        local function findType(name)
            for i, t in ipairs(init.types) do
                if t == name then return i end
            end
        end
        local function findBase(typeIdx, wantedName)
            local list = craftBaseList(it, typeIdx)
            if not list then return nil end
            for i, b in ipairs(list) do
                if b.name == wantedName then return i, b end
            end
            return 1, list[1]
        end

        -- Type switch updates base list and resets baseSel to 1; bad type refused.
        -- Viscera has no rarity: whatever is picked, the result is a plain NORMAL item.
        local visceraType
        for i, t in ipairs(init.types) do if t:find("^Viscera") then visceraType = visceraType or i end end
        local crViscera = visceraType and pob_itemsCraftNewCreate(3, "ST Viscera", visceraType, 1) or { }
        res.visceraCraftOk = crViscera.ok == true and it.displayItem ~= nil and it.displayItem.type == "Viscera"
            and it.displayItem.rarity == "NORMAL" and not it.displayItem.crafted

        local beltType = findType("Belt")
        local swordType = findType("One Handed Sword")
        local flaskType = findType("Flask: Life")
        local charmType = findType("Jewel: Charm")
        local tinctureType = findType("Tincture")
        local amuletType = findType("Amulet")
        local ringType = findType("Ring")
        local jewelType = findType("Jewel")
        local quiverType = findType("Quiver")
        local graftType = findType("Graft")
        res.fixtureTypesFound = beltType ~= nil and swordType ~= nil and flaskType ~= nil
            and charmType ~= nil and tinctureType ~= nil and amuletType ~= nil
            and ringType ~= nil and jewelType ~= nil and quiverType ~= nil

        local beltInit = pob_itemsCraftNewInit(beltType)
        res.typeSwitchOk = beltInit.ok == true and beltInit.typeSel == beltType and beltInit.baseSel == 1
            and #beltInit.bases == #craftBaseList(it, beltType)
        res.badTypeRefused = not pob_itemsCraftNewInit(99999).ok

        -- Live base tooltip for Leather Belt renders name + implicit life mod.
        local leatherIdx = findBase(beltType, "Leather Belt")
        local tip = pob_itemsCraftNewTooltip(3, "Preview Belt", beltType, leatherIdx)
        local tipTxt = linesText(tip.lines)
        res.baseTooltipOk = tipTxt:find("Preview Belt", 1, true) ~= nil
            and tipTxt:find("Leather Belt", 1, true) ~= nil
            and tipTxt:find("maximum Life", 1, true) ~= nil

        -- Rare weapon: crafted=true, quality normalised to 20, title applied, no edit-text trigger.
        local swordIdx = findBase(swordType, "Corsair Sword")
        local crSword = pob_itemsCraftNewCreate(3, "ST Crafted Blade", swordType, swordIdx)
        res.rareWeaponOk = crSword.ok == true and crSword.openEditText == false
            and it.displayItem ~= nil and it.displayItem.rarity == "RARE"
            and it.displayItem.crafted == true and it.displayItem.title == "ST Crafted Blade"
            and it.displayItem.quality == 20 and #it.displayItem.implicitModLines > 0
            and it.displayItem.implicitModLines[1].modList ~= nil and #it.displayItem.implicitModLines[1].modList > 0

        -- Blank title falls back to "New Item" for rarity >= 3.
        local crBlank = pob_itemsCraftNewCreate(3, "   ", beltType, leatherIdx)
        res.blankTitleDefault = crBlank.ok == true and it.displayItem.title == "New Item"

        -- quality = nil for Amulet / Belt / Jewel / Quiver / Ring / Graft.
        local qualNil = true
        for _, tIdx in ipairs({ amuletType, beltType, jewelType, quiverType, ringType, graftType }) do
            if tIdx then
                local cr = pob_itemsCraftNewCreate(3, "", tIdx, 1)
                if not (cr.ok and it.displayItem and it.displayItem.quality == nil) then
                    qualNil = false
                end
            end
        end
        res.qualityNilTypes = qualNil

        -- Flask / Charm / Tincture: RARE (3) clamps to MAGIC (2) with crafted=true,
        -- while lastCraftRaritySel preserves the user's chosen rarity (3).
        local crFlask = pob_itemsCraftNewCreate(3, "Ignored", flaskType, 1)
        local flaskClamped = crFlask.ok and crFlask.openEditText == false
            and it.displayItem.rarity == "MAGIC" and it.displayItem.crafted == true
            and it.displayItem.quality == 20 and it.lastCraftRaritySel == 3
        local crCharm = pob_itemsCraftNewCreate(3, "Ignored", charmType, 1)
        local charmClamped = crCharm.ok and crCharm.openEditText == false
            and it.displayItem.rarity == "MAGIC" and it.displayItem.crafted == true
            and it.displayItem.quality == nil
        local crTinc = pob_itemsCraftNewCreate(3, "Ignored", tinctureType, 1)
        local tincClamped = crTinc.ok and crTinc.openEditText == false
            and it.displayItem.rarity == "MAGIC" and it.displayItem.crafted == true
            and it.displayItem.quality == 20
        res.rareClampMagic = flaskClamped and charmClamped and tincClamped

        -- NORMAL: not crafted, does NOT open edit-text popup.
        local crNorm = pob_itemsCraftNewCreate(1, "Ignored", beltType, leatherIdx)
        res.normalNoEditText = crNorm.ok and crNorm.openEditText == false
            and it.displayItem.rarity == "NORMAL" and not it.displayItem.crafted

        -- MAGIC: crafted, does NOT open edit-text popup.
        local crMagic = pob_itemsCraftNewCreate(2, "Ignored", beltType, leatherIdx)
        res.magicCrafted = crMagic.ok and crMagic.openEditText == false
            and it.displayItem.rarity == "MAGIC" and it.displayItem.crafted == true

        -- UNIQUE & RELIC: non-crafted and non-NORMAL -> triggers edit-text popup.
        local crUniq = pob_itemsCraftNewCreate(4, "ST Unique Belt", beltType, leatherIdx)
        res.uniqueOpensEditText = crUniq.ok and crUniq.openEditText == true
            and it.displayItem.rarity == "UNIQUE" and not it.displayItem.crafted
            and it.displayItem.title == "ST Unique Belt"
        local crRelic = pob_itemsCraftNewCreate(5, "", beltType, leatherIdx)
        res.relicOpensEditText = crRelic.ok and crRelic.openEditText == true
            and it.displayItem.rarity == "RELIC" and not it.displayItem.crafted
            and it.displayItem.title == "New Item"

        -- lastCraftRaritySel / TypeSel / BaseSel preserved across re-init.
        local reinit = pob_itemsCraftNewInit()
        res.lastSelPreserved = reinit.raritySel == 5 and reinit.typeSel == beltType and reinit.baseSel == leatherIdx

        -- Invalid arguments refused.
        res.invalidRefused = not pob_itemsCraftNewCreate(99, "", beltType, 1).ok
            and not pob_itemsCraftNewCreate(3, "", 99999, 1).ok
            and not pob_itemsCraftNewCreate(3, "", beltType, 99999).ok
    end)
    it.lastCraftRaritySel, it.lastCraftTypeSel, it.lastCraftBaseSel = savedRarity, savedType, savedBase
    pcall(function() it:SetDisplayItem() end)
    itRestore(bm, it, snap)
    return finish(res, ok, err)
end

-- Phase 6 Part 6.4: comparison tooltips (slotOnlyTooltips, equipped diffs,
-- influence header art/badges, DB source text, Shift-held granted-skill child
-- tooltips, jewel-radius cloned-spec compare), rules (IsItemValidForSlot,
-- GetComparisonSlotNameForItem, CopyAnointsAndEldritchImplicits non-aliasing
-- + hover safety), pob_itemsPaste, and Ctrl+D showStatDifferences toggle.
function pob_selftestItemsCompare()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local snap = itSnapshot(bm, it)
    local spec = bm.spec
    local specSnap = spec:CreateUndoState()
    local savedJewels = copyTable(spec.jewels, true)
    local savedSlotOnly = main.slotOnlyTooltips
    local savedMigrate = main.migrateEldritchImplicits
    local savedFlavour = main.showFlavourText
    local savedShowDiff = it.showStatDifferences
    local res = { }
    local ok, err = pcall(function()
        it:SetDisplayItem()
        it.showStatDifferences = true
        main.showFlavourText = true
        main.slotOnlyTooltips = true

        local function add(raw)
            local item = new("Item"):Item(raw)
            if not item.base then error("fixture base missing: " .. tostring(raw:match("\n(.-)\n"))) end
            item:NormaliseQuality()
            it:AddItem(item, true)
            return item
        end

        -- 1. Influence header art & badges (dual + single influence)
        local infHelm = add("Rarity: Rare\nCP Dual Helm\nIron Hat\nShaper Item\nElder Item\n+30 to maximum Life\n")
        local singleHelm = add("Rarity: Rare\nCP Single Helm\nIron Hat\nSearing Exarch Item\n+20 to maximum Life\n")
        it:PopulateSlots()
        local infTip = pob_itemsTooltip("item", infHelm.id, false)
        res.influenceDualHeader = infTip.header == "RARE" and infTip.showHeaderArt == true
            and infTip.influenceHeader1 == "Shaper" and infTip.influenceHeader2 == "Elder"
            and infTip.influenceIcon1:find("shapericon.png", 1, true) ~= nil
            and infTip.influenceIcon2:find("eldericon.png", 1, true) ~= nil
            and infTip.headerLeft:find("itemsheaderrareleft.png", 1, true) ~= nil
            and infTip.color:sub(1, 1) == "#"
        local sTip = pob_itemsTooltip("item", singleHelm.id, false)
        res.influenceSingleMirror = sTip.influenceHeader1 == "Exarch" and sTip.influenceHeader2 == "Exarch"

        -- 2. Source text in DB mode
        dbRun("unique", 20000)
        local srcName
        for name, uItem in pairs(main.uniqueDB.list) do
            if uItem.source and uItem.source ~= "" then srcName = name break end
        end
        local srcTip = srcName and pob_itemsTooltip("unique", srcName, false) or { lines = { } }
        res.sourceTextShown = srcName ~= nil and linesText(srcTip.lines):find("Source:", 1, true) ~= nil

        -- 3. Shift-held granted-skill child tooltips
        local skillRing = add("Rarity: Rare\nCP Skill Ring\nGold Ring\nGrants Level 20 Herald of Ash Skill\n")
        local tipNoShift = pob_itemsTooltip("item", skillRing.id, false)
        local tipShift = pob_itemsTooltip("item", skillRing.id, true)
        res.grantedSkillTipHint = linesText(tipNoShift.lines):find("Hold Shift", 1, true) ~= nil
            and #tipNoShift.children == 0
        res.grantedSkillShiftChild = #tipShift.children >= 1 and #tipShift.children[1].lines > 0
            and linesText(tipShift.children[1].lines):find("Herald of Ash", 1, true) ~= nil
            and IsKeyDown("SHIFT") == false

        -- 4. Equipped diffs + main.slotOnlyTooltips
        local ring1 = add("Rarity: Rare\nCP Ring One\nGold Ring\n+10 to maximum Life\n")
        local ring2 = add("Rarity: Rare\nCP Ring Two\nGold Ring\n+15 to maximum Life\n")
        local ring3 = add("Rarity: Rare\nCP Ring Upgrade\nGold Ring\n+80 to maximum Life\n")
        it:PopulateSlots()
        pob_itemsEquip("Ring 1", ring1.id)
        pob_itemsEquip("Ring 2", ring2.id)

        main.slotOnlyTooltips = true
        local slotOnlyTxt = linesText(pob_itemsSlotTooltip("Ring 1", ring3.id, false).lines)
        res.slotOnlyOneSlot = slotOnlyTxt:find("Equipping this item in Ring 1 will give you:", 1, true) ~= nil
            and slotOnlyTxt:find("Equipping this item in Ring 2 will give you:", 1, true) == nil
            and slotOnlyTxt:find("Life", 1, true) ~= nil

        main.slotOnlyTooltips = false
        local allSlotsTxt = linesText(pob_itemsSlotTooltip("Ring 1", ring3.id, false).lines)
        res.slotAllTwoSlots = allSlotsTxt:find("Equipping this item in Ring 1 will give you:", 1, true) ~= nil
            and allSlotsTxt:find("Equipping this item in Ring 2 will give you:", 1, true) ~= nil

        main.slotOnlyTooltips = true
        local removeTxt = linesText(pob_itemsSlotTooltip("Ring 1", 0, false).lines)
        res.slotSelfRemoveDiff = removeTxt:find("Removing this item from Ring 1 will give you:", 1, true) ~= nil
            and removeTxt:find("Life", 1, true) ~= nil

        -- 5. Rules: IsItemValidForSlot & GetComparisonSlotNameForItem
        local bow = add("Rarity: Rare\nCP Bow\nShort Bow\n")
        local quiver = add("Rarity: Rare\nCP Quiver\nSerrated Arrow Quiver\n")
        local shield = add("Rarity: Rare\nCP Shield\nSplintered Tower Shield\n")
        local wand = add("Rarity: Rare\nCP Wand\nDriftwood Wand\n")
        local dagger = add("Rarity: Rare\nCP Dagger\nGlass Shank\n")
        local sword = add("Rarity: Rare\nCP Sword\nRusted Sword\n")
        it:PopulateSlots()
        pob_itemsEquip("Weapon 1", bow.id)
        res.validBowOffhand = pob_itemsIsValidForSlot("item", quiver.id, "Weapon 2") == true
            and pob_itemsIsValidForSlot("item", shield.id, "Weapon 2") == false
        pob_itemsEquip("Weapon 1", wand.id)
        res.validWandDualWield = pob_itemsIsValidForSlot("item", wand.id, "Weapon 2") == true
            and pob_itemsIsValidForSlot("item", dagger.id, "Weapon 2") == false

        res.compareSlotEquipped = pob_itemsCompareSlot("item", ring2.id, false) == "Ring 2"
        res.compareSlotPrimary = pob_itemsCompareSlot("item", ring3.id, false) == "Ring 1"
        pob_itemsSetWeaponSet(2)
        res.compareSlotSwapActive = pob_itemsCompareSlot("item", sword.id, true) == "Weapon 1 Swap"
        pob_itemsSetWeaponSet(1)

        -- 6. Jewel-radius cloned-spec comparison (Intuitive Leap + disconnected node)
        -- Intuitive Leap has zero stat mods of its own; any diff on removal can ONLY
        -- come from buildSpecForJewelComparison cloning the spec and pruning discNode.
        local leap = add("Rarity: Unique\nIntuitive Leap\nViridian Jewel\nRadius: Small\nPassives in Radius can be Allocated without being connected to your tree\n")
        local plainJewel = add("Rarity: Rare\nCP Plain Jewel\nCobalt Jewel\n+10 to maximum Life\n")
        it:PopulateSlots()
        local sockNode
        for _, n in pairs(spec.nodes) do
            if n.type == "Socket" and not n.expansionJewel and not n.charmSocket and n.path and #n.path > 0 then
                -- Pick a socket whose Small radius contains at least one stat node not on its path.
                local onPath = { [n.id] = true }
                for _, pn in ipairs(n.path) do onPath[pn.id] = true end
                local hasCandidate = false
                for rnId, rn in pairs(n.nodesInRadius and n.nodesInRadius[1] or { }) do
                    if not onPath[rnId] and (rn.type == "Normal" or rn.type == "Notable") and rn.modList and #rn.modList > 0 then
                        hasCandidate = true
                        break
                    end
                end
                if hasCandidate and (not sockNode or #n.path < #sockNode.path) then
                    sockNode = n
                end
            end
        end
        res.jewelSocketFound = sockNode ~= nil
        if sockNode then
            spec:AllocNode(sockNode)
            spec:BuildAllDependsAndPaths()
            bm.buildFlag = true
            pob_recalculate()
            -- Empty allocated socket is chosen by GetComparisonSlotNameForItem for unequipped jewels.
            res.compareSlotEmptyJewel = pob_itemsCompareSlot("item", plainJewel.id, false) == ("Jewel " .. sockNode.id)

            local sockSlotName = "Jewel " .. sockNode.id
            pob_itemsEquip(sockSlotName, leap.id)
            spec:BuildAllDependsAndPaths()
            bm.buildFlag = true
            pob_recalculate()

            -- Pick an unallocated, disconnected stat node inside Intuitive Leap's radius.
            local discNode
            for _, n in pairs(spec.nodes) do
                if not n.alloc and (n.type == "Normal" or n.type == "Notable")
                        and n.intuitiveLeapLikesAffecting and #n.intuitiveLeapLikesAffecting > 0
                        and n.modList and #n.modList > 0 then
                    local adjAlloc = false
                    for _, ln in ipairs(n.linked or { }) do
                        if ln.alloc then adjAlloc = true break end
                    end
                    if not adjAlloc then discNode = n break end
                end
            end
            res.radiusDiscNodeFound = discNode ~= nil
            if discNode then
                spec:AllocNode(discNode)
                spec:BuildAllDependsAndPaths()
                bm.buildFlag = true
                pob_recalculate()
                local leapTip = pob_itemsSlotTooltip(sockSlotName, leap.id, false)
                local leapTxt = linesText(leapTip.lines)
                local afterHdr = leapTxt:match("Removing this item from .- will give you:(.*)$") or ""
                res.radiusJewelCompareDiff = discNode.alloc == true
                    and afterHdr:find("%^x[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][%+%-]") ~= nil
                res.radiusSpecUnmutated = spec.allocNodes[discNode.id] ~= nil
                    and spec.jewels[sockNode.id] == leap.id and it.items[-1] == nil
            end
        end

        -- 7. CopyAnointsAndEldritchImplicits: non-aliasing on editor paths + hover safety
        local anointedAmu = add("Rarity: Rare\nCP Equipped Amu\nGold Amulet\nImplicits: 2\n{crafted}Allocates Beef\n12% increased Rarity of Items found\n")
        local eldritchHelm = add("Rarity: Rare\nCP Eldritch Helm\nIron Hat\nSearing Exarch Item\nImplicits: 1\n{exarch}10% increased Armour\n")
        it:PopulateSlots()
        pob_itemsEquip("Amulet", anointedAmu.id)
        pob_itemsEquip("Helmet", eldritchHelm.id)
        main.migrateEldritchImplicits = true

        -- Hovering an un-anointed Shaper amulet must NOT copy anoints or touch displayItem.
        local shaperAmuRaw = "Item Class: Amulets\r\nRarity: Rare\r\nCP Shaper Amu\r\nGold Amulet\r\nShaper Item\r\n+25 to maximum Life\r\n"
        local hoverAmu = add(shaperAmuRaw:gsub("\r\n", "\n"))
        it:SetDisplayItem()
        local hTip = pob_itemsTooltip("item", hoverAmu.id, false)
        res.hoverNoAnointCopy = #hoverAmu.enchantModLines == 0
            and linesText(hTip.lines):find("Allocates Beef", 1, true) == nil
            and it.displayItem == nil

        -- Pasting a Shaper amulet triggers ItemsTab.lua:2047 alias + :2056 early return;
        -- createDisplayItemSafe MUST break the enchantModLines alias!
        local pasted = pob_itemsPaste(shaperAmuRaw)
        local dispAmu = it.displayItem
        local anointCopied = dispAmu ~= nil and #dispAmu.enchantModLines == 1
            and dispAmu.enchantModLines[1].line == "Allocates Beef"
        local notAliased = dispAmu ~= nil and dispAmu.enchantModLines ~= anointedAmu.enchantModLines
        if dispAmu then
            -- Mutating displayItem's enchantModLines must NOT affect the equipped amulet.
            dispAmu.enchantModLines[1].line = "MUTATED_TEST"
        end
        res.anointNonAliasing = pasted.ok == true and anointCopied and notAliased
            and anointedAmu.enchantModLines[1].line == "Allocates Beef"

        -- Eldritch implicit migration via paste also breaks implicitModLines alias.
        local plainHelmRaw = "Rarity: Rare\nCP Pasted Helm\nIron Hat\n+40 to maximum Life\n"
        local pHelm = pob_itemsPaste(plainHelmRaw)
        local dispHelm = it.displayItem
        res.eldritchNonAliasing = pHelm.ok == true and dispHelm ~= nil
            and dispHelm.cleansing == true and #dispHelm.implicitModLines >= 1
            and dispHelm.implicitModLines ~= eldritchHelm.implicitModLines

        -- Invalid / empty paste refused without clobbering displayItem.
        res.pasteInvalidRefused = not pob_itemsPaste("").ok
            and not pob_itemsPaste("Not an item\nTotally Bogus Base\n").ok
            and it.displayItem == dispHelm

        -- 8. Ctrl+D showStatDifferences toggle refreshes display tooltip
        local beforeToggle = linesText(pob_itemsGetLists().display.lines)
        local tOff = pob_itemsToggleStatDiff()
        local offTxt = linesText(pob_itemsGetLists().display.lines)
        local tOn = pob_itemsToggleStatDiff()
        local onTxt = linesText(pob_itemsGetLists().display.lines)
        res.ctrlDToggle = tOff.ok == true and tOff.showStatDifferences == false
            and offTxt:find("Press Ctrl+D", 1, true) ~= nil
            and offTxt:find("Equipping this item", 1, true) == nil
            and tOn.ok == true and tOn.showStatDifferences == true
            and beforeToggle:find("Equipping this item", 1, true) ~= nil
            and onTxt:find("Equipping this item", 1, true) ~= nil
    end)
    main.slotOnlyTooltips = savedSlotOnly
    main.migrateEldritchImplicits = savedMigrate
    main.showFlavourText = savedFlavour
    it.showStatDifferences = savedShowDiff
    pcall(function() it:SetDisplayItem() end)
    pcall(function()
        spec:RestoreUndoState(specSnap)
        spec.jewels = copyTable(savedJewels, true)
        spec:BuildAllDependsAndPaths()
    end)
    itRestore(bm, it, snap)
    return finish(res, ok, err)
end

-- Phase 6 Part 6.5: <Items> XML save/load round-trip through Build.lua
-- (activeItemSet, useSecondWeaponSet, showStatDifferences, <Item id variant
-- variantAlt..5> raw text + <ModRange>, <ItemSet> + <Slot name itemId
-- itemPbURL active> + <SocketIdURL>, <TradeSearchWeights>, legacy flat
-- <Slot> import, allocated jewel socket preservation, real build stability).
function pob_selftestItemsPersist()
    local bm, it = ctx()
    if not it then return { ok = false, error = "no itemsTab" } end
    local res = { }
    local ok, err = pcall(function()
        pob_itemsDeleteAll()
        it:SetDisplayItem()

        local function add(raw)
            local item = new("Item"):Item(raw)
            if not item.base then error("fixture base missing: " .. tostring(raw:match("\n(.-)\n"))) end
            item:NormaliseQuality()
            it:AddItem(item, true)
            return item
        end

        -- 1. Build rich fixture: multi-variant item with ModRanges, flask,
        -- swap sword, socketed jewel, 2 item sets, URLs, trade weights.
        local variantItem = add("Rarity: Unique\nPS Variant Ring\nGold Ring\n"
            .. "Variant: V1\nVariant: V2\nSelected Variant: 2\n"
            .. "Has Alt Variant: true\nSelected Alt Variant: 1\n"
            .. "Has Alt Variant Two: true\nSelected Alt Variant Two: 2\n"
            .. "Has Alt Variant Three: true\nSelected Alt Variant Three: 1\n"
            .. "Has Alt Variant Four: true\nSelected Alt Variant Four: 2\n"
            .. "Has Alt Variant Five: true\nSelected Alt Variant Five: 1\n"
            .. "{range:0.75}+(25-40) to maximum Life\n"
            .. "{range:0.25}+(10-30) to Strength\n")
        local flask = add("Rarity: Magic\nPS Life Flask\nSmall Life Flask\n")
        local sword = add("Rarity: Rare\nPS Swap Sword\nRusted Sword\n+20 to Strength\n")
        local jewel = add("Rarity: Rare\nPS Socket Jewel\nCobalt Jewel\n+15 to maximum Life\n")
        it:PopulateSlots()

        -- Allocate a jewel socket on the passive spec.
        local spec = bm.spec
        local sockNode
        for _, n in pairs(spec.nodes) do
            if n.type == "Socket" and not n.expansionJewel and not n.charmSocket and n.path and #n.path > 0 then
                if not sockNode or #n.path < #sockNode.path then sockNode = n end
            end
        end
        res.socketFound = sockNode ~= nil
        local sockId = sockNode and sockNode.id or 0
        if sockNode then
            spec:AllocNode(sockNode)
            spec:BuildAllDependsAndPaths()
            it:UpdateSockets()
            pob_itemsEquip("Jewel " .. sockId, jewel.id)
        end

        -- Set 1 (Default): Ring 1 + pbURL, Flask 1 active, SocketIdURL.
        pob_itemsEquip("Ring 1", variantItem.id)
        it.activeItemSet["Ring 1"].pbURL = "https://pob.test/ring1"
        pob_itemsEquip("Flask 1", flask.id)
        pob_itemsSetFlaskActive("Flask 1", true)
        if sockId ~= 0 then
            it.activeItemSet[sockId] = { pbURL = "https://pob.test/jewel1" }
        end

        -- Set 2 (active): Weapon Set II, Weapon 1 Swap equipped, SocketIdURL.
        pob_itemsNewSet("PS Boss Set")
        pob_itemsSetActiveSet(2)
        pob_itemsSetWeaponSet(2)
        pob_itemsEquip("Weapon 1 Swap", sword.id)
        if sockId ~= 0 then
            it.activeItemSet[sockId] = { pbURL = "https://pob.test/jewel2" }
        end

        -- Non-default showStatDifferences + TradeSearchWeights (1 positive, 1 zero).
        it.showStatDifferences = false
        local pickedStat
        for _, entry in ipairs(bm.data.powerStatList) do
            if type(entry) == "table" and entry.stat == "Life" then pickedStat = entry break end
        end
        if not pickedStat then
            for _, entry in ipairs(bm.data.powerStatList) do
                if type(entry) == "table" and entry.stat then pickedStat = entry break end
            end
        end
        it.tradeQuery.statSortSelectionList = {
            { label = pickedStat.label, stat = pickedStat.stat, weightMult = 1.75, transform = pickedStat.transform },
            { label = "Ignored Zero", stat = "Mana", weightMult = 0 },
        }
        bm.buildFlag = true
        pob_recalculate()

        local vId, fId, sId, jId = variantItem.id, flask.id, sword.id, jewel.id
        local xml = bm:SaveDB(nil)
        local itemsXml = xml:match("<Items.-</Items>") or ""

        -- 2. Writer assertions on serialised <Items> XML.
        res.xmlItemsAttribs = itemsXml:find('activeItemSet="2"', 1, true) ~= nil
            and itemsXml:find('useSecondWeaponSet="true"', 1, true) ~= nil
            and itemsXml:find('showStatDifferences="false"', 1, true) ~= nil
        res.xmlVariantAttribs = itemsXml:find('variant="2"', 1, true) ~= nil
            and itemsXml:find('variantAlt="1"', 1, true) ~= nil
            and itemsXml:find('variantAlt2="2"', 1, true) ~= nil
            and itemsXml:find('variantAlt3="1"', 1, true) ~= nil
            and itemsXml:find('variantAlt4="2"', 1, true) ~= nil
            and itemsXml:find('variantAlt5="1"', 1, true) ~= nil
        res.xmlModRanges = itemsXml:find('<ModRange', 1, true) ~= nil
            and itemsXml:find('range="0.75"', 1, true) ~= nil
            and itemsXml:find('range="0.25"', 1, true) ~= nil
        res.xmlItemSets = itemsXml:find('<ItemSet', 1, true) ~= nil
            and itemsXml:find('title="PS Boss Set"', 1, true) ~= nil
            and itemsXml:find('useSecondWeaponSet="true"', 1, true) ~= nil
        res.xmlSlotsAndActive = itemsXml:find('name="Flask 1"', 1, true) ~= nil
            and itemsXml:find('active="true"', 1, true) ~= nil
            and itemsXml:find('itemPbURL="https://pob.test/ring1"', 1, true) ~= nil
        res.xmlSocketIdURL = sockId ~= 0
            and itemsXml:find('<SocketIdURL', 1, true) ~= nil
            and itemsXml:find('nodeId="' .. tostring(sockId) .. '"', 1, true) ~= nil
            and itemsXml:find('itemPbURL="https://pob.test/jewel1"', 1, true) ~= nil
            and itemsXml:find('itemPbURL="https://pob.test/jewel2"', 1, true) ~= nil
        res.xmlTradeWeights = itemsXml:find('<TradeSearchWeights>', 1, true) ~= nil
            and itemsXml:find('stat="' .. pickedStat.stat .. '"', 1, true) ~= nil
            and itemsXml:find('weightMult="1.75"', 1, true) ~= nil
            and itemsXml:find('Ignored Zero', 1, true) == nil

        -- 3. Full save -> load round-trip through Build.lua.
        pob_loadBuildXML(xml, "Items Persist Probe")
        bm, it = ctx()
        it:UpdateSockets()

        res.rtItemsAttribs = it.activeItemSetId == 2
            and it.activeItemSet.useSecondWeaponSet == true
            and it.showStatDifferences == false
            and #it.itemSetOrderList == 2 and #it.itemOrderList == 4

        local loadedVar = it.items[vId]
        res.rtVariants = loadedVar ~= nil and loadedVar.variant == 2
            and loadedVar.hasAltVariant == true and loadedVar.variantAlt == 1
            and loadedVar.hasAltVariant2 == true and loadedVar.variantAlt2 == 2
            and loadedVar.hasAltVariant3 == true and loadedVar.variantAlt3 == 1
            and loadedVar.hasAltVariant4 == true and loadedVar.variantAlt4 == 2
            and loadedVar.hasAltVariant5 == true and loadedVar.variantAlt5 == 1
        res.rtModRanges = loadedVar ~= nil and #loadedVar.explicitModLines >= 2
            and math.abs((loadedVar.explicitModLines[1].range or -1) - 0.75) < 1e-9
            and math.abs((loadedVar.explicitModLines[2].range or -1) - 0.25) < 1e-9

        res.rtSet2AndSwap = it.activeItemSet.title == "PS Boss Set"
            and it.slots["Weapon 1 Swap"].selItemId == sId
            and it.activeItemSet[sockId] ~= nil and it.activeItemSet[sockId].pbURL == "https://pob.test/jewel2"

        pob_itemsSetActiveSet(1)
        res.rtSet1AndFlask = it.activeItemSet.useSecondWeaponSet == false
            and it.slots["Ring 1"].selItemId == vId
            and it.activeItemSet["Ring 1"].pbURL == "https://pob.test/ring1"
            and it.slots["Flask 1"].selItemId == fId
            and it.slots["Flask 1"].active == true
            and it.activeItemSet[sockId] ~= nil and it.activeItemSet[sockId].pbURL == "https://pob.test/jewel1"

        res.rtJewelSocket = sockId ~= 0
            and bm.spec.allocNodes[sockId] ~= nil
            and bm.spec.jewels[sockId] == jId
            and it.slots["Jewel " .. sockId] ~= nil
            and it.slots["Jewel " .. sockId].selItemId == jId

        local tw = it.tradeQuery.statSortSelectionList
        res.rtTradeWeights = #tw == 1 and tw[1].stat == pickedStat.stat
            and math.abs((tw[1].weightMult or 0) - 1.75) < 1e-6
            and tw[1].transform == pickedStat.transform

        -- 4. Legacy <ModRange> reader when raw text lacks {range:...} tags.
        local strippedXml = xml:gsub("{range:[^}]+}", "")
        pob_loadBuildXML(strippedXml, "Items ModRange Legacy Probe")
        bm, it = ctx()
        local mrItem = it.items[vId]
        res.legacyModRangeOk = mrItem ~= nil and #mrItem.explicitModLines >= 2
            and math.abs((mrItem.explicitModLines[1].range or -1) - 0.75) < 1e-9
            and math.abs((mrItem.explicitModLines[2].range or -1) - 0.25) < 1e-9

        -- 5. Legacy flat <Slot> import (pre-ItemSet XML).
        local legacyItems = '<Items useSecondWeaponSet="true" showStatDifferences="false">'
            .. '<Item id="1">Rarity: Rare\nPS Flat Ring\nGold Ring\n+30 to maximum Life</Item>'
            .. '<Item id="2">Rarity: Magic\nPS Flat Flask\nSmall Life Flask</Item>'
            .. '<Slot name="Ring 1" itemId="1"/>'
            .. '<Slot name="Flask 1" itemId="2" active="true"/>'
            .. '</Items>'
        local flatXml = xml
            :gsub("<Sockets>.-</Sockets>", "<Sockets/>")
            :gsub("<Items.-</Items>", function() return legacyItems end, 1)
        pob_loadBuildXML(flatXml, "Items Flat Slot Probe")
        bm, it = ctx()
        res.legacyFlatSlotOk = #it.itemSetOrderList == 1 and it.activeItemSetId == 1
            and it.activeItemSet.useSecondWeaponSet == true
            and it.showStatDifferences == false
            and it.slots["Ring 1"].selItemId == 1
            and it.items[1] ~= nil and it.items[1].title == "PS Flat Ring"
            and it.slots["Flask 1"].selItemId == 2
            and it.slots["Flask 1"].active == true

        -- 6. Real build stability (OccVortex.xml): load -> save -> load preserves
        -- every item, equipped slot, and allocated jewel socket.
        local f = io.open(_SRC_DIR .. "/../spec/TestBuilds/3.13/OccVortex.xml", "r")
        if f then
            local real = f:read("*a")
            f:close()
            pob_loadBuildXML(real, "Items Stable Probe")
            bm, it = ctx()
            it:UpdateSockets()
            local function itemSig(b, t)
                local parts = { tostring(#t.itemOrderList), tostring(#t.itemSetOrderList), tostring(t.activeItemSetId) }
                for _, slot in ipairs(t.orderedSlots) do
                    if slot.selItemId and slot.selItemId ~= 0 then
                        parts[#parts + 1] = slot.slotName .. "=" .. tostring(slot.selItemId) .. ":" .. tostring(slot.active and true or false)
                    end
                end
                local jewelCount = 0
                for nodeId, jid in pairs(b.spec.jewels or { }) do
                    if jid and jid ~= 0 then jewelCount = jewelCount + 1 end
                end
                parts[#parts + 1] = "jewels=" .. tostring(jewelCount)
                return table.concat(parts, "|"), #t.itemOrderList, jewelCount
            end
            local sig1, itemCnt1, jewelCnt1 = itemSig(bm, it)
            local x1 = bm:SaveDB(nil)
            pob_loadBuildXML(x1, "Items Stable Probe")
            bm, it = ctx()
            it:UpdateSockets()
            local sig2 = itemSig(bm, it)
            res.realBuildStable = itemCnt1 > 0 and jewelCnt1 > 0 and sig1 == sig2
        else
            res.realBuildStable = false
            res.realBuildMissing = true
        end
    end)
    main:SetMode("BUILD", false, "Unnamed build")
    runCallback("OnFrame")
    return finish(res, ok, err)
end
