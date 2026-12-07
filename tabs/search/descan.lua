module 'aux.descan'

-- Local addition: Disenchant scan. One button searches the auction house for green and
-- blue gear under set prices (per level band and kind), lists what it found in a window
-- with every item ticked, and "Buy" buys the ticked ones. /timf descan changes the prices.
--
-- The game only accepts a purchase from a click, so Buy takes one auction per click.
-- (Old: the scan stopped on each page with ticked auctions. Now it reads everything first
-- and shows one list; Buy then buys the next ticked one, looking it up as needed.)
-- The scan stopped on each page that has ticked auctions: they are on screen right then, so
-- each click buys one at once with no second search. Once it has stopped on a page it
-- only moves on by itself when everything found there was bought; otherwise (unticked,
-- or gone/bought by someone else) it waits, and only Next carries on (from the same page, since buying
-- moves later auctions up onto it). Auctions passed over with Next are looked up one by
-- one after the scan, as before.

local aux = require 'aux'
local gui = require 'aux.gui'
local money = require 'aux.util.money'
local scan = require 'aux.core.scan'
local scan_util = require 'aux.util.scan'

-- levels are required levels, as in the auction house's own level search
local GROUPS = {
	{key = 'armor51',  label = '51-55 green armour',  quality = 2, min = 51, max = 55, kind = 'armor',  price = 20100},
	{key = 'armor56',  label = '56-59 green armour',  quality = 2, min = 56, max = 59, kind = 'armor',  price = 32000},
	{key = 'blue51',   label = '51-59 blues',         quality = 3, min = 51, max = 59, kind = 'any',    price = 22500},
	{key = 'weapon51', label = '51-55 green weapons', quality = 2, min = 51, max = 55, kind = 'weapon', price = 50000},
	{key = 'shield51', label = '51-55 green shields', quality = 2, min = 51, max = 55, kind = 'shield', price = 50000},
	{key = 'weapon56', label = '56-60 green weapons', quality = 2, min = 56, max = 60, kind = 'weapon', price = 90000},
	{key = 'shield56', label = '56-60 green shields', quality = 2, min = 56, max = 60, kind = 'shield', price = 90000},
	{key = 'armor41',  label = '41-45 green armour',  quality = 2, min = 41, max = 45, kind = 'armor',  price = 8500},
	{key = 'weapon41', label = '41-45 green weapons', quality = 2, min = 41, max = 45, kind = 'weapon', price = 32500},
	{key = 'shield41', label = '41-45 green shields', quality = 2, min = 41, max = 45, kind = 'shield', price = 32500},
}

for i = 1, getn(GROUPS) do GROUPS[i].order = i end

-- the searches sent to the auction house: weapons and armour (shields are armour) of
-- green or better in the two level bands, so every auction is looked at once
local SEARCHES = {
	{class = 1, min_level = 41, max_level = 45, quality = 2},
	{class = 2, min_level = 41, max_level = 45, quality = 2},
	{class = 1, min_level = 51, max_level = 60, quality = 2},
	{class = 2, min_level = 51, max_level = 60, quality = 2},
}

local function prices()
	aux.account_data.de_scan = aux.account_data.de_scan or {}
	return aux.account_data.de_scan
end

local function limit(group)
	return prices()[group.key] or group.price
end

local function queries()
	local list = {}
	for i = 1, getn(SEARCHES) do
		local s = SEARCHES[i]
		tinsert(list, {blizzard_query = {min_level = s.min_level, max_level = s.max_level, class = s.class, quality = s.quality}})
	end
	return list
end

local WEAPON, ARMOR
local function group_of(a)
	if not WEAPON then WEAPON, ARMOR = GetAuctionItemClasses() end
	if not a.buyout_price or a.buyout_price <= 0 or not a.level then return end
	if a.owner and a.owner == UnitName('player') then return end
	local kind
	if a.slot == 'INVTYPE_SHIELD' then kind = 'shield'
	elseif a.class == WEAPON then kind = 'weapon'
	elseif a.class == ARMOR then kind = 'armor' end
	if not kind then return end
	for i = 1, getn(GROUPS) do
		local g = GROUPS[i]
		if a.quality == g.quality and a.level >= g.min and a.level <= g.max and (g.kind == 'any' or g.kind == kind) then
			if a.unit_buyout_price <= limit(g) then return g end
			return
		end
	end
end

