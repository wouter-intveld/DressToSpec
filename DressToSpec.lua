local ADDON = ...
local BRAND = "|cffcda552Dress|r to Spec"

local RETRY = 0.5 -- seconds until the next try while casting or while items move
local SETTLE = 0.3 -- seconds after a swap ends before gear that is not on counts as a failure
local SWAP_TIMEOUT = 3 -- seconds after which a swap that never reported back is judged by what is on
local MAX_TRIES = 5
local MAX_LOAD_TRIES = 20 -- looks for sets that are not loaded yet
local LATE = 30 -- seconds in which a riding swap that was given up can still land

-- Per character:
--   sets[group]: equipment set ID for spec group 1 (Primary) and 2 (Secondary)
--   riding: equipment set ID worn while mounted
--     A link is false once its set was deleted: the game may give the ID to a new set.
--   quiet: true turns the chat messages off
--   ride: from just before riding gear goes on until it is off again. Saved for a
--     logout or reload. { set = the riding set,
--       slots[slot] = key of the item worn before the ride, false for none,
--       gear[slot] = ID of the riding item, 0 for none,
--       rest[slot] = what still has to go back on where the spec set left riding
--         gear on; only once the spec set is on }
local db

local lastGroup -- the spec group last seen, to tell a real switch from other talent events
local specOwed = false -- the spec changed and its set is not on yet
local mounted = false -- as last seen, to tell when a ride starts or ends
local override = false -- you put on a set yourself during this ride, so it stays on
-- The swap under way: { set, purpose, group = the active spec group, worn = pieces
-- on before, before = db.ride before, checkAt, reported }
local request
local expired -- a riding swap given up without word from the game: { set, ride, at }
local tries = 0 -- swaps asked for since the last event that called for one
local loadTries = 0
local waiting = false -- a swap waits for the end of combat or for resurrection
local setsMissing = false -- riding gear must come off, but the set for that is not loaded yet
local retryPending = false
local saidStaysOn, saidStuck, saidStaysOff = false, false, false -- messages given: this ride (2), this session

local function Print(msg)
    print(BRAND .. ": " .. msg)
end

local function Say(msg)
    if not db.quiet then Print(msg) end
end

-- The ID when that set still exists, else nil.
local function Existing(setID)
    if setID and C_EquipmentSet.GetEquipmentSetInfo(setID) then return setID end
end

local function SetName(setID)
    if setID == nil then return "none" end
    return Existing(setID) and C_EquipmentSet.GetEquipmentSetInfo(setID) or "deleted set"
end

local function ActiveGroup()
    return C_SpecializationInfo.GetActiveSpecGroup()
end

---------------------------------------------------------------------------
-- Swapping
---------------------------------------------------------------------------

-- How many items of the set you do not carry. The game's own numLost leaves out
-- items in the bank.
local function NumMissing(setID)
    local needed, total = {}, 0
    for _, itemID in pairs(C_EquipmentSet.GetItemIDs(setID)) do
        -- 0 and 1 stand for an empty and an ignored slot.
        if itemID > 1 then needed[itemID] = (needed[itemID] or 0) + 1 end
    end
    for itemID, count in pairs(needed) do
        total = total + math.max(0, count - C_Item.GetItemCount(itemID))
    end
    local _, _, _, _, _, _, _, numLost = C_EquipmentSet.GetEquipmentSetInfo(setID)
    return math.max(numLost, total)
end

-- Every piece of the set that you carry is on, and how many that are.
local function IsOn(setID)
    local name, _, _, isEquipped, numItems, numEquipped = C_EquipmentSet.GetEquipmentSetInfo(setID)
    if not name then return false, 0 end
    return isEquipped or numEquipped + NumMissing(setID) >= numItems, numEquipped
end

-- Item ID, enchant, gems and suffix: tells copies of an item apart. The rest of
-- a link changes with your level and spec.
local function Key(link)
    return link and link:match("item:([^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*)") or false
end

local function KeyID(key)
    return key and tonumber(key:match("^%d+")) or 0
end

local function Worn(slot)
    return Key(GetInventoryItemLink("player", slot))
