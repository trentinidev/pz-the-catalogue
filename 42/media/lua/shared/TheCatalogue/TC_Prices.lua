--[[ The Catalogue -- the price engine.

     Two layers. TC_Overrides.lua pins the items whose price carries balance weight;
     everything else lands on the formula below, which reads only what a ScriptItem
     will reliably give us: its display category and its weight.

     WHY NOT INSTANTIATE EVERY ITEM. instanceItem() would hand us the full
     InventoryItem API -- damage, nutrition, capacity -- and a far smarter formula.
     It would also mean constructing ~5,000 Java objects during the loading screen to
     read four fields off each and throw them away. The category table below buys most
     of that accuracy for none of that cost, and the overrides cover the rest.

     The index is built lazily on first use, not at file load: getAllItems() is not
     safe to call while scripts are still being parsed.
]]

TheCatalogue = TheCatalogue or {}
local TC = TheCatalogue

--[[ Base price per display category, before the weight curve.

     Read these as "what a typical, unremarkable member of this category costs".
     Weight then spreads the category out -- see priceFromFormula.

     The categories are the game's own DisplayCategory values, all 80 of them as of
     42.20. An unlisted category falls back to DEFAULT_BASE rather than vanishing,
     so a future patch adding a category leaves those items buyable at a dull price
     rather than silently dropping them out of the catalogue.
]]
local DEFAULT_BASE = 4

local CATEGORY_BASE = {
    -- Food and drink
    Food = 1.1, Cooking = 6, Water = 1, WaterContainer = 8,

    -- Weapons. Weapon is the firearms-and-serious-blades bucket; the rest are the
    -- improvised categories, priced as the scavenged junk they are.
    Weapon = 95, ToolWeapon = 13, WeaponCrafted = 9, WeaponPart = 55,
    MaterialWeapon = 6, HouseholdWeapon = 6, JunkWeapon = 4, SportsWeapon = 12,
    GardeningWeapon = 8, CookingWeapon = 7, InstrumentWeapon = 10,
    AnimalPartWeapon = 4, FishingWeapon = 7, FirstAidWeapon = 5,
    VehicleMaintenanceWeapon = 8, WeaponImprovised = 4, BrokenWeapon = 1,
    Ammo = 9, Explosives = 70,

    -- Tools and hardware
    Tool = 14, Material = 3.5, Household = 5, Electronics = 40,
    VehicleMaintenance = 26, Security = 55, Paint = 5,

    -- Carry
    Container = 5, Bag = 30,

    -- Furniture. Cheap per kilo on purpose: the weight curve does the work, and a
    -- looted couch should not outprice a rifle.
    Furniture = 2.2, Appearance = 5, Memento = 3, Junk = 1, Teddy = 3,

    -- Paper
    Literature = 3.5, SkillBook = 40, RecipeResource = 26, Cartography = 14,
    Entertainment = 9,

    -- Medicine
    FirstAid = 10, Bandage = 1.5,

    -- Worn
    Clothing = 11, ProtectiveGear = 32, Accessory = 7,

    -- Outdoors
    Camping = 16, Fishing = 11, Trapping = 9, Gardening = 4.5,
    LightSource = 14, FireSource = 2.5, AnimalPart = 3,

    -- Signal
    Communications = 40, Instrument = 75, Sports = 13,

    -- Odds and ends
    Bug = 0.5, Generic = 2,
}

TC.CATEGORY_BASE = CATEGORY_BASE

--[[ The weight curve.

     Sub-linear on purpose. A 40 kg generator should not cost fifty times a 0.8 kg can
     of beans purely on mass, but weight is still the only handle the formula has on
     "how much stuff is this", so it has to count for something. w^0.85 splits the
     difference; the 0.55 floor keeps featherweight items from rounding to nothing.
]]
local function weightFactor(w)
    if type(w) ~= "number" or w <= 0 then return 0.55 end
    return 0.55 + 0.45 * (w ^ 0.85)
end

--[[ The least the catalogue will pay for something it agrees to buy.

     The buy side has always floored at a dollar (roundPrice, just below). This is the
     same floor facing the other way, so the two sides of the counter round the same. ]]
local MIN_SELL = 1

local function roundPrice(p)
    if p < 1 then return 1 end
    return math.floor(p + 0.5)
end

--[[ Formula price for one ScriptItem. Returns nil for anything the catalogue
     refuses to trade, which is how excluded items stay out of the index.

     Material value is ADDED to the formula result rather than replacing it, so a gold
     necklace is worth its gold plus the small amount the piece itself is worth, and a
     gold-set diamond is worth both stones' worth of markup. Without this the weight
     curve prices every piece of jewellery in the game at about four dollars, since
     weight is the only magnitude the formula can see. ]]
local function priceFromFormula(scriptItem, fullType)
    local cat = scriptItem:getDisplayCategory()
    if cat and TC.EXCLUDED_CATEGORIES[cat] then return nil end

    -- A base registered through the API wins, so a mod can name a sensible price for a
    -- DisplayCategory this table has never heard of.
    local base = (cat and TC.REGISTERED_BASES and TC.REGISTERED_BASES[cat])
                 or (cat and CATEGORY_BASE[cat])
                 or DEFAULT_BASE

    local ok, w = pcall(function() return scriptItem:getActualWeight() end)
    if not ok then w = 1 end

    local price = base * weightFactor(w)

    local material = TC.MATERIAL_VALUES and TC.MATERIAL_VALUES[fullType]
    if material then price = price + material end

    return roundPrice(price)
end

