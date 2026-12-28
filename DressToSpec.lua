local ADDON = ...
local BRAND = "|cffcda552Dress|r to Spec"

local RETRY = 0.5 -- seconds until the next try while casting or while items move
local SWAP_TIMEOUT = 3 -- seconds after which a swap that never reported back is forgotten

-- Per character:
--   sets[group]: equipment set ID for spec group 1 (Primary) and 2 (Secondary)
--   riding: equipment set ID worn while mounted
--   quiet: true turns the chat messages off
--   returnTo: set only while the riding set is on; the set to go back to when
--     the active spec has none. Saved, so a logout while mounted is no problem.
local db

local lastGroup -- the spec group last seen, to tell a real switch from other talent events
local specOwed = false -- the spec changed and its set is not on yet
local waiting = false -- a swap waits for the end of combat or for resurrection
local retryPending = false
local requested, requestedAt -- the set this addon is putting on right now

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
    return Existing(setID) and C_EquipmentSet.GetEquipmentSetInfo(setID) or "none"
end

local function ActiveGroup()
    return C_SpecializationInfo.GetActiveSpecGroup()
end

---------------------------------------------------------------------------
-- Swapping
---------------------------------------------------------------------------

-- The set that belongs on now, or nil to leave the gear alone.
local function Target()
    local home = Existing(db.sets[ActiveGroup()]) or Existing(db.returnTo)
    local riding = IsMounted() and not UnitOnTaxi("player") and not IsInInstance()
    if riding and home and Existing(db.riding) then return db.riding end
    if specOwed or db.returnTo then return home end
end

local Swap

local function Retry()
    retryPending = false
    Swap()
end

function Swap()
    waiting = false
    local setID = Target()
    if not setID then
        specOwed = false
        return
    end
    if InCombatLockdown() or UnitIsDeadOrGhost("player") then
        waiting = true
        if db.returnTo and setID ~= db.riding then
            Say("your riding gear stays on until you can swap.")
        end
        return
    end
    local moving = requested and GetTime() - requestedAt < SWAP_TIMEOUT
    -- Only the type is looked at: the name can be a secret value. It needs the
    -- local, as without a cast the call returns nothing and type() would fail.
    local castName = UnitCastingInfo("player")
    if moving or type(castName) ~= "nil"
        or C_EquipmentSet.EquipmentSetContainsLockedItems(setID) then
        if not retryPending then
            retryPending = true
            C_Timer.After(RETRY, Retry)
        end
        return
    end

    local toRiding = setID == db.riding
    local name, _, _, isEquipped, _, _, _, numLost = C_EquipmentSet.GetEquipmentSetInfo(setID)
    if not toRiding then specOwed = false end
    if isEquipped then
        if not toRiding then db.returnTo = nil end
        return
    end
    if toRiding then db.returnTo = Existing(db.sets[ActiveGroup()]) or db.returnTo end
    requested, requestedAt = setID, GetTime()
    if C_EquipmentSet.UseEquipmentSet(setID) == false then
        requested = nil
        Print("could not put on " .. name .. ".")
        return
    end
    if numLost > 0 then
        Say(("putting on %s, %d missing."):format(name, numLost))
    else
        Say("putting on " .. name .. ".")
    end
end

local function OnSwapFinished(completed, setID)
    if issecretvalue(setID) then return end
    if setID == requested then
        requested = nil
        if completed then
            if setID ~= db.riding then db.returnTo = nil end
        elseif InCombatLockdown() then
            -- The fight started halfway through; finish afterwards.
            waiting = true
            if setID ~= db.riding then specOwed = true end
        end
        return
    end
    -- You put on another set yourself. Once that took the riding set off, it is
    -- your choice and stays on.
    if completed and db.returnTo and setID ~= db.riding then
        local _, _, _, ridingOn = C_EquipmentSet.GetEquipmentSetInfo(db.riding)
        if not ridingOn then
            db.returnTo = nil
            specOwed = false
        end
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
        Print("Riding: " .. SetName(db.riding))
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
        for _, e in ipairs({
            "PLAYER_ENTERING_WORLD", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_TALENT_UPDATE",
            "PLAYER_MOUNT_DISPLAY_CHANGED", "EQUIPMENT_SWAP_FINISHED",
            "PLAYER_REGEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST",
        }) do
            frame:RegisterEvent(e)
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        lastGroup = lastGroup or ActiveGroup()
        -- Logged out or zoned with the riding set on. The sets load a moment after login.
        if db.returnTo then C_Timer.After(1, Swap) end
    elseif event == "ACTIVE_TALENT_GROUP_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
        local group = ActiveGroup()
        if not lastGroup or group == lastGroup then return end
        lastGroup = group
        specOwed = true
        Swap()
    elseif event == "PLAYER_MOUNT_DISPLAY_CHANGED" then
        Swap()
    elseif event == "EQUIPMENT_SWAP_FINISHED" then
        OnSwapFinished(arg1, arg2)
    elseif waiting then -- combat ended or you are alive again
        Swap()
    end
end)