end

-- What has to go back on where riding gear is still on with this set on: what
-- you wore before the ride. setID nil: no set, so in every slot.
local function Leftovers(setID)
    local ride, rest = db.ride, {}
    local ignores = setID and C_EquipmentSet.GetIgnoredSlots(setID) or {}
    local itemIDs = setID and C_EquipmentSet.GetItemIDs(setID) or {}
    for slot, before in pairs(ride.slots) do
        local worn = Worn(slot)
        local wornID = KeyID(worn)
        if wornID == ride.gear[slot] then
            local want = before
            if setID and not ignores[slot] then
                local itemID = itemIDs[slot] or 0
                if itemID == wornID then
                    want = worn
                elseif itemID <= 1 then
                    want = false
                end
            end
            if want ~= worn then rest[slot] = want end
        end
    end
    return rest
end

local function CanRide()
    return IsMounted() and not UnitOnTaxi("player") and not IsInInstance()
end

-- Why the linked riding set does not go on, or nil.
local function RidingProblem()
    if Existing(db.riding) and not Existing(db.sets[ActiveGroup()]) then return "the active spec has no set" end
end

-- The set that belongs on now and what for, or nil.
local function Target()
    local home = Existing(db.sets[ActiveGroup()])
    if not home then return end
    if CanRide() and not override and Existing(db.riding) then return db.riding, "riding" end
    if specOwed or (db.ride and not db.ride.rest) then return home, "spec" end
end

-- Done before the riding set goes on, so that no reload, deleted set or late
-- swap can lose the way back.
local function RecordRide(setID)
    local old, slots, gear = db.ride, {}, {}
    if old then
        -- Riding gear is still on here, so what was worn before is known already.
        for slot in pairs(old.rest or old.slots) do
            slots[slot], gear[slot] = old.slots[slot], old.gear[slot]
        end
    end
    local itemIDs = C_EquipmentSet.GetItemIDs(setID)
    for slot, ignored in pairs(C_EquipmentSet.GetIgnoredSlots(setID)) do
        if not ignored then
            if slots[slot] == nil then slots[slot] = Worn(slot) end
            local itemID = itemIDs[slot] or 0
            gear[slot] = itemID > 1 and itemID or 0
        end
    end
    db.ride = { set = setID, slots = slots, gear = gear }
end

-- group: the active spec group when the swap was asked for.
local function Arrived(purpose, group)
    request = nil
    tries = 0
    if purpose == "spec" and group == ActiveGroup() then specOwed = false end
end

-- The swap under way had its time: go by what is on, not by what the game reported.
local function Settle()
    local r = request
    request = nil
    local on, worn = IsOn(r.set)
    if on then
        Arrived(r.purpose, r.group)
    elseif r.purpose == "riding" and worn <= r.worn then
        if not r.reported then expired = { set = r.set, ride = db.ride, at = GetTime() } end
        db.ride = r.before
    end
end

local Swap

local function Retry()
    retryPending = false
    Swap()
end

local function RetryLater()
    if retryPending then return end
    retryPending = true
    C_Timer.After(RETRY, Retry)
end

-- In combat or dead: goes on afterwards.
local function Blocked(ridingComesOff)
    if not InCombatLockdown() and not UnitIsDeadOrGhost("player") then return false end
    waiting = true
    if ridingComesOff and not saidStaysOn then
        saidStaysOn = true
        Say("your riding gear stays on until you can swap.")
    end
    return true
end

local function Casting()
    -- Only the type is looked at: the name can be a secret value. It needs the
    -- local, as without a cast the call returns nothing and type() would fail.
    local castName = UnitCastingInfo("player")
    return type(castName) ~= "nil"
end

-- The bag slot with the item: that very copy, or another one unless that could
-- be the riding item itself. Third result: it is there, but still moving.
local function FindInBags(key, ridingID)
    local otherBag, otherSlot, moving
    for bag = 0, NUM_BAG_SLOTS do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID == KeyID(key) then
                local exact = Key(info.hyperlink) == key
                if exact or info.itemID ~= ridingID then
                    if info.isLocked then
                        moving = true
                    elseif exact then
                        return bag, slot
                    else
                        otherBag, otherSlot = bag, slot
                    end
                end
            end
        end
    end
    return otherBag, otherSlot, moving
