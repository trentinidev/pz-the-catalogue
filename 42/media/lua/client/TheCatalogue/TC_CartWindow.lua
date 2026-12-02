--[[ The Catalogue -- the cart.

     Buying one line at a time works, but stocking up means a dozen separate
     transactions and a dozen separate withdrawals of cash. A cart collects the lines
     first and settles once, which is both less tedious and closer to what placing an
     order from a catalogue actually was.

     The cart holds fullTypes and quantities, never item instances -- nothing exists yet
     to hold. Prices are re-read at checkout rather than remembered from when the line
     was added, so a sandbox multiplier changed mid-session cannot be locked in at the
     old rate.
]]

TheCatalogue = TheCatalogue or {}
local TC = TheCatalogue

local FONT_HGT_SMALL  = getTextManager():getFontHeight(UIFont.Small)
local FONT_HGT_MEDIUM = getTextManager():getFontHeight(UIFont.Medium)
local FONT_HGT_LARGE  = getTextManager():getFontHeight(UIFont.Large)

local PAD        = 14
local BOTTOM_PAD = PAD * 2
-- 34, not 30, so a 26px inventory icon has the same breathing room it gets in the buy
-- list. The icon size is the fixed thing here; the row follows it.
local ROW_HGT    = 34
local ICON       = TC.UI.ICON
local BUTTON_HGT = FONT_HGT_MEDIUM + 12
local HEADER_HGT = FONT_HGT_SMALL + 12

-- ---------------------------------------------------------------------------

--[[ Where the three numeric columns end, counted back from the right edge.

     These were fixed offsets -- 176, 92, 4 -- which held at one font size and no other.
     At a larger UI scale "Unit price" is wide enough to start before "Quantity" has
     finished, and the header read "QuantiUnit price" with the two words stacked on each
     other.

     Measured off the widest thing each column can hold instead: its own heading, or a
     number long enough to cover any realistic cart, whichever is bigger. Worked out on
     first use rather than at load, because the headings are translated strings and
     translations are not guaranteed to be loaded while this file is being read. ]]
local cartStops
local function columnStops()
    if cartStops then return cartStops end

    local tm = getTextManager()
    local F  = UIFont.Small

    local function width(key, sample)
        return math.max(tm:MeasureStringX(F, getText(key)),
                        tm:MeasureStringX(F, sample)) + TC.UI.CELL_PAD * 2
    end

    local totalW = width("IGUI_TC_Total",     "$999999")
    local unitW  = width("IGUI_TC_UnitPrice", "$99999")
    local qtyW   = width("IGUI_TC_Quantity",  "999")

    -- Counted back from the scrollbar, not from the border: at 4px the last digit of
    -- the total drew underneath the scroll track and no resize could rescue it.
    local edge = TC.UI.SCROLL_GUTTER

    cartStops = {
        total = edge,
        unit  = edge + totalW,
        qty   = edge + totalW + unitW,
        name  = edge + totalW + unitW + qtyW,   -- what the name column has to give up
    }
    return cartStops
end

TC_CartList = ISScrollingListBox:derive("TC_CartList")

function TC_CartList:doDrawItem(y, item, alt)
    local line = item.item
    local w = self:getWidth()

    if self.selected == item.index then
        self:drawRect(0, y, w, ROW_HGT - 1, 0.55, 0.24, 0.34, 0.45)
    end
    self:drawRect(0, y + ROW_HGT - 1, w, 1, 0.25, 1, 1, 1)

    local ty = y + (ROW_HGT - FONT_HGT_SMALL) / 2
    local unit = TC.getBuyPrice(line.fullType) or 0
    local c = columnStops()

    -- The same icon the buy list shows, at the same size, so a line here is recognisable
    -- as the row it was added from rather than as a name that has to be read.
    local icon = TC.iconFor(line.fullType)
    if icon then
        self:drawTextureScaledAspect(icon, TC.UI.CELL_PAD, y + (ROW_HGT - ICON) / 2,
                                     ICON, ICON, 1, 1, 1, 1)
    end

    -- Indented past the icon whether or not one was found, so a modded item with no
    -- texture does not shunt its own name left out of the column.
    local nameX = TC.UI.CELL_PAD + ICON + TC.UI.CELL_PAD
    self:drawText(TC.truncate(UIFont.Small, line.name, w - c.name - nameX),
                  nameX, ty, 1, 1, 1, 1, UIFont.Small)
    TC.drawRight(self, tostring(line.qty),       w - c.qty,   ty, UIFont.Small, 0.72, 0.72, 0.76)
    TC.drawRight(self, "$" .. unit,              w - c.unit,  ty, UIFont.Small, 0.62, 0.62, 0.66)
    TC.drawRight(self, "$" .. (unit * line.qty), w - c.total, ty, UIFont.Small, 0.78, 0.96, 0.78)

    return y + ROW_HGT
