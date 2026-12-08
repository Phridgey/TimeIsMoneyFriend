module 'aux.shopscan'

-- Local addition: Shopping scans (Disenchant scan and Herb scan).
--
-- The button opens a panel; nothing is searched until Start. You set a budget, a highest
-- price for each kind of item, and the order of the kinds. Start searches the auction house
-- one kind at a time, top of the list first, and buys every auction at or under its price
-- while the budget lasts. So the kinds at the top are bought first.
--
-- Disenchant scan prices are the same ones /timf descan uses (aux.account_data.de_scan).

local aux = require 'aux'
local gui = require 'aux.gui'
local money = require 'aux.util.money'
local scan = require 'aux.core.scan'

------------------------------------------------------------------------------
-- the two scans
------------------------------------------------------------------------------
local WEAPON_CLASS, ARMOR_CLASS = 1, 2   -- places in the auction house's class list
local WEAPON, ARMOR                      -- their names, as auctions report them
local SHIELD_SUB

local function shield_subclass()
	if not SHIELD_SUB then
		local subs = {GetAuctionItemSubClasses(ARMOR_CLASS)}
		for i = 1, getn(subs) do
			if subs[i] == 'Shields' then SHIELD_SUB = i end
		end
	end
	return SHIELD_SUB
end

local function kind_of(a)
	if not WEAPON then WEAPON, ARMOR = GetAuctionItemClasses() end
	if a.slot == 'INVTYPE_SHIELD' then return 'shield' end
	if a.class == WEAPON then return 'weapon' end
	if a.class == ARMOR then return 'armor' end
end

-- a gear kind: the search sent for it, and which auctions belong to it
local function gear(key, label, quality, min, max, kind, price)
	local g = {key = key, label = label, quality = quality, min = min, max = max, kind = kind, price = price}
	g.query = function()
		local q = {min_level = min, max_level = max, quality = quality}
		if kind == 'weapon' then q.class = WEAPON_CLASS
		elseif kind == 'armor' then q.class = ARMOR_CLASS
		elseif kind == 'shield' then q.class = ARMOR_CLASS q.subclass = shield_subclass() end
		return q
	end
	g.matches = function(a)
		if not a.level or a.quality ~= quality or a.level < min or a.level > max then return false end
		local k = kind_of(a)
		if not k then return false end
		return kind == 'any' or kind == k
	end
	return g
end

local function herb(name, id)
	local g = {key = strlower(gsub(name, ' ', '_')), label = name}
	g.query = function() return {name = name} end
	g.matches = function(a) return a.name == name or (id and a.item_id == id) end
	return g
end

local CONFIGS = {
	de = {
		title = 'Disenchant scan',
		frame_name = 'TIMFShopScanDE',
		price_key = 'de_scan', order_key = 'de_scan_order', budget_key = 'de_scan_budget',
		price_head = 'Most per item',
		groups = {
			gear('armor51',  '51-55 green armour',  2, 51, 55, 'armor',  20100),
			gear('armor56',  '56-59 green armour',  2, 56, 59, 'armor',  32000),
			gear('blue51',   '51-59 blues',         3, 51, 59, 'any',    22500),
			gear('weapon51', '51-55 green weapons', 2, 51, 55, 'weapon', 50000),
			gear('shield51', '51-55 green shields', 2, 51, 55, 'shield', 50000),
			gear('weapon56', '56-60 green weapons', 2, 56, 60, 'weapon', 90000),
			gear('shield56', '56-60 green shields', 2, 56, 60, 'shield', 90000),
			gear('armor41',  '41-45 green armour',  2, 41, 45, 'armor',  8500),
			gear('weapon41', '41-45 green weapons', 2, 41, 45, 'weapon', 32500),
			gear('shield41', '41-45 green shields', 2, 41, 45, 'shield', 32500),
		},
	},
	herb = {
		title = 'Herb scan',
		frame_name = 'TIMFShopScanHerb',
		price_key = 'herb_scan', order_key = 'herb_scan_order', budget_key = 'herb_scan_budget',
		price_head = 'Most per herb',
		groups = {
			herb('Dreamfoil', 13463),
			herb('Mountain Silversage', 13465),
			herb('Gromsblood', 8846),
			herb('Plaguebloom', 13466),
			herb('Firebloom', 4625),
			herb('Black Lotus', 13468),
		},
	},
}

