-- Random play in a fake client, to compare two versions of the addon:
--   lua5.1 tests/random.lua [path to DressToSpec.lua] [runs per mode] [seed]
-- Counts the runs that broke a rule and gives the shortest way to break each one.
-- Only a rule that no timing in the game excuses (HARD) makes the test fail.
local DIR = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = DIR .. "/?.lua;" .. package.path
local K = require("character")
K.path = arg[1] or (DIR .. "/../DressToSpec.lua")
local RUNS = tonumber(arg[2]) or 1000
local SEED = tonumber(arg[3]) or 1
local HARD = { ["lua error"] = true, ["timer still running"] = true, ["more than 60 swaps asked for"] = true }

local state = SEED
local function rnd(n)
    state = (state * 1103515245 + 12345) % 2147483648
    return math.floor(state / 65536) % n + 1
end

local function wait(dt)
    return { "wait " .. dt, function(w) w:advance(dt) end }
end

local ACTIONS = {
    wait(0.05), wait(0.15), wait(0.25), wait(0.45), wait(0.6), wait(1.1), wait(3.2), wait(6), wait(35),
    { "mount", function(w)
        if not w.mounted then w.chosenThisRide = false end
        w:mount()
    end },
    { "mount", function(w)
        if not w.mounted then w.chosenThisRide = false end
        w:mount()
    end },
    { "dismount", function(w) w:dismount() end },
    { "dismount", function(w) w:dismount() end },
    { "fight", function(w) w:fight() end },
    { "peace", function(w) w:peace() end },
    { "spec", function(w)
        if not w.combat and not w.mounted then w:spec(3 - w.group) end
    end },
    { "pvp set by hand", function(w)
        if w.combat then return end
        w:manual(K.PVP)
        w.manualUsed = true
        if w.mounted then w.chosenThisRide = true end
    end },
    { "weapons set by hand", function(w)
        if w.combat then return end
        w:manual(K.WEAPONS)
        w.manualUsed = true
    end },
    { "enter instance", function(w) w:zone(true) end },
    { "leave instance", function(w) w:zone(false) end },
    { "reload", function(w)
        w:reload()
        w.reloaded = true
    end },
    { "cast", function(w) w.casting = true end },
    { "cast ends", function(w) w.casting = false end },
    { "next swap takes 3.5 s", function(w) w.nextSwapDelay = 3.5 end },
    { "next swap is lost", function(w) w.nextSwapDelay = "never" end },
    { "die", function(w)
        if w.dead then return end
        w:dismount()
        w.dead = true
        w:peace()
    end },
    { "rise", function(w)
        if not w.dead then return end
        w.dead = false
        w:fire("PLAYER_UNGHOST")
        w:fire("PLAYER_ALIVE")
    end },
    { "log out and in", function(w)
        w.mounted, w.dead = false, false
        w:relog(3)
        w.reloaded = true
    end },
    { "trinket by hand", function(w)
        if w.combat then return end
        local b, s = w:findInBags(w.it.pTrinket)
        if not b then return end
        w.bags[b].items[s], w.inv[13] = w.inv[13], w.it.pTrinket
        w.manualUsed = true
    end },
    { "delete riding set", function(w)
        if w.sets[K.RIDING] then w.envNow.C_EquipmentSet.DeleteEquipmentSet(K.RIDING) end
        w.manualUsed, w.ridingGone = true, true
    end },
    { "delete primary set", function(w)
        if w.sets[K.PRIMARY] then w.envNow.C_EquipmentSet.DeleteEquipmentSet(K.PRIMARY) end
        w.manualUsed, w.primaryGone = true, true
    end },
}