end

-- ---------------------------------------------------------------------------

TC_CartWindow = ISCollapsableWindow:derive("TC_CartWindow")
TC_CartWindow.instances = TC_CartWindow.instances or {}

function TC_CartWindow:new(x, y, w, h, playerNum)
    local o = ISCollapsableWindow:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.playerNum = playerNum
    o.player = getSpecificPlayer(playerNum)
    -- No back-reference to the buy window any more: the cart it shows is the
    -- player's, and this window outlives any one pane. See TC_Cart.lua.
    o.message = nil
    o.messageIsError = false
    o:setResizable(true)
    -- Never narrower than the button row, so a resize cannot clip a label.
    o.minimumWidth = math.max(560, PAD * 2 + TC.buttonRowWidth(
        { getText("IGUI_TC_RemoveSelected"), getText("IGUI_TC_ClearAll"),
          getText("IGUI_TC_Checkout"), getText("IGUI_TC_Rush") }, UIFont.Medium))
    o.minimumHeight = 420
    return o
end

function TC_CartWindow:listGeometry()
    local listY = self:titleBarHeight() + PAD + HEADER_HGT
    local listH = self.height - listY - BOTTOM_PAD - BUTTON_HGT - PAD
                  - FONT_HGT_LARGE - FONT_HGT_SMALL - PAD
    return listY, listH
end

--[[ The bottom row, worked out once and used by both creation and resize.

     Two copies of a layout expression is how the two drift apart, and this one is
     re-run on every resize. ]]
function TC_CartWindow:buttonSlots()
    return TC.buttonRow(PAD, self.width - PAD * 2,
                        { getText("IGUI_TC_RemoveSelected"),
                          getText("IGUI_TC_ClearAll"),
                          getText("IGUI_TC_Checkout"),
                          getText("IGUI_TC_Rush") },
                        UIFont.Medium)
end

function TC_CartWindow:createChildren()
    ISCollapsableWindow.createChildren(self)

    local listY, listH = self:listGeometry()

    self.list = TC_CartList:new(PAD, listY, self.width - PAD * 2, listH)
    self.list:initialise(); self.list:instantiate()
    self.list.itemheight = ROW_HGT
    self.list.drawBorder = true
    self.list.target = self
    self:addChild(self.list)

    -- Sized from their own labels rather than from the window, so "Place order" cannot
    -- run out through its border when the cart is narrow and "Rush" cannot become a
    -- banner when it is wide. See TC.buttonRow.
    local slots = self:buttonSlots()
    local by = self.height - BOTTOM_PAD - BUTTON_HGT

    local handlers = { TC_CartWindow.onRemove, TC_CartWindow.onClear,
                       TC_CartWindow.onCheckout, TC_CartWindow.onRush }
    local buttons = {}
    for i, slot in ipairs(slots) do
        local b = ISButton:new(slot.x, by, slot.w, BUTTON_HGT, slot.text, self, handlers[i])
        b:initialise(); b:instantiate()
        self:addChild(b)
        buttons[i] = b
    end

    self.removeBtn, self.clearBtn, self.checkoutBtn, self.rushBtn =
        buttons[1], buttons[2], buttons[3], buttons[4]

    self:refreshList()
end

--[[ Keyed by player, not reached through the window that opened this one.

     It used to be `self.buyWindow.cart`, which was fine while the buy window was both
     the only way in and guaranteed to outlive this one. The rail is neither: it closes
     the buy window to show the ledger, and the cart is meant to stay open across that.
     See TC_Cart.lua. ]]
function TC_CartWindow:cart()
    return TC.cart(self.playerNum)
end

function TC_CartWindow:refreshList()
    self.list:clear()
    for _, line in ipairs(self:cart()) do
        self.list:addItem(line.name, line)
    end
end

function TC_CartWindow:totals()
    local total, weight, count = 0, 0, 0
    for _, line in ipairs(self:cart()) do
        local unit = TC.getBuyPrice(line.fullType) or 0
        total  = total + unit * line.qty
        weight = weight + (line.weight or 0) * line.qty
        count  = count + line.qty
    end
    return total, weight, count
