-- A small model of the parts of the WoW client that DressToSpec touches.
-- Shapes follow Blizzard_APIDocumentationGenerated of client 1.60.1. Engine
-- behaviour that the UI source does not show is a knob in opts.
local Fake = {}
Fake.__index = Fake

local unpack = unpack or table.unpack

local function deepcopy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = deepcopy(x) end
    return t
end
Fake.deepcopy = deepcopy

local WEAPON = { [16] = true, [17] = true, [18] = true }

function Fake.new(opts)
    local w = setmetatable({}, Fake)
    w.opts = opts or {}
    w.now, w.q, w.seq, w.gen = 1000, {}, 0, 0
    w.inv, w.invLock = {}, {}
    w.bags = {}
    for b = 0, 4 do w.bags[b] = { size = b == 0 and (w.opts.bagSize or 24) or 0, items = {}, lock = {} } end
    w.bank = {}
    w.sets = {}
    w.setsLoaded = true
    w.mounted, w.taxi, w.instance, w.combat, w.dead, w.casting = false, false, false, false, false, false
    w.group = 1
    w.log, w.errors, w.trace = {}, {}, {}
    w.frames = {}
    w.uses = 0 -- UseEquipmentSet calls
    return w
end

function Fake:item(id, name, enchant)
    name = name or ("Item" .. id)
    return { id = id, name = name,
        link = ("|cffffffff|Hitem:%d:%s:::::::60:::::|h[%s]|h|r"):format(id, enchant or "", name) }
end

function Fake:note(msg)
    table.insert(self.trace, ("%7.2f %s"):format(self.now - 1000, msg))
end

---------------------------------------------------------------------------
-- Clock
---------------------------------------------------------------------------
function Fake:after(delay, fn, kind)
    self.seq = self.seq + 1
    table.insert(self.q, { at = self.now + delay, seq = self.seq, fn = fn, kind = kind or "engine", gen = self.gen })
end

function Fake:call(fn, ...)
    local args, n = { ... }, select("#", ...)
    local ok, err = xpcall(function() return fn(unpack(args, 1, n)) end, debug.traceback)
    if not ok then
        table.insert(self.errors, err)
        self:note("LUA ERROR: " .. tostring(err):match("^[^\n]*"))
    end
    return ok
end

function Fake:advance(dt)
    local target = self.now + dt
    while true do
        local best
        for i, e in ipairs(self.q) do
            if e.at <= target + 1e-9 then
                local b = best and self.q[best]
                if not b or e.at < b.at or (e.at == b.at and e.seq < b.seq) then best = i end
            end
        end
        if not best then break end
        local e = table.remove(self.q, best)
        if e.at > self.now then self.now = e.at end
        if e.kind ~= "timer" or e.gen == self.gen then self:call(e.fn) end
    end
    self.now = target
end

function Fake:timers()
    local n = 0
    for _, e in ipairs(self.q) do
        if e.kind == "timer" and e.gen == self.gen then n = n + 1 end
    end
    return n
end

function Fake:fire(event, ...)
    if event ~= "ADDON_LOADED" then
        local a, b = ...
        self:note(event .. (a ~= nil and ("(" .. tostring(a) .. (b ~= nil and ", " .. tostring(b) or "") .. ")") or ""))
    end
    local frames = self.frames
    for i = 1, #frames do
        local f = frames[i]
        if f.events[event] and f.handler then self:call(f.handler, f, event, ...) end
    end
end

---------------------------------------------------------------------------
-- Items and sets
---------------------------------------------------------------------------
-- slots[slot]: an item, 0 for a slot that must be empty, nil or 1 for an ignored slot.
function Fake:addSet(id, name, slots)
    local s = { name = name, slots = {} }
    for slot = 1, 19 do s.slots[slot] = slots[slot] == nil and 1 or slots[slot] end
    self.sets[id] = s
    return id
end

function Fake:findInBags(item)
    for b = 0, 4 do
        local B = self.bags[b]
        for s = 1, B.size do
            if B.items[s] == item then return b, s end
        end
    end
end

function Fake:freeSlot()
    for b = 0, 4 do
        local B = self.bags[b]
        for s = 1, B.size do
            if B.items[s] == nil and not B.lock[s] then return b, s end
        end
    end
end

function Fake:putInBag(item)
    local b, s = self:freeSlot()
    assert(b, "bags full in setup")
    self.bags[b].items[s] = item
end

function Fake:inBank(item)
    for _, it in ipairs(self.bank) do
        if it == item then return true end
    end
    return false
end