------------------------------------------------------------------------------
-- state
------------------------------------------------------------------------------
local ROWS, ROW_HEIGHT = 18, 20
local found = {}      -- {record, group, checked, bought, gone}
local window, rows, status, buy_button, rescan_button
local offset = 0
local scanning        -- the search is running
local paused          -- {qi, page}: the scan is stopped on this page for buying
local pausing         -- set while the scan winds down to a pause
local rereading       -- the page is being read again because the list on screen went stale
local scan_gen = 0    -- each scan's number: callbacks from an older scan are ignored
local unticked, passed = {}, {}   -- by auction signature, kept when a page is read again
local autobuy           -- Scan & Buy is running: buy each auction under its limit as it is read
local auto_pending      -- the auction a Scan & Buy purchase was just sent for
local auto_failed       -- a Scan & Buy purchase wasn't accepted: buying by itself is off for this scan
local starting_auto
local auto_recent = {}  -- signatures just bought (the list on screen can lag a moment behind)
local auto_ok, auto_misses = 0, 0
local lost = {}   -- pages ("search:page") where something found went missing before it was bought
local target          -- the ticked auction the next Buy click buys
local target_index    -- its place on the auction house page, once found
local finding         -- looking it up
local bidding         -- a purchase is under way
local generation = 0  -- each lookup's number: answers from an older one are ignored
local bought_count = 0
local note            -- a one-off message for the status line
local status_stale    -- the status line still shows the stopped-page text
local resume          -- {qi, page}: where the running search is up to
local progress_at     -- when the running search last moved on
local trace_sent      -- when the last search was sent (timing trace)

local function wanted(f) return f.checked and not f.bought and not f.gone end
-- ticked auctions on the page the scan is stopped on
local function on_page(f) return paused and f.qi == paused.qi and f.page == paused.page end
local function buyable_here(f) return wanted(f) and not f.passed and on_page(f) end

local function ticked_total()
	local n, total = 0, 0
	for i = 1, getn(found) do
		local f = found[i]
		if wanted(f) then n = n + 1 total = total + f.record.buyout_price end
	end
	return n, total
end

local update   -- below

local status_adapter = {
	update_status = function() end,
	set_text = function() end,
}

local function locate()
	generation = generation + 1
	local my = generation
	target, target_index, finding = nil, nil, nil
	for i = 1, getn(found) do
		if wanted(found[i]) then target = found[i] break end
	end
	if not target then update() return end
	finding = true
	update()
	local t = target
	scan_util.find(t.record, status_adapter,
		function()   -- stopped
			if my ~= generation then return end
			finding = nil
			update()
		end,
		function()   -- not listed any more
			if my ~= generation then return end
			t.gone = true
			return locate()
		end,
		function(index)
			if my ~= generation then return end
			finding = nil
			target_index = index
			update()
		end)
end

------------------------------------------------------------------------------
-- the window
------------------------------------------------------------------------------
update = function()
	if not window then return end
	local n = getn(found)
	offset = max(0, min(offset, n - ROWS))
	for i = 1, ROWS do
		local row = rows[i]
		local f = found[i + offset]
		if f then
			local r = f.record
			row.item = f
			row.check:SetChecked(wanted(f))
			if f.bought or f.gone then row.check:Disable() else row.check:Enable() end
			row.icon:SetTexture(r.texture)
			local color = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[r.quality]
			local tag = f.bought and ' |cff40ff40(bought)|r' or f.gone and ' |cff888888(gone)|r'
				or f.missing and on_page(f) and ' |cffff8040(not on this page)|r'
				or f == target and (target_index and ' |cffffd100<- next|r' or ' |cff888888(finding...)|r') or ''
			row.name:SetText((color and color.hex or '') .. r.name .. FONT_COLOR_CODE_CLOSE .. tag)
			row.level:SetText(r.level)
			row.price:SetText(money.to_string(r.buyout_price, nil, true))
			row.group:SetText(f.group.label)
			row:Show()
		else
			row.item = nil
			row:Hide()
		end
	end
	local c, total = ticked_total()
	if scanning and not paused then
		buy_button:Disable()
		buy_button:SetText('Buy')
	elseif target and target_index and not bidding then
		buy_button:Enable()
		buy_button:SetText(format('Buy (%d)', c))
	else
		buy_button:Disable()
		buy_button:SetText(finding and 'Finding...' or bidding and 'Buying...' or 'Buy')
	end
	if paused then
		status_stale = true
		local here = 0
		for i = 1, n do if buyable_here(found[i]) then here = here + 1 end end
		if here > 0 then
			status:SetText(format('Page %d of search %d: %d to buy here.  Next carries on.', paused.page + 1, paused.qi, here))
		else
			status:SetText(format('Page %d of search %d: nothing left to buy here%s.  Press Next to carry on.', paused.page + 1, paused.qi,
				bought_count > 0 and format(' (bought %d so far)', bought_count) or ''))
		end
	elseif scanning then
		if status_stale then status:SetText(note or 'Scanning...') status_stale = nil end
	else
		local text = format('%d found, %d ticked: %s', n, c, money.to_string(total, nil, true))
		if bought_count > 0 then text = text .. format('  (bought %d)', bought_count) end
		if note then text = note .. '  ' .. text end
		status:SetText(text)
	end
	if paused then
		rescan_button:SetText('Next')
		rescan_button:Enable()
	else
		rescan_button:SetText('Rescan')
		if scanning then rescan_button:Disable() else rescan_button:Enable() end
	end
end