end

function TC_CartWindow:onRemove()
    local sel = self.list.items[self.list.selected]
    if not sel then return end
    local cart = self:cart()
    for i, line in ipairs(cart) do
        if line == sel.item then table.remove(cart, i); break end
    end
    self:refreshList()
    self.message = nil
end

function TC_CartWindow:onClear()
    local cart = self:cart()
    for i = #cart, 1, -1 do table.remove(cart, i) end
    self:refreshList()
    self.message = nil
end

--[[ Everything that can REFUSE the order is checked here, before the action starts,
     so the player hears about it immediately rather than after standing still. The
     charge and the delivery happen in onOrderComplete.

     A cart order takes the same interruptible time as a single purchase. It used to
     complete instantly, which made the cart the fast way to shop mid-fight and turned
     the order action into a pointless tax on buying one thing at a time. ]]
-- Same reason as TC_BuyWindow: the button arrives as the first argument, so the flag
-- cannot ride in that slot.
function TC_CartWindow:onCheckout() self:startCheckout(false) end
function TC_CartWindow:onRush()     self:startCheckout(true)  end

--[[ The cart as the stock counter wants to see it: id, name and quantity.

     Built in one place because both the pre-action check and the commit need it, and the
     only thing worse than checking the allowance twice is checking it against two
     differently-shaped baskets. ]]