------------------------------------------------------------------------------
-- saved settings
------------------------------------------------------------------------------
local function saved(key)
	aux.account_data[key] = aux.account_data[key] or {}
	return aux.account_data[key]
end

-- the price set for a kind; nil (herbs with no price yet) means "don't buy"
local function limit(cfg, g)
	local p = saved(cfg.price_key)[g.key]
	if p == nil then p = g.price end
	if p and p > 0 then return p end
end

-- the kinds in the order chosen (new kinds go at the bottom)
local function ordered(cfg)
	local order = saved(cfg.order_key)
	local by_key, used, list = {}, {}, {}
	for i = 1, getn(cfg.groups) do by_key[cfg.groups[i].key] = cfg.groups[i] end
	for i = 1, getn(order) do
		local g = by_key[order[i]]
		if g and not used[g.key] then tinsert(list, g) used[g.key] = true end
	end
	for i = 1, getn(cfg.groups) do
		local g = cfg.groups[i]
		if not used[g.key] then tinsert(list, g) end
	end
	return list
end

local function move(cfg, i, step)
	local list = ordered(cfg)
	local j = i + step
	if j < 1 or j > getn(list) then return end
	list[i], list[j] = list[j], list[i]
	local order = saved(cfg.order_key)
	for k = getn(order), 1, -1 do tremove(order, k) end
	for k = 1, getn(list) do tinsert(order, list[k].key) end
end

------------------------------------------------------------------------------
-- one run at a time (both panels share the auction house)
------------------------------------------------------------------------------
local run          -- the scan running now: {cfg, list, qi, page, budget, spent, ...}
local run_gen = 0
local pending      -- the purchase just sent: {record, group, sent}
-- the auction just bought, so it isn't bought again while the list on screen still shows it.
-- Identical auctions (same price, size and time left) look the same, so the slot it was in
-- and the list's state are part of it: once the list has updated, the next one is fair game.
local recent = {}
local list_gen = 0   -- counts auction list updates
local function recent_key(a) return (a.search_signature or '?') .. '@' .. tostring(a.index) end
local function is_recent(a)
	local e = recent[recent_key(a)]
	return e and e.gen == list_gen and GetTime() - e.t < 5
end
local panels = {}  -- cfg id -> panel

local function at_auction_house()
	return AuctionFrame and aux.frame and aux.frame:IsShown() and not aux.is_away()
end

local function refresh(cfg)
	local p = cfg and panels[cfg.id]
	if p then p.update() end
end

-- every decision on a matching auction, for checking (aux.account_data.shopscan_log, last 300)
local function log(text)
	local l = aux.account_data.shopscan_log or {}
	aux.account_data.shopscan_log = l
	tinsert(l, format('%s %s', date('%H:%M:%S'), text))
	while getn(l) > 300 do tremove(l, 1) end
end

local function finish(text)
	if not run then return end
	log('scan ended: ' .. tostring(text))
	-- what each search read, for checking: aux.account_data.shopscan_trace
	local t = {date('%m-%d %H:%M:%S') .. ' ' .. run.cfg.id .. ': ' .. (text or '')}
	for i = 1, getn(run.list) do
		local g = run.list[i]
		local c = run.counts[g.key]
		tinsert(t, format('%s: searched %s, read %d, matched %d, lowest %s%s', g.label, tostring(run.searched[g.key] and true or false),
			c and c.read or 0, c and c.matched or 0, tostring(run.low[g.key]), c and c.other or ''))
	end
	aux.account_data.shopscan_trace = t
	for i = 1, getn(run.list) do
		local g = run.list[i]
		local w = run.why[g.key]
		if w then
			aux.print(format('%s: %d %s at or under your price not bought (e.g. %s: %s; budget left %s).', run.cfg.title,
				w.n, g.label, money.to_string(w.price, nil, true), w.text,
				money.to_string(math.max(run.budget - run.spent, 0), nil, true)))
		end
	end
	for i = 1, getn(run.list) do
		local g = run.list[i]
		local c = run.counts[g.key]
		if run.searched[g.key] and not (c and c.matched > 0) then
			aux.print(format('%s: the %s search found %d auctions, none of them %s.%s', run.cfg.title, g.label,
				c and c.read or 0, g.label, c and c.other or ''))
		end
	end
	local cfg = run.cfg
	run.done = true
	run.note = text
	run.scanning = nil
	refresh(cfg)