end

local function FreeBagSlot(used)
    for bag = 0, NUM_BAG_SLOTS do
        local _, family = C_Container.GetContainerNumFreeSlots(bag)
        if family == 0 then
            for _, slot in ipairs(C_Container.GetContainerFreeSlots(bag) or {}) do
                if not used[bag * 1000 + slot] then return bag, slot end
            end
        end
    end
end

-- Starts the move for one slot. Returns "moving", "full" or, with nothing left to
-- do, "done".
local function PutBackSlot(slot, want, used)
    if IsInventoryItemLocked(slot) then return "moving" end
    if want then
        local bag, bagSlot, moving = FindInBags(want, db.ride.gear[slot])
        if bag then
            C_Container.PickupContainerItem(bag, bagSlot)
            EquipCursorItem(slot)
            ClearCursor()
            return "moving"
        end
        if moving then return "moving" end
    end
    -- Nothing was worn here, or you no longer carry it.
    if not Worn(slot) then return "done" end
    local bag, bagSlot = FreeBagSlot(used)
    if not bag then return "full" end
    used[bag * 1000 + bagSlot] = true
    PickupInventoryItem(slot)
    C_Container.PickupContainerItem(bag, bagSlot)
    ClearCursor()
    return "moving"
end

-- The last step of a ride: riding gear that the spec set left on comes off.
local function PutBack()
    local rest = db.ride.rest
    for slot, want in pairs(rest) do
        local worn = Worn(slot)
        -- Back on, or you put something else there yourself.
        if worn == want or KeyID(worn) ~= db.ride.gear[slot] then rest[slot] = nil end
    end
    if next(rest) == nil then
        db.ride = nil
        return
    end
    if Blocked(true) then return end
    if Casting() or GetCursorInfo() then
        RetryLater()
        return
    end
    local moving, full, used = false, false, {}
    if tries < MAX_TRIES then
        for slot, want in pairs(rest) do
            local state = PutBackSlot(slot, want, used)
            if state == "done" then rest[slot] = nil end
            moving = moving or state == "moving"
            full = full or state == "full"
        end
    end
    if next(rest) == nil then
        db.ride = nil
    elseif moving then
        tries = tries + 1
        RetryLater()
    else
        waiting = true -- tried again after the next fight, ride or loading screen
        if not saidStuck then
            saidStuck = true
            Print("some riding gear stays on: " .. (full and "your bags are full." or "it could not be taken off."))
        end
    end
end

function Swap()
    waiting, setsMissing = false, false
    if request then
        if GetTime() < request.checkAt then
            RetryLater()
            return
        end
        Settle()
    end
    local setID, purpose = Target()
    if not setID then
        specOwed = false
        local ride = db.ride
        if not ride or (CanRide() and not ride.rest) then return end
        if not ride.rest then
            -- A deleted set has no ID here any more, so one with an ID is still to load.
            if db.sets[ActiveGroup()] and loadTries < MAX_LOAD_TRIES then
                setsMissing = true
                loadTries = loadTries + 1
                RetryLater()
                return
            end
            ride.rest = Leftovers()
        end
        PutBack()
        return
    end
    local isOn = IsOn(setID)
    if not isOn then
        if Blocked(db.ride and purpose == "spec") then return end
        if Casting() or C_EquipmentSet.EquipmentSetContainsLockedItems(setID) then
            RetryLater()
            return
        end
        if tries >= MAX_TRIES then
            Print("could not put on all of " .. C_EquipmentSet.GetEquipmentSetInfo(setID) .. ".")
            if purpose == "riding" then return end
            isOn = true -- as far as it goes
        end
    end
    if isOn then
        tries = 0
        if purpose == "riding" then
            RecordRide(setID)
        else
            specOwed = false
            if db.ride then
                db.ride.rest = Leftovers(setID)
                PutBack()
            end
        end
        return
    end

    local name, _, _, _, _, worn = C_EquipmentSet.GetEquipmentSetInfo(setID)
    tries = tries + 1
    if tries == 1 then
        local numMissing = NumMissing(setID)
        Say("putting on " .. name .. (numMissing > 0 and (", %d missing."):format(numMissing) or "."))
    end
    request = { set = setID, purpose = purpose, group = ActiveGroup(), worn = worn, before = db.ride,
        checkAt = GetTime() + SWAP_TIMEOUT }
    if purpose == "riding" then
        expired = nil
        RecordRide(setID)
    end
    if C_EquipmentSet.UseEquipmentSet(setID) == false and request then
        if purpose == "riding" then db.ride = request.before end
        request = nil
    end
    RetryLater()