local function run(seq, opts)
    local w = K.world(opts)
    for _, i in ipairs(seq) do ACTIONS[i][2](w) end
    local v = {}
    local function bad(class, detail)
        v[#v + 1] = { class = class, detail = detail }
    end

    -- Riding, out of combat, outside, and quiet for a minute.
    w.casting = false
    w.nextSwapDelay = nil
    if w.dead then
        w.dead = false
        w:fire("PLAYER_UNGHOST")
        w:fire("PLAYER_ALIVE")
    end
    w:peace()
    if w.instance then w:zone(false) end
    if not w.mounted then
        w.chosenThisRide = false
        w:mount()
    end
    w:advance(60)
    local noHome = w.primaryGone and w.group == 1
    if not w.chosenThisRide and not w.ridingGone and not noHome then
        local it = w.it
        if not (w.inv[8] == it.rFeet and w.inv[10] == it.rHands and w.inv[13] == it.rTrinket) then
            bad("riding gear not on while riding" .. (w.reloaded and ", after a reload" or ""), w:worn())
        end
    end

    K.quiet(w)
    if #w.errors > 0 then bad("lua error", w.errors[1]:match("^[^\n]*")) end
    if w:timers() > 0 then bad("timer still running", tostring(w:timers())) end
    if w.uses > 60 then bad("more than 60 swaps asked for", tostring(w.uses)) end
    if K.ridingOn(w) then bad("riding gear on after the ride", K.ridingOn(w)) end
    if w:db().ride ~= nil then bad("ride record left", w:db().ride.rest and "with rest" or "no rest") end
    if not w.manualUsed then
        local home = w.sets[w.group == 1 and K.PRIMARY or K.SECONDARY]
        for slot = 1, 19 do
            local want = home.slots[slot]
            if type(want) == "table" then
                if w.inv[slot] ~= want and w:findInBags(want) then
                    bad("spec item not on", "slot " .. slot .. ": " .. (w.inv[slot] and w.inv[slot].name or "empty"))
                end
            elseif w.inv[slot] ~= w.start[slot] then
                bad("not what was worn before the ride", "slot " .. slot .. ": " ..
                    (w.inv[slot] and w.inv[slot].name or "empty"))
            end
        end
    end
    return v, w
end

local function has(v, class)
    for _, x in ipairs(v) do
        if x.class == class then return x end
    end
end

local function minimize(seq, opts, class)
    local changed = true
    while changed do
        changed = false
        for i = #seq, 1, -1 do
            local shorter = {}
            for j, a in ipairs(seq) do
                if j ~= i then shorter[#shorter + 1] = a end
            end
            if has(run(shorter, opts), class) then
                seq, changed = shorter, true
            end
        end
    end
    return seq
end

local MODES = {
    { name = "combat drops a swap without a report", combatLanding = "silent" },
    { name = "combat drops a swap, report says failed", combatLanding = "false" },
    { name = "combat drops a swap, report says completed", combatLanding = "true" },
    { name = "combat holds a swap, it lands before the end-of-combat event", combatLanding = "queue", queuedFirst = true },
    { name = "combat holds a swap, it lands after the end-of-combat event", combatLanding = "queue", queuedFirst = false },
}

local broken = false

for m, mode in ipairs(MODES) do
    local found, order, total = {}, {}, 0
    for n = 1, RUNS do
        local opts = { combatLanding = mode.combatLanding, queuedFirst = mode.queuedFirst, homeIgnores = 13,
            banked = n % 2 == 0, swapDelay = n % 3 == 0 and 0.7 or 0.2 }
        local seq = {}
        for _ = 1, 4 + rnd(14) do seq[#seq + 1] = rnd(#ACTIONS) end
        local v = run(seq, opts)
        if #v > 0 then total = total + 1 end
        for _, x in ipairs(v) do
            local f = found[x.class]
            if not f then
                f = { count = 0, seq = seq, opts = opts }
                found[x.class] = f
                order[#order + 1] = x.class
            end
            f.count = f.count + 1
            if #seq < #f.seq then f.seq, f.opts = seq, opts end
        end
    end
    print(("== %s: %d of %d runs broke a rule"):format(mode.name, total, RUNS))
    for _, class in ipairs(order) do
        local f = found[class]
        local seq = minimize(f.seq, f.opts, class)
        local names = {}
        for _, i in ipairs(seq) do names[#names + 1] = ACTIONS[i][1] end
        local x = has(run(seq, f.opts), class)
        print(("   %5d x %s (%s)"):format(f.count, class, x and x.detail or "?"))
        print(("           shortest: %s   [banked=%s swapDelay=%s]"):format(table.concat(names, "; "),
            tostring(f.opts.banked), tostring(f.opts.swapDelay)))
        broken = broken or HARD[class]
    end
end

os.exit(broken and 1 or 0)