end

local start_from   -- below

-- a search that got no answer is sent again (the server sometimes drops one)
local watchdog = CreateFrame('Frame')
watchdog:RegisterEvent('AUCTION_ITEM_LIST_UPDATE')
watchdog:SetScript('OnEvent', function()
	list_gen = list_gen + 1
	if run and run.scanning then run.progress_at = GetTime() end
end)
local since = 0
watchdog:SetScript('OnUpdate', function()
	since = since + arg1
	if since < .5 then return end
	since = 0
	if not run or not run.scanning or pending or aux.bid_in_progress() or not at_auction_house() then return end
	local now = GetTime()
	if now - run.progress_at < 6 or not CanSendAuctionQuery() then return end
	run.retries = (run.retries or 0) + 1
	run.note = format('No answer from the auction house, asking again... [%d]', run.retries)
	start_from(run.qi, run.page)
end)

-- why an auction would not be bought, or nil if it would be
local function why_not(r, g, a)
	local cap = limit(r.cfg, g)
	if not cap then return 'line off' end
	if not a.buyout_price or a.buyout_price <= 0 then return 'no buyout' end
	if (a.unit_buyout_price or a.buyout_price) > cap then return 'over price' end
	if a.owner and a.owner == UnitName('player') then return 'yours' end
	if r.spent + a.buyout_price > r.budget then return 'budget' end
	if GetMoney() < a.buyout_price then return 'gold' end
	local sig = a.search_signature
	if is_recent(a) then return 'just bought' end
end

-- would this auction be bought? (price, budget, gold, not ours, not just bought)
local function buys(r, g, a)
	local cap = limit(r.cfg, g)
	if not cap or not a.buyout_price or a.buyout_price <= 0 then return false end
	if (a.unit_buyout_price or a.buyout_price) > cap then return false end
	if a.owner and a.owner == UnitName('player') then return false end
	if r.spent + a.buyout_price > r.budget or GetMoney() < a.buyout_price then return false end
	local sig = a.search_signature
	if is_recent(a) then return false end
	return true
end

