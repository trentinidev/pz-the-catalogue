--[[ The Catalogue -- orders, lead times and delivery.

     Until now the catalogue was a vending machine: press buy, receive goods. That
     works, and it is also the reason the mod trivialises the game once you have an
     income -- there is never a reason to plan, because everything is always available
     immediately.

     An order separates paying from receiving. You commit the money now and the goods
     turn up hours later, wherever you happen to be standing, in a parcel dropped at
     your feet. That turns "I will buy it when I need it" into "I need to work out what
     I will need", which is the kind of planning the rest of the game already rewards.

     THE ONE STATE THAT HAS TO SURVIVE A SAVE. Everything else in this mod is either
     derived (the price index) or a live reference (the sell staging). An order is a
     promise made before a save and kept after one, so it lives on the player's modData
     -- the same place the wishlist and the ledger live, and the only persistence the
     game offers Lua without a save hook.

     Time is measured with getWorldAgeHours, which counts forward from world creation
     and never runs backwards. Wall-clock time would be wrong: an order placed at dusk
     should arrive after a night's sleep, not after the player has been away from their
     desk for eight hours.
]]

TheCatalogue = TheCatalogue or {}
local TC = TheCatalogue

local ORDERS_KEY = "TheCatalogue_Orders"

--[[ The parcels a delivery can arrive in, smallest first.

     The first five are vanilla. The last three are ours, and they exist because
     vanilla's largest box holds 20 while a single generator weighs 40 -- without them
     the heaviest goods in the catalogue could not be packed at all. See
     media/scripts/thecatalogue.txt.

     THE ENGINE HAS THE LAST WORD ON SIZE, and it used to be ignored here. A container
     that is itself an item is capped by the game at 50 minus the item's own weight --
     read straight out of ItemContainer.getCapacity and InventoryContainer.setCapacity in
     42.23's jar. These tiers were declared 25, 50 and 100; the game made the last two 49,
     and this table went on believing 100. So a big order was packed with up to a hundred
     kilos into a box that holds 49 and arrived over capacity: a crate that nothing could
     be put back into once something was taken out. capOf below asks the engine what each
     type really holds, so editing a script to a number the game will not honour cannot
     reopen this.

     THE TIERS ARE 20, 50 AND 100. The 20 and the 50 are items. The 50 weighs nothing so
     that the engine's "50 minus its own weight" leaves it the whole 50. The 100 cannot be
     an item at all, so it is not in this table: it is the delivery crate, a world object
     stood beside the character, and TC.packAndDrop reaches for it first whenever a load
     is more than 50. Vanilla's Parcel_ExtraLarge is left out because it also holds 20 and
     would win the tie, and the 20 that should arrive is the one drawn for this mod.
     Parcel_10XL is still defined, for saves that already hold one, but nothing packs
     into it any more. ]]
local PARCELS = {
    { type = "Base.Parcel_ExtraSmall", cap = 1 },
    { type = "Base.Parcel_Small",      cap = 2 },
    { type = "Base.Parcel_Medium",     cap = 5 },
    { type = "Base.Parcel_Large",      cap = 10 },
    { type = "Catalogue.Parcel_XXL",   cap = 20 },
    { type = "Catalogue.Parcel_5XL",   cap = 50 },
}

--[[ What a parcel type will REALLY hold, asked of the engine once and remembered.

     One instance per type for the life of the session -- eight objects, ever -- and the
     answer is the capacity the game enforces after every clamp it applies, which is the
     only number worth packing against. Falls back to the declared figure if the type
     cannot be built, which is no worse than before. ]]
local realCap = {}

local function capOf(p)
    local c = realCap[p.type]
    if c == nil then
        c = p.cap
        local item = instanceItem(p.type)
        local inv = item and TC.contentsOf(item)
        if inv then
            local engine = inv:getCapacity()
            if type(engine) == "number" and engine > 0 and engine < c then
                TC.warn("%s holds %s, not the %s declared -- packing to the engine's figure",
                        p.type, tostring(engine), tostring(c))
                c = engine
            end
        end
        realCap[p.type] = c
    end
    return c
end