end

-- Something happened that can call for other gear.
local function Start()
    tries, loadTries = 0, 0
    Swap()
end

local function OnSwapFinished(completed, setID)
    if issecretvalue(setID) or setID == nil then return end
    if request and setID == request.set then
        if IsOn(setID) then
            Arrived(request.purpose, request.group)
            Swap() -- you may have mounted or dismounted meanwhile
        else
            request.checkAt = GetTime() + SETTLE
            request.reported = true
        end
        return
    end
    -- You put on a set yourself, or a swap of ours reported back late. The game
    -- can call a swap completed that combat cut short, so the set must be on.
    if not completed or not IsOn(setID) then return end
    if setID == db.riding and CanRide() then
        override = false
        Start()
        return
    end
    if expired and setID == expired.set and GetTime() - expired.at < LATE then
        db.ride, expired = expired.ride, nil
        Start()
        return
    end
    -- The riding set itself, or one that leaves riding gear on (weapons alone),
    -- does not end the ride.
    if db.ride then
        if setID == db.ride.set or next(Leftovers(setID)) ~= nil then return end
        for slot, ignored in pairs(C_EquipmentSet.GetIgnoredSlots(setID)) do
            if ignored and db.ride.slots[slot] ~= nil then return end
        end
    end
    override = IsMounted()
    db.ride, request = nil, nil
    specOwed, waiting = false, false
end

local function OnMountChanged()
    if IsMounted() ~= mounted then
        mounted = IsMounted()
        override = false
        if mounted then saidStaysOn, saidStuck = false, false end
    end
    local problem = CanRide() and not saidStaysOff and RidingProblem()
    if problem then
        saidStaysOff = true
        Say("your riding gear stays off: " .. problem .. ".")
    end
    Start()
end

local function OnSetDeleted(setID)
    for group = 1, 2 do
        if db.sets[group] == setID then db.sets[group] = false end
    end
    if db.riding == setID then db.riding = false end
    for _, ride in pairs({ db.ride, request and request.before, expired and expired.ride }) do
        if ride.set == setID then ride.set = false end
    end
    if request and request.set == setID then request = nil end
end

---------------------------------------------------------------------------
-- Linking sets: the settings panel and the Equipment Manager's cog menu
---------------------------------------------------------------------------
local LINKS = {
    { key = "primary", name = "Primary spec", tooltip = "The equipment set for your primary spec.",
        get = function() return db.sets[1] end, set = function(setID) db.sets[1] = setID end },
    { key = "secondary", name = "Secondary spec", tooltip = "The equipment set for your secondary spec.",
        get = function() return db.sets[2] end, set = function(setID) db.sets[2] = setID end },
    { key = "riding", name = "Riding",
        tooltip = "The equipment set to wear while mounted outside instances. Ignore every slot in it that should not "
            .. "change. It needs a set on your active spec to go back to.",
        get = function() return db.riding end, set = function(setID) db.riding = setID end },
}

local settingsCategory