start_from = function(qi, page)
	run_gen = run_gen + 1
	local my = run_gen
	local r = run
	local queries = {}
	for i = qi, getn(r.list) do
		local q = r.list[i].query()
		if i == qi then q.first_page = page end
		tinsert(queries, {blizzard_query = q})
	end
	if getn(queries) == 0 then return finish('Done.') end
	local query_no = qi - 1
	r.scanning = true
	r.qi, r.page = qi, page
	r.progress_at = GetTime()
	refresh(r.cfg)
	scan.start{
		type = 'list',
		queries = queries,
		ignore_owner = true,
		auto_buy_validator = function(a)
			if my ~= run_gen or r ~= run then return false end
			local g = r.list[query_no]
			if g then
				local c = r.counts[g.key] or {read = 0, matched = 0}
				r.counts[g.key] = c
				c.read = c.read + 1
				if g.matches(a) then c.matched = c.matched + 1
				elseif c.read - c.matched <= 3 then
					c.other = (c.other or '') .. format(' [%s #%s]', tostring(a.name), tostring(a.item_id))
				end
			end
			if not g or not g.matches(a) then return false end
			local reason = why_not(r, g, a)
			log(format('%s x%s %s each (cap %s) page %s idx %s: %s  [spent %d of %d, pending %s, bid busy %s]',
				tostring(a.name), tostring(a.aux_quantity), tostring(a.unit_buyout_price), tostring(limit(r.cfg, g)),
				tostring(a.page), tostring(a.index), reason or 'BUY', r.spent, r.budget, tostring(pending ~= nil),
				tostring(aux.bid_in_progress())))
			if not buys(r, g, a) then
				-- not bought: note the cheapest one still listed (per item / per herb)
				local unit = a.unit_buyout_price or a.buyout_price
				local sig = a.search_signature
				local mine = a.owner and a.owner == UnitName('player')
				local just_bought = is_recent(a)
				if unit and unit > 0 and not mine and not just_bought then
					if not r.low[g.key] or unit < r.low[g.key] then
						r.low[g.key] = unit
						r.low_qty[g.key] = a.aux_quantity or 1   -- the cheapest can be a big stack
					end
					-- cheap enough, but the budget or your gold ran short
					local cap = limit(r.cfg, g)
					if cap and unit <= cap then
						r.skipped = r.skipped + 1
						-- why it wasn't bought, said in chat when the scan ends
						local why = r.spent + a.buyout_price > r.budget and 'over what is left of the budget'
							or GetMoney() < a.buyout_price and 'more gold than you have'
							or 'not bought'
						r.why[g.key] = r.why[g.key] or {n = 0, text = why, price = a.buyout_price}
						r.why[g.key].n = r.why[g.key].n + 1
					end
				end
				return false
			end
			local cap = limit(r.cfg, g)
			if not cap or not a.buyout_price or a.buyout_price <= 0 then return false end
			if (a.unit_buyout_price or a.buyout_price) > cap then return false end
			if a.owner and a.owner == UnitName('player') then return false end
			if r.spent + a.buyout_price > r.budget then r.skipped = r.skipped + 1 return false end
			if GetMoney() < a.buyout_price then r.skipped = r.skipped + 1 return false end
			local sig = a.search_signature
			if is_recent(a) then return false end
			recent[recent_key(a)] = {gen = list_gen, t = GetTime()}
			r.spent = r.spent + a.buyout_price   -- held until the server answers
			pending = {record = a, group = g, sent = GetTime(), run = r}
			return true
		end,
		on_start_query = function()
			if my ~= run_gen then return end
			query_no = query_no + 1
			r.qi, r.page = query_no, query_no == qi and page or 0
			if r.list[query_no] then r.searched[r.list[query_no].key] = true end
			r.progress_at = GetTime()
			r.pages = nil
			refresh(r.cfg)
		end,
		on_page_loaded = function(rel, total)
			if my ~= run_gen then return end
			r.progress_at = GetTime()
			r.page_no, r.pages = rel, total
			refresh(r.cfg)
		end,
		on_page_scanned = function()
			if my ~= run_gen then return end
			r.page = (r.page or 0) + 1   -- where to carry on if the next page is lost
			r.progress_at = GetTime()
			if r.budget - r.spent <= 0 and not pending then
				scan.stop()
				run_gen = run_gen + 1   -- the stopped search's last callbacks are ignored
				finish('Budget used up.')
			end
		end,
		on_complete = function()
			if my ~= run_gen then return end
			finish('Done.')
		end,
		on_abort = function()
			if my ~= run_gen then return end
			if r.budget - r.spent <= 0 then finish('Budget used up.') else finish(r.stopping and 'Stopped.' or 'Search stopped.') end
		end,
	}
end

-- the server answers every purchase; only "Bid accepted" counts as bought
local confirm = CreateFrame('Frame')
confirm:RegisterEvent('CHAT_MSG_SYSTEM')
confirm:SetScript('OnEvent', function()
	if arg1 ~= ERR_AUCTION_BID_PLACED or not pending then
		if pending and arg1 then log('server: ' .. arg1) end
		return
	end
	log('server: bid accepted for ' .. tostring(pending.record.name))
	local p = pending
	pending = nil
	local r = p.run
	r.ok = r.ok + 1
	tinsert(r.bought, {record = p.record, group = p.group})
	refresh(r.cfg)
end)
local watch = CreateFrame('Frame')
watch:SetScript('OnUpdate', function()
	if pending and GetTime() - pending.sent > 5 then
		local r = pending.run
		log('no answer for ' .. tostring(pending.record.name) .. ' after 5s: not bought')
		r.spent = r.spent - pending.record.buyout_price   -- not bought: give the budget back
		r.missed = r.missed + 1
		pending = nil
		if r.ok == 0 and r.missed >= 2 and r == run and r.scanning then
			r.stopping = true
			scan.abort()
			aux.print('Shopping scan: the server did not accept purchases made this way. Stopped.')
		end
		refresh(r.cfg)
	end
end)

