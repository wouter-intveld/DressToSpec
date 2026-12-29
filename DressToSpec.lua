local ADDON = ...
local BRAND = "|cffcda552Dress|r to Spec"

local RETRY = 0.5 -- seconds until the next try while casting or while items move
local SETTLE = 0.3 -- seconds after a swap ends before gear that is not on counts as a failure
local SWAP_TIMEOUT = 3 -- seconds after which a swap that never reported back is judged by what is on
local MAX_TRIES = 5
local MAX_LOAD_TRIES = 20 -- looks for sets that are not loaded yet
local LATE = 30 -- seconds out of combat in which a riding swap can still land

-- Per character:
--   sets[group]: equipment set ID for spec group 1 (Primary) and 2 (Secondary)
--   riding: equipment set ID worn while mounted
--   quiet: true turns the chat messages off
--   ride: from just before riding gear goes on until it is off again. Saved for a
--     logout or reload. { set = the riding set,
--       at = when it was asked for, nil once it was seen on,
--       slots[slot] = key of the item worn before the ride, false for none,
--       gear[slot] = ID of the riding item, 0 for none,
--       rest[slot] = what still has to go back on where the spec set left riding
--         gear on; only once the spec set is on }
--   specOwed: the spec changed and its set is not on yet
--   mounted: as last seen, to tell when a ride starts or ends
--   override: you put on a set yourself during this ride, so it stays on
local db

local lastGroup -- the spec group last seen, to tell a real switch from other talent events
-- The swap under way: { set, checkAt }
local request
local tries = 0 -- swaps asked for since the last event that called for one
local loadTries = 0
local waiting = false -- a swap waits for the end of combat or for resurrection
local setsMissing = false -- a set that is needed now is not loaded yet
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
    if not setID then return "none" end -- false: deleted, saved by v0.1.4 or older
    return Existing(setID) and C_EquipmentSet.GetEquipmentSetInfo(setID) or "not found"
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

-- Riding gear of the ride is on in some slot.
local function RidingOn()
    local ride = db.ride
    for slot, itemID in pairs(ride.gear) do
        if KeyID(Worn(slot)) == itemID and (itemID ~= 0 or ride.slots[slot]) then return true end
    end
    return false
end

-- A set that is needed now is linked but not there: still to load, as the link of a
-- deleted set has no ID any more.
local function Loading()
    local riding = CanRide() and not db.override and db.riding
    if riding and not Existing(riding) then return true end
    local home = (riding or db.specOwed or db.ride) and db.sets[ActiveGroup()]
    return home and not Existing(home)
end

-- The set that belongs on now and what for, or nil.
local function Target()
    local home = Existing(db.sets[ActiveGroup()])
    if not home then return end
    if CanRide() and not db.override and Existing(db.riding) then return db.riding, "riding" end
    if db.specOwed or (db.ride and not db.ride.rest and (not db.ride.at or RidingOn())) then return home, "spec" end
end

-- Done before the riding set goes on, so that no reload, deleted set or late
-- swap can lose the way back.
-- askedAt: when the swap was asked for, nil once the riding set is on.
local function RecordRide(setID, askedAt)
    local old, slots, gear = db.ride, {}, {}
    if old then
        -- Where riding gear is still on, what was worn before is known already.
        for slot, itemID in pairs(old.gear) do
            if KeyID(Worn(slot)) == itemID and (itemID ~= 0 or old.slots[slot]) then
                slots[slot], gear[slot] = old.slots[slot], itemID
            end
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
    db.ride = { set = setID, slots = slots, gear = gear, at = askedAt }
end

-- The swap under way is over: go by what is on, not by what the game reported.
local function Settle()
    local setID = request.set
    request = nil
    if not IsOn(setID) then return end
    tries = 0
    if db.ride and db.ride.set == setID then db.ride.at = nil end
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
    if Loading() then
        setsMissing = true
        if loadTries < MAX_LOAD_TRIES then
            loadTries = loadTries + 1
            RetryLater()
            return
        end
    end
    local setID, purpose = Target()
    if not setID then
        if not setsMissing then db.specOwed = false end
        local ride = db.ride
        if not ride or (CanRide() and not ride.rest) then return end
        if not ride.rest then
            if not RidingOn() then
                -- No riding gear is on, so the ride is over. A swap still under way can land for a while.
                if ride.at and InCombatLockdown() then ride.at = GetTime() end -- lands after the fight
                local age = ride.at and GetTime() - ride.at
                if not age or age < 0 or age >= LATE then db.ride = nil else RetryLater() end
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
            db.specOwed = false
            if db.ride then
                db.ride.rest = Leftovers(setID)
                PutBack()
            end
        end
        return
    end

    local name = C_EquipmentSet.GetEquipmentSetInfo(setID)
    tries = tries + 1
    if tries == 1 then
        local numMissing = NumMissing(setID)
        Say("putting on " .. name .. (numMissing > 0 and (", %d missing."):format(numMissing) or "."))
    end
    request = { set = setID, checkAt = GetTime() + SWAP_TIMEOUT }
    if purpose == "riding" then RecordRide(setID, GetTime()) end
    if C_EquipmentSet.UseEquipmentSet(setID) == false and request and request.set == setID then request = nil end
    RetryLater()
