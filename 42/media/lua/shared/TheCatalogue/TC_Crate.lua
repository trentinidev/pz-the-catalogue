--[[ The Catalogue -- the delivery crate: a hundred-capacity box that stands on the floor.

     WHY THIS IS NOT AN ITEM. A container that is itself an item is capped by the engine
     at 50 -- ItemContainer.getCapacity clamps every item container to it, read straight
     out of 42.23's jar, and no script setting gets past that. A container that belongs to
     an object in the world is capped at 100 instead. So the largest delivery tier is a
     world object: a crate set down beside the character, opened like any other crate, and
     not something anyone carries. That was the trade on offer, and it was the one chosen.

     IT IS PACKAGING, AND PACKAGING MUST NOT BE MONEY. Every crate tile the game has is a
     piece of furniture this catalogue will buy, which made a free delivery crate a thing
     to sell -- the exact loop the oversized parcels closed in 0.7. So:

       - it is collected the moment it is empty. The game will not let anyone pick up a
         container with something in it, and the instant the last item leaves, the crate
         goes, so there is never a moment it can be lifted and sold;
       - selling it where it stands is refused (TC_FurnitureMenu reads the mark below).

     DERIVED FROM THE OBJECT, REMEMBERED IN GLOBAL MOD DATA. The mark lives on the crate's
     own modData, which saves with the object. A short list of where crates stand lives in
     the world's global mod data, so the collector has a handful of squares to look at
     rather than the whole map, and only ever looks at squares that are loaded.
]]

TheCatalogue = TheCatalogue or {}
local TC = TheCatalogue

--[[ The tile: the game's own wooden crate. A plain crate is what a hardware wholesaler
     would ship a pallet load in, it already carries a container, and it is solid, which
     is why it is set down NEXT to the character rather than on their square. ]]
TC.CRATE_SPRITE = "carpentry_01_16"

-- The world-container ceiling. More than this and the engine clamps it anyway.
TC.CRATE_CAP = 100

--[[ The container's type, which is also how the loot window names it: it reads
     IGUI_ContainerTitle_<type>, so a type of our own is what makes the crate say
     "Parcel - 100" instead of "Crate". The key is defined in IG_UI.json. ]]
TC.CRATE_TYPE = "TheCatalogueCrate"
TC.CRATE_TITLE_KEY = "IGUI_ContainerTitle_TheCatalogueCrate"

local MARK    = "TC_deliveryCrate"
local REG_KEY = "TheCatalogue_Crates"

local function registry()
    return ModData.getOrCreate(REG_KEY)
end

local function key(sq)
    return sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ()
end

function TC.isDeliveryCrate(obj)
    return obj ~= nil and obj:hasModData() and obj:getModData()[MARK] == true
end

--[[ A square next to the character a solid crate can stand on.

     Free (nothing solid on it, nobody standing there), on the same floor, and not on the
     far side of a wall or a closed door from where the character stands -- a delivery
     set down in the next room is not a delivery. Orthogonal neighbours first, so the
     crate lands in front of the player more often than in a corner. ]]
local function freeSquareNear(player)
    local here = player:getCurrentSquare()
    local cell = getCell()
    if not here or not cell then return nil end

    local x, y, z = here:getX(), here:getY(), here:getZ()
    local reg = registry()
    local around = { {1,0}, {0,1}, {-1,0}, {0,-1}, {1,1}, {-1,1}, {1,-1}, {-1,-1} }

    for _, d in ipairs(around) do
        local sq = cell:getGridSquare(x + d[1], y + d[2], z)
        if sq and sq:isFree(false) and not here:isBlockedTo(sq) and not reg[key(sq)] then
            return sq
        end
    end
    return nil
end

--[[ Stand a crate beside the player and hand back its container, or nil.

     The construction is vanilla's own, from ISMoveableSpriteProps placing a solid
     moveable: an IsoThumpable on the tile, containers made from the sprite's properties,
     added as a special object, OnObjectAdded fired for anything that listens. It is NOT
     made thumpable: a delivery that a passing zombie can smash open and scatter is worse
     than one that waits.

     nil when there is nowhere to put it, and the packer then falls back to item parcels,
     which the engine caps at 50 but which can always be set down. ]]
function TC.placeDeliveryCrate(player)
    if not player then return nil end
    local sq = freeSquareNear(player)
    if not sq then return nil end

    local obj = IsoThumpable.new(getCell(), sq, TC.CRATE_SPRITE, false, {})
    if not obj then return nil end

    obj:setIsThumpable(false)
    obj:setBlockAllTheSquare(true)
    obj:setCanPassThrough(false)
    obj:setHoppable(false)

    obj:createContainersFromSpriteProperties()
    local c = obj:getContainer()
    if not c then return nil end

    c:setType(TC.CRATE_TYPE)
    c:setCapacity(TC.CRATE_CAP)
    c:setExplored(true)
    obj:getModData()[MARK] = true

    sq:AddSpecialObject(obj)
    if isServer() then obj:transmitCompleteItemToClients() end
    triggerEvent("OnObjectAdded", obj)

    registry()[key(sq)] = true
    return c, obj
end

local function crateOn(sq)
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if TC.isDeliveryCrate(o) then return o end
    end
    return nil
end

--[[ Take away every delivery crate that has been emptied.

     Run on OnContainerUpdate, which fires as items move, so the crate goes the moment
     the last thing leaves it; and every game minute as a backstop, for an emptying the
     event did not announce. Squares that are not loaded are left alone -- their crates
     are collected the next time anyone is near them. A registered square with no crate on
     it any more (destroyed, or removed some other way) is simply forgotten. ]]
function TC.collectEmptyCrates()
    local cell = getCell()
    if not cell then return end
    local reg = registry()

    for k in pairs(reg) do
        local x, y, z = string.match(k, "^(-?%d+),(-?%d+),(-?%d+)$")
        local sq = x and cell:getGridSquare(tonumber(x), tonumber(y), tonumber(z))
        if sq then
            local o = crateOn(sq)
            if not o then
                reg[k] = nil
            else
                local c = o:getContainer()
                if not c or c:getItems():isEmpty() then
                    triggerEvent("OnObjectAboutToBeRemoved", o)
                    sq:transmitRemoveItemFromSquare(o)
                    reg[k] = nil
                end
            end
        end
    end
end

Events.OnContainerUpdate.Add(TC.collectEmptyCrates)
Events.EveryOneMinute.Add(TC.collectEmptyCrates)