local function start(cfg, budget)
	if run and run.scanning then return end
	if not at_auction_house() then aux.print(cfg.title .. ': open the auction house first.') return end
	local list = {}
	local all = ordered(cfg)
	for i = 1, getn(all) do
		if limit(cfg, all[i]) then tinsert(list, all[i]) end
	end
	if getn(list) == 0 then aux.print(cfg.title .. ': set a price for at least one line first.') return end
	for k in pairs(recent) do recent[k] = nil end
	pending = nil
	run = {cfg = cfg, list = list, budget = budget, spent = 0, bought = {}, ok = 0, missed = 0, skipped = 0,
		low = {}, low_qty = {}, searched = {}, counts = {}, why = {}}
	for id, p in pairs(panels) do p.update() end
	start_from(1, 0)
end

local function stop()
	if run and run.scanning then
		run.stopping = true
		scan.abort()
	end
end

------------------------------------------------------------------------------
-- the panel
------------------------------------------------------------------------------
local ROW, BOUGHT_ROWS, BOUGHT_ROW = 24, 8, 18

local function plain(amount) return money.to_string(amount, nil, true, nil, true) end

local function create_panel(cfg)
	local p = {}
	local f = CreateFrame('Frame', cfg.frame_name, UIParent)
	f:Hide()   -- new frames start shown; open() shows it (otherwise the first click hid it)
	p.frame = f
	gui.set_window_style(f)
	local shade = f:CreateTexture(nil, 'BACKGROUND')
	shade:SetPoint('TOPLEFT', 3, -3)
	shade:SetPoint('BOTTOMRIGHT', -3, 3)
	shade:SetTexture(0, 0, 0, .3)
	f:SetFrameStrata('DIALOG')
	f:SetToplevel(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag('LeftButton')
	f:SetScript('OnDragStart', function() this:StartMoving() end)
	f:SetScript('OnDragStop', function() this:StopMovingOrSizing() end)
	tinsert(UISpecialFrames, cfg.frame_name)

	local n = getn(cfg.groups)
	f:SetWidth(510)   -- room for "4g 69s 98c  120%  x10" beside each price
	f:SetHeight(64 + 22 + n * ROW + 30 + BOUGHT_ROWS * BOUGHT_ROW + 44)
	f:SetPoint('TOPLEFT', aux.frame, 'TOPRIGHT', 6, 0)

	local title = gui.label(f, gui.font_size.medium)
	title:SetPoint('TOPLEFT', 10, -8)
	title:SetText(cfg.title)

	-- switch to the other scan (one button on the auction house bar opens both)
	local other = cfg.id == 'de' and 'herb' or 'de'
	local switch = gui.button(f, gui.font_size.small)
	switch:SetPoint('TOPRIGHT', -8, -6)
	gui.set_size(switch, 110, 22)
	switch:SetText(CONFIGS[other].title .. ' >')
	switch:SetScript('OnClick', function() open(other) end)
	p.switch = switch

	-- budget
	local blabel = gui.label(f, gui.font_size.small)
	blabel:SetPoint('TOPLEFT', 12, -38)
	blabel:SetText('Budget')

	local budget_box = gui.editbox(f)
	budget_box:SetPoint('LEFT', blabel, 'RIGHT', 8, 0)
	budget_box:SetWidth(90)
	budget_box:SetHeight(22)
	budget_box:SetAlignment('RIGHT')
	local function budget() return aux.account_data[cfg.budget_key] end
	budget_box.formatter = function()
		local b = budget()
		return b and money.to_string(b, nil, true) or '|cff888888gold|r'
	end
	budget_box.enter = function() this:ClearFocus() end
	budget_box.focus_loss = function()
		local text = this:GetText()
		if text and text ~= '' then
			local amount = money.from_string(text)
			if amount and amount > 0 then aux.account_data[cfg.budget_key] = aux.round(amount)
			else aux.print(cfg.title .. ': "' .. text .. '" is not an amount. Try 50 (gold) or 12g50s.') end
		end
		p.update()
	end

	local go = gui.button(f, gui.font_size.small)
	go:SetPoint('LEFT', budget_box, 'RIGHT', 8, 0)
	gui.set_size(go, 110, 24)
	go:SetScript('OnClick', function()
		if run and run.scanning then
			if run.cfg == cfg then stop() end
			return
		end
		budget_box:ClearFocus()
		local b = budget()
		if not b or b <= 0 then aux.print(cfg.title .. ': enter a budget first.') return end
		start(cfg, b)
	end)

	-- the table of kinds
	local head1 = gui.label(f, gui.font_size.small)
	head1:SetPoint('TOPLEFT', 60, -66)
	head1:SetText('Bought first at the top')
	head1:SetTextColor(.6, .6, .6)
	local head2 = gui.label(f, gui.font_size.small)
	head2:SetPoint('TOPLEFT', 230, -66)
	head2:SetText(cfg.price_head)
	head2:SetTextColor(.6, .6, .6)
	-- shown once a scan has run: the cheapest one left, and that as a share of your price
	local head3 = gui.label(f, gui.font_size.small)
	head3:SetPoint('TOPLEFT', 338, -66)
	head3:SetText('Lowest each / % / stack')
	head3:SetTextColor(.6, .6, .6)
	p.head3 = head3

	local rows = {}
	for i = 1, n do
		local y = -84 - (i - 1) * ROW
		local r = {}
		local index = i

		local up = gui.button(f, gui.font_size.small)
		up:SetPoint('TOPLEFT', 10, y)
		gui.set_size(up, 20, 20)
		up:SetText('^')
		up:SetScript('OnClick', function() move(cfg, index, -1) p.update() end)
		r.up = up

		local down = gui.button(f, gui.font_size.small)
		down:SetPoint('LEFT', up, 'RIGHT', 2, 0)
		gui.set_size(down, 20, 20)
		down:SetText('v')
		down:SetScript('OnClick', function() move(cfg, index, 1) p.update() end)
		r.down = down

		local name = gui.label(f, gui.font_size.small)
		name:SetPoint('LEFT', down, 'RIGHT', 8, 0)
		name:SetWidth(170)
		name:SetJustifyH('LEFT')
		r.name = name

		local box = gui.editbox(f)
		box:SetPoint('TOPLEFT', 230, y + 1)
		box:SetWidth(80)
		box:SetHeight(22)
		box:SetAlignment('RIGHT')
		box.formatter = function()
			local g = r.group
			local cap = g and limit(cfg, g)
			return cap and money.to_string(cap, nil, true) or '|cff888888off|r'
		end
		box.enter = function() this:ClearFocus() end
		box.focus_loss = function()
			local g = r.group
			local text = this:GetText()
			if g and text and text ~= '' then
				local amount = money.from_string(text)
				if amount and amount >= 0 then
					amount = aux.round(amount)
					if g.price and amount == g.price then saved(cfg.price_key)[g.key] = nil
					else saved(cfg.price_key)[g.key] = amount end
				else
					aux.print(cfg.title .. ': "' .. text .. '" is not a price. Try 81s or 2g1s (0 turns a line off).')
				end
			end
			p.update()
		end
		r.box = box

		local reset = gui.button(f, gui.font_size.small)
		reset:SetPoint('LEFT', box, 'RIGHT', 4, 0)
		gui.set_size(reset, 20, 20)
		reset:SetText('x')
		reset:SetScript('OnClick', function()
			if r.group then saved(cfg.price_key)[r.group.key] = nil end
			p.update()
		end)
		reset:SetScript('OnEnter', function()
			GameTooltip:SetOwner(this, 'ANCHOR_RIGHT')
			GameTooltip:SetText(cfg.groups[1].price and 'Back to the default price' or 'Turn this line off')
			GameTooltip:Show()
		end)
		reset:SetScript('OnLeave', function() GameTooltip:Hide() end)
		r.reset = reset

		local default = gui.label(f, gui.font_size.small)
		default:SetPoint('LEFT', reset, 'RIGHT', 4, 0)
		default:SetTextColor(.6, .6, .6)
		r.default = default

		rows[i] = r
	end

	-- what was bought
	local list_top = -84 - n * ROW - 8
	local bhead = gui.label(f, gui.font_size.small)
	bhead:SetPoint('TOPLEFT', 12, list_top)
	bhead:SetText('Bought this run')
	bhead:SetTextColor(.6, .6, .6)

	local offset = 0
	local brows = {}
	for i = 1, BOUGHT_ROWS do
		local b = CreateFrame('Button', nil, f)
		b:SetHeight(BOUGHT_ROW)
		b:SetPoint('TOPLEFT', 10, list_top - 16 - (i - 1) * BOUGHT_ROW)
		b:SetPoint('RIGHT', f, 'RIGHT', -10, 0)
		local hl = b:CreateTexture(nil, 'HIGHLIGHT')
		hl:SetAllPoints()
		hl:SetTexture(1, 1, 1, .1)
		b.icon = b:CreateTexture(nil, 'ARTWORK')
		b.icon:SetWidth(BOUGHT_ROW - 2)
		b.icon:SetHeight(BOUGHT_ROW - 2)
		b.icon:SetPoint('LEFT', 2, 0)
		b.name = gui.label(b, gui.font_size.small)
		b.name:SetPoint('LEFT', b.icon, 'RIGHT', 4, 0)
		b.name:SetWidth(200)
		b.name:SetJustifyH('LEFT')
		b.price = gui.label(b, gui.font_size.small)
		b.price:SetPoint('LEFT', b.name, 'RIGHT', 4, 0)
		b.price:SetWidth(80)
		b.price:SetJustifyH('RIGHT')
		b.group = gui.label(b, gui.font_size.small)
		b.group:SetPoint('LEFT', b.price, 'RIGHT', 8, 0)
		b.group:SetPoint('RIGHT', b, 'RIGHT', -2, 0)
		b.group:SetJustifyH('LEFT')
		b.group:SetTextColor(.6, .6, .6)
		b:SetScript('OnEnter', function()
			local l = this.line
			if not l then return end
			GameTooltip:SetOwner(this, 'ANCHOR_LEFT')
			GameTooltip:AddLine(format('%s: %d bought in %d auctions', l.group.label, l.units, l.auctions))
			for k, rec in ipairs(l.items) do
				if k > 15 then GameTooltip:AddLine('...', .6, .6, .6) break end
				local qty = rec.aux_quantity or rec.count or 1
				GameTooltip:AddDoubleLine((rec.name or '?') .. (qty > 1 and (' x' .. qty) or ''),
					money.to_string(rec.buyout_price, nil, true), .9, .9, .9, 1, 1, 1)
			end
			GameTooltip:Show()
		end)
		b:SetScript('OnLeave', function() GameTooltip:Hide() end)
		brows[i] = b
	end
	f:EnableMouseWheel(true)
	f:SetScript('OnMouseWheel', function()
		offset = offset - arg1 * 3
		p.update()
	end)

	local status = gui.label(f, gui.font_size.small)
	status:SetPoint('BOTTOMLEFT', 12, 14)
	status:SetWidth(330)
	status:SetJustifyH('LEFT')

	local close = gui.button(f, gui.font_size.small)
	close:SetPoint('BOTTOMRIGHT', -8, 8)
	gui.set_size(close, 60, 24)
	close:SetText('Close')
	close:SetScript('OnClick', function() f:Hide() end)

	f:SetScript('OnHide', function()
		if run and run.scanning and run.cfg == cfg then stop() end
	end)

	p.update = function()
		local mine = run and run.cfg == cfg and run
		local busy = run and run.scanning
		-- table
		local list = ordered(cfg)
		for i = 1, n do
			local r, g = rows[i], list[i]
			r.group = g
			local cap = limit(cfg, g)
			r.name:SetText(g.label)
			if not cap then r.name:SetTextColor(.5, .5, .5)
			elseif g.quality == 3 then r.name:SetTextColor(.3, .55, 1)
			elseif g.quality == 2 then r.name:SetTextColor(.2, 1, .2)
			else r.name:SetTextColor(1, 1, 1) end
			if not r.box.focused then
				r.box:SetText(cap and plain(cap) or '')
				-- the box shows its overlay when not typing in it; refresh that too, since
				-- setting the same text again does not
				r.box.overlay:SetText(r.box.formatter())
			end
			local set = saved(cfg.price_key)[g.key] ~= nil
			if mine and mine.searched[g.key] then
				-- after (or during) a scan: the cheapest one left on the auction house
				local low = mine.low[g.key]
				if low and cap then
					-- over your price by even a copper never reads as 100% (it wasn't bought)
					local pct = low <= cap and floor(low / cap * 100) or math.max(101, ceil(low / cap * 100))
					local color = low <= cap and '|cff40ff40' or pct <= 120 and '|cffffd100' or '|cffff6040'
					local qty = mine.low_qty[g.key] or 1
					r.default:SetText(money.to_string(low, nil, true) .. '  ' .. color .. pct .. '%|r'
						.. '  |cff888888x' .. qty .. '|r')
				else
					r.default:SetText(low and money.to_string(low, nil, true) or '-')
				end
			elseif g.price then
				r.default:SetText(set and ('default ' .. money.to_string(g.price, nil, true)) or 'default')
			else
				r.default:SetText('')
			end
			if set then r.reset:Enable() else r.reset:Disable() end
			if i == 1 or busy then r.up:Disable() else r.up:Enable() end
			if i == n or busy then r.down:Disable() else r.down:Enable() end
		end
		if not budget_box.focused then
			local b = budget()
			budget_box:SetText(b and plain(b) or '')
			budget_box.overlay:SetText(budget_box.formatter())
		end
		if mine then p.head3:Show() else p.head3:Hide() end
		-- no switching while a scan runs (the two panels sit in the same place)
		if busy then p.switch:Disable() else p.switch:Enable() end
		-- button
		if busy and mine then go:SetText('Stop') go:Enable()
		elseif busy then go:SetText('Other scan running') go:Disable()
		else go:SetText('Scan & Buy') go:Enable() end
		-- bought list: one line per kind (herb or gear line), with how many and the average
		local bought = mine and mine.bought or {}
		local lines, by_key = {}, {}
		for _, item in ipairs(bought) do
			local key = item.group.key
			local l = by_key[key]
			if not l then
				l = {group = item.group, record = item.record, units = 0, auctions = 0, total = 0, items = {}}
				by_key[key] = l
				tinsert(lines, l)
			end
			local qty = item.record.aux_quantity or item.record.count or 1
			l.units = l.units + qty
			l.auctions = l.auctions + 1
			l.total = l.total + item.record.buyout_price
			tinsert(l.items, item.record)
		end
		local count = getn(lines)
		offset = max(0, min(offset, count - BOUGHT_ROWS))
		for i = 1, BOUGHT_ROWS do
			local b, l = brows[i], lines[i + offset]
			if l then
				b.line = l
				b.record = l.record
				b.icon:SetTexture(l.record.texture)
				local color = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[l.record.quality]
				b.name:SetText((color and color.hex or '') .. l.group.label .. FONT_COLOR_CODE_CLOSE .. '  x' .. l.units)
				b.price:SetText(money.to_string(l.total, nil, true))
				b.group:SetText('avg ' .. money.to_string(floor(l.total / l.units + .5), nil, true) .. ' each')
				b:Show()
			else
				b.line, b.record = nil, nil
				b:Hide()
			end
		end
		-- status
		if mine then
			local left = mine.budget - mine.spent
			local text
			if mine.scanning then
				local g = mine.list[mine.qi]
				text = format('%s (%d of %d)', g and g.label or '...', mine.qi or 0, getn(mine.list))
				if mine.pages and mine.page_no then text = text .. format(', page %d/%d', mine.page_no, max(mine.pages, 1)) end
			else
				text = mine.note or 'Done.'
			end
			text = text .. format('   Spent %s of %s', money.to_string(mine.spent, nil, true), money.to_string(mine.budget, nil, true))
			if not mine.scanning and mine.skipped > 0 and left < mine.budget then
				text = text .. format(' (%d more over budget)', mine.skipped)
			end
			status:SetText(text)
		else
			status:SetText('Set a budget and prices, then Scan & Buy.')
		end
	end

	panels[cfg.id] = p
	return p
end

------------------------------------------------------------------------------
-- opening
------------------------------------------------------------------------------
for id, cfg in pairs(CONFIGS) do cfg.id = id end

function M.open_last()
	return open(aux.account_data.shopscan_last or 'de')
end

function M.open(id)
	local cfg = CONFIGS[id]
	if not cfg then return end
	aux.account_data.shopscan_last = id
	local p = panels[id] or create_panel(cfg)
	-- the Professions panel and the other scan's panel sit in the same place
	local professions = require 'aux.core.professions'
	if professions.set_professions_open then professions.set_professions_open(false) end
	for other, q in pairs(panels) do
		if other ~= id and q.frame:IsShown() and not (run and run.scanning and run.cfg.id == other) then q.frame:Hide() end
	end
	if p.frame:IsShown() then p.frame:Hide() return end
	p.frame:Show()
	p.frame:Raise()
	p.update()
end