--[[ Our own sort, because table.sort here is a recursive quicksort that this data
     reliably blows the stack of.

     WHAT HAPPENED. Clicking a column header threw `Stack overflow` out of Kahlua's
     quicksort_comp, three hundred and fifty frames deep. Two things compound to make
     that the worst case it has:

       1. Enormous runs of an identical key. 899 vanilla items are priced $1, 465 at $2,
          321 at $5. Sorting by price is sorting one long plateau.
       2. The array handed in is ALREADY SORTED by the tie-break. TC.entries is built in
          name order and every comparator below falls through to the name, so inside that
          plateau the comparator says "already in order" for every pair -- which is the
          textbook pivot-degenerate input. Recursion depth goes to the length of the run
          rather than to log of it.

     A bottom-up merge sort has no recursion at all, is O(n log n) on every input rather
     than on lucky ones, and is stable, so the name order the entries arrive in survives
     as the tie-break for free. The extra array it needs is the price of not crashing.
]]
local function mergeSort(arr, less)
    local n = #arr
    if n < 2 then return arr end

    local src, dst = arr, {}
    local width = 1

    while width < n do
        local i = 1
        while i <= n do
            local mid = math.min(i + width - 1, n)
            local hi  = math.min(i + width * 2 - 1, n)
            local a, b, k = i, mid + 1, i

            -- `less(b, a)` rather than `not less(a, b)`: on a tie this takes the LEFT
            -- run first, which is what makes the sort stable.
            while a <= mid and b <= hi do
                if less(src[b], src[a]) then dst[k] = src[b]; b = b + 1
                else                         dst[k] = src[a]; a = a + 1 end
                k = k + 1
            end
            while a <= mid do dst[k] = src[a]; a = a + 1; k = k + 1 end
            while b <= hi  do dst[k] = src[b]; b = b + 1; k = k + 1 end

            i = i + width * 2
        end
        src, dst = dst, src
        width = width * 2
    end

    if src ~= arr then
        for i = 1, n do arr[i] = src[i] end
    end
    return arr
end

-- ---------------------------------------------------------------------------
-- The index
-- ---------------------------------------------------------------------------

TC.entries     = nil   -- array, sorted by display name, for the buy list
TC.priceByType = nil   -- fullType -> base price, for O(1) lookup when selling
TC.catByType   = nil   -- fullType -> DisplayCategory, for the per-category sell rate

