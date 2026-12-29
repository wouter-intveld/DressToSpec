-- Runs the addon in a fake client: lua5.1 tests/run.lua [path to DressToSpec.lua] [part of a name]
-- With a part of a name, only those scenarios run and their traces are printed.
local DIR = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = DIR .. "/?.lua;" .. package.path
local K = require("character")
K.path = arg[1] or (DIR .. "/../DressToSpec.lua")
local only = arg[2]

local total, failed = 0, 0
local function scenario(name, fn)
    if only and not name:find(only, 1, true) then return end
    local fails = {}
    local function expect(cond, msg)
        if not cond then fails[#fails + 1] = msg end
    end
    local ok, w = pcall(fn, expect)
    if not ok then
        fails[#fails + 1] = "harness error: " .. tostring(w)
        w = nil
    end
    if w and #w.errors > 0 then fails[#fails + 1] = "addon error: " .. w.errors[1]:match("^[^\n]*") end
    total = total + 1
    if #fails > 0 then failed = failed + 1 end
    print((#fails == 0 and "PASS  " or "FAIL  ") .. name)
    for _, f in ipairs(fails) do print("        - " .. f) end
    if w and (#fails > 0 or only) then
        for _, line in ipairs(w.trace) do print("        | " .. line) end
    end
end

local function said(w, text)
    for _, line in ipairs(w.log) do
        if line:find(text, 1, true) then return true end
    end
    return false
end

local function sameAsStart(w)
    for slot = 1, 19 do
        if w.inv[slot] ~= w.start[slot] then return false end
    end
    return true
end

scenario("ride: riding set on at mount, spec set back at dismount", function(expect)
    local w = K.world()
    w:mount()
    w:advance(5)
    expect(w.inv[8] == w.it.rFeet and w.inv[10] == w.it.rHands and w.inv[13] == w.it.rTrinket, "riding gear on: " .. w:worn())
    expect(w:db().ride ~= nil, "ride recorded")
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("ride: spec set ignores the trinket slot, the coin comes back", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:mount()
    w:advance(5)
    expect(w.inv[13] == w.it.rTrinket, "riding crop on")
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    return w
end)

scenario("ride: spec boots in the bank, the old boots come back", function(expect)
    local w = K.world({ banked = true })
    w:mount()
    w:advance(5)
    expect(w.inv[8] == w.it.rFeet, "spur boots on")
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("ride: nothing worn before in an ignored slot, riding gear goes to the bags", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:putInBag(w.inv[13])
    w.inv[13] = nil
    w.start[13] = nil
    w:mount()
    w:advance(5)
    w:dismount()
    w:advance(10)
    expect(w.inv[13] == nil, "trinket slot empty again: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    return w
end)

scenario("ride: full bags, riding gear stays on and the addon says so", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:putInBag(w.inv[13])
    w.inv[13] = nil
    w:mount()
    w:advance(5)
    local n = 0
    while w:freeSlot() do
        n = n + 1
        w:putInBag(w:item(900 + n, "Junk" .. n))
    end
    w:dismount()
    w:advance(10)
    expect(w.inv[13] == w.it.rTrinket, "riding crop still on")
    expect(said(w, "your bags are full"), "the addon says the bags are full")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("combat: knocked off the mount, riding gear stays until the fight ends", function(expect)
    local w = K.world()
    w:mount()
    w:advance(5)
    w:fight()
    w:dismount()
    w:advance(8)
    expect(K.ridingOn(w) ~= nil, "riding gear still on in the fight")
    expect(said(w, "stays on until you can swap"), "the addon says so")
    w:peace()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    return w
end)

scenario("spec: switching spec puts the other set on", function(expect)
    local w = K.world()
    w:spec(2)
    w:advance(5)
    expect(w.inv[1] == w.it.head2 and w.inv[13] == w.it.trinketB, "secondary gear on: " .. w:worn())
    expect(not w:db().specOwed, "nothing owed")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("override: a set chosen while riding stays on for the ride and after", function(expect)
    local w = K.world()
    w:mount()
    w:advance(5)
    w:manual(K.PVP)
    w:advance(5)
    expect(w.inv[8] == w.it.pFeet, "pvp boots on")
    expect(w:db().override, "override set")
    w:zone(false)
    w:advance(5)
    expect(w.inv[8] == w.it.pFeet, "pvp boots still on after a loading screen")
    w:dismount()
    w:advance(10)
    expect(w.inv[8] == w.it.pFeet, "pvp boots still on after the ride")
    expect(w:db().ride == nil, "ride record gone")
    return w
end)

scenario("override: weapons alone do not end the ride", function(expect)
    local w = K.world()
    w:mount()
    w:advance(5)
    w:manual(K.WEAPONS)
    w:advance(5)
    expect(not w:db().override, "no override")
    w:dismount()
    w:advance(10)
    expect(K.ridingOn(w) == nil, "riding gear off: " .. w:worn())
    return w
end)

scenario("quick: dismount before the riding swap lands", function(expect)
    local w = K.world()
    w:mount()
    w:advance(0.1)
    w:dismount()
    w:advance(20)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("reload: reload while riding, then dismount", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:mount()
    w:advance(5)
    w:reload()
    w:advance(5)
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    return w
end)

scenario("relog: log out riding, log in on foot, sets load late", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:mount()
    w:advance(5)
    w.mounted = false
    w:relog(3)
    w:advance(20)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("deleted: riding set deleted while riding", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:mount()
    w:advance(5)
    w.envNow.C_EquipmentSet.DeleteEquipmentSet(K.RIDING)
    w:advance(2)
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().riding == nil, "link removed")
    return w
end)

scenario("deleted: spec set deleted while riding", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:mount()
    w:advance(5)
    w.envNow.C_EquipmentSet.DeleteEquipmentSet(K.PRIMARY)
    w:advance(2)
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    return w
end)

scenario("swap report not reliable in combat: knocked off into a fight", function(expect)
    local w = K.world({ combatLanding = "true" })
    w:mount()
    w:advance(5)
    w:fight()
    w:dismount()
    w:advance(8)
    w:peace()
    w:advance(10)
    expect(sameAsStart(w), w:worn())
    return w
end)

scenario("reload before the riding swap lands, then dismount", function(expect)
    local w = K.world({ swapDelay = 0.7 })
    w:mount()
    w:advance(0.1)
    w:reload()
    w:advance(5)
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), w:worn())
    return w
end)

scenario("late swap: riding swap lands after 3.5 s, player on foot by then", function(expect)
    local w = K.world()
    w.nextSwapDelay = 3.5
    w:mount()
    w:advance(1)
    w:dismount()
    w:advance(20)
    expect(sameAsStart(w), w:worn())
    return w
end)

scenario("spec change during a swap ends in the set of the active spec", function(expect)
    local w = K.world({ swapDelay = 0.7 })
    w:spec(2)
    w:advance(0.1)
    w:spec(1)
    w:advance(15)
    expect(sameAsStart(w), w:worn())
    return w
end)

scenario("riding set with a banked piece: one swap, and the ride ends", function(expect)
    local w = K.world({ ridingBanked = true })
    w:mount()
    w:advance(20)
    expect(w.uses == 1, "swaps asked for while riding: " .. w.uses)
    w:dismount()
    w:advance(20)
    expect(sameAsStart(w), w:worn())
    expect(w:timers() == 0, "timer left")
    return w
end)

scenario("spec set with a banked piece: one swap on a spec change", function(expect)
    local w = K.world()
    local b, s = w:findInBags(w.it.feet2)
    w.bags[b].items[s] = nil
    table.insert(w.bank, w.it.feet2)
    w:spec(2)
    w:advance(30)
    expect(w.uses == 1, "swaps asked for: " .. w.uses)
    return w
end)

scenario("late swap: a set chosen just before mounting is still going on", function(expect)
    local w = K.world({ homeIgnores = 13, swapDelay = 0.7 })
    w:manual(K.PVP)
    w:advance(0.5)
    w:mount()
    w:advance(10)
    w:dismount()
    w:advance(10)
    expect(K.ridingOn(w) == nil, "riding gear off after the ride, but on: " .. tostring(K.ridingOn(w)))
    return w
end)

scenario("late swap: the riding set lands after a fight, still riding", function(expect)
    local w = K.world({ homeIgnores = 13, combatLanding = "queue", queuedFirst = true })
    w:mount()
    w:advance(0.1)
    w:fight()
    w:advance(5)
    w:peace()
    w:advance(5)
    expect(w.inv[13] == w.it.rTrinket, "riding crop on while riding")
    local before = w:db().ride and w:db().ride.slots[13]
    expect(before and before:find("^513:"), "ride record holds the coin for slot 13, holds: " .. tostring(before))
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride, but: " .. w:worn())
    return w
end)

scenario("late swap: the riding set lands after a short fight, on foot", function(expect)
    local w = K.world({ homeIgnores = 13, combatLanding = "queue", queuedFirst = true })
    w:mount()
    w:advance(0.1)
    w:fight()
    w:dismount()
    w:advance(10)
    w:peace()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride, but: " .. w:worn())
    return w
end)

scenario("late swap: the riding set lands after a long fight, on foot", function(expect)
    local w = K.world({ homeIgnores = 13, combatLanding = "queue", queuedFirst = true })
    w:mount()
    w:advance(0.1)
    w:fight()
    w:dismount()
    w:advance(40)
    w:peace()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride, but: " .. w:worn())
    return w
end)

scenario("late swap: the riding set lands after you chose a set on foot", function(expect)
    local w = K.world()
    w.nextSwapDelay = 4
    w:mount()
    w:advance(0.1)
    w:dismount()
    w:advance(3.2)
    w:manual(K.PVP)
    w:advance(40)
    expect(K.ridingOn(w) == nil, "riding gear off: " .. w:worn())
    expect(w:db().ride == nil, "ride record gone")
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("late swap: the game reports the riding set before it is on", function(expect)
    local w = K.world()
    w.nextSwapDelay = 0.8
    w:mount()
    w:advance(0.1)
    w:fire("EQUIPMENT_SWAP_FINISHED", true, K.RIDING)
    w:dismount()
    w:advance(40)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    return w
end)

scenario("ride: a piece swapped by hand while riding, the spec set still comes back", function(expect)
    local w = K.world({ ridingBootsOnly = true })
    w:mount()
    w:advance(5)
    local b, s = w:findInBags(w.it.oldFeet)
    w.bags[b].items[s], w.inv[8] = w.inv[8], w.it.oldFeet
    w:dismount()
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    return w
end)

scenario("ride: riding gear that stayed on was replaced by hand before the next ride", function(expect)
    local w = K.world({ homeIgnores = 13 })
    w:putInBag(w.inv[13])
    w.inv[13] = nil
    w:mount()
    w:advance(5)
    local n = 0
    while w:freeSlot() do
        n = n + 1
        w:putInBag(w:item(900 + n, "Junk" .. n))
    end
    w:dismount()
    w:advance(10)
    expect(w.inv[13] == w.it.rTrinket, "riding crop still on")
    local b, s = w:findInBags(w.it.pTrinket)
    w.bags[b].items[s], w.inv[13] = w.inv[13], w.it.pTrinket
    w.bags[0].items[w.bags[0].size] = nil
    w:mount()
    w:advance(5)
    w:dismount()
    w:advance(10)
    expect(w.inv[13] == w.it.pTrinket, "the new trinket is back: " .. w:worn())
    return w
end)

scenario("override: a riding piece that never went on does not undo your set", function(expect)
    local w = K.world({ ridingBanked = true })
    w.sets[K.PVP].slots[10] = 1
    w:mount()
    w:advance(5)
    w:manual(K.PVP)
    w:advance(5)
    w:dismount()
    w:advance(10)
    expect(w.inv[8] == w.it.pFeet, "pvp boots still on: " .. w:worn())
    return w
end)

scenario("reload: the spec set waits for the end of a fight", function(expect)
    local w = K.world()
    w:spec(2)
    w:advance(0.1)
    w:fight()
    w:advance(4)
    w:reload()
    w:advance(5)
    w:peace()
    w:advance(10)
    expect(w.inv[1] == w.it.head2, "secondary gear on, but: " .. w:worn())
    return w
end)

scenario("reload: riding gear waits for the end of a fight", function(expect)
    local w = K.world()
    w:fight()
    w:mount()
    w:advance(2)
    w:reload()
    w:advance(5)
    w:peace()
    w:advance(10)
    expect(w.inv[13] == w.it.rTrinket, "riding gear on, but: " .. w:worn())
    return w
end)

scenario("relog: mount before the sets are loaded", function(expect)
    local w = K.world()
    w:relog(3)
    w:advance(1.5)
    w:mount()
    w:advance(20)
    expect(w.inv[13] == w.it.rTrinket, "riding gear on, but: " .. w:worn())
    return w
end)

scenario("spec: switched before the sets are loaded", function(expect)
    local w = K.world()
    w:relog(14)
    w:advance(1.5)
    w:spec(2)
    w:advance(20)
    expect(w.inv[1] == w.it.head2, "secondary gear on: " .. w:worn())
    expect(w:timers() == 0, "no timer left")
    return w
end)

scenario("reload: a set chosen while riding stays on", function(expect)
    local w = K.world()
    w:mount()
    w:advance(5)
    w:manual(K.PVP)
    w:advance(5)
    w:reload()
    w:advance(5)
    expect(w.inv[8] == w.it.pFeet, "pvp boots still on: " .. w:worn())
    return w
end)

scenario("override: weapons alone inside an instance do not keep riding gear off", function(expect)
    local w = K.world()
    w:zone(true)
    w:mount()
    w:advance(3)
    w:manual(K.WEAPONS)
    w:advance(3)
    expect(not w:db().override, "weapons alone do not count as a chosen set, override = " .. tostring(w:db().override))
    w:zone(false)
    w:advance(5)
    expect(w.inv[13] == w.it.rTrinket, "riding gear on outside, but: " .. w:worn())
    return w
end)

scenario("override: a loading screen ends the ride without a mount event", function(expect)
    local w = K.world()
    w:mount()
    w:advance(5)
    w:manual(K.PVP)
    w:advance(5)
    w.mounted = false
    w:zone(true)
    w:advance(5)
    w:zone(false)
    w:advance(5)
    w:mount()
    w:advance(10)
    expect(w.inv[13] == w.it.rTrinket, "riding gear on for the new ride, but: " .. w:worn())
    return w
end)

scenario("link: the active spec's set goes on at once", function(expect)
    local w = K.world()
    w:choose("DressToSpec_primary", K.PVP)
    w:advance(5)
    expect(w.inv[8] == w.it.pFeet, "pvp boots on: " .. w:worn())
    w:choose("DressToSpec_secondary", K.PRIMARY)
    w:advance(5)
    expect(w.inv[8] == w.it.pFeet, "the other spec's set stays off: " .. w:worn())
    return w
end)

scenario("link: the riding set goes on and comes off during a ride", function(expect)
    local w = K.world({ homeIgnores = 13, links = function(db) db.riding = nil end })
    w:mount()
    w:advance(5)
    w:choose("DressToSpec_riding", K.RIDING)
    w:advance(5)
    expect(w.inv[13] == w.it.rTrinket, "riding crop on: " .. w:worn())
    w:choose("DressToSpec_riding", -1)
    w:advance(10)
    expect(sameAsStart(w), "gear as before the ride: " .. w:worn())
    return w
end)

scenario("slash: a deleted link shows as none", function(expect)
    local w = K.world({ links = function(db) db.sets[2] = false end })
    w.envNow.C_EquipmentSet.DeleteEquipmentSet(K.RIDING)
    w:slash("")
    expect(said(w, "Riding: none"), "the riding link is gone")
    expect(said(w, "Secondary: none"), "a link that an older version cleared is gone")
    return w
end)

scenario("slash: says why the riding set stays off", function(expect)
    local w = K.world()
    w:slash("")
    expect(not said(w, "(off: "), "nothing keeps it off")
    w:zone(true)
    w:slash("")
    expect(said(w, "(off: you are in an instance)"), "instance")
    w:zone(false)
    w:mount()
    w:advance(5)
    w:manual(K.PVP)
    w:advance(5)
    w:slash("")
    expect(said(w, "(off: you put on another set during this ride)"), "own set")
    return w
end)

scenario("slash: the settings do not open in combat", function(expect)
    local w = K.world()
    w:fight()
    w:slash("options")
    expect(not w.settingsOpened and said(w, "cannot be opened in combat"), "stays closed and says so")
    w:peace()
    w:slash("options")
    expect(w.settingsOpened, "opens after the fight")
    return w
end)

print(("%d scenarios, %d failed"):format(total, failed))
os.exit(failed == 0 and 0 or 1)