end

-- Something happened that can call for other gear.
local function Start()
    tries, loadTries = 0, 0
    Swap()
end

-- The set leaves a slot alone that riding gear is in, can still land in, or will go in.
local function LeavesRidingGear(setID)
    local ignores = C_EquipmentSet.GetIgnoredSlots(setID)
    local ride = db.ride
    if ride then
        if next(Leftovers(setID)) ~= nil then return true end
        for slot in pairs(ride.slots) do
            if ignores[slot] and (ride.at or KeyID(Worn(slot)) == ride.gear[slot]) then return true end
        end
    elseif IsMounted() and Existing(db.riding) then
        for slot, ignored in pairs(C_EquipmentSet.GetIgnoredSlots(db.riding)) do
            if not ignored and ignores[slot] then return true end
        end
    end
    return false
end

local function OnSwapFinished(completed, setID)
    if issecretvalue(setID) or setID == nil then return end
    if request and setID == request.set then
        if IsOn(setID) then
            Settle()
            Swap() -- you may have mounted or dismounted meanwhile
        else
            request.checkAt = GetTime() + SETTLE
        end
        return
    end
    -- You put on a set yourself, or a swap of ours reported back late. The game
    -- can call a swap completed that combat cut short, so the set must be on.
    if not completed or not IsOn(setID) then return end
    -- While a swap of ours is under way, a set that lands is not a choice for this ride.
    if request then return end
    if setID == db.riding and CanRide() then
        db.override = false
        Start()
        return
    end
    if db.ride and setID == db.ride.set then
        Start() -- a swap of ours can land late: the ride ends as usual
        return
    end
    -- Weapons alone, for example, do not end the ride.
    if LeavesRidingGear(setID) then return end
    db.override = IsMounted()
    db.specOwed, waiting = false, false
    -- Riding gear that can still land has to come off again.
    if db.ride and db.ride.at then RetryLater() else db.ride = nil end
end

-- Also after a loading screen, which can end a ride.
local function OnMountChanged()
    if IsMounted() ~= db.mounted then
        db.mounted = IsMounted()
        db.override = false
        if db.mounted then saidStaysOn, saidStuck = false, false end
    end
    local problem = CanRide() and not saidStaysOff and RidingProblem()
    if problem then
        saidStaysOff = true
        Say("your riding gear stays off: " .. problem .. ".")
    end
    Start()
end

-- The game may give the ID to a new set.
local function OnSetDeleted(setID)
    for group = 1, 2 do
        if db.sets[group] == setID then db.sets[group] = nil end
    end
    if db.riding == setID then db.riding = nil end
    if db.ride and db.ride.set == setID then db.ride.set = nil end
    if request and request.set == setID then request = nil end
end

---------------------------------------------------------------------------
-- Linking sets: the settings panel and the Equipment Manager's cog menu
---------------------------------------------------------------------------

-- A set that belongs on now goes on at once.
local function LinkSpec(group, setID)
    db.sets[group] = setID
    if group == ActiveGroup() then db.specOwed = setID ~= nil end
    Start()
end

local LINKS = {
    { key = "primary", name = "Primary spec", tooltip = "The equipment set for your primary spec.",
        get = function() return db.sets[1] end, set = function(setID) LinkSpec(1, setID) end },
    { key = "secondary", name = "Secondary spec", tooltip = "The equipment set for your secondary spec.",
        get = function() return db.sets[2] end, set = function(setID) LinkSpec(2, setID) end },
    { key = "riding", name = "Riding",
        tooltip = "The equipment set to wear while mounted outside instances. Ignore every slot in it that should not "
            .. "change. It needs a set on your active spec to go back to.",
        get = function() return db.riding end,
        set = function(setID)
            db.riding = setID
            Start()
        end },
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

-- Why the linked riding set would not go on if you mounted here, or nil.
local function RidingOff()
    if not Existing(db.riding) then return end
    if RidingProblem() then return RidingProblem() end
    if UnitOnTaxi("player") then return "you are on a flight path" end
    if IsInInstance() then return "you are in an instance" end
    if db.override then return "you put on another set during this ride" end
end

SLASH_DRESSTOSPEC1 = "/dts"
SLASH_DRESSTOSPEC2 = "/dresstospec"
SlashCmdList.DRESSTOSPEC = function(msg)
    local cmd = msg:lower():match("^%S*")
    if cmd == "" then
        local group = ActiveGroup()
        Print("Primary: " .. SetName(db.sets[1]) .. (group == 1 and " (active)" or ""))
        Print("Secondary: " .. SetName(db.sets[2]) .. (group == 2 and " (active)" or ""))
        local problem = RidingOff()
        Print("Riding: " .. SetName(db.riding) .. (problem and " (off: " .. problem .. ")" or ""))
    elseif cmd == "options" or cmd == "config" then
        if InCombatLockdown() then
            Print("the settings cannot be opened in combat.")
        else
            Settings.OpenToCategory(settingsCategory:GetID())
        end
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
        C_Timer.After(1, OnMountChanged) -- the sets load a moment after login
    elseif event == "ACTIVE_TALENT_GROUP_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
        local group = ActiveGroup()
        if not lastGroup or group == lastGroup then return end
        lastGroup = group
        db.specOwed = true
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