function Fake:count(id)
    local n = 0
    for slot = 1, 19 do
        if self.inv[slot] and self.inv[slot].id == id then n = n + 1 end
    end
    for b = 0, 4 do
        local B = self.bags[b]
        for s = 1, B.size do
            if B.items[s] and B.items[s].id == id then n = n + 1 end
        end
    end
    return n
end

function Fake:setInfo(id)
    local set = self.setsLoaded and self.sets[id]
    if not set then return end
    local numItems, numEq, numInv, numLost, numIgn, all = 0, 0, 0, 0, 0, true
    for slot = 1, 19 do
        local want = set.slots[slot]
        if want == 1 then
            numIgn = numIgn + 1
        elseif want == 0 then
            if self.inv[slot] then all = false end
        else
            numItems = numItems + 1
            if self.inv[slot] == want then
                numEq = numEq + 1
            else
                all = false
                if self:findInBags(want) then
                    numInv = numInv + 1
                elseif not self:inBank(want) then
                    numLost = numLost + 1
                end
            end
        end
    end
    return set.name, 134400, id, all, numItems, numEq, numInv, numLost, numIgn
end

-- The moves of a set swap. True when every piece you carry went on.
function Fake:moveSet(id)
    local set, ok = self.sets[id], true
    for slot = 1, 19 do
        local want = set.slots[slot]
        if type(want) == "table" then
            if self.inv[slot] ~= want then
                local b, s = self:findInBags(want)
                if b then
                    self.bags[b].items[s], self.inv[slot] = self.inv[slot], want
                end
            end
        elseif want == 0 and self.inv[slot] then
            local b, s = self:freeSlot()
            if b then
                self.bags[b].items[s], self.inv[slot] = self.inv[slot], nil
            else
                ok = false
            end
        end
    end
    return ok
end

function Fake:landSet(id)
    if not self.sets[id] then return end
    if self.combat then
        local mode = self.opts.combatLanding or "silent"
        self:note("swap of " .. self.sets[id].name .. " cut short by combat (" .. mode .. ")")
        if mode == "false" then
            self:fire("EQUIPMENT_SWAP_FINISHED", false, id)
        elseif mode == "true" then
            self:fire("EQUIPMENT_SWAP_FINISHED", true, id)
        elseif mode == "queue" then
            self.queued = id
        end
        return
    end
    local ok = self:moveSet(id)
    self:fire("EQUIPMENT_SWAP_FINISHED", ok, id)
end

-- The player (Equipment Manager) or the addon asks the game for a set.
function Fake:useSet(id, who)
    local set = self.setsLoaded and self.sets[id]
    if not set then return false end
    self.uses = self.uses + 1
    self:note((who or "addon") .. ": UseEquipmentSet(" .. set.name .. ")")
    local delay = self.opts.swapDelay or 0.2
    if self.nextSwapDelay then delay, self.nextSwapDelay = self.nextSwapDelay, nil end
    if delay == "never" then return true end
    self:after(delay, function() self:landSet(id) end)
    return true
end

---------------------------------------------------------------------------
-- Cursor
---------------------------------------------------------------------------
function Fake:pickupBag(b, s)
    local B, c = self.bags[b], self.cursor
    if c then
        if c.kind == "inv" and B.items[s] == nil and not B.lock[s] then
            self.cursor = nil
            B.lock[s] = true
            self:note("move: slot " .. c.slot .. " " .. c.item.name .. " to the bags")
            self:after(self.opts.moveDelay or 0.2, function()
                B.lock[s], self.invLock[c.slot] = nil, nil
                if self.combat and not WEAPON[c.slot] then return end
                if self.inv[c.slot] == c.item and B.items[s] == nil then
                    B.items[s], self.inv[c.slot] = c.item, nil
                end
            end)
        end
        return
    end
    if B.items[s] and not B.lock[s] then
        B.lock[s] = true
        self.cursor = { kind = "bag", bag = b, slot = s, item = B.items[s] }
    end
end

function Fake:equipCursor(slot)
    local c = self.cursor
    if not c or c.kind ~= "bag" or self.invLock[slot] then return end
    if self.combat and not WEAPON[slot] then return end
    self.cursor = nil
    self.invLock[slot] = true
    local B = self.bags[c.bag]
    self:note("move: " .. c.item.name .. " to slot " .. slot)
    self:after(self.opts.moveDelay or 0.2, function()
        B.lock[c.slot], self.invLock[slot] = nil, nil
        if self.combat and not WEAPON[slot] then return end
        if B.items[c.slot] == c.item then
            B.items[c.slot], self.inv[slot] = self.inv[slot], c.item
        end
    end)