local function create_window()
	window = CreateFrame('Frame', 'TIMFDisenchantScan', UIParent)
	gui.set_window_style(window)
	-- local change: a little more opaque than the standard window (about 20%)
	local shade = window:CreateTexture(nil, 'BACKGROUND')
	shade:SetPoint('TOPLEFT', 3, -3)
	shade:SetPoint('BOTTOMRIGHT', -3, 3)
	shade:SetTexture(0, 0, 0, .3)
	-- above the auction house window and its neighbours
	window:SetFrameStrata('DIALOG')
	window:SetWidth(470)
	window:SetHeight(ROWS * ROW_HEIGHT + 78)
	window:SetPoint('TOPLEFT', aux.frame, 'TOPRIGHT', 6, 0)
	window:SetToplevel(true)
	window:SetMovable(true)
	window:EnableMouse(true)
	window:RegisterForDrag('LeftButton')
	window:SetScript('OnDragStart', function() this:StartMoving() end)
	window:SetScript('OnDragStop', function() this:StopMovingOrSizing() end)
	window:EnableMouseWheel(true)
	window:SetScript('OnMouseWheel', function()
		offset = offset - arg1 * 3
		update()
	end)
	window:SetScript('OnHide', function()
		restore_owner()
		if scanning or finding then scan.abort() end
		generation = generation + 1
		scan_gen = scan_gen + 1
		scanning, finding, target, target_index, paused, pausing = nil, nil, nil, nil, nil, nil
	end)
	tinsert(UISpecialFrames, 'TIMFDisenchantScan')

	local title = gui.label(window, gui.font_size.medium)
	title:SetPoint('TOPLEFT', 10, -8)
	title:SetText('Disenchant scan')

	rows = {}
	for i = 1, ROWS do
		local row = CreateFrame('Button', nil, window)
		row:SetHeight(ROW_HEIGHT)
		row:SetPoint('TOPLEFT', 8, -28 - (i - 1) * ROW_HEIGHT)
		row:SetPoint('RIGHT', window, 'RIGHT', -8, 0)
		local hl = row:CreateTexture(nil, 'HIGHLIGHT')
		hl:SetAllPoints()
		hl:SetTexture(1, 1, 1, .1)

		local check = gui.checkbox(row)
		check:SetPoint('LEFT', 2, 0)
		check:SetScript('OnClick', function()
			local f = this:GetParent().item
			if f and not f.bought and not f.gone then
				f.checked = this:GetChecked() and true or false
				unticked[f.record.search_signature] = not f.checked or nil
				return choose()
			end
			update()
		end)
		row.check = check

		local icon = row:CreateTexture(nil, 'ARTWORK')
		icon:SetWidth(ROW_HEIGHT - 2)
		icon:SetHeight(ROW_HEIGHT - 2)
		icon:SetPoint('LEFT', check, 'RIGHT', 4, 0)
		row.icon = icon

		row.name = gui.label(row, gui.font_size.small)
		row.name:SetPoint('LEFT', icon, 'RIGHT', 4, 0)
		row.name:SetWidth(175)
		row.name:SetJustifyH('LEFT')

		row.level = gui.label(row, gui.font_size.small)
		row.level:SetPoint('LEFT', row.name, 'RIGHT', 2, 0)
		row.level:SetWidth(22)
		row.level:SetJustifyH('RIGHT')

		row.price = gui.label(row, gui.font_size.small)
		row.price:SetPoint('LEFT', row.level, 'RIGHT', 4, 0)
		row.price:SetWidth(70)
		row.price:SetJustifyH('RIGHT')

		row.group = gui.label(row, gui.font_size.small)
		row.group:SetPoint('LEFT', row.price, 'RIGHT', 8, 0)
		row.group:SetPoint('RIGHT', row, 'RIGHT', -2, 0)
		row.group:SetJustifyH('LEFT')
		row.group:SetTextColor(.6, .6, .6)

		row:SetScript('OnEnter', function()
			if this.item then
				GameTooltip:SetOwner(this, 'ANCHOR_LEFT')
				GameTooltip:SetHyperlink(this.item.record.itemstring)
				GameTooltip:AddLine('Seller: ' .. (this.item.record.owner or '?'), .7, .7, .7)
				GameTooltip:Show()
			end
		end)
		row:SetScript('OnLeave', function() GameTooltip:Hide() end)
		row:SetScript('OnClick', function()
			local f = this.item
			if not f or f.bought or f.gone then return end
			if IsShiftKeyDown() and ChatFrameEditBox:IsVisible() then
				ChatFrameEditBox:Insert(f.record.link)
				return
			end
			f.checked = not f.checked
			unticked[f.record.search_signature] = not f.checked or nil
			return choose()
		end)
		rows[i] = row
	end

	status = gui.label(window, gui.font_size.small)
	status:SetPoint('BOTTOMLEFT', 10, 14)
	status:SetWidth(240)
	status:SetJustifyH('LEFT')

	local close = gui.button(window, gui.font_size.small)
	close:SetPoint('BOTTOMRIGHT', -8, 8)
	gui.set_size(close, 60, 24)
	close:SetText('Close')
	close:SetScript('OnClick', function() window:Hide() end)

	buy_button = gui.button(window, gui.font_size.small)
	buy_button:SetPoint('RIGHT', close, 'LEFT', -5, 0)
	gui.set_size(buy_button, 80, 24)
	buy_button:SetScript('OnClick', function() buy() end)

	rescan_button = gui.button(window, gui.font_size.small)
	rescan_button:SetPoint('RIGHT', buy_button, 'LEFT', -5, 0)
	gui.set_size(rescan_button, 60, 24)
	rescan_button:SetText('Rescan')
	rescan_button:SetScript('OnClick', function()
		if paused then next_page() elseif IsShiftKeyDown() then start() else start_autobuy() end
	end)

	-- Scan & Buy: the same scan, buying every auction under its limit the moment it is read
	local auto = gui.button(window, gui.font_size.small)
	auto:SetPoint('TOPRIGHT', -8, -8)
	gui.set_size(auto, 90, 22)
	auto:SetText('Scan & Buy')
	auto:SetScript('OnClick', function() start_autobuy() end)

	local set_prices = gui.button(window, gui.font_size.small)
	set_prices:SetPoint('RIGHT', auto, 'LEFT', -5, 0)
	gui.set_size(set_prices, 60, 22)
	set_prices:SetText('Prices')
	set_prices:SetScript('OnClick', function() show_prices() end)