local function RegisterSettings()
    local category = Settings.RegisterVerticalLayoutCategory(BRAND)
    for _, link in ipairs(LINKS) do
        local setting = Settings.RegisterProxySetting(category, "DressToSpec_" .. link.key, Settings.VarType.Number,
            link.name, -1, function() return Existing(link.get()) or -1 end, function(value)
                link.set(value ~= -1 and value or nil)
            end)
        Settings.CreateDropdown(category, setting, function()
            local container = Settings.CreateControlTextContainer()
            container:Add(-1, "None")
            for _, setID in ipairs(C_EquipmentSet.GetEquipmentSetIDs()) do
                container:Add(setID, SetName(setID))
            end
            return container:GetData()
        end, link.tooltip)
    end
    local chat = Settings.RegisterProxySetting(category, "DressToSpec_chat", Settings.VarType.Boolean,
        "Chat messages", true, function() return not db.quiet end, function(value) db.quiet = not value or nil end)
    Settings.CreateCheckbox(category, chat, "Say in chat which set goes on.")
    Settings.RegisterAddOnCategory(category)
    settingsCategory = category
end

-- The menu does not say which set it was opened for, but the mouse is still
-- on that set's cog while the menu is built.
local function ClickedSet(pane)
    local setID
    pane.ScrollBox:ForEachFrame(function(row)
        if row.EditButton:IsMouseOver() then setID = row.setID end
    end)
    return setID
end

Menu.ModifyMenu("MENU_PAPERDOLL_FRAME", function(pane, root)
    local setID = ClickedSet(pane)
    if not setID then return end
    root:CreateDivider()
    root:CreateTitle(BRAND)
    for _, link in ipairs(LINKS) do
        root:CreateCheckbox(link.name, function() return link.get() == setID end, function()
            link.set(link.get() ~= setID and setID or nil)
        end)
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
SLASH_DRESSTOSPEC1 = "/dts"
SLASH_DRESSTOSPEC2 = "/dresstospec"
SlashCmdList.DRESSTOSPEC = function(msg)
    local cmd = msg:lower():match("^%S*")
    if cmd == "" then
        local group = ActiveGroup()
        Print("Primary: " .. SetName(db.sets[1]) .. (group == 1 and " (active)" or ""))
        Print("Secondary: " .. SetName(db.sets[2]) .. (group == 2 and " (active)" or ""))
        local problem = RidingProblem()
        Print("Riding: " .. SetName(db.riding) .. (problem and " (off: " .. problem .. ")" or ""))
    elseif cmd == "options" or cmd == "config" then
        Settings.OpenToCategory(settingsCategory:GetID())
    else
        Print("commands:")
        print("  /dts - show the linked sets")
        print("  /dts options - open the settings")
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        DressToSpecDB = DressToSpecDB or { sets = {} }
        db = DressToSpecDB
        -- Saved by v0.1.2 or older.
        if db.ride and not db.ride.gear then db.ride.slots, db.ride.gear = {}, {} end
        frame:UnregisterEvent("ADDON_LOADED")
        RegisterSettings()
        hooksecurefunc(C_EquipmentSet, "DeleteEquipmentSet", OnSetDeleted)
        for _, e in ipairs({
            "PLAYER_ENTERING_WORLD", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_TALENT_UPDATE",
            "PLAYER_MOUNT_DISPLAY_CHANGED", "EQUIPMENT_SWAP_FINISHED", "EQUIPMENT_SETS_CHANGED",
            "PLAYER_REGEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST",
        }) do
            frame:RegisterEvent(e)
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        lastGroup = lastGroup or ActiveGroup()
        local loggedIn = arg1 or arg2 -- or reloaded, which forgets a set you chose yourself
        if loggedIn then mounted = IsMounted() end
        -- The sets load a moment after login.
        if db.ride or not loggedIn then C_Timer.After(1, Start) end
    elseif event == "ACTIVE_TALENT_GROUP_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
        local group = ActiveGroup()
        if not lastGroup or group == lastGroup then return end
        lastGroup = group
        specOwed = true
        Start()
    elseif event == "PLAYER_MOUNT_DISPLAY_CHANGED" then
        OnMountChanged()
    elseif event == "EQUIPMENT_SWAP_FINISHED" then
        OnSwapFinished(arg1, arg2)
    elseif event == "EQUIPMENT_SETS_CHANGED" then
        if setsMissing then Start() end
    elseif waiting then -- combat ended or you are alive again
        Start()
    end
end)