function TC_CartWindow:stockLines()
    local out = {}
    for _, line in ipairs(self:cart()) do
        out[#out + 1] = { fullType = line.fullType, name = line.name, qty = line.qty }
    end
    return out
end

function TC_CartWindow:startCheckout(rush)
    local cart = self:cart()
    if #cart == 0 then
        self:setMessage(getText("IGUI_TC_CartEmpty"), true)
        return
    end

    for _, line in ipairs(cart) do
        if not TC.canDeliver(line.fullType) then
            TC.warn("cart refused: unknown item %s", tostring(line.fullType))
            self:setMessage(getText("IGUI_TC_ItemUnavailable"), true)
            return
        end
    end

    local due = select(1, self:totals())
    if rush then due = due + TC.rushSurcharge(due) end
    if TC.purseBalance(self.player, TC.onlineAccount(self.playerNum)) < due then
        self:setMessage(getText("IGUI_TC_InsufficientFunds"), true)
        return
    end

    --[[ A cart outlives the day it was filled. Checked before the allowance, because
         "they are not carrying that today" is the stronger and more actionable answer,
         and reported as a LIST -- a cart assembled yesterday can have several lines that
         went out of stock overnight, and telling the player one per checkout would be a
         cruel way to spend an evening. ]]
    local gone = TC.unavailableLines(self:stockLines())
    if #gone > 0 then
        self:setMessage(getText("IGUI_TC_CartOutOfStock",
                                table.concat(gone, ", "),
                                TC.etaShort(TC.restockHours())), true)
        return
    end

    local okStock, name, left = TC.stockCheck(self.player, self:stockLines())
    if not okStock then
        self:setMessage(getText("IGUI_TC_OutOfStock", name, left), true)
        return
    end

    local seconds = TC.opt("OrderSeconds")
    if type(seconds) ~= "number" or seconds <= 0 then
        self:onOrderComplete({ rush = rush })
        return
    end

    TC.warn("cart: queueing checkout of %s line(s) ($%s%s)", tostring(#cart), tostring(due), rush and ", rush" or "")
    self:setMessage(getText("IGUI_TC_Ordering"), false)
    ISTimedActionQueue.add(TC_OrderAction:new(self.player, self, { rush = rush }, seconds))
end

function TC_CartWindow:onOrderCancelled()
    self:setMessage(getText("IGUI_TC_OrderCancelled"), true)
end

function TC_CartWindow:onOrderComplete(payload)
    local cart = self:cart()
    if #cart == 0 then return end

    local rush = payload and payload.rush and true or false

    -- Re-priced and re-checked after the action: seconds passed, and the player may
    -- have spent money or had the cart changed underneath them.
    local total = select(1, self:totals())
    if rush then total = total + TC.rushSurcharge(total) end

    if TC.purseBalance(self.player, TC.onlineAccount(self.playerNum)) < total then
        self:setMessage(getText("IGUI_TC_InsufficientFunds"), true)
        return
    end

    -- Re-checked for the same reason the total is re-priced: the cart or the week's
    -- allowance may have moved during the action. Before the money, so a no costs nothing.
    local stockLines = self:stockLines()

    -- Re-checked after the action for the same reason the total is re-priced, and because
    -- a day can turn over inside the couple of seconds the order takes.
    local gone = TC.unavailableLines(stockLines)
    if #gone > 0 then
        self:setMessage(getText("IGUI_TC_CartOutOfStock",
                                table.concat(gone, ", "),
                                TC.etaShort(TC.restockHours())), true)
        return
    end

    local okStock, name, left = TC.stockCheck(self.player, stockLines)
    if not okStock then
        self:setMessage(getText("IGUI_TC_OutOfStock", name, left), true)
        return
    end

    if not TC.purseTake(self.player, TC.onlineAccount(self.playerNum), total) then
        self:setMessage(getText("IGUI_TC_InsufficientFunds"), true)
        return
    end

    -- Paid for, so the allowance is spent. Recorded from the basket that was CHECKED,
    -- not rebuilt from the cart below, because the rush branch clears lines as it goes.
    TC.stockTake(self.player, stockLines)

    -- A normal cart is booked for delivery; only a rush cart is handed over now.
    if not rush then
        local lines, count = {}, 0
        for _, line in ipairs(cart) do
            table.insert(lines, {
                fullType = line.fullType, name = line.name, qty = line.qty,
                weight = line.weight or 0, unit = TC.getBuyPrice(line.fullType) or 0,
            })
            count = count + line.qty
        end

        local order = TC.placeOrder(self.player, lines, total, TC.onlineAccount(self.playerNum))
        self:onClear()
        self:setMessage(getText("IGUI_TC_CartOrdered", count,
                                TC.etaPhrase(TC.hoursLeft(order))), false)
        return
    end

    local inv = self.player:getInventory()
    local lines, delivered, owed = {}, 0, 0

    for _, line in ipairs(cart) do
        local unit, got = TC.getBuyPrice(line.fullType) or 0, 0
        for _ = 1, line.qty do
            if inv:AddItem(line.fullType) then got = got + 1 end
        end
        delivered = delivered + got
        owed = owed + unit * (line.qty - got)
        if got > 0 then table.insert(lines, { name = line.name, qty = got }) end
    end

    if owed > 0 then
        TC.purseGive(self.player, TC.onlineAccount(self.playerNum), owed)
        TC.warn("cart short by $%d, refunded", owed)
    end

    if delivered > 0 then
        TC.logTransaction(self.player, "buy", lines, total - owed)
    end

    self:onClear()
    self:setMessage(getText("IGUI_TC_CheckedOut", delivered, total - owed), false)
end

function TC_CartWindow:prerender()
    ISCollapsableWindow.prerender(self)

    local listY, listH = self:listGeometry()
    local listW = self.width - PAD * 2
    local headerY = listY - HEADER_HGT

    self:drawRect(PAD, headerY, listW, HEADER_HGT, 0.75, 0.13, 0.13, 0.15)
    self:drawRectBorder(PAD, headerY, listW, HEADER_HGT, 0.5, 0.4, 0.4, 0.4)

    local hy = headerY + (HEADER_HGT - FONT_HGT_SMALL) / 2
    local F = UIFont.Small
    -- Over the name, past the icon column, matching the rows below it.
    self:drawText(getText("IGUI_TC_ColItem"), PAD + TC.UI.CELL_PAD * 2 + ICON,
                  hy, 0.72, 0.72, 0.76, 1, F)

    -- Drawn through the same right-aligning helper the rows use, so a heading sits
    -- exactly over its own numbers instead of twelve pixels to the side of them.
    local c = columnStops()
    for _, col in ipairs({ { "IGUI_TC_Quantity",  c.qty },
                           { "IGUI_TC_UnitPrice", c.unit },
                           { "IGUI_TC_Total",     c.total } }) do
        TC.drawRight(self, getText(col[1]), PAD + listW - col[2], hy, F, 0.72, 0.72, 0.76)
    end

    if #self:cart() == 0 then
        local hint = getText("IGUI_TC_CartEmpty")
        local hw = getTextManager():MeasureStringX(UIFont.Medium, hint)
        self:drawText(hint, (self.width - hw) / 2, listY + listH / 2 - FONT_HGT_MEDIUM,
                      0.6, 0.6, 0.64, 1, UIFont.Medium)
    end

    local total, weight, count = self:totals()
    local footY = listY + listH + PAD
    self:drawRect(PAD, footY - 6, listW, 1, 0.3, 1, 1, 1)

    self:drawText(getText("IGUI_TC_CartSummary", count, string.format("%.1f", weight)),
                  PAD, footY + 6, 0.62, 0.62, 0.66, 1, UIFont.Small)

    local tText = "$" .. total
    local tw = getTextManager():MeasureStringX(UIFont.Large, tText)
    local label = getText("IGUI_TC_Total")
    local lw = getTextManager():MeasureStringX(UIFont.Small, label)
    self:drawText(tText, self.width - PAD - tw, footY, 0.85, 1, 0.85, 1, UIFont.Large)
    self:drawText(label, self.width - PAD - tw - lw - PAD,
                  footY + (FONT_HGT_LARGE - FONT_HGT_SMALL) / 2, 0.68, 0.68, 0.72, 1, UIFont.Small)

    local msgText, msgErr = self:activeMessage()
    if msgText then
        local msg = TC.truncate(UIFont.Small, msgText, listW)
        local my = footY + FONT_HGT_LARGE + 6
        if msgErr then
            self:drawText(msg, PAD, my, 1, 0.3, 0.3, 1, UIFont.Small)
        else
            self:drawText(msg, PAD, my, 0.6, 1, 0.6, 1, UIFont.Small)
        end
    end
end

function TC_CartWindow:onResize()
    ISCollapsableWindow.onResize(self)
    local listY, listH = self:listGeometry()
    self.list:setWidth(self.width - PAD * 2)
    self.list:setHeight(listH)

    local by = self.height - BOTTOM_PAD - BUTTON_HGT
    local slots = self:buttonSlots()
    for i, b in ipairs({ self.removeBtn, self.clearBtn, self.checkoutBtn, self.rushBtn }) do
        b:setX(slots[i].x)
        b:setY(by)
        b:setWidth(slots[i].w)
        -- The title is re-set as well as the width: below a certain size the labels are
        -- truncated to fit, and growing the window has to give the words back.
        b:setTitle(slots[i].text)
    end
end

function TC_CartWindow:close()
    ISCollapsableWindow.close(self)
    self:removeFromUIManager()
    TC_CartWindow.instances[self.playerNum] = nil
end

--[[ Where the cart goes: beside the catalogue, not on top of it.

     The point of the cart being its own window rather than a fourth rail pane is that
     you can see it AND the list you are adding to. Opening it centred would put it
     over the list and give that up, so it docks to whichever railed window is open --
     to the right of it, or to the left when there is no room to the right.

     Falls back to centred when the cart is somehow opened with no catalogue window
     around, which is not a route that exists today but is one line to survive. ]]
local function dockPosition(w, h)
    local sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight()
    local GAP = 8

    local frame
    for _, cls in ipairs({ TC_BuyWindow, TC_SellWindow, TC_HistoryWindow }) do
        for _, win in pairs(cls and cls.instances or {}) do
            frame = win
            break
        end
        if frame then break end
    end
    if not frame then return (sw - w) / 2, (sh - h) / 2 end

    local x = frame.x + frame.width + GAP
    if x + w > sw then x = frame.x - w - GAP end
    x = math.max(0, math.min(x, sw - w))

    return x, math.max(0, math.min(frame.y, sh - h))
end

function TC.openCartWindow(playerNum)
    local existing = TC_CartWindow.instances[playerNum]
    if existing then
        existing:refreshList()
        existing:setVisible(true)
        existing:bringToTop()
        return existing
    end

    local w = math.min(680, getCore():getScreenWidth() - 80)
    local h = math.min(520, getCore():getScreenHeight() - 80)
    local x, y = dockPosition(w, h)
    local win = TC_CartWindow:new(x, y, w, h, playerNum)
    win:initialise(); win:instantiate()
    win:setTitle(TC.windowTitle(playerNum, "cart"))
    win:addToUIManager()
    TC_CartWindow.instances[playerNum] = win
    return win
end
TC.applyMessageBehaviour(TC_CartWindow)

--[[ The rail's cart entry: open it if it is shut, shut it if it is open.

     A toggle rather than an open, because the cart is the one thing on the rail that
     sits BESIDE the catalogue rather than inside it. Once it is docked there, the
     button that opened it is the only obvious way to get the space back. ]]
function TC.toggleCartWindow(playerNum)
    local existing = TC_CartWindow.instances[playerNum]
    if existing then
        existing:close()
        return nil
    end
    return TC.openCartWindow(playerNum)
end