end

------------------------------------------------------------------------------
-- scanning and buying
------------------------------------------------------------------------------
local function at_auction_house()
	return AuctionFrame and aux.frame and aux.frame:IsShown() and not aux.is_away()
end

-- where the auction is on the page now on screen (buying moves later ones up)
local function index_on_page(record)
	local n = GetNumAuctionItems('list')
	for i = 1, n do
		if scan_util.test(record, i) then return i end
	end
end

local run_scan

-- run something a little later (once)
local pending, pending_at
local timer = CreateFrame('Frame')
timer:Hide()
timer:SetScript('OnUpdate', function()
	if GetTime() >= pending_at then run_pending() end
end)
function M.run_pending()
	timer:Hide()
	local f = pending
	pending = nil
	if f then f() end
end
function M.later(delay, f)
	pending, pending_at = f, GetTime() + delay
	timer:Show()
end

-- watchdog: a search that was sent but never answered is asked again. The game allows a
-- new search only every so often (CanSendAuctionQuery); while it is allowed and nothing
-- has come back for READY seconds, the request was lost, so the scan carries on from the
-- page it was up to. Each restart is noted in aux.account_data.de_scan_log.
local READY = 2.5

-- timing trace for slow scans: every search sent, every answer, every page read, kept in
-- aux.account_data.de_scan_trace (last 80 lines)
function M.trace(text)
	local t = aux.account_data.de_scan_trace or {}
	aux.account_data.de_scan_trace = t
	tinsert(t, format('%.2f %s', GetTime(), text))
	while getn(t) > 400 do tremove(t, 1) end
end
-- Lua errors while a scan runs go into the trace too (then on to the usual handler)
local original_handler = geterrorhandler()
seterrorhandler(function(msg)
	if scanning then trace('  ERROR: ' .. tostring(msg)) end
	return original_handler(msg)
end)
local original_query = _G.QueryAuctionItems
_G.QueryAuctionItems = function(name, minl, maxl, slot, class, subclass, page, a, b, c)
	if scanning then
		trace_sent = GetTime()
		trace(format('sent class %s lvl %s-%s page %s (can send: %s)', tostring(class), tostring(minl), tostring(maxl),
			tostring(page), tostring(CanSendAuctionQuery())))
	end
	return original_query(name, minl, maxl, slot, class, subclass, page, a, b, c)
end
local stalls = 0
local last_wait_note
local ready_since
local last_list_update = 0
local watchdog = CreateFrame('Frame')
watchdog:RegisterEvent('AUCTION_ITEM_LIST_UPDATE')
watchdog:SetScript('OnEvent', function()
	last_list_update = GetTime()
	if false and scanning and trace_sent then
		local _, total = GetNumAuctionItems('list')
		trace(format('  answer +%.2fs: %d on page, %d in all', GetTime() - trace_sent, (GetNumAuctionItems('list')), total or 0))
	end
end)
local since_check = 0
watchdog:SetScript('OnUpdate', function()
	since_check = since_check + arg1
	if since_check < .25 then return end
	since_check = 0
	if not scanning or paused or pausing or bidding or not progress_at or not resume
		or not window or not window:IsShown() or not at_auction_house() then
		ready_since = nil
		return
	end
	local now = GetTime()
	-- note what it is waiting on, every 2 seconds without progress
	if now - progress_at >= 2 and now - (last_wait_note or 0) >= 2 then
		last_wait_note = now
		trace(format('  waiting %.1fs: can send %s, sent %s, answer since %s', now - progress_at,
			tostring(CanSendAuctionQuery()), trace_sent and format('%.1fs ago', now - trace_sent) or 'never',
			tostring(trace_sent and last_list_update >= trace_sent)))
	end
	-- an answer to the last search sent came back: it is being read, not lost
	if trace_sent and last_list_update >= trace_sent and trace_sent >= progress_at then ready_since = nil return end
	if not CanSendAuctionQuery() or now - progress_at < READY then ready_since = nil return end
	ready_since = ready_since or now
	if now - ready_since < READY then return end
	ready_since = nil
	local at = resume
	stalls = stalls + 1
	local log = aux.account_data.de_scan_log or {}
	aux.account_data.de_scan_log = log
	tinsert(log, format('%s search %d page %d: no answer for %.1fs (last list update %.1fs ago)', date('%m-%d %H:%M:%S'),
		at.qi, at.page + 1, now - progress_at, now - last_list_update))
	while getn(log) > 30 do tremove(log, 1) end
	progress_at = now
	if at.qi > getn(SEARCHES) then
		-- every search was read; only the finish was lost
		scan_gen = scan_gen + 1   -- the stalled search's late answers are ignored
		scanning = nil
		return locate()
	end
	rereading = nil
	run_scan(at.qi, at.page)
	status:SetText(format('Search %d: no answer, asking again... [%d]', at.qi, stalls))
end)

