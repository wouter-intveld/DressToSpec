local ADDON = ...
local BRAND = "|cffcda552Dress|r to Spec"

local RETRY = 0.5 -- seconds until the next try while casting or while items move
local SETTLE = 0.3 -- seconds after a swap ends before gear that is not on counts as a failure
local SWAP_TIMEOUT = 3 -- seconds after which a swap that never reported back is judged by what is on
local MAX_TRIES = 5

-- Per character:
--   sets[group]: equipment set ID for spec group 1 (Primary) and 2 (Secondary)
--   riding: equipment set ID worn while mounted
--     A link is false once its set was deleted: the game may give the ID to a new set.
--   quiet: true turns the chat messages off
--   ride: only while riding gear is on: { set = the riding set, home = the set to
--     go back to when the active spec has none }. Saved for a logout while mounted.
local db

local lastGroup -- the spec group last seen, to tell a real switch from other talent events
local specOwed = false -- the spec changed and its set is not on yet
local mounted = false -- as last seen, to tell when a ride starts or ends
local override = false -- you put on a set yourself during this ride, so it stays on
local request -- the swap under way: { set, purpose, home, worn = pieces on before, checkAt }
local tries = 0 -- swaps asked for since the last event that called for one
local waiting = false -- a swap waits for the end of combat or for resurrection
local setsMissing = false -- riding gear must come off, but the sets are not loaded yet
local retryPending = false
local saidStaysOn, saidStaysOff = false, false -- messages given: this ride, this session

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

-- Every piece of the set that you still have is on, and how many that are.
local function IsOn(setID)
    local _, _, _, isEquipped, numItems, numEquipped, _, numLost = C_EquipmentSet.GetEquipmentSetInfo(setID)
    return isEquipped or numEquipped + numLost >= numItems, numEquipped
end

-- Why putting on the set would leave riding gear on, or nil when it takes all
-- of it off. The missing items are found by counting: GetItemLocations would
-- name their slots, but crashes the Forever client for some sets.
local function Gap(setID, ridingID)
    local ignores = C_EquipmentSet.GetIgnoredSlots(setID)
    local ridingIgnores = C_EquipmentSet.GetIgnoredSlots(ridingID)
    for slot, ignored in pairs(ignores) do
        if ignored and not ridingIgnores[slot] then return "ignores a slot" end
    end
    local needed, found = {}, 0
    local itemIDs = C_EquipmentSet.GetItemIDs(setID)
    for _, itemID in pairs(itemIDs) do
        needed[itemID] = (needed[itemID] or 0) + 1
    end
    for slot, itemID in pairs(itemIDs) do
        -- 0 and 1 stand for an empty and an ignored slot.
        if itemID > 1 and C_Item.GetItemCount(itemID) < needed[itemID] then
            if not ridingIgnores[slot] then return "misses an item for a slot" end
            found = found + 1
        end
    end
    -- Another copy of the missing item can hide which slot it is.
    local _, _, _, _, _, _, _, numLost = C_EquipmentSet.GetEquipmentSetInfo(setID)
    if found < numLost then return "misses an item, maybe for a slot" end
end

local function CanRide()
    return IsMounted() and not UnitOnTaxi("player") and not IsInInstance()
end

-- Why the linked riding set does not go on, or nil.
local function RidingProblem()
    if not Existing(db.riding) then return end
    local home = Existing(db.sets[ActiveGroup()])
    if not home then return "the active spec has no set" end
    local gap = Gap(home, db.riding)
    if gap then return ("%s %s that %s uses"):format(SetName(home), gap, SetName(db.riding)) end
end

-- The set that belongs on now, what for, and the set to go back to after a
-- ride; or nil to leave the gear alone.
local function Target()
    local ride = db.ride
    local back = ride and Existing(ride.home)
    local home = Existing(db.sets[ActiveGroup()]) or back
    if not home then return end
    if CanRide() and not override and Existing(db.riding) and not Gap(home, db.riding) then
        return db.riding, "riding", home
    end
    -- The spec changed during the ride to a set that would leave riding gear on:
    -- the old one goes on first.
    if back and back ~= home and Existing(ride.set) and Gap(home, ride.set) then
        return back, "undo"
    end
    if ride or specOwed then return home, "spec" end