end

function Fake:pickupInv(slot)
    if self.cursor then return end
    if self.inv[slot] and not self.invLock[slot] then
        self.invLock[slot] = true
        self.cursor = { kind = "inv", slot = slot, item = self.inv[slot] }
    end
end

function Fake:clearCursor()
    local c = self.cursor
    if not c then return end
    if c.kind == "bag" then self.bags[c.bag].lock[c.slot] = nil else self.invLock[c.slot] = nil end
    self.cursor = nil
end

---------------------------------------------------------------------------
-- The globals the addon sees
---------------------------------------------------------------------------
function Fake:env()
    local w = self
    local env = setmetatable({}, { __index = _G })
    env._G = env
    env.print = function(...)
        local t = {}
        for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
        local line = table.concat(t, " "):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        table.insert(w.log, line)
        w:note("  chat: " .. line)
    end
    env.GetTime = function() return w.now end
    env.issecretvalue = function() return false end
    env.NUM_BAG_SLOTS = 4
    env.C_Timer = { After = function(s, fn) w:after(s, fn, "timer") end }
    env.C_EquipmentSet = {
        GetEquipmentSetInfo = function(id) return w:setInfo(id) end,
        GetEquipmentSetIDs = function()
            local t = {}
            if w.setsLoaded then
                for id in pairs(w.sets) do t[#t + 1] = id end
            end
            table.sort(t)
            return t
        end,
        GetItemIDs = function(id)
            local set = w.setsLoaded and w.sets[id]
            if not set then return end
            local t = {}
            for slot = 1, 19 do
                local x = set.slots[slot]
                t[slot] = type(x) == "table" and x.id or x
            end
            return t
        end,
        GetIgnoredSlots = function(id)
            local set = w.setsLoaded and w.sets[id]
            if not set then return end
            local t = {}
            for slot = 1, 19 do t[slot] = set.slots[slot] == 1 end
            return t
        end,
        EquipmentSetContainsLockedItems = function(id)
            local set = w.sets[id]
            if not set then return false end
            for slot = 1, 19 do
                local x = set.slots[slot]
                if type(x) == "table" then
                    if w.inv[slot] == x and w.invLock[slot] then return true end
                    local b, s = w:findInBags(x)
                    if b and w.bags[b].lock[s] then return true end
                end
            end
            return false
        end,
        UseEquipmentSet = function(id) return w:useSet(id, "addon") end,
        DeleteEquipmentSet = function(id)
            w.sets[id] = nil
            w:fire("EQUIPMENT_SETS_CHANGED")
        end,
    }
    env.C_Item = { GetItemCount = function(id) return w:count(id) end }
    env.C_SpecializationInfo = { GetActiveSpecGroup = function() return w.group end }
    env.C_Container = {
        GetContainerNumSlots = function(b) return w.bags[b] and w.bags[b].size or 0 end,
        GetContainerItemInfo = function(b, s)
            local B = w.bags[b]
            local it = B and B.items[s]
            if not it then return end
            return { itemID = it.id, hyperlink = it.link, isLocked = B.lock[s] or false, stackCount = 1 }
        end,
        GetContainerNumFreeSlots = function(b)
            local B, n = w.bags[b], 0
            for s = 1, B.size do
                if B.items[s] == nil then n = n + 1 end
            end
            return n, 0
        end,
        GetContainerFreeSlots = function(b)
            local B, t = w.bags[b], {}
            for s = 1, B.size do
                if B.items[s] == nil then t[#t + 1] = s end
            end
            return t
        end,
        PickupContainerItem = function(b, s) w:pickupBag(b, s) end,
    }
    env.GetInventoryItemLink = function(_, slot) return w.inv[slot] and w.inv[slot].link or nil end
    env.IsMounted = function() return w.mounted end
    env.UnitOnTaxi = function() return w.taxi end
    env.IsInInstance = function() return w.instance, w.instance and "party" or "none" end
    env.InCombatLockdown = function() return w.combat end
    env.UnitIsDeadOrGhost = function() return w.dead end
    env.UnitCastingInfo = function()
        if w.casting then return "Spell" end
    end
    env.GetCursorInfo = function()
        if w.cursor then return "item", w.cursor.item.id, w.cursor.item.link end
    end
    env.IsInventoryItemLocked = function(slot) return w.invLock[slot] or false end
    env.EquipCursorItem = function(slot) w:equipCursor(slot) end
    env.PickupInventoryItem = function(slot) w:pickupInv(slot) end
    env.ClearCursor = function() w:clearCursor() end
    env.hooksecurefunc = function(tbl, name, hook)
        local orig = tbl[name]
        tbl[name] = function(...)
            local r = { orig(...) }
            hook(...)
            return unpack(r)
        end
    end
    env.CreateFrame = function()
        local f = { events = {} }
        function f:RegisterEvent(e) self.events[e] = true end
        function f:UnregisterEvent(e) self.events[e] = nil end
        function f:SetScript(_, fn) self.handler = fn end
        table.insert(w.frames, f)
        return f
    end
    local noop = function() end
    env.Settings = {
        VarType = { Number = "number", Boolean = "boolean" },
        RegisterVerticalLayoutCategory = function() return { GetID = function() return 1 end } end,
        RegisterProxySetting = function() return {} end,
        CreateDropdown = noop, CreateCheckbox = noop, RegisterAddOnCategory = noop, OpenToCategory = noop,
        CreateControlTextContainer = function() return { Add = noop, GetData = function() return {} end } end,
    }
    env.Menu = { ModifyMenu = function(_, fn) w.menuHook = fn end }
    env.SlashCmdList = {}
    return env
end

---------------------------------------------------------------------------
-- The addon
---------------------------------------------------------------------------
function Fake:load()
    self.gen = self.gen + 1
    self.frames = {}
    self.cursor = nil
    local env = self:env()
    env.DressToSpecDB = deepcopy(self.saved)
    local chunk = assert(loadfile(self.path))
    setfenv(chunk, env)
    self.envNow = env
    self:call(chunk, "DressToSpec", {})
    self:fire("ADDON_LOADED", "DressToSpec")
end

function Fake:db() return self.envNow.DressToSpecDB end

-- A file-level local of the addon, by name.
function Fake:up(name)
    local seen, found = {}, nil
    local function walk(fn)
        if seen[fn] or found then return end
        seen[fn] = true
        local i = 1
        while true do
            local n, v = debug.getupvalue(fn, i)
            if not n then break end
            if n == name then
                found = { v }
                return
            end
            if type(v) == "function" then walk(v) end
            i = i + 1
        end
    end
    for _, f in ipairs(self.frames) do
        if f.handler then walk(f.handler) end
    end
    return found and found[1]
end

---------------------------------------------------------------------------
-- What the player does
---------------------------------------------------------------------------
function Fake:mount()
    if self.mounted then return end
    self.mounted = true
    self:fire("PLAYER_MOUNT_DISPLAY_CHANGED")
end

function Fake:dismount()
    if not self.mounted then return end
    self.mounted = false
    self:fire("PLAYER_MOUNT_DISPLAY_CHANGED")
end

function Fake:fight()
    if self.combat then return end
    self.combat = true
    self:fire("PLAYER_REGEN_DISABLED")
end

function Fake:peace()
    if not self.combat then return end
    self.combat = false
    local id = self.queued
    self.queued = nil
    if id and self.opts.queuedFirst then self:landSet(id) end
    self:fire("PLAYER_REGEN_ENABLED")
    if id and not self.opts.queuedFirst then self:landSet(id) end
end

function Fake:spec(g)
    if g == self.group then return end
    local prev = self.group
    self.group = g
    self:fire("ACTIVE_TALENT_GROUP_CHANGED", g, prev)
    self:fire("PLAYER_TALENT_UPDATE")
end

function Fake:zone(instance)
    self.instance = instance or false
    self:fire("PLAYER_ENTERING_WORLD", false, false)
end

function Fake:manual(id) return self:useSet(id, "player") end

function Fake:reload()
    self.saved = deepcopy(self.envNow.DressToSpecDB)
    self:note("-- reload --")
    self:load()
    self:fire("PLAYER_ENTERING_WORLD", false, true)
end

-- Log out and in again. setsDelay: seconds until the sets are loaded.
function Fake:relog(setsDelay)
    self.saved = deepcopy(self.envNow.DressToSpecDB)
    self:note("-- log out, log in --")
    self.combat, self.casting = false, false
    self:load()
    if setsDelay then
        self.setsLoaded = false
        self:after(setsDelay, function()
            self.setsLoaded = true
            self:fire("EQUIPMENT_SETS_CHANGED")
        end)
    end
    self:fire("PLAYER_ENTERING_WORLD", true, false)
end

function Fake:worn()
    local t = {}
    for slot = 1, 19 do
        if self.inv[slot] then t[#t + 1] = slot .. "=" .. self.inv[slot].name end
    end
    return table.concat(t, ", ")
end

return Fake