-- pick the next auction to buy: one on the stopped page, else carry on scanning, else
-- (scan over) look the next passed-over one up
function M.choose()
	if paused then
		generation = generation + 1
		target, target_index, finding = nil, nil, nil
		local left = 0
		for i = 1, getn(found) do
			local f = found[i]
			if buyable_here(f) then
				left = left + 1
				local index = index_on_page(f.record)
				if index then
					f.missing = nil
					target, target_index = f, index
					break
				end
			end
		end
		if target then trace(format('  next to buy found at index %d', target_index)) update() return end
		if left > 0 then
			trace(format('  %d to buy not found on the page on screen (%d listed); %s', left,
				(GetNumAuctionItems('list')), paused.fresh and 'marking missing' or 'reading the page again'))
			if not paused.fresh then
				-- the list on screen is out of date (a purchase changes it): read this page
				-- again quietly; auctions still there come back, ones others bought drop off
				-- (a moment later: the scan that just stopped must finish winding down first)
				local at = paused
				lost[at.qi .. ':' .. at.page] = true
				paused = nil
				rereading = true
				scanning = true
				note = 'Refreshing this page...'
				progress_at = GetTime()
				update()
				local my = scan_gen
				return later(.3, function()
					trace(format('  re-read due: same scan %s, rereading %s', tostring(my == scan_gen), tostring(rereading)))
					if my == scan_gen and rereading then run_scan(at.qi, at.page) end
				end)
			end
			-- just read and still not found: say so; Next carries on
			for i = 1, getn(found) do
				local f = found[i]
				if buyable_here(f) then f.missing = true end
			end
			update()
			return
		end
		-- nothing left to buy here. Every auction found on this page bought: carry on by
		-- itself. Anything else (unticked, gone, bought by someone else): wait for Next.
		local all = not lost[paused.qi .. ':' .. paused.page]
		for i = 1, getn(found) do
			local f = found[i]
			if on_page(f) and not f.bought then all = false end
		end
		if all then
			trace('  everything found here was bought: carrying on')
			local at = paused
			paused = nil
			return run_scan(at.qi, at.page)
		end
		trace('  nothing left to buy here, but not all of it was bought; waiting for Next')
		update()
		return
	end
	if scanning then update() return end
	if target and target_index and wanted(target) then update() return end
	return locate()
end

-- Next: leave the rest of this page for later and carry on scanning
function M.next_page()
	if not paused then return end
	for i = 1, getn(found) do
		local f = found[i]
		if buyable_here(f) then f.passed = true passed[f.record.search_signature] = true end
	end
	target, target_index = nil, nil
	-- carry on: read this page again (anything left on it is now passed over) and go on from there
	local at = paused
	paused = nil
	trace('  Next pressed: carrying on')
	return run_scan(at.qi, at.page)
end

