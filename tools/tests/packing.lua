--[[ TC.packAndDrop, exercised outside the game.

     Loads the REAL TC_Orders.lua against a fake engine and pins how a delivery is split
     between the 20 and 50 item parcels and the 100 delivery crate.

     WHAT IT IS FOR. Every failure here is quiet in game: a parcel packed past what the
     engine lets it hold (the 0.17.0 "100 in a box that holds 49" bug), a unit packed into
     nothing and lost, a loop that never finishes when a crate cannot be placed, or a
     crate used for a load a single parcel would have carried. None of them throws.

     The fake parcels enforce the engine's real ceiling -- 50 minus the item's weight for
     an item container -- so a test that packs past it fails here the way the game would
     have shown it.

     Run from the repo root:  luajit tools/tests/packing.lua
     tools/check.sh runs it.
]]

TheCatalogue = {}
local TC = TheCatalogue

-- ---- the fake engine -------------------------------------------------------------

local WEIGHT = { ["Catalogue.Parcel_XXL"] = 1.0, ["Catalogue.Parcel_5XL"] = 0.0 }
local DECLARED = {
    ["Base.Parcel_ExtraSmall"] = 1, ["Base.Parcel_Small"] = 2, ["Base.Parcel_Medium"] = 5,
    ["Base.Parcel_Large"] = 10, ["Catalogue.Parcel_XXL"] = 20, ["Catalogue.Parcel_5XL"] = 50,
}