--[[ Walk every item the game knows about and price it once.

     getObsolete() and isHidden() are the game's own "this is not a real item" flags.
     They cost nothing to honour and they are the only filter that will keep working
     when the devs retire an item in a future patch.
]]
function TC.buildIndex()
    if TC.entries then return end

    local started = getTimestampMs()

    TC.entries     = {}
    TC.priceByType = {}
    TC.catByType   = {}

    local all = getAllItems()
    if not all then
        TC.warn("getAllItems() returned nil -- index left empty")
        return
    end

    local overrides = TC.PRICE_OVERRIDES or {}
    local skipped = 0
    local n = 0
    local packs = {}   -- boxes waiting for the price of what they hold

    for i = 0, all:size() - 1 do
        local si = all:get(i)
        -- getFullName is called directly rather than through pcall. The old form
        -- allocated a fresh closure on every one of eleven thousand iterations purely
        -- to guard a getter that does not throw.
        local fullType = si:getFullName()

        --[[ Category exclusions belong HERE, not inside the formula.

             They used to be checked only by priceFromFormula, which is the last layer
             of four -- so anything the generated table or the modded-item pricer
             answered first slipped straight past them. That is how "Animal Corpse"
             ended up on the shelf: excluded from the generated table by the offline
             generator, then priced anyway by the runtime pricer, which never asked.

             One gate, before any pricing is attempted, so every layer obeys it. ]]
        local category = si:getDisplayCategory()

        if fullType and not TC.EXCLUDED_ITEMS[fullType]
           and not (category and TC.EXCLUDED_CATEGORIES[category])
           and not si:getObsolete() and not si:isHidden() then

            --[[ Four layers, most specific first.

                 TC_Overrides    hand-set, and now only where this mod deliberately
                                 disagrees with the study -- two items
                 TC_PriceTable   imported, every vanilla item, priced one at a time by
                                 the study (tools/import_prices.sh)
                 priceUnknownItem  modded items: one instance is built so the same
                                 judgements can read BodyLocation, Calories, Capacity
                                 and the rest, which live on InventoryItem and are not
                                 reachable from the ScriptItem this loop walks
                 formula         category and weight -- last resort, for an item that
                                 refuses to instantiate at all
            ]]
            -- Full precedence, and why each layer sits where it does, is documented
            -- at the top of TC_API.lua.
            local price = (TC.REGISTERED_PRICES and TC.REGISTERED_PRICES[fullType])
                          or overrides[fullType]
                          or (TC.PRICE_TABLE and TC.PRICE_TABLE[fullType])
                          or (TC.runValueHandlers and TC.runValueHandlers(si, fullType))

            --[[ The two formula layers are scaled here and the four above are not.

                 Everything above states a price in dollars: a mod's registered price, a
                 hand override, the imported study, a mod's own value handler. The two
                 below WORK ONE OUT, and they do it with the judgements the old generated
                 table used, on the old base scale. TC.MOD_PRICE_SCALE is what lands them
                 on the study's footing; see the note on it in TC_Config.lua.

                 Applied at index time rather than at display time because only these two
                 layers want it, and TC.PRICE_SCALE at display time cannot tell which
                 layer a stored price came from. ]]
            local packStem, packCount, packOuter = nil, nil, nil

            if not price then
                --[[ One instance, two questions. priceUnknownItem builds the instance to
                     read the rich properties and returns the pack spec from the same one,
                     because building a second would double the cost that already makes
                     the first open of the buy window take a moment.

                     Written out rather than chained with `or`, which would discard every
                     return but the first. ]]
                price, packStem, packCount, packOuter = TC.priceUnknownItem(si, fullType)
                if not price then price = priceFromFormula(si, fullType) end
                if price then price = price * (TC.MOD_PRICE_SCALE or 1) end
            end

            if price then
                TC.priceByType[fullType] = price
                TC.catByType[fullType]   = category or "Generic"

                -- Resolved after the loop: the sibling this box holds may not be priced
                -- yet, and a carton of boxes needs its boxes done first.
                if packStem then
                    packs[#packs + 1] = {
                        fullType = fullType,
                        module   = si:getModuleName() or "Base",
                        stem     = packStem,
                        count    = packCount,
                        outer    = packOuter,
                        index    = n + 1,
                    }
                end

                local name = si:getDisplayName() or fullType
                local module = si:getModuleName() or "Base"
                n = n + 1
                TC.entries[n] = {
                    fullType = fullType,
                    name     = name,
                    lower    = string.lower(name .. " " .. fullType),
                    price    = price,
                    category = category or "Generic",
                    module   = module,
                    weight   = si:getActualWeight() or 0,
                    -- NO icon here. Resolving getNormalTexture() for every item in the
                    -- game costs eleven thousand texture lookups at load, to draw about
                    -- twenty rows. TC.entryIcon fetches it on first draw instead.
                    script   = si,
                }
            else
                skipped = skipped + 1
            end
        end
    end

    --[[ Now price the packs, at count times what they hold.

         Deferred to here for two reasons. The sibling a box holds may come later in
         getAllItems() than the box does, so asking during the loop would miss it. And a
         carton of boxes has to wait for its boxes: the mod that prompted this ships
         cartons of twelve boxes of six, so the chain is two deep.

         Hence the repeat. Three passes settle any chain three levels deep, and it stops
         early the moment a pass changes nothing, so the ordinary case costs one pass over
         a list that is empty in a vanilla-only game.

         The sibling is looked for in Base first and then in the box's own module: nearly
         every pack in practice holds a vanilla item, and a mod that packs its own gets
         the second try. Anything unresolved keeps the price the ordinary rules gave it. ]]
    --[[ Which fullTypes are packs that have not been settled yet.

         A carton must not read its box's price until the box has been resolved: in the
         first pass that price is still whatever the ordinary rules guessed, and reading
         it then would fix the carton at twelve times a guess and mark it done. This is
         the whole reason the passes exist. ]]
    local pending = {}
    for _, p in ipairs(packs) do pending[p.fullType] = p end

    local function unitPrice(fullType)
        local p = pending[fullType]
        if p and not p.done then return nil end     -- a pack still waiting on its own
        return TC.priceByType[fullType]
    end

    local resolved = 0
    for _ = 1, 3 do
        local changed = 0
        for _, p in ipairs(packs) do
            if not p.done then
                local unit
                if p.outer then
                    -- A carton holds boxes. Look for the box before the bare item.
                    unit = unitPrice(p.module .. "." .. p.stem .. "Box")
                        or unitPrice("Base." .. p.stem .. "Box")
                end
                unit = unit
                    or unitPrice("Base." .. p.stem)
                    or unitPrice(p.module .. "." .. p.stem)
                if unit then
                    local price = unit * p.count
                    TC.priceByType[p.fullType] = price
                    local e = TC.entries[p.index]
                    if e and e.fullType == p.fullType then e.price = price end
                    p.done = true
                    changed = changed + 1
                end
            end
        end
        resolved = resolved + changed
        if changed == 0 then break end
    end

    if #packs > 0 then
        TC.log("priced %d of %d packs from what they hold", resolved, #packs)
    end

    --[[ And the furniture, which getAllItems() cannot show us.

         A sofa is not an item in this game, it is a tile; picking one up makes a
         Base.Moveable carrying the sprite. So the loop above sees ONE entry called
         "Moveable" standing for every piece of furniture in Knox County, and buying it
         hands over a Moveable with no sprite in it, which cannot be placed. That entry
         is dropped by TC.EXCLUDED_ITEMS and these 1,114 stand in its place.

         The fullType is "Moveables." .. sprite, which the engine's InventoryItemFactory
         reads directly, so these behave like any other fullType everywhere downstream --
         cart, ledger, orders, sell window. TC.createItem is what turns one back into an
         item; see its note on sprite grids.

         Priced per category rather than per piece: TC_Furniture.lua says why, and holds
         the money. ]]
    local moveableScript = getScriptManager():FindItem("Base.Moveable")
    local furniture = 0

    for i = 1, #(TC.FURNITURE or {}) do
        local row = TC.FURNITURE[i]
        local fullType = TC.furnitureType(row.s)
        local price = TC.furnitureBase(row.s)

        if price and not TC.EXCLUDED_ITEMS[fullType] and not TC.priceByType[fullType] then
            TC.priceByType[fullType] = price
            TC.catByType[fullType]   = "Furniture"
            n = n + 1
            furniture = furniture + 1
            TC.entries[n] = {
                fullType = fullType,
                name     = row.n,
                lower    = string.lower(row.n .. " " .. fullType),
                price    = price,
                -- The same DisplayCategory the 340 furniture ITEMS carry, so one filter
                -- shows the whole department instead of splitting it in two.
                category = "Furniture",
                module   = "Base",
                weight   = row.w or 0,
                -- The icon is NOT taken from this script: Base.Moveable's is the
                -- question mark. TC.entryIcon draws the piece's own tile instead.
                script   = moveableScript,
            }
        end
    end

    if furniture > 0 then TC.log("listed %d pieces of furniture", furniture) end

    -- mergeSort, not table.sort: see its header. This call has never been the one that
    -- overflowed -- getAllItems order is not pathological -- but there is no reason to
    -- keep a second, riskier sort in the file for it.
    mergeSort(TC.entries, function(a, b)
        if a.name == b.name then return a.fullType < b.fullType end
        return a.name < b.name
    end)

    -- Timed because this is the one unavoidable pass over every item in the game, and
    -- if the window ever feels slow to open again this number says whether the cost is
    -- here or in the window.
    TC.log("indexed %d items (%d excluded) in %d ms",
           #TC.entries, skipped, getTimestampMs() - started)
end

--[[ The inventory texture for an entry, resolved on first draw and kept.

     Only the handful of rows actually on screen ever ask, so the cost is paid for
     dozens of items instead of eleven thousand, and spread over the frames the player
     scrolls through rather than landing all at once on the loading of the window. ]]
function TC.entryIcon(e)
    if e.icon == nil then
        local sprite = TC.furnitureSprite(e.fullType)
        if sprite then
            e.icon = TC.furnitureIcon(sprite) or false
        elseif e.script then
            e.icon = e.script:getNormalTexture() or false
        else
            e.icon = false        -- false, not nil, so we never retry a failed lookup
        end
    end
    if e.icon == false then return nil end
    return e.icon
end

--[[ The picture of a piece of furniture: its own tile, not the Moveable's icon.

     Every one of the 1,114 pieces used to borrow Base.Moveable's icon, on the belief that
     it was "the icon the game itself draws for a moveable in an inventory". It is not.
     Base.Moveable's script icon is `default` -- the blue question mark -- and the game
     never shows it for a real piece, because a picked-up moveable draws its own tile. So a
     third of the shelf on any given day was a column of question marks.

     getTexture with the sprite name is how vanilla draws a tile anywhere outside the
     world (the build menu, the moveable info window, the mannequin and light-switch
     panels). The tile is tall and the cell is square; drawTextureScaledAspect, which every
     list here already uses, fits it without distortion. ]]
function TC.furnitureIcon(sprite)
    if not sprite then return nil end
    return getTexture(sprite)
end

--[[ Would the counter refuse this entry as perishable? Resolved on first ask, and kept.

     ONE INSTANCE, FOR ONE ROW. Perishability lives on the InventoryItem and not on the
     ScriptItem the index walks -- vanilla's own Lua never reads it off a script, so there
     is no getter here worth betting on. Building an instance for all 4,899 rows is exactly
     the cost the header of this file refuses to pay; building one for the row the player
     has actually selected is nothing, and it is the same trade TC.entryIcon makes.

     `false` rather than nil for "asked and no", so a miss is not re-instantiated on every
     frame the detail panel draws. ]]
function TC.entryPerishable(e)
    if not e then return false end

    if e.perishable == nil then
        e.perishable = false
        if e.fullType and not TC.furnitureSprite(e.fullType) then
            local ok, item = pcall(function() return instanceItem(e.fullType) end)
            if ok and item then e.perishable = TC.isPerishable(item) end
        end
    end

    return e.perishable
end

--[[ The inventory icon for a fullType, for the lists that hold a fullType rather than a
     catalogue entry -- the cart and the ledger.

     entryIcon above caches on the entry it is given, which works because the buy list
     hands back the same entry table every frame. The cart and the ledger have no such
     table to hang it on: a ledger row is rebuilt from modData, and a cart line is a
     plain record. So the cache lives here, keyed by fullType.

     `false` rather than nil for a miss, so a fullType the script manager does not know
     -- an item from a mod that has since been removed, which the ledger is full of once
     a save is old enough -- is looked up once and not once per frame after that. ]]
local iconCache = {}

function TC.iconFor(fullType)
    if not fullType then return nil end

    if iconCache[fullType] == nil then
        -- Furniture has no script item of its own to ask -- "Moveables.<sprite>" is an
        -- address, not an entry in the script manager -- so it shows its own tile, the
        -- same picture the buy window shows for it. See TC.furnitureIcon.
        local sprite = TC.furnitureSprite(fullType)
        if sprite then
            iconCache[fullType] = TC.furnitureIcon(sprite) or false
        else
            local ok, tex = pcall(function()
                local script = getScriptManager():FindItem(fullType)
                return script and script:getNormalTexture() or false
            end)
            iconCache[fullType] = (ok and tex) or false
        end
    end

    if iconCache[fullType] == false then return nil end
    return iconCache[fullType]
end

--[[ Display price for an entry, straight off the stored base. Saves the fullType table
     lookup that getBuyPrice does, which matters when this is called per row per frame. ]]
function TC.entryPrice(e)
    return roundPrice(e.price * TC.PRICE_SCALE * TC.opt("PriceMultiplier"))
end

-- ---------------------------------------------------------------------------
-- Sorted views of the index
-- ---------------------------------------------------------------------------

local function comparatorFor(key, asc)
    return function(a, b)
        if key == "cat" then
            if a.category ~= b.category then
                if asc then return a.category < b.category end
                return a.category > b.category
            end
            if a.name ~= b.name then return a.name < b.name end
            return a.fullType < b.fullType
        end

        if key == "mid" then
            local aw, bw = a.weight or 0, b.weight or 0
            if aw ~= bw then
                if asc then return aw < bw end
                return aw > bw
            end
            if a.name ~= b.name then return a.name < b.name end
            return a.fullType < b.fullType
        end

        if key == "price" then
            -- The stored base, not getBuyPrice(). The sandbox multiplier is positive
            -- and uniform, so it cannot change the ordering, and reading it through a
            -- function for every one of a quarter-million comparisons was most of what
            -- made a price sort expensive.
            if a.price ~= b.price then
                if asc then return a.price < b.price end
                return a.price > b.price
            end
            if a.name ~= b.name then return a.name < b.name end
            return a.fullType < b.fullType
        end

        if a.name ~= b.name then
            if asc then return a.name < b.name end
            return a.name > b.name
        end
        return a.fullType < b.fullType
    end
end

--[[ The whole index in the requested order.

     Sorting ten thousand entries through a Lua comparator is not cheap on this
     interpreter, so each ordering is built at most once per session and kept. The
     default view -- name, ascending -- is the order buildIndex already leaves the
     index in, so opening the window sorts nothing at all.
]]
function TC.sortedEntries(key, asc)
    TC.buildIndex()

    if key == "name" and asc then return TC.entries end

    TC.sortCache = TC.sortCache or {}
    local cacheKey = key .. (asc and "+" or "-")
    local cached = TC.sortCache[cacheKey]
    if cached then return cached end

    local arr = {}
    for i = 1, #TC.entries do arr[i] = TC.entries[i] end
    mergeSort(arr, comparatorFor(key, asc))

    TC.sortCache[cacheKey] = arr
    return arr
end

-- ---------------------------------------------------------------------------
-- Queries
-- ---------------------------------------------------------------------------

--[[ Buy price for one unit, with the sandbox multiplier folded in.
     Applied at query time rather than baked into the index, so an admin changing
     PriceMultiplier mid-save takes effect without a rebuild. ]]
function TC.getBuyPrice(fullType)
    TC.buildIndex()
    local base = TC.priceByType[fullType]
    if not base then return nil end
    return roundPrice(base * TC.PRICE_SCALE * TC.opt("PriceMultiplier"))
end

--[[ How intact an item is, as a fraction of 1.

     Four separate vanilla systems model "worn out" and none of them share an
     interface, so each is asked in turn and the first that answers wins:
       condition   -- weapons, clothing, tools
       usedDelta   -- drainables: bleach, fuel, a half-smoked cigarette
       age         -- perishable food, which also has a hard rotten flag
     Anything that models no wear at all is worth full price, which is correct for
     a nail or a can of beans.
]]
--[[ Asked with instanceof rather than by calling a getter inside pcall.

     The old form wrapped each of six getters in its own pcall, because getCondition
     does not exist on a can of beans and isRotten does not exist on an axe, and
     calling a missing method here throws. That meant up to six closure allocations
     per item -- fine once, ruinous when the sell window was valuing every staged item
     on every frame. Asking the item what it IS costs one call and no allocation, and
     these four class names are the same ones the game's own Lua tests against.
]]
--[[ Does this item rot?

     THE TEST IS THE ENGINE'S, NOT A CATEGORY'S. Tinned beans and a caught bass are both
     DisplayCategory Food, and only one of them is something a mail-order company could
     resell. Vanilla tells the two apart by whether the item declares DaysFresh at all:
     497 food ids do, every tin and sack in the game does not, and at runtime that shows
     up as a finite OffAgeMax. A category name would have swept up the tins -- which is
     the mistake the EXCLUDED_CATEGORIES comment in TC_Config.lua exists to remember.

     The 1000000 sentinel is the same one conditionRatio below already trusts to mean
     "this never goes off"; the two have to agree or an item could be refused by one and
     scaled by the other. ]]
function TC.isPerishable(item)
    if not item then return false end
    if not instanceof(item, "Food") then return false end

    local offAge, offAgeMax = item:getOffAge(), item:getOffAgeMax()
    return type(offAge) == "number" and type(offAgeMax) == "number"
           and offAgeMax > offAge and offAgeMax < 1000000
end

function TC.conditionRatio(item)
    if not item then return 1 end

    if instanceof(item, "Food") then
        -- Rotten is worth essentially nothing, however fresh the condition claims.
        if item:isRotten() then return 0.02 end

        local age, offAge, offAgeMax = item:getAge(), item:getOffAge(), item:getOffAgeMax()
        if type(age) == "number" and type(offAge) == "number" and type(offAgeMax) == "number"
           and offAgeMax > offAge and offAgeMax < 1000000 then
            if age <= offAge then return 1 end
            -- Stale but not rotten: fade from full price down to a tenth.
            local decay = (age - offAge) / (offAgeMax - offAge)
            return math.max(0.1, 1 - decay * 0.9)
        end
        return 1
    end

    --[[ B42 fluids are their own system, not drainables.

         A water bottle, a petrol can and a bleach bottle hold a FluidContainer, and
         they are not DrainableComboItems, so the drainable branch never saw them and a
         half-empty bottle sold for the price of a full one. getFilledRatio is what the
         game's own fluid UI reads.

         An empty vessel is still worth something -- the bottle itself is the thing you
         are buying half the time -- so the ratio floors at a quarter rather than at
         nothing. ]]
    local okFluid, fc = pcall(function() return item:getFluidContainer() end)
    if okFluid and fc then
        local okRatio, ratio = pcall(function() return fc:getFilledRatio() end)
        if okRatio and type(ratio) == "number" then
            return 0.25 + 0.75 * math.max(0, math.min(1, ratio))
        end
        return 1
    end

    --[[ How full a drainable is. NOT getUsedDelta -- that getter is gone in B42.

         B41 spelled the remaining fraction usedDelta. B42 kept setUsedDelta and dropped
         the getter, and the reading half is now getCurrentUsesFloat: 1.0 for a full can
         of petrol, 0.0 for an empty one. getUseDelta survives but means something else
         entirely -- how much ONE use consumes -- so reaching for the nearest-looking
         name would have priced a bottle by its sip size.

         The old call was nil, and calling nil is a hard error rather than a nil result,
         so every attempt to stage a drainable for sale threw. ]]
    if instanceof(item, "DrainableComboItem") then
        local left = item:getCurrentUsesFloat()
        if type(left) == "number" and left >= 0 and left <= 1 then return left end
        return 1
    end

    if instanceof(item, "HandWeapon") or instanceof(item, "Clothing") then
        local cond, condMax = item:getCondition(), item:getConditionMax()
        if type(cond) == "number" and type(condMax) == "number" and condMax > 0 then
            return math.max(0, math.min(1, cond / condMax))
        end
    end

    return 1
end

--[[ Market value of one item and everything inside it, BEFORE the sell spread.

     Kept separate from getSellValue for one reason: the spread must be applied
     exactly once, to the finished total. Folding it in here and then summing would
     charge it again for every level of nesting, so a book in a bag would be paid at
     ratio squared.

     Nesting is bounded by a visited set rather than a depth limit -- see MAX_NODES.
]]
--[[ Guard against a container graph that loops or is absurdly deep.

     The old code capped nesting at three levels, which was fine for vanilla and wrong
     in principle: a mod can nest deeper, and anything past the cap was removed with
     the container WITHOUT being priced -- silent loss, the same failure as selling a
     bag with money in it.

     A visited set is the correct guard. It cannot lose anything to a depth limit, it
     stops a genuine cycle dead, and the counter is only a backstop against a graph
     pathological enough that something else has already gone wrong. ]]
local MAX_NODES = 4096

--[[ What the company is KEEN to buy back, as a multiplier on the sandbox sell ratio.

     WHY THIS EXISTS. The spread used to be one number for everything, which meant the
     catalogue paid the same tenth for an assault rifle and for a souvenir snow globe.
     That is a wasted dimension: the player had no reason to choose WHAT to carry out of
     a house, only how much, and "carry everything" is not a decision.

     A mail-order company with no competition and a county full of corpses wants exactly
     what it cannot easily restock -- weapons, ammunition, medicine, tools, radios -- and
     has no use at all for your collection of ornaments. Paying 25% for the first and 5%
     for the second makes a backpack a set of choices rather than a volume.

     A MULTIPLIER, NOT A RATE, and that is what keeps the sandbox honest. SellRatio stays
     the one dial an admin turns to make selling better or worse across the board; these
     numbers only say how the categories sit RELATIVE to each other. Setting SellRatio to
     0 still turns selling off completely, and doubling it still doubles everything.

     Unlisted categories are 1.0 on purpose -- the ordinary rate. A future patch adding a
     category leaves its items selling at the sandbox figure rather than silently at
     nothing, which is the same reasoning as DEFAULT_BASE on the buy side.

     Furniture is deliberately NOT discounted. Selling a sofa back is a whole feature with
     its own tool and carpentry requirements, and taxing it twice would make the effort not
     worth it. ]]
local CATEGORY_SELL = {
    -- Hard to restock, immediately useful, and the reason to go out at all.
    Weapon = 2.5, WeaponPart = 2.5, Ammo = 2.5, Explosives = 2.5,
    FirstAid = 2.5, Electronics = 2.5, Communications = 2.5, Security = 2.5,
    Tool = 2.5, VehicleMaintenance = 2.5,

    -- Worth having, not worth a premium.
    ToolWeapon = 1.5, SkillBook = 1.5, RecipeResource = 1.5, Cartography = 1.5,
    ProtectiveGear = 1.5, Camping = 1.5, LightSource = 1.5, Material = 1.5,
    Instrument = 1.5, WaterContainer = 1.5, Bandage = 1.5,

    -- Nobody is mail-ordering an ornament in the middle of an outbreak. The improvised
    -- weapons are here because they are sticks with nails in them, not armoury.
    Junk = 0.5, Appearance = 0.5, Memento = 0.5, Teddy = 0.5, Bug = 0.5,
    Entertainment = 0.5, BrokenWeapon = 0.5, WeaponCrafted = 0.5,
    JunkWeapon = 0.5, WeaponImprovised = 0.5, HouseholdWeapon = 0.5,
}

TC.CATEGORY_SELL = CATEGORY_SELL

--[[ The sell multiplier for one fullType, or 1.0.

     Reads the index's category map rather than instantiating anything. A fullType the
     index has never seen -- an item from a mod removed since the save was made, which the
     ledger is full of -- is ordinary rather than refused. ]]
function TC.sellRate(fullType)
    if not TC.opt("CategorySellRates") then return 1.0 end
    if not fullType then return 1.0 end

    local cat = TC.catByType and TC.catByType[fullType]
    if not cat then return 1.0 end

    return CATEGORY_SELL[cat] or 1.0
end

local function rawValue(item, visited)
    visited = visited or { n = 0 }

    if visited[item] then return nil, "cycle" end
    visited[item] = true
    visited.n = visited.n + 1
    if visited.n > MAX_NODES then
        TC.warn("container graph exceeded %d nodes; valuation stopped at %s",
                MAX_NODES, tostring(item:getFullType()))
        return nil, "toobig"
    end

    local fullType = item:getFullType()

    --[[ Delivery packaging is a carrier worth nothing, but it is still a carrier: the
         contents below are valued as usual and the box goes with the sale. Checked
         before the exclusion list, because the oversized parcels are on that list to
         keep them off the shelf and returning nil here would make a full crate
         unsellable until the player emptied it by hand. ]]
    local value
    if TC.isPackaging(item) then
        value = 0
    else
        --[[ Furniture is addressed by its SPRITE, not by its fullType.

             A sofa picked up in the world is a Base.Moveable carrying a sprite name, and
             so is a fridge, and so is a road cone -- one fullType for every piece of
             furniture in Knox County. That fullType is on the exclusion list precisely
             so the one meaningless entry it stands for stays off the shelf, and asking
             the sprite FIRST is what stops the exclusion from swallowing the sofa along
             with it.

             Three answers, in order. The sprite, for the 1,114 pieces the catalogue
             lists. Then the item's own fullType, which is what the 340 pieces the game
             ships AS items have and what keeps their study prices. Then the Misc rate,
             for a tile from a mod that this build has never seen -- unlisted furniture
             is still furniture, and refusing to buy it would be a worse answer than
             paying the going rate for an unknown piece. ]]
        local sprite = TC.moveableSprite(item)

        local unit
        if sprite then
            unit = TC.getBuyPrice(TC.furnitureType(sprite))
                or TC.getBuyPrice(fullType)
                or roundPrice(TC.FURNITURE_PRICES.Misc * TC.PRICE_SCALE
                              * TC.opt("PriceMultiplier"))
        else
            if TC.EXCLUDED_ITEMS[fullType] then return nil, "excluded" end
            unit = TC.getBuyPrice(fullType)
        end

        if not unit then return nil, "notlisted" end

        --[[ The company does not buy what rots, and the SELL side alone refuses it.

             Ordering food stays untouched: a mail-order company can ship you tinned
             peaches, and "you may buy it but not sell it" is the asymmetry that stops
             farming, fishing and foraging from being a money printer. All three produce
             dozens of items a trip, every one of them at the dollar floor, at no risk and
             without end -- 496 ids in this catalogue, averaging $1.29 each.

             Checked HERE, inside the node, so that a bag of fish is refused fish by fish
             while the bag itself still sells. Returning nil from the top would have made
             the whole bag unsellable because something in it was perishable. ]]
        if not TC.opt("AcceptPerishableFood") and TC.isPerishable(item) then
            return nil, "perishable"
        end

        local ratio = TC.conditionRatio(item)
        local minCond = TC.opt("MinConditionToSell")
        if minCond > 0 and ratio < minCond then return nil, "condition" end

        --[[ The category's appetite, folded in HERE and not at the end.

             It has to be per node, because a bag of rifles and ornaments is two different
             rates in one sale -- which is exactly the case the single multiply at the end
             cannot express. Applying it as a WEIGHT ON THE RAW VALUE rather than as a rate
             of its own is what keeps that final multiply intact: the payout is
             SellRatio x sum(raw x rate), so the spread is still applied exactly once to
             the finished total, and the invariant the next two comments depend on holds.

             Furniture is addressed by the sprite for the same reason `unit` is. ]]
        local rate = TC.sellRate(sprite and TC.furnitureType(sprite) or fullType)

        value = unit * ratio * rate

        --[[ Nothing the catalogue agrees to buy is bought for nothing.

             Every buy price is already floored at a dollar by roundPrice, so at the
             default 30% spread EVERY dollar item sold for thirty cents and displayed as
             $0 -- the player handed over a real thing and was paid nothing for it. Which
             reads as the item being refused, except it was not refused: it was taken.

             The floor is written in RAW dollars, MIN_SELL divided by the spread, rather
             than clamped at the end. That is not a flourish; it is the only spot where
             the clamp does not break something else:

               - The spread is still applied exactly once, to the finished total. Clamping
                 after the multiply would mean clamping the total, so a bag of forty junk
                 items would floor at one dollar between them.
               - A container is worth what its contents are worth loose. Each item inside
                 gets its own floor here, so forty items in a bag pay the same forty
                 dollars they pay one at a time. Anything else teaches the player to empty
                 every bag by hand before selling.

             Packaging is untouched by design -- it never reaches this branch -- so an
             empty parcel is still worth zero and a full one is still worth its contents.

             A sandbox SellRatio of zero means "selling pays nothing", which is a real
             answer and not a bug to be floored away; it also cannot be divided by.

             THE CATEGORY RATE IS NOT IN THIS DIVISION, and the first version of it was.
             The rate is already folded into `value` above, and the only thing applied
             after this point is the spread -- so MIN_SELL / spread is exactly the raw
             figure that comes out as one dollar, whatever rate got it there. Dividing by
             the rate as well floored the 0.5 categories at $2 and the 2.5 categories at
             40 cents: one paid four times the floor it was meant to, the other displayed
             as $0, which is the bug this floor exists to prevent. Caught by the test
             harness and not by playing, which is the only reason it is a comment and not
             a changelog entry. ]]
        local spread = TC.opt("SellRatio")
        if spread > 0 then
            local floorRaw = MIN_SELL / spread
            if value < floorRaw then value = floorRaw end
        end
    end

    -- Contents, when the sandbox allows it. A rifle case full of rifles is worth
    -- the case plus the rifles; this is what makes "sell everything" workable.
    if TC.opt("SellContainerContents") then
        local inv = TC.contentsOf(item)
        if inv then
            local items = inv:getItems()
            for i = 0, items:size() - 1 do
                local subValue = rawValue(items:get(i), visited)
                if subValue then value = value + subValue end
            end
        end
    end

    return value
end

--[[ What the catalogue actually pays for one InventoryItem.

     Returns value, reason. A nil value means it will not be bought, and reason names
     the rule that refused it so the UI can say something useful.
]]
function TC.getSellValue(item)
    if not item then return nil, "invalid" end
    local value, reason = rawValue(item)
    if not value then return nil, reason end
    return value * TC.opt("SellRatio")
end

--[[ Same as getSellValue but rounded to whole dollars.

     FOR DISPLAY ONLY. Never sum these: rounding each line and then adding them up
     destroys the spread on cheap items. Ten $1 items at a 0.9 sell ratio are worth
     $9.00, but each line rounds to $1 and the sum comes to $10 -- the player is paid
     more than the items are worth, and the configured 10% spread silently vanishes on
     exactly the bulk junk sales where it matters most.

     Sum getSellValue instead and round the total once. TC.sumSellValues does that. ]]
function TC.getSellPriceRounded(item)
    local v, reason = TC.getSellValue(item)
    if not v then return nil, reason end
    return math.max(0, math.floor(v + 0.5))
end

--[[ What a clean one of these fetches back, quoted from a catalogue price alone.

     The buy window states the spread before the player commits, and it used to work the
     arithmetic out itself. That was fine until the sell side gained a floor: a dollar
     item was advertised at "sells back for $0" and then actually paid a dollar. A quote
     the shop does not honour is worse than no quote, so both sides read this.

     `fullType` is optional and only decides the category rate. It is optional rather than
     required because the furniture quote has a sprite and not an id, and because a quote
     at the ordinary rate is a better failure than no quote at all -- but every caller that
     CAN name the item should, or the window advertises a tenth and the counter pays a
     quarter. ]]
function TC.sellBackPrice(unit, fullType)
    if type(unit) ~= "number" then return 0 end

    local v = unit * TC.opt("SellRatio") * TC.sellRate(fullType)
    -- Zero here means the sandbox turned selling off, not a rounding accident.
    if v > 0 and v < MIN_SELL then v = MIN_SELL end
    return math.max(0, math.floor(v + 0.5))
end

--[[ Total payout for a list of items: full precision throughout, rounded once.
     Returns the whole-dollar total and the count of items that were actually worth
     something. ]]
function TC.sumSellValues(items)
    local sum, n = 0, 0
    for _, item in ipairs(items) do
        local v = TC.getSellValue(item)
        if v then sum = sum + v; n = n + 1 end
    end
    return math.max(0, math.floor(sum + 0.5)), n
end

-- ---------------------------------------------------------------------------
-- Protecting what a sale must never destroy
-- ---------------------------------------------------------------------------

--[[ Would selling this item pay for it?

     A nil from rawValue means the catalogue will not pay: currency, an unlisted item,
     something too broken to accept. Selling the BAG such a thing sits in used to
     destroy it anyway, because removing the container removes everything inside it.
     Money was the worst case -- a backpack with $500 in it paid nothing for the notes
     and deleted them.
]]
local function isPaidFor(item)
    return (rawValue(item)) ~= nil
end

--[[ Pull everything a sale must not destroy out of a container and hand it back.

     Walks the whole tree under `item` and moves anything that will not be paid for --
     currency, favourites, the catalogue itself, unlisted or refused items -- into the
     player's inventory before the container is removed. Returns the list of what was
     rescued so the UI can say so.

     Favourites are rescued even though they would be paid for: a favourite is the
     player's own explicit "do not touch this", and honouring it only at the top level
     while quietly selling it out of a bag would be worse than not honouring it at all.
]]
function TC.rescueProtected(item, player, out, guard)
    out = out or {}
    guard = (guard or 0) + 1
    if guard > 16 then return out end          -- pathological nesting or a cycle

    local inv = TC.contentsOf(item)
    if not inv then return out end

    local playerInv = player:getInventory()
    local contents = inv:getItems()

    -- Collected first, moved second: mutating a container while iterating its own
    -- item list is how you skip half the contents.
    local doomed = {}
    for i = 0, contents:size() - 1 do
        table.insert(doomed, contents:get(i))
    end

    for _, sub in ipairs(doomed) do
        TC.rescueProtected(sub, player, out, guard)

        local favourite = false
        local okFav, fav = pcall(function() return sub:isFavorite() end)
        if okFav then favourite = fav end

        -- Wishlisted items are protected exactly like favourites. Strictly the
        -- wishlist is a SHOPPING list, so protecting what you already own from being
        -- sold is a stretch of its meaning -- but a player who put a star on something
        -- reads that star as "I care about this", and a sale that ignores it is a
        -- nasty surprise. Two ways to mark something, one behaviour.
        local wished = TC.isWished(player, sub:getFullType())

        if favourite or wished or sub:getFullType() == TC.ITEM_FULL or not isPaidFor(sub) then
            local c = sub:getContainer()
            if c then c:Remove(sub) end
            playerInv:AddItem(sub)
            table.insert(out, sub)
        end
    end

    return out
end