run_scan = function(qi, page)
	scan_gen = scan_gen + 1
	local my = scan_gen
	-- auctions read earlier from this page (not bought) are read again below
	for i = getn(found), 1, -1 do
		local f = found[i]
		if f.qi == qi and f.page == page and not f.bought then tremove(found, i) end
	end
	local list = queries()
	for k = 1, qi - 1 do tremove(list, 1) end
	list[1].blizzard_query.first_page = page
	scanning, pausing = true, nil
	local query_no, page_no = qi - 1, 0
	local current_page
	local first_page, loaded_page, last_page = page, page, page
	-- where to carry on from if the search stalls (see the watchdog below)
	resume = {qi = qi, page = page}
	progress_at = GetTime()
	update()
	scan.start{
		type = 'list',
		queries = list,
		-- don't wait for sellers' names: when the server is slow to send them, each page
		-- would otherwise sit for 5 seconds (the scan only needs items and prices)
		ignore_owner = true,
		-- Scan & Buy: buy as it reads (TIMF's own scan buys, then reads the same slot again)
		auto_buy_validator = function(record)
			if not autobuy or auto_failed or my ~= scan_gen then return false end
			local g = group_of(record)
			if not g or unticked[record.search_signature] or GetMoney() < record.buyout_price then return false end
			local sig = record.search_signature
			if auto_recent[sig] and GetTime() - auto_recent[sig] < 3 then return false end
			auto_recent[sig] = GetTime()
			auto_pending = {record = record, group = g, qi = query_no, page = record.page, sent = GetTime()}
			trace('  buying ' .. tostring(record.name))
			return true
		end,
		on_start_query = function()
			if my ~= scan_gen then return end
			query_no = query_no + 1
			page_no = 0
			first_page = query_no == qi and page or 0
			resume = {qi = query_no, page = first_page}
			progress_at = GetTime()
		end,
		on_page_loaded = function(rel, total_pages, last)
			if my ~= scan_gen then return end
			page_no = page_no + 1
			loaded_page = first_page + (rel or 1) - 1
			last_page = last or loaded_page
			progress_at = GetTime()
			trace(format('  page %d of %d read +%.2fs', loaded_page + 1, last_page + 1, GetTime() - (trace_sent or GetTime())))
			status:SetText(format('Scanning %d / %d (page %d / %d)', query_no, getn(SEARCHES), page_no, max(total_pages, 1)))
		end,
		on_auction = function(record)
			if my ~= scan_gen then return end
			current_page = record.page
			local g = group_of(record)
			if g then
				local sig = record.search_signature
				tinsert(found, {record = record, group = g, qi = query_no, page = record.page,
					checked = not unticked[sig], passed = passed[sig]})
			end
		end,
		on_page_scanned = function()
			if my == scan_gen then
				local hits, why = 0, ''
				for i = 1, getn(found) do
					local f = found[i]
					if f.qi == query_no and f.page == current_page then
						hits = hits + 1
						if not wanted(f) or f.passed then why = why .. format(' [%s c%s p%s b%s g%s]', f.record.name or '?',
							tostring(f.checked), tostring(f.passed), tostring(f.bought), tostring(f.gone)) end
					end
				end
				trace(format('  page %d scanned (%d listed, %d wanted%s%s)', loaded_page + 1, (GetNumAuctionItems('list')), hits,
					pausing and ', already pausing' or '', why))
			end
			if my ~= scan_gen or pausing then return end
			local here = 0
			for i = 1, getn(found) do
				local f = found[i]
				if wanted(f) and not f.passed and f.qi == query_no and f.page == current_page then here = here + 1 end
			end
			if false and (here > 0 or rereading) then   -- (stopping on pages: switched off, one list at the end instead)
				-- stop on this page: its auctions are on screen and can be bought at once
				-- (a re-read of a page we had stopped on stops again even if nothing is left,
				-- so the scan never moves on by itself after it has found something)
				trace(format('  stop on page %d: %d to buy (fresh read: %s)', loaded_page + 1, here, tostring(rereading)))
				pausing = {qi = query_no, page = current_page, fresh = rereading}
				rereading = nil
				note = nil
				scan.stop()
				paused = pausing
				scan_gen = scan_gen + 1   -- the stopped scan's last callbacks are ignored
				scanning = true
				choose()
				return
			end
			rereading = nil
			if note == 'Refreshing this page...' then note = nil end
			if loaded_page < last_page then
				resume = {qi = query_no, page = loaded_page + 1}
			else
				resume = {qi = query_no + 1, page = 0}
			end
			progress_at = GetTime()
			update()
		end,
		on_complete = function()
			if my ~= scan_gen then return end
			scanning = nil
			table.sort(found, function(a, b)
				if a.group ~= b.group then return a.group.order < b.group.order end
				return a.record.unit_buyout_price < b.record.unit_buyout_price
			end)
			locate()
		end,
		on_abort = function()
			if my ~= scan_gen then return end
			scanning, paused = nil, nil
			note = 'Scan stopped.'
			update()
		end,
	}
end

-- Matching an auction found earlier against the list on screen compares a "signature"
-- that normally includes the seller's name. The scan reads pages before sellers' names
-- arrive (much faster), so the name was "?" when found and real when looked up again:
-- the same auction no longer matched, so it was "not on this page" or "gone". While
-- the disenchant scan is open, signatures leave the seller out.
local saved_ignore
function M.restore_owner()
	if saved_ignore ~= nil then aux.account_data.ignore_owner = saved_ignore; saved_ignore = nil end
end
local logout = CreateFrame('Frame')
logout:RegisterEvent('PLAYER_LOGOUT')
logout:SetScript('OnEvent', function() restore_owner() end)

function M.start()
	if scanning and not paused then return end
	if not starting_auto then autobuy = nil end
	if not at_auction_house() then aux.print('Disenchant scan: open the auction house first.') return end
	if saved_ignore == nil then saved_ignore = aux.account_data.ignore_owner or false end
	aux.account_data.ignore_owner = true
	if not window then create_window() end
	-- the Professions panel sits in the same place
	local professions = require 'aux.core.professions'
	if professions.set_professions_open then professions.set_professions_open(false) end
	window:Show()
	window:Raise()   -- to the front every time DE Scan is pressed
	for i = getn(found), 1, -1 do tremove(found, i) end
	for k in pairs(unticked) do unticked[k] = nil end
	for k in pairs(passed) do passed[k] = nil end
	for k in pairs(lost) do lost[k] = nil end
	offset, bought_count, note = 0, 0, nil
	generation = generation + 1
	target, target_index, finding, bidding, paused, rereading = nil, nil, nil, nil, nil, nil
	status:SetText('Scanning...')
	run_scan(1, 0)
end

-- one click, one auction: buy the one found, then look up the next
local confirmed
local confirm = CreateFrame('Frame')
confirm:RegisterEvent('CHAT_MSG_SYSTEM')
confirm:SetScript('OnEvent', function()
	if arg1 ~= ERR_AUCTION_BID_PLACED then return end
	confirmed = true
	-- a Scan & Buy purchase went through: list it as bought
	if auto_pending then
		local p = auto_pending
		auto_pending = nil
		auto_ok, auto_misses = auto_ok + 1, 0
		tinsert(found, {record = p.record, group = p.group, qi = p.qi, page = p.page, checked = true, bought = true})
		bought_count = bought_count + 1
		update()
	end
end)
-- a Scan & Buy purchase that got no "Bid accepted" within 5 s didn't go through
local auto_watch = CreateFrame('Frame')
auto_watch:SetScript('OnUpdate', function()
	if auto_pending and GetTime() - auto_pending.sent > 5 then
		trace('  purchase not accepted: ' .. tostring(auto_pending.record.name))
		auto_pending = nil
		auto_misses = auto_misses + 1
		-- one miss can be someone else buying it first; two in a row with none accepted
		-- means the server wants a click for every purchase
		if not auto_failed and auto_ok == 0 and auto_misses >= 2 then
			auto_failed = true
			aux.print('Scan & Buy: the server did not accept a purchase made without a click. Carrying on as a normal scan: use Buy.')
		end
	end
end)

function M.start_autobuy()
	if scanning and not paused then return end
	autobuy, auto_failed, auto_pending = true, nil, nil
	auto_ok, auto_misses = 0, 0
	for k in pairs(auto_recent) do auto_recent[k] = nil end
	starting_auto = true
	start()
	starting_auto = nil
end

function M.buy()
	if (scanning and not paused) or bidding or not target or not target_index or aux.bid_in_progress() then return end
	if not at_auction_house() then aux.print('Disenchant scan: open the auction house first.') return end
	local f, index = target, target_index
	if not scan_util.test(f.record, index) then return locate() end   -- the page changed: find it again
	if GetMoney() < f.record.buyout_price then
		note = '|cffff4040Not enough gold.|r'
		update()
		return
	end
	bidding = true
	note = nil
	update()
	-- the purchase only counts when the server says "Bid accepted"; aux also gives up
	-- waiting after 5 seconds, which used to mark a failed purchase as bought
	confirmed = nil
	aux.place_bid('list', index, f.record.buyout_price, function()
		bidding = nil
		if not confirmed then
			trace('  purchase not confirmed: ' .. tostring(f.record.name))
			note = '|cffff8040Not bought (someone else may have). Looking again...|r'
			return locate()
		end
		f.bought = true
		if paused then paused.fresh = nil end   -- the page on screen has changed
		bought_count = bought_count + 1
		choose()
	end)
	-- the purchase was not sent (it can only fail before sending when gold ran short):
	-- let the next click try again
	if not aux.bid_in_progress() and bidding and not f.bought then bidding = nil update() end
end

------------------------------------------------------------------------------
-- price table: one row per kind of item, type a new price and press Enter
------------------------------------------------------------------------------
local prices_window, price_rows

local function plain(amount) return money.to_string(amount, nil, true, nil, true) end

local function refresh_prices()
	if not price_rows then return end
	for i = 1, getn(price_rows) do
		local r = price_rows[i]
		local g = r.group
		local set = prices()[g.key]
		if not r.box.focused then r.box:SetText(plain(limit(g))) end
		r.default:SetText(set and ('default ' .. money.to_string(g.price, nil, true)) or 'default')
		r.default:SetTextColor(.6, .6, .6)
		if set then r.reset:Enable() else r.reset:Disable() end
	end
end

local function save_price(g, text)
	local amount = money.from_string(text or '')
	if not amount or amount <= 0 then
		aux.print('Disenchant scan: "' .. (text or '') .. '" is not a price. Try 81s or 2g1s.')
		return
	end
	amount = aux.round(amount)
	if amount == g.price then prices()[g.key] = nil else prices()[g.key] = amount end
end

local function create_prices_window()
	prices_window = CreateFrame('Frame', 'TIMFDisenchantPrices', UIParent)
	gui.set_window_style(prices_window)
	local shade = prices_window:CreateTexture(nil, 'BACKGROUND')
	shade:SetPoint('TOPLEFT', 3, -3)
	shade:SetPoint('BOTTOMRIGHT', -3, 3)
	shade:SetTexture(0, 0, 0, .3)
	prices_window:SetFrameStrata('DIALOG')
	prices_window:SetToplevel(true)
	prices_window:SetMovable(true)
	prices_window:EnableMouse(true)
	prices_window:RegisterForDrag('LeftButton')
	prices_window:SetScript('OnDragStart', function() this:StartMoving() end)
	prices_window:SetScript('OnDragStop', function() this:StopMovingOrSizing() end)
	prices_window:SetScript('OnShow', function() refresh_prices() end)
	tinsert(UISpecialFrames, 'TIMFDisenchantPrices')

	local ROW = 26
	prices_window:SetWidth(330)
	prices_window:SetHeight(getn(GROUPS) * ROW + 90)
	if aux.frame then
		prices_window:SetPoint('TOPLEFT', aux.frame, 'TOPRIGHT', 6, 0)
	else
		prices_window:SetPoint('CENTER', 0, 0)
	end

	local title = gui.label(prices_window, gui.font_size.medium)
	title:SetPoint('TOPLEFT', 10, -8)
	title:SetText('Disenchant scan: most to pay')

	local head1 = gui.label(prices_window, gui.font_size.small)
	head1:SetPoint('TOPLEFT', 12, -32)
	head1:SetText('Items')
	head1:SetTextColor(.6, .6, .6)
	local head2 = gui.label(prices_window, gui.font_size.small)
	head2:SetPoint('TOPLEFT', 160, -32)
	head2:SetText('Buy at or under')
	head2:SetTextColor(.6, .6, .6)

	price_rows = {}
	for i = 1, getn(GROUPS) do
		local g = GROUPS[i]
		local y = -48 - (i - 1) * ROW
		local r = {group = g}

		local name = gui.label(prices_window, gui.font_size.small)
		name:SetPoint('TOPLEFT', 12, y - 5)
		name:SetText(g.label)
		if g.quality == 3 then name:SetTextColor(.3, .55, 1) else name:SetTextColor(.2, 1, .2) end

		local box = gui.editbox(prices_window)
		box:SetPoint('TOPLEFT', 160, y)
		box:SetWidth(70)
		box:SetHeight(22)
		box:SetAlignment('RIGHT')
		box.formatter = function() return money.to_string(limit(g), nil, true) end
		box.enter = function() this:ClearFocus() end
		box.focus_loss = function()
			save_price(g, this:GetText())
			refresh_prices()
		end
		box.escape = function() refresh_prices() end
		r.box = box

		local reset = gui.button(prices_window, gui.font_size.small)
		reset:SetPoint('LEFT', box, 'RIGHT', 6, 0)
		gui.set_size(reset, 22, 22)
		reset:SetText('x')
		reset:SetScript('OnClick', function() prices()[g.key] = nil refresh_prices() end)
		reset:SetScript('OnEnter', function()
			GameTooltip:SetOwner(this, 'ANCHOR_RIGHT')
			GameTooltip:SetText('Back to the default price')
			GameTooltip:Show()
		end)
		reset:SetScript('OnLeave', function() GameTooltip:Hide() end)
		r.reset = reset

		local default = gui.label(prices_window, gui.font_size.small)
		default:SetPoint('LEFT', reset, 'RIGHT', 6, 0)
		r.default = default

		price_rows[i] = r
	end

	local hint = gui.label(prices_window, gui.font_size.small)
	hint:SetPoint('BOTTOMLEFT', 12, 40)
	hint:SetText('Type e.g. 81s or 2g1s, then Enter. Price is per item.')
	hint:SetTextColor(.6, .6, .6)

	local close = gui.button(prices_window, gui.font_size.small)
	close:SetPoint('BOTTOMRIGHT', -8, 8)
	gui.set_size(close, 60, 24)
	close:SetText('Close')
	close:SetScript('OnClick', function() prices_window:Hide() end)

	local all = gui.button(prices_window, gui.font_size.small)
	all:SetPoint('RIGHT', close, 'LEFT', -5, 0)
	gui.set_size(all, 90, 24)
	all:SetText('All defaults')
	all:SetScript('OnClick', function()
		aux.account_data.de_scan = {}
		refresh_prices()
	end)
end

function M.show_prices()
	if not prices_window then create_prices_window() end
	if prices_window:IsShown() then prices_window:Hide() else prices_window:Show() end
end

------------------------------------------------------------------------------
-- /timf descan [name price | reset | scan]
------------------------------------------------------------------------------
function M.slash(arguments)
	local key, value = arguments[2] and strlower(arguments[2]), arguments[3]
	if key == nil or key == '' or key == 'prices' then return show_prices() end
	if key == 'list' then
		aux.print('Disenchant scan prices (change one with /timf descan <name> <price>, e.g. /timf descan armor51 2g1s; /timf descan reset puts them back):')
		for i = 1, getn(GROUPS) do
			local g = GROUPS[i]
			local set = prices()[g.key]
			aux.print(format('- %s: %s  (%s)%s', aux.color.blue(g.key), money.to_string(limit(g), nil, true), g.label, set and '' or ' default'))
		end
		return
	end
	if key == 'reset' then
		aux.account_data.de_scan = {}
		aux.print('Disenchant scan prices put back to the defaults.')
		return
	end
	if key == 'scan' then return start() end
	for i = 1, getn(GROUPS) do
		local g = GROUPS[i]
		if g.key == key then
			local amount = value and money.from_string(value)
			if not amount or amount <= 0 then
				aux.print('Disenchant scan: give a price, e.g. /timf descan ' .. key .. ' 2g1s')
				return
			end
			prices()[key] = aux.round(amount)
			aux.print(format('Disenchant scan: %s now %s or less.', g.label, money.to_string(prices()[key], nil, true)))
			return
		end
	end
	aux.print('Disenchant scan: no price called "' .. key .. '". /timf descan lists them.')
end