local function largestCap() return capOf(PARCELS[#PARCELS]) end

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------

function TC.orders(player)
    if not player then return {} end
    local md = player:getModData()
    if type(md[ORDERS_KEY]) ~= "table" then md[ORDERS_KEY] = {} end
    return md[ORDERS_KEY]
end

--[[ Hours since the world was created.

     Shared rather than file-local since 0.15.0: the weekly stock bucket in TC_Stock.lua
     needs the same clock, and two readings of "what time is it" that could drift apart is
     a bug waiting to be written. ]]
function TC.worldHours()
    local gt = getGameTime()
    if not gt then return 0 end
    return gt:getWorldAgeHours()
end

local worldHours = TC.worldHours

-- ---------------------------------------------------------------------------
-- Lead time
-- ---------------------------------------------------------------------------

--[[ How long an order takes, in game hours.

     The first cut had a five-hour base and a sub-linear weight term, which meant a
     single pistol round took six hours to arrive -- the same six hours as a chest of
     tools, because the base swamped everything else. The lead time carried no
     information: it was a flat tax on shopping rather than a reason to think about
     what you were shopping for.

     So the base is nearly nothing and BULK is what costs time. The weight term is
     SUPER-linear, which is the one counter-intuitive choice here and the one that
     makes the curve read correctly: doubling the size of a load more than doubles the
     job, because it stops being something a van drops off on its round and starts
     being a delivery of its own. One round is a padded envelope; a hundred rounds is a
     box; a crate of medical supplies is a morning's work.

     Value USED TO BE a weak term, on the reasoning that an expensive light thing should
     still turn up quickly. That was wrong, and the note on the exponent below says why:
     it made the dearest purchases in the game the least gated ones. Worth now compounds
     too, though more gently than bulk, so a van with one route takes its time over
     something irreplaceable whether or not it is heavy.

     The per-unit term does the same job for count, and covers items the game gives no
     weight at all, where quantity would otherwise be free.

     Roughly, at the default multiplier:

         1 pistol round            ~20 minutes
         100 pistol rounds         ~4.5 hours
         a bandage                 ~20 minutes
         a pistol                  ~19 hours
         a rifle                   ~2 days
         a generator, a gold bar   the 4-day ceiling

     Clamped at both ends: a floor so nothing is instant (that is what Rush is for and
     what the player pays a premium for), and a ceiling so a bulk order still arrives.
     Returns FRACTIONAL hours -- rounding here would collapse every quick delivery to
     the same value, and the display rounds anyway.
]]
function TC.orderEta(lines)
    local weight, value, count = 0, 0, 0
    for _, l in ipairs(lines) do
        local qty = l.qty or 1
        weight = weight + (l.weight or 0) * qty
        value  = value  + (l.unit or 0) * qty
        count  = count  + qty
    end

    --[[ WHY THE VALUE EXPONENT IS 0.75 AND NOT 0.5.

         At a square root the value term was decoration, and it left the curve saying
         something it did not mean. Lead time was almost purely a function of MASS, so a
         generator at $13,500 and 40 kg took the full four days while a gold bar at
         $194,500 and almost no weight arrived in about fifteen hours. The most expensive
         purchases in the game were the least gated ones, which is exactly backwards: a
         heavy thing is awkward to ship, but a priceless one is the thing a company with
         one van would actually take its time over.

         0.75 bites where it should and nowhere else. The curve barely moves at the bottom
         -- a $5 tin is 0.1 h either way -- and at the top it finally reaches the cap:

                             value term at ^0.5   at ^0.75
             $5 tin                  0.07 h        0.10 h
             $225 crowbar            0.45 h        1.7 h
             $4,400 pistol           2.0 h         16 h
             $12,600 M1A             3.5 h         36 h
             $194,500 gold bar       13 h          279 h -> capped at 96

         So the dearest things on the shelf are now four days out whether they are heavy
         or not, and the ordinary shopping trip is unchanged. ]]
    local hours = 0.25
                  + (weight ^ 1.3) * 1.5    -- bulk, and it compounds
                  + (value  ^ 0.75) * 0.03  -- and worth, which compounds harder
                  + (count  ^ 0.5) * 0.04   -- handling, even for weightless goods

    hours = hours * (TC.opt("DeliveryHoursMultiplier") or 1.0)

    if hours < 0.25 then hours = 0.25 end
    if hours > 96 then hours = 96 end
    return hours
end

--[[ How a wait is put into words.

     Two forms, because the two places that show one have very different room. The
     phrase goes in a sentence ("arriving in about 20 minutes"); the short form goes in
     the ledger's When column, beside timestamps and in far less space.

     Under an hour it counts in MINUTES. Saying "under 1h" for everything below the
     hour throws away the whole point of the rebalanced lead times: a twenty-minute
     delivery and a fifty-minute one are different plans, and the ledger redraws every
     frame, so a real countdown is there for free.

     Nothing here is ever exact. Minutes are rounded to the nearest five and hours to
     the nearest whole one -- a delivery is somebody else's schedule, and an approximate
     answer is both what a real one would give you and what stops the player watching a
     clock instead of playing. Below five minutes there is no useful number left to
     give, so it says so in words.
]]
local function minutesLeft(hours)
    -- To the nearest five, so the figure ticks in steps a person would actually say.
    return math.floor(hours * 60 / 5 + 0.5) * 5
end

function TC.etaPhrase(hours)
    if hours >= 1 then return getText("IGUI_TC_EtaHours", math.floor(hours + 0.5)) end

    local mins = minutesLeft(hours)
    if mins < 5 then return getText("IGUI_TC_EtaSoon") end
    return getText("IGUI_TC_EtaMinutes", mins)
end

function TC.etaShort(hours)
    if hours >= 1 then return getText("IGUI_TC_LedgerEta", math.floor(hours + 0.5)) end

    local mins = minutesLeft(hours)
    if mins < 5 then return getText("IGUI_TC_LedgerImminent") end
    return getText("IGUI_TC_LedgerMinutes", mins)
end

--[[ What paying to skip the wait costs, on top of the order. ]]
function TC.rushSurcharge(total)
    local pct = TC.opt("RushFeePercent") or 20
    return math.floor(total * pct / 100 + 0.5)
end

-- ---------------------------------------------------------------------------
-- Placing
-- ---------------------------------------------------------------------------

--[[ Record a paid order. The money has already left the player by the time this is
     called -- an order in the list is a debt the catalogue owes, never a pending
     charge, so a save mid-flight can never lose track of who is owed what. ]]
--[[ `account` is the bank account the order was PAID FROM, or nil when it was paid in
     notes. It rides on the order because a refund can happen days later -- cancelled,
     refused at the door, or undeliverable -- and by then the session that placed it is
     long gone. Money goes back where it came from, which is the only rule a player would
     accept without being told it. ]]
function TC.placeOrder(player, lines, paid, account)
    local orders = TC.orders(player)
    local now = worldHours()

    local order = {
        id      = string.format("%d-%d", math.floor(now), #orders + 1),
        lines   = lines,
        paid    = paid,
        account = account,
        placed  = now,
        due     = now + TC.orderEta(lines),
    }

    table.insert(orders, order)
    return order
end

function TC.pendingCount(player)
    return #TC.orders(player)
end

--[[ Hours left on an order, floored at zero. ]]
function TC.hoursLeft(order)
    local left = (order.due or 0) - worldHours()
    if left < 0 then return 0 end
    return left
end

-- ---------------------------------------------------------------------------
-- Packing
-- ---------------------------------------------------------------------------

local function smallestParcelFor(weight)
    for _, p in ipairs(PARCELS) do
        if capOf(p) >= weight then return p end
    end
    return PARCELS[#PARCELS]
end

--[[ Put one unit on the ground.

     Built as an object rather than handed over as a fullType string, because furniture
     is not a script item: "Moveables.<sprite>" is an address the engine understands
     only through its own factory, and TC.createItem is where this mod does the same
     thing on purpose -- including picking the anchor tile of a multi-tile piece, which
     is the difference between delivering a bed and delivering half of one. ]]
local function dropOne(square, fullType)
    local item = TC.createItem(fullType)
    if item then
        square:AddWorldInventoryItem(item, 0, 0, 0)
    else
        -- Last resort: let the engine try the string. A delivery that arrives as the
        -- wrong thing is still better than one that silently arrives as nothing.
        square:AddWorldInventoryItem(fullType, 0, 0, 0)
    end
end

--[[ Pack a delivery into as few parcels as it needs and drop them at the player's feet.

     Greedy, and deliberately so: the goods are already paid for, so there is nothing to
     win by packing optimally and a lot to lose by getting clever and dropping an item.
     Each parcel is sized to whatever is still waiting, then filled until the next item
     would not fit.

     An item heavier than the largest crate cannot be boxed at all and is set down
     beside the parcels. That used to be a branch kept for a modded item that might one
     day be heavy enough; furniture walks straight into it, because a wardrobe weighs
     more than the biggest crate holds and arrives standing beside the boxes.
]]
function TC.packAndDrop(player, lines)
    local square = player:getSquare()
    if not square then return 0, 0 end

    -- Flatten to individual units: parcels hold items, not stacks.
    local units = {}
    for _, l in ipairs(lines) do
        for _ = 1, l.qty do
            table.insert(units, { fullType = l.fullType, weight = l.weight or 0 })
        end
    end

    -- Heaviest first, so a big awkward item picks the crate size instead of being left
    -- over at the end with nowhere to go.
    table.sort(units, function(a, b) return a.weight > b.weight end)

    local parcelCount, looseCount = 0, 0
    local i = 1

    --[[ The delivery crate, for anything an item parcel cannot hold.

         Item parcels stop at 50 -- the engine's ceiling -- so a load bigger than that, or a
         single piece heavier than 50, goes into a crate stood on the floor beside the
         character, which holds 100 (TC_Crate.lua). Tried only while there is somewhere to
         put one: the first time no free square is found, the packer stops asking and does
         what it always did, item parcels and anything heavier set down loose. ]]
    local crateOK = true

    while i <= #units do
        local ceiling = crateOK and TC.CRATE_CAP or largestCap()
        local packedCrate = false

        -- A load that only a crate can carry, packed into one before anything else.
        if crateOK and units[i].weight <= TC.CRATE_CAP then
            local remaining = 0
            for j = i, #units do
                if units[j].weight <= TC.CRATE_CAP then remaining = remaining + units[j].weight end
            end
            if remaining > largestCap() or units[i].weight > largestCap() then
                local crate = TC.placeDeliveryCrate(player)
                if crate then
                    local used = 0
                    while i <= #units do
                        local u = units[i]
                        if u.weight > TC.CRATE_CAP or used + u.weight > TC.CRATE_CAP then break end
                        local made = TC.createItem(u.fullType)
                        if made then crate:AddItem(made) else dropOne(square, u.fullType) end
                        used = used + u.weight
                        i = i + 1
                    end
                    parcelCount = parcelCount + 1
                    packedCrate = true
                else
                    crateOK = false
                    ceiling = largestCap()
                end
            end
        end

        if packedCrate then
            -- the crate took what it could; go round again for the rest
        elseif units[i] and units[i].weight > ceiling then
            dropOne(square, units[i].fullType)
            looseCount = looseCount + 1
            i = i + 1
        elseif units[i] then
            local remaining = 0
            for j = i, #units do
                if units[j].weight <= largestCap() then remaining = remaining + units[j].weight end
            end

            local spec   = smallestParcelFor(remaining)
            local parcel = instanceItem(spec.type)
            if not parcel then
                -- Cannot make the box: set the goods down rather than lose them.
                for j = i, #units do
                    dropOne(square, units[j].fullType)
                    looseCount = looseCount + 1
                end
                break
            end

            local inv, used = parcel:getInventory(), 0
            while i <= #units do
                local u = units[i]
                if u.weight > largestCap() then break end
                if used + u.weight > capOf(spec) then break end
                local made = TC.createItem(u.fullType)
                if made then inv:AddItem(made) else dropOne(square, u.fullType) end
                used = used + u.weight
                i = i + 1
            end

            -- Stamped as packaging so the catalogue will not buy its own box back. A
            -- vanilla parcel is otherwise ordinary loot, so the mark goes on this
            -- instance rather than on the type.
            TC.markPackaging(parcel)

            square:AddWorldInventoryItem(parcel, 0, 0, 0)
            parcelCount = parcelCount + 1
        end
    end

    return parcelCount, looseCount
end

-- ---------------------------------------------------------------------------
-- Delivery
-- ---------------------------------------------------------------------------

--[[ Mark everything whose time is up as ARRIVED, and refund anything undeliverable.

     Arriving and receiving are two steps, not one. Goods used to appear at the
     player's feet the moment the clock ran out, which meant a delivery could land
     while they were fighting, swimming, or halfway up a rope, and the first they knew
     of it was a parcel left somewhere they were no longer standing. Now the van turns
     up and waits: the order is flagged, the player is told, and the goods are put down
     only when they say so.

     An arrived order STAYS in the list until it is collected, which is what makes it
     safe. The list lives on modData and survives a save, so a delivery that lands two
     minutes before someone quits is still there when they come back. Nothing is spawned
     until TC.collectOrders, and nothing is removed until it has been.

     Returns the number that arrived on this pass and the number refunded.

     Refunds are always in full. The player did not choose for a delivery to fail, and
     charging them a cancellation fee for the mod's own inability to spawn an item
     would be punishing them for our problem.
]]
--[[ Can this fullType still be turned into the thing that was paid for?

     getScriptManager():FindItem used to be the whole test, and it is not enough for
     furniture. It resolves a "Moveables.<sprite>" id for ANY sprite -- that prefix is
     special-cased by the engine, which is the only reason furniture can be bought at all
     -- so it says yes to a sprite the game no longer lets anyone pick up.

     42.23 made that real. Four ladders lost IsMoveAble, becoming fixed climbable ladders,
     and the grindstone sprite was removed outright. An order for one of them placed on
     42.22 and landing on 42.23 would have passed FindItem and arrived as a Moveable that
     cannot be placed, or as nothing -- paid for either way.

     So furniture is asked of the generated table instead, which is rebuilt from the
     game's own tile definitions and lists exactly what the installed build still lets you
     pick up. Anything else keeps the script-manager test. An order that fails is refunded
     in full by the caller, which is the behaviour this function exists to reach. ]]
function TC.canDeliver(fullType)
    if not fullType then return false end

    local sprite = TC.furnitureSprite(fullType)
    if sprite then return TC.furnitureRow(sprite) ~= nil end

    return getScriptManager():FindItem(fullType) ~= nil
end

function TC.deliverDueOrders(player)
    if not player then return 0, 0 end

    local orders = TC.orders(player)
    if #orders == 0 then return 0, 0 end

    local now = worldHours()
    local arrived, refunded = 0, 0
    local kept = {}

    for _, order in ipairs(orders) do
        if order.arrived then
            -- Already waiting to be collected. Nothing to do until the player says so.
            table.insert(kept, order)

        elseif (order.due or 0) > now then
            table.insert(kept, order)

        else
            -- Prove every line can still be made before the player is told anything,
            -- so a delivery is all or nothing rather than half a parcel and a refund.
            -- Checked here rather than at collection because a refund the player has
            -- to click a button to receive is a worse experience than one that simply
            -- appears with an explanation.
            local ok = true
            for _, l in ipairs(order.lines or {}) do
                if not TC.canDeliver(l.fullType) then
                    ok = false
                end
            end

            if ok then
                order.arrived = true
                arrived = arrived + 1
                table.insert(kept, order)
                TC.log("order %s arrived, awaiting collection", tostring(order.id))
            else
                TC.purseGive(player, order.account, order.paid or 0)
                TC.warn("order %s could not be delivered, refunded $%d",
                        tostring(order.id), order.paid or 0)
                refunded = refunded + 1
            end
        end
    end

    local md = player:getModData()
    md[ORDERS_KEY] = kept

    return arrived, refunded
end

--[[ Two ways to get your money back, and they are deliberately not worth the same.

     CANCELLING is free. The order has not been made up yet -- nothing has been picked,
     packed or driven anywhere -- so calling it off costs the company nothing and costs
     the player nothing. A hundred per cent back.

     DENYING is not. The goods are at the door; somebody assembled and carried them. Three
     quarters back, and the quarter is the difference between changing your mind and
     wasting somebody's afternoon. It is also what stops "order everything, deny what I
     no longer want" from being a free warehouse.

     Rush needs no special case: a rush purchase never becomes an order at all. It is
     handed over across the counter, so there is nothing sitting in the list to cancel and
     nothing to turn away at the door.
]]
TC.DENY_REFUND = 0.75

--[[ Call off an order that has not arrived. Full refund. Returns the amount, or nil if
     the order is already at the door -- which is Deny's job, at Deny's rate. ]]
function TC.cancelOrder(player, order)
    if not player or not order or order.arrived then return nil end

    local orders = TC.orders(player)
    local kept = {}
    local found = false
    for _, o in ipairs(orders) do
        if o == order then found = true else table.insert(kept, o) end
    end
    if not found then return nil end

    local refund = math.floor((order.paid or 0) + 0.5)
    player:getModData()[ORDERS_KEY] = kept
    -- The week's supply goes back with the money. An allowance kept after a refund would
    -- mean cancelling silently cost the player a generator they never received.
    TC.stockRestore(player, order.lines)
    TC.purseGive(player, order.account, refund)
    TC.logTransaction(player, "cancel", order.lines or {}, refund)
    TC.log("cancelled order %s, refunded $%d", tostring(order.id), refund)
    return refund
end

--[[ Turn away everything waiting at the door. Refunds TC.DENY_REFUND of what was paid.

     Everything, not one order, because the arrival window shows the whole doorstep merged
     into one list and answers it with one button. Accepting half a delivery and refusing
     the other half is a question nobody asked to be given.
]]
function TC.denyArrived(player)
    if not player then return 0, 0 end

    local orders = TC.orders(player)
    local kept, denied, refund = {}, 0, 0

    for _, o in ipairs(orders) do
        if not o.arrived then
            table.insert(kept, o)
        else
            --[[ Rounded DOWN, not to the nearest dollar.

                 To the nearest, a $2 order refunds $2 -- 75% of two is one and a half,
                 which rounds back up to the whole thing, and refusing a cheap delivery
                 costs nothing at all. Every order under $3 was free to turn away.

                 Down, the quarter is always really taken: $2 gives back $1, $5 gives back
                 $3. The company keeps the odd cent, which is exactly what a company would
                 do and exactly what makes the penalty real at every price. ]]
            local back = math.floor((o.paid or 0) * TC.DENY_REFUND)
            refund = refund + back
            denied = denied + 1

            --[[ REFUNDED PER ORDER, INSIDE THE LOOP, and it has to be.

                 This turns away everything at the door at once, and those orders need not
                 have been paid for the same way -- one bought at a kitchen table out of a
                 pocket, the next bought at a computer out of an account. A single payment
                 of the total at the end has only one account to send it to, and would put
                 the cash order's money in the bank or the bank order's money on the floor.

                 Each order carries the account it was paid from precisely so that its own
                 refund can find its way home. ]]
            TC.purseGive(player, o.account, back)

            --[[ And the week's supply, in full, even though only three quarters of the
                 money comes back. The quarter is a restocking fee on goods that were
                 assembled and carried to you; it is not a claim that the company then
                 failed to have them. Keeping the allowance as well would charge the
                 refusal twice, once in cash and once in a week of waiting. ]]
            TC.stockRestore(player, o.lines)

            TC.logTransaction(player, "deny", o.lines or {}, back)
            TC.log("denied order %s, refunded $%d of $%d",
                   tostring(o.id), back, o.paid or 0)
        end
    end

    if denied == 0 then return 0, 0 end

    player:getModData()[ORDERS_KEY] = kept
    return denied, refund
end

--[[ The orders standing at the door, in the order they arrived. ]]
function TC.arrivedOrders(player)
    local out = {}
    for _, order in ipairs(TC.orders(player)) do
        if order.arrived then table.insert(out, order) end
    end
    return out
end

function TC.arrivedCount(player)
    return #TC.arrivedOrders(player)
end

--[[ Take delivery: pack everything waiting and set it down at the player's feet.

     Returns the number of orders collected and the number of parcels put down, or
     nil when there is nowhere to put them. An order is removed only after its goods
     have actually been spawned, so a failure here loses nothing -- the delivery is
     still waiting on the next attempt.
]]
function TC.collectOrders(player)
    if not player or not player:getSquare() then return nil end

    local orders = TC.orders(player)
    local kept, collected, parcels = {}, 0, 0

    for _, order in ipairs(orders) do
        if not order.arrived then
            table.insert(kept, order)
        else
            local boxes, loose = TC.packAndDrop(player, order.lines)
            TC.logTransaction(player, "buy", order.lines, order.paid or 0)
            TC.log("collected order %s as %d parcel(s), %d loose",
                   tostring(order.id), boxes, loose)
            collected = collected + 1
            parcels = parcels + boxes + loose
        end
    end

    player:getModData()[ORDERS_KEY] = kept
    return collected, parcels
end