local function newContainer(cap)
    local c = { items = {}, cap = cap }
    function c:AddItem(it) self.items[#self.items + 1] = it; return it end
    function c:getCapacity() return self.cap end
    return c
end

-- Item containers: the engine clamps to 50 - weight at script load and to 50 on read.
function instanceItem(fullType)
    local declared = DECLARED[fullType]
    if not declared then return { fullType = fullType, weight = 1 } end
    local w = WEIGHT[fullType] or 1.0
    local cap = math.min(declared, math.floor(50 - w), 50)
    local inv = newContainer(cap)
    return { fullType = fullType, isParcel = true, inv = inv,
             getInventory = function(self) return self.inv end }
end

function TC.contentsOf(item) return item and item.inv end
function TC.warn() end
function TC.log() end
function TC.markPackaging(p) p.packaging = true end
function TC.createItem(ft) return { fullType = ft } end

local CRATES_ALLOWED = 99
local crates = {}
TC.CRATE_CAP = 100
function TC.placeDeliveryCrate(player)
    if #crates >= CRATES_ALLOWED then return nil end
    local c = newContainer(100)
    crates[#crates + 1] = c
    return c
end

local ground = {}
local SQUARE = {
    AddWorldInventoryItem = function(self, item) ground[#ground + 1] = item end,
}
local PLAYER = { getSquare = function() return SQUARE end }

dofile("42/media/lua/shared/TheCatalogue/TC_Orders.lua")

-- ---- helpers -----------------------------------------------------------------------

local WEIGHTS = {}
local function line(ft, qty, w) WEIGHTS[ft] = w; return { fullType = ft, qty = qty, weight = w } end

local function reset(allowed) ground = {}; crates = {}; CRATES_ALLOWED = allowed or 99 end

local function loadOf(c)
    local s = 0
    for _, it in ipairs(c.items) do s = s + (WEIGHTS[it.fullType] or 0) end
    return s
end

-- Everything delivered: inside parcels on the ground, inside crates, or loose.
local function audit()
    local n, overfull = 0, 0
    for _, g in ipairs(ground) do
        if g.isParcel then
            n = n + #g.inv.items
            if loadOf(g.inv) > g.inv.cap + 1e-9 then overfull = overfull + 1 end
        else
            n = n + 1
        end
    end
    for _, c in ipairs(crates) do
        n = n + #c.items
        if loadOf(c) > c.cap + 1e-9 then overfull = overfull + 1 end
    end
    return n, overfull
end

local function parcelsOfType(t)
    local k = 0
    for _, g in ipairs(ground) do if g.isParcel and g.fullType == t then k = k + 1 end end
    return k
end

local pass, fail = 0, 0
local function check(l, got, want)
  if got == want then pass = pass + 1
  else fail = fail + 1; print(("FAIL  %-58s got %s want %s"):format(l, tostring(got), tostring(want))) end
end

-- ---- the cases ---------------------------------------------------------------------

-- 1. small order: one small parcel, no crate
reset()
TC.packAndDrop(PLAYER, { line("Base.Nails", 3, 0.1) })
check("small order uses no crate", #crates, 0)
check("small order: one parcel", #ground, 1)
check("small order: nothing lost", (audit()), 3)

-- 2. 18 kg: our 20-parcel, not vanilla's
reset()
TC.packAndDrop(PLAYER, { line("Base.Thing18", 1, 18) })
check("18 kg goes in the 20 parcel", parcelsOfType("Catalogue.Parcel_XXL"), 1)

-- 3. 45 kg in one go: the 50 parcel, still no crate
reset()
TC.packAndDrop(PLAYER, { line("Base.Brick", 45, 1) })
check("45 kg: one 50 parcel", parcelsOfType("Catalogue.Parcel_5XL"), 1)
check("45 kg: no crate", #crates, 0)
local n3, over3 = audit()
check("45 kg: all 45 delivered", n3, 45)
check("45 kg: nothing overfull", over3, 0)

-- 4. 90 kg: one crate, holds all of it
reset()
TC.packAndDrop(PLAYER, { line("Base.Brick", 90, 1) })
check("90 kg: one crate", #crates, 1)
check("90 kg: crate holds 90", loadOf(crates[1]), 90)
check("90 kg: no item parcels", #ground, 0)

-- 5. 230 kg: crates fill to 100 and never past
reset()
TC.packAndDrop(PLAYER, { line("Base.Brick", 230, 1) })
local n5, over5 = audit()
check("230 kg: all 230 delivered", n5, 230)
check("230 kg: nothing overfull", over5, 0)
check("230 kg: first crate full", loadOf(crates[1]), 100)

-- 6. a single 70 kg piece: too big for any parcel, fits a crate
reset()
TC.packAndDrop(PLAYER, { line("Base.Generator70", 1, 70) })
check("70 kg piece goes in a crate", #crates, 1)
check("70 kg piece: not loose", #ground, 0)

-- 7. a 150 kg piece: bigger than a crate, set down loose
reset()
TC.packAndDrop(PLAYER, { line("Base.Engine150", 1, 150) })
check("150 kg piece is set down loose", #ground, 1)
check("150 kg piece: no crate wasted", #crates, 0)

-- 8. NO ROOM FOR A CRATE: falls back to item parcels, never overfills, terminates
reset(0)
TC.packAndDrop(PLAYER, { line("Base.Brick", 120, 1) })
local n8, over8 = audit()
check("no room: still delivers all 120", n8, 120)
check("no room: no parcel past the engine cap", over8, 0)
check("no room: no crates placed", #crates, 0)

-- 9. no room and a 70 kg piece: loose, not jammed into a 50
reset(0)
TC.packAndDrop(PLAYER, { line("Base.Generator70", 1, 70) })
check("no room, 70 kg piece: set down loose", #ground, 1)
check("no room, 70 kg piece: it is not in a parcel", ground[1].isParcel == nil, true)

-- 10. room for exactly one crate, 260 kg: one crate then parcels
reset(1)
TC.packAndDrop(PLAYER, { line("Base.Brick", 260, 1) })
local n10, over10 = audit()
check("one crate then parcels: all 260 delivered", n10, 260)
check("one crate then parcels: nothing overfull", over10, 0)
check("one crate then parcels: exactly one crate", #crates, 1)

-- 11. mixed order, random, 300 rounds: nothing lost, nothing overfull, always finishes
math.randomseed(7)
local lost, overfull = 0, 0
for _ = 1, 300 do
    reset(math.random(0, 3))
    local lines, total = {}, 0
    for k = 1, math.random(1, 6) do
        local w = ({ 0.1, 0.5, 2, 8, 30, 45, 60, 110 })[math.random(1, 8)]
        local q = math.random(1, 12)
        lines[#lines + 1] = line("Base.Item" .. k .. "_" .. w, q, w)
        total = total + q
    end
    TC.packAndDrop(PLAYER, lines)
    local n, over = audit()
    if n ~= total then lost = lost + 1 end
    overfull = overfull + over
end
check("300 random orders: nothing lost", lost, 0)
check("300 random orders: nothing overfull", overfull, 0)

print(("\n%d passed, %d failed"):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