end

local function Arrived(setID, purpose, home)
    request = nil
    tries = 0
    if purpose == "riding" then
        db.ride = { set = setID, home = home }
    else
        local ridingID = db.ride and Existing(db.ride.set)
        local gap = ridingID and Gap(setID, ridingID)
        if gap then
            Say(("some riding gear stays on: %s %s that %s uses."):format(SetName(setID), gap, SetName(ridingID)))
        end
        db.ride = nil
        specOwed = purpose == "undo"
    end
end

-- The swap under way had its time: go by what is on, not by what the game reported.
local function Settle()
    local r = request
    request = nil
    if not Existing(r.set) then return end
    local on, worn = IsOn(r.set)
    if on then
        Arrived(r.set, r.purpose, r.home)
    elseif r.purpose == "riding" and not db.ride and worn > r.worn then
        db.ride = { set = r.set, home = r.home } -- half of it is on and has to come off again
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

function Swap()
    waiting, setsMissing = false, false
    if request then
        if GetTime() < request.checkAt then
            RetryLater()
            return
        end
        Settle()
    end
    local setID, purpose, home = Target()
    if not setID then
        specOwed = false
        setsMissing = db.ride ~= nil and #C_EquipmentSet.GetEquipmentSetIDs() == 0
        if setsMissing and tries < MAX_TRIES then
            tries = tries + 1
            RetryLater()
        end
        return
    end
    if IsOn(setID) then
        Arrived(setID, purpose, home)
        if specOwed and purpose == "undo" then Swap() end
        return
    end
    if InCombatLockdown() or UnitIsDeadOrGhost("player") then
        waiting = true
        if db.ride and purpose ~= "riding" and not saidStaysOn then
            saidStaysOn = true
            Say("your riding gear stays on until you can swap.")
        end
        return
    end
    -- Only the type is looked at: the name can be a secret value. It needs the
    -- local, as without a cast the call returns nothing and type() would fail.
    local castName = UnitCastingInfo("player")
    if type(castName) ~= "nil" or C_EquipmentSet.EquipmentSetContainsLockedItems(setID) then
        RetryLater()
        return
    end

    local name, _, _, _, _, worn, _, numLost = C_EquipmentSet.GetEquipmentSetInfo(setID)
    if tries >= MAX_TRIES then
        specOwed = false
        Print("could not put on all of " .. name .. ".")
        return
    end
    tries = tries + 1
    if tries == 1 then
        Say("putting on " .. name .. (numLost > 0 and (", %d missing."):format(numLost) or "."))
    end
    request = { set = setID, purpose = purpose, home = home, worn = worn, checkAt = GetTime() + SWAP_TIMEOUT }
    if C_EquipmentSet.UseEquipmentSet(setID) == false then request = nil end
    RetryLater()
end

-- Something happened that can call for other gear.
local function Start()
    tries = 0
    Swap()
end

local function OnSwapFinished(completed, setID)
    if issecretvalue(setID) or setID == nil then return end
    if request and setID == request.set then
        if IsOn(setID) then
            Arrived(setID, request.purpose, request.home)
            Swap() -- you may have mounted or dismounted meanwhile
        else
            request.checkAt = GetTime() + SETTLE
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
    -- The riding set itself, or one that leaves riding gear on (weapons alone),
    -- does not end the ride.
    local ridingID = db.ride and Existing(db.ride.set)
    if ridingID and (setID == ridingID or Gap(setID, ridingID)) then return end
    override = IsMounted()
    db.ride, request = nil, nil
    specOwed, waiting = false, false
end

local function OnMountChanged()
    if IsMounted() ~= mounted then
        mounted = IsMounted()
        override = false
        if mounted then saidStaysOn = false end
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
    if db.ride then
        if db.ride.set == setID then db.ride.set = false end
        if db.ride.home == setID then db.ride.home = false end
    end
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
