-- A standard character for the scenarios, and the checks that every run shares.
local Fake = require("client")
local K = {}

K.RIDING, K.PRIMARY, K.SECONDARY, K.PVP, K.WEAPONS = 2, 0, 1, 3, 4

-- Slots: 1 head, 5 chest, 8 feet, 10 hands, 13 and 14 trinkets, 16 main hand.
-- opts.homeIgnores: slot that both spec sets ignore; the player wears a Lucky Coin there.
-- opts.ridingBootsOnly: the riding set is just the boots.
-- opts.ridingBanked: the riding gloves are in the bank.
-- opts.banked: the Primary set's boots are in the bank; the player wears Old Boots.
function K.world(opts)
    opts = opts or {}
    local w = Fake.new(opts)
    w.path = K.path
    local it = {}
    local function I(key, id, name)
        it[key] = w:item(id, name)
        return it[key]
    end
    I("head", 101, "Helm") I("chest", 105, "Robe") I("feet", 108, "Boots") I("hands", 110, "Gloves")
    I("trinket", 113, "Trinket") I("trinket2", 114, "Trinket Two") I("weapon", 116, "Staff")
    I("rFeet", 208, "Spur Boots") I("rHands", 210, "Riding Gloves") I("rTrinket", 213, "Riding Crop")
    I("head2", 301, "Helm B") I("chest2", 305, "Robe B") I("feet2", 308, "Boots B") I("hands2", 310, "Gloves B")
    I("trinketB", 313, "Trinket B")
    I("pHead", 401, "PvP Helm") I("pChest", 405, "PvP Robe") I("pFeet", 408, "PvP Boots")
    I("pHands", 410, "PvP Gloves") I("pTrinket", 413, "PvP Trinket") I("pWeapon", 416, "PvP Staff")
    I("coin", 513, "Lucky Coin") I("oldFeet", 508, "Old Boots")
    w.it = it

    local primary = { [1] = it.head, [5] = it.chest, [8] = it.feet, [10] = it.hands, [13] = it.trinket,
        [14] = it.trinket2, [16] = it.weapon }
    local secondary = { [1] = it.head2, [5] = it.chest2, [8] = it.feet2, [10] = it.hands2, [13] = it.trinketB,
        [14] = it.trinket2, [16] = it.weapon }
    local worn = { [1] = it.head, [5] = it.chest, [8] = it.feet, [10] = it.hands, [13] = it.trinket,
        [14] = it.trinket2, [16] = it.weapon }
    local bagged = { "rFeet", "rHands", "rTrinket", "head2", "chest2", "feet2", "hands2", "trinketB", "pHead",
        "pChest", "pFeet", "pHands", "pTrinket", "pWeapon" }
    if opts.homeIgnores then
        local slot = opts.homeIgnores
        primary[slot], secondary[slot] = nil, nil
        w:putInBag(worn[slot])
        worn[slot] = it.coin
    else
        bagged[#bagged + 1] = "coin"
    end
    if opts.banked then
        table.insert(w.bank, it.feet)
        worn[8] = it.oldFeet
    else
        bagged[#bagged + 1] = "oldFeet"
    end
    for slot, item in pairs(worn) do w.inv[slot] = item end
    for _, key in ipairs(bagged) do
        if opts.ridingBanked and key == "rHands" then
            table.insert(w.bank, it[key])
        else
            w:putInBag(it[key])
        end
    end

    w:addSet(K.PRIMARY, "Primary", primary)
    w:addSet(K.SECONDARY, "Secondary", secondary)
    w:addSet(K.RIDING, "Riding", opts.ridingBootsOnly and { [8] = it.rFeet }
        or { [8] = it.rFeet, [10] = it.rHands, [13] = it.rTrinket })
    w:addSet(K.PVP, "PvP", { [1] = it.pHead, [5] = it.pChest, [8] = it.pFeet, [10] = it.pHands,
        [13] = it.pTrinket, [14] = it.trinket2, [16] = it.pWeapon })
    w:addSet(K.WEAPONS, "Weapons", { [16] = it.pWeapon })
    w.saved = { sets = { [1] = K.PRIMARY, [2] = K.SECONDARY }, riding = K.RIDING }
    if opts.links then opts.links(w.saved) end
    w.start = {}
    for slot = 1, 19 do w.start[slot] = w.inv[slot] end
    w:load()
    w:fire("PLAYER_ENTERING_WORLD", true, false)
    w:advance(2)
    return w
end

function K.ridingOn(w)
    local t = {}
    for slot = 1, 19 do
        local item = w.inv[slot]
        if item and (item == w.it.rFeet or item == w.it.rHands or item == w.it.rTrinket) then
            t[#t + 1] = slot .. "=" .. item.name
        end
    end
    return #t > 0 and table.concat(t, ", ") or nil
end

-- The player is on foot, out of combat, and nothing happened for a long time.
function K.quiet(w, seconds)
    w.casting = false
    w:clearCursor()
    if w.dead then
        w.dead = false
        w:fire("PLAYER_ALIVE")
    end
    w:peace()
    w:dismount()
    w:advance(seconds or 150)
end

return K
