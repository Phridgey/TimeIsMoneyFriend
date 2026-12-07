module 'aux.tabs.stats'

-- Local addition: the Ledger tab. Daily bars of your auction house trading, recorded by the
-- AuxStats addon (AuxStatsDB.events: "time;kind;count;copper;item name").

local aux = require 'aux'
local gui = require 'aux.gui'
local money = require 'aux.util.money'

local tab = aux.tab 'Ledger'

-- kind: b bought, d deposit, r deposit returned, s sold, e expired, c cancelled, l deposit lost,
-- i gold received in a trade, o gold given in a trade, v vendor sales, w vendor spending
-- field: g gold, n item count, c number of auctions
M.SERIES = {
	{key = 'spent',      kind = 'b', field = 'g', label = 'AH Spending',     gold = true, color = {.95, .35, .35}, on = true},
	{key = 'earned',     kind = 's', field = 'g', label = 'AH Sales',        gold = true, color = {.35, .85, .4},  on = true},
	-- gold handed over in player trades (tips, payments)
	{key = 'trade_in',   kind = 'i', field = 'g', label = 'Trade Income',    gold = true, color = {.95, .85, .3},  on = true},
	{key = 'trade_out',  kind = 'o', field = 'g', label = 'Trade Payments',  gold = true, color = {.75, .45, .95}, on = true},
	-- deposits on auctions that came back unsold: the deposit cost that is actually spent
	{key = 'lost',       kind = 'l', field = 'g', label = 'Deposits Lost',   gold = true, color = {.95, .62, .2},  on = true},
	-- vendor visits: gold from selling, and gold spent there (repairs, reagents, buyback)
	{key = 'vendor_in',  kind = 'v', field = 'g', label = 'Vendor Sales',    gold = true, color = {.6, .8, .55},   on = true},
	{key = 'vendor_out', kind = 'w', field = 'g', label = 'Vendor Spending', gold = true, color = {.8, .55, .45},  on = true},
	{key = 'bought',     kind = 'b', field = 'n', label = 'Items Bought',    color = {.45, .62, 1}},
}

M.RANGES = {7, 14, 30, 90}

function M.db()
	_G.AuxStatsDB = _G.AuxStatsDB or {}
	local db = _G.AuxStatsDB
	db.events = db.events or {}
	db.show = db.show or {}
	db.selected = db.selected or {}
	return db
end

-- parsed events, oldest first: {t=, k=, n=, g=, name=, acct=}
-- Each WoW account keeps its own ledger. SyncLedger.bat (run with the game closed) copies the
-- other accounts' lines into db().imported[account] and writes this account's name into
-- db().account, so the Ledger can show several accounts.
local function parse(line, acct, out)
	local _, _, t, k, n, g, rest = strfind(line, '^(%d+);(%a);(%-?%d+);(%-?%d+);(.*)$')
	if t then
		local name = rest
		local _, _, a = strfind(rest, '^([^;]*);[^;]*$')   -- newer lines end with the character
		if a then name = a end
		tinsert(out, {t = tonumber(t), k = k, n = tonumber(n), g = tonumber(g), name = name, acct = acct})
	end
end

do
	local parsed, parsed_key = {}, nil
	local shown_list, shown_key

	function M.own_account() return db().account or '' end

	function M.all_events()
		local list = db().events
		local key = getn(list)
		for acct, lines in pairs(db().imported or {}) do key = key .. ';' .. acct .. getn(lines) end
		if parsed_key ~= key then
			parsed = {}
			local own = own_account()
			for i = 1, getn(list) do parse(list[i], own, parsed) end
			for acct, lines in pairs(db().imported or {}) do
				if acct ~= own then
					for i = 1, getn(lines) do parse(lines[i], acct, parsed) end
				end
			end
			table.sort(parsed, function(x, y) return x.t < y.t end)
			parsed_key = key
			shown_key = nil
		end
		return parsed
	end

	-- accounts left out of the Ledger and Trades tabs (db().accts_off[name] = true)
	function M.acct_on(acct)
		local off = db().accts_off
		return not (off and off[acct])
	end
	function M.set_acct(acct, on)
		db().accts_off = db().accts_off or {}
		db().accts_off[acct] = (not on) or nil
		shown_key = nil
	end

	-- this account first, then the others
	function M.accounts()
		local own = own_account()
		local list = {}
		for acct in pairs(db().imported or {}) do
			if acct ~= own then tinsert(list, acct) end
		end
		table.sort(list)
		tinsert(list, 1, own)
		return list
	end

	-- the events of the accounts ticked
	function M.events()
		local all = all_events()
		local key = parsed_key
		for acct in pairs(db().accts_off or {}) do key = key .. ';-' .. acct end
		if shown_key ~= key then
			local off = db().accts_off
			if not off or not next(off) then
				shown_list = all
			else
				shown_list = {}
				for _, e in ipairs(all) do
					if not off[e.acct] then tinsert(shown_list, e) end
				end
			end
			shown_key = key
		end
		return shown_list
	end
end

function M.day_start(t)
	local d = date('*t', t)
	d.hour, d.min, d.sec = 0, 0, 0
	return time(d)
end

-- day starts for the last n days, oldest first, today last; and day start -> position
function M.days(n)
	local list, index = {}, {}
	local noon = day_start(time()) + 12 * 3600
	for i = n - 1, 0, -1 do
		local d = day_start(noon - i * 86400)
		tinsert(list, d)
		index[d] = getn(list)
	end
	return list, index
end

function M.short_money(copper)
	if not copper or copper == 0 then return '0' end
	if copper >= 10000 then return floor(copper / 10000 + .5) .. 'g' end
	if copper >= 100 then return floor(copper / 100 + .5) .. 's' end
	return copper .. 'c'
end

-- a pool of textures and font strings on a frame, reused on every redraw
function M.canvas(parent)
	local c = {parent = parent, tex = {}, text = {}, nt = 0, nf = 0}
	function c:reset()
		for i = 1, getn(self.tex) do self.tex[i]:Hide() end
		for i = 1, getn(self.text) do self.text[i]:Hide() end
		self.nt, self.nf = 0, 0
	end
	function c:rect(x, y, w, h, r, g, b, a)
		self.nt = self.nt + 1
		local t = self.tex[self.nt]
		if not t then
			t = self.parent:CreateTexture(nil, 'ARTWORK')
			self.tex[self.nt] = t
		end
		t:SetTexture(r, g, b, a or 1)
		t:ClearAllPoints()
		t:SetPoint('BOTTOMLEFT', self.parent, 'BOTTOMLEFT', x, y)
		t:SetWidth(math.max(1, w))
		t:SetHeight(math.max(1, h))
		t:Show()
		return t
	end
	function c:label(x, y, s, justify, r, g, b)
		self.nf = self.nf + 1
		local f = self.text[self.nf]
		if not f then
			f = self.parent:CreateFontString(nil, 'OVERLAY')
			f:SetFont(gui.font, 11)
			self.text[self.nf] = f
		end
		f:SetText(s)
		f:SetTextColor(r or .7, g or .7, b or .7)
		f:ClearAllPoints()
		local point = justify == 'RIGHT' and 'BOTTOMRIGHT' or justify == 'CENTER' and 'BOTTOM' or 'BOTTOMLEFT'
		f:SetPoint(point, self.parent, 'BOTTOMLEFT', x, y)
		f:Show()
		return f
	end
	-- a line of small squares from (x0, y0) to (x1, y1)
	function c:line(x0, y0, x1, y1, size, r, g, b)
		local steps = math.max(1, math.ceil(math.max(math.abs(x1 - x0), math.abs(y1 - y0)) / 2))
		for k = 0, steps do
			local f = k / steps
			self:rect(x0 + (x1 - x0) * f - size / 2, y0 + (y1 - y0) * f - size / 2, size, size, r, g, b)
		end
	end
	return c
end

-- range buttons along the top of a tab; on_change(days)
function M.range_buttons(parent, anchor_x, get, set)
	local buttons = {}
	for i, n in ipairs(RANGES) do
		local btn = gui.checkbutton(parent, gui.font_size.small)
		gui.set_size(btn, 58, 20)
		btn:SetPoint('TOPLEFT', aux.frame.content, 'TOPLEFT', anchor_x + (i - 1) * 62, -6)
		btn:SetText(n .. ' Days')
		btn.days = n
		btn:SetScript('OnClick', function()
			set(this.days)
			for _, b in ipairs(buttons) do b:SetChecked(b.days == this.days) end
		end)
		tinsert(buttons, btn)
	end
	for _, b in ipairs(buttons) do b:SetChecked(b.days == get()) end
	return buttons
end

------------------------------------------------------------------------------

function tab.OPEN()
	frame:Show()
	chars_label()
	draw()
end

function tab.CLOSE()
	frame:Hide()
	if chars_window then chars_window:Hide() end
end

------------------------------------------------------------------------------
-- accounts to include
------------------------------------------------------------------------------
local function acct_text(acct)
	if acct == own_account() then
		return (acct == '' and 'This account' or acct) .. '  |cff888888(logged in)|r'
	end
	return acct
end

function M.chars_label()
	if not chars_button then return end
	local list = accounts()
	local on = 0
	for _, a in ipairs(list) do if acct_on(a) then on = on + 1 end end
	chars_button:SetText(on == getn(list) and 'Accounts: all' or format('Accounts: %d of %d', on, getn(list)))
end

function M.toggle_chars()
	if not chars_window then
		local w = CreateFrame('Frame', 'TIMFLedgerCharacters', UIParent)
		chars_window = w
		w:Hide()
		gui.set_window_style(w)
		w:SetFrameStrata('DIALOG')
		w:SetToplevel(true)
		w:SetMovable(true)
		w:EnableMouse(true)
		w:RegisterForDrag('LeftButton')
		w:SetScript('OnDragStart', function() this:StartMoving() end)
		w:SetScript('OnDragStop', function() this:StopMovingOrSizing() end)
		w:SetWidth(240)
		w:SetPoint('TOPLEFT', aux.frame, 'TOPRIGHT', 6, 0)
		tinsert(UISpecialFrames, 'TIMFLedgerCharacters')
		local title = gui.label(w, gui.font_size.medium)
		title:SetPoint('TOPLEFT', 10, -8)
		title:SetText('Accounts to include')
		w.note = gui.label(w, gui.font_size.small)
		w.note:SetWidth(220)
		w.note:SetJustifyH('LEFT')
		w.note:SetTextColor(.6, .6, .6)
		w.note:SetText('Other accounts are as of the last SyncLedger (run it with the game closed).')
		local close = gui.button(w, gui.font_size.small)
		close:SetPoint('BOTTOMRIGHT', -8, 8)
		gui.set_size(close, 60, 22)
		close:SetText('Close')
		close:SetScript('OnClick', function() chars_window:Hide() end)
		local all = gui.button(w, gui.font_size.small)
		all:SetPoint('RIGHT', close, 'LEFT', -5, 0)
		gui.set_size(all, 60, 22)
		all:SetText('All')
		all:SetScript('OnClick', function()
			db().accts_off = {}
			fill_chars()
			chars_label()
			draw()
		end)
		w.rows = {}
		w:SetScript('OnShow', function() fill_chars() end)
	end
	if chars_window:IsShown() then chars_window:Hide() else chars_window:Show() chars_window:Raise() end
end

function M.fill_chars()
	local w = chars_window
	local list = accounts()
	for i, acct in ipairs(list) do
		local row = w.rows[i]
		if not row then
			row = gui.checkbox(w)
			row:SetPoint('TOPLEFT', 10, -32 - (i - 1) * 22)
			row.text = gui.label(w, gui.font_size.small)
			row.text:SetPoint('LEFT', row, 'RIGHT', 6, 0)
			row:SetScript('OnClick', function()
				set_acct(this.acct, this:GetChecked() and true or false)
				chars_label()
				draw()
			end)
			w.rows[i] = row
		end
		row.acct = acct
		row:SetChecked(acct_on(acct))
		row.text:SetText(acct_text(acct))
		row.text:SetTextColor(.9, .9, .9)
		row:Show()
		row.text:Show()
	end
	for i = getn(list) + 1, getn(w.rows) do w.rows[i]:Hide() w.rows[i].text:Hide() end
	if getn(list) < 2 then
		w.note:SetText('Only this account so far. To add your other accounts: close every WoW window, then double-click SyncLedger.bat in your Octowow folder.')
	else
		w.note:SetText('Other accounts are as of the last time SyncLedger.bat was run (with the game closed).')
	end
	local rows_h = 32 + getn(list) * 22
	w.note:ClearAllPoints()
	w.note:SetPoint('TOPLEFT', 10, -rows_h - 4)
	w:SetHeight(rows_h + 4 + math.max(w.note:GetHeight() or 0, 56) + 44)
end

local function shown(s)
	local v = db().show[s.key]
	if v == nil then return s.on and true or false end
	return v
end

function aux.handle.INIT_UI()
	frame = CreateFrame('Frame', nil, aux.frame)
	frame:SetAllPoints()
	frame:Hide()

	range_buttons(frame, 4, function() return db().stats_days or 30 end,
		function(n) db().stats_days = n draw() end)

	-- characters to include: a button on the range row opens its own small window
	chars_button = gui.button(frame, gui.font_size.small)
	gui.set_size(chars_button, 130, 20)
	chars_button:SetPoint('TOPLEFT', aux.frame.content, 'TOPLEFT', 4 + getn(RANGES) * 62 + 14, -6)
	chars_button:SetScript('OnClick', function() toggle_chars() end)
	chars_label()

	-- one toggle per series: a small square filled with the colour of its bars when shown,
	-- empty when hidden; the whole line (square and label) is clickable
	checks = {}
	local function paint(b)
		local c = b.series.color
		if b.on then
			b.fill:SetTexture(c[1], c[2], c[3], 1)
			b.text:SetTextColor(.9, .9, .9)
		else
			b.fill:SetTexture(.08, .08, .08, 1)
			b.text:SetTextColor(.5, .5, .5)
		end
	end
	for i, s in ipairs(SERIES) do
		local b = CreateFrame('Button', nil, frame)
		-- two rows of four
		b:SetPoint('TOPLEFT', aux.frame.content, 'TOPLEFT', 6 + math.mod(i - 1, 4) * 186, -34 - floor((i - 1) / 4) * 22)
		b:SetWidth(180)
		b:SetHeight(16)
		local edge = b:CreateTexture(nil, 'BACKGROUND')
		edge:SetWidth(14)
		edge:SetHeight(14)
		edge:SetPoint('LEFT', 0, 0)
		edge:SetTexture(.45, .45, .45, 1)
		local fill = b:CreateTexture(nil, 'ARTWORK')
		fill:SetPoint('TOPLEFT', edge, 'TOPLEFT', 1, -1)
		fill:SetPoint('BOTTOMRIGHT', edge, 'BOTTOMRIGHT', -1, 1)
		b.fill = fill
		local text = b:CreateFontString(nil, 'OVERLAY')
		text:SetFont(gui.font, 12)
		text:SetPoint('LEFT', edge, 'RIGHT', 5, 0)
		text:SetText(s.label)
		b.text = text
		local hl = b:CreateTexture(nil, 'HIGHLIGHT')
		hl:SetAllPoints()
		hl:SetTexture(1, 1, 1, .06)
		b.series = s
		b.on = shown(s)
		paint(b)
		b:SetScript('OnClick', function()
			this.on = not this.on
			db().show[this.series.key] = this.on and true or false
			paint(this)
			draw()
		end)
		tinsert(checks, b)
	end

	graph = gui.panel(frame)
	graph:SetPoint('TOPLEFT', aux.frame.content, 'TOPLEFT', 0, -78)
	graph:SetPoint('BOTTOMRIGHT', aux.frame.content, 'BOTTOMRIGHT', 0, 0)
	canvas_ = canvas(graph)

	hover = CreateFrame('Frame', nil, graph)
	hover:SetAllPoints()
	hover:EnableMouse(true)
	hover:SetScript('OnLeave', function() GameTooltip:Hide() this.day = nil if this.mark then this.mark:Hide() end end)
	hover:SetScript('OnUpdate', function() if MouseIsOver(this) then hover_update() end end)

	totals = frame:CreateFontString(nil, 'OVERLAY')
	totals:SetFont(gui.font, 13)
	-- two lines, kept clear of the Blizzard UI and Close buttons on the right
	totals:SetPoint('TOPLEFT', aux.frame.content, 'BOTTOMLEFT', 4, -4)
	totals:SetPoint('RIGHT', aux.frame, 'RIGHT', -160, 0)
	totals:SetJustifyH('LEFT')
end

local LEFT, RIGHT, TOP, BOTTOM = 56, 44, 12, 20

-- money text that still reads as money when it is zero ('0c', not a bare '0')
local function gold_text(v)
	if not v or v == 0 then return '|cffa0a0a00c' .. FONT_COLOR_CODE_CLOSE end
	return money.to_string2(v)
end

-- sums[day][series key]
local function sums(days, index)
	local out = {}
	for i = 1, getn(days) do out[i] = {} end
	for _, e in ipairs(events()) do
		local i = index[day_start(e.t)]
		if i then
			for _, s in ipairs(SERIES) do
				if e.k == s.kind then
					local v = s.field == 'g' and e.g or s.field == 'n' and math.max(e.n, 1) or 1
					out[i][s.key] = (out[i][s.key] or 0) + v
				end
			end
		end
	end
	return out
end

function M.draw()
	if not frame or not frame:IsShown() then return end
	local c = canvas_
	c:reset()
	local w, h = graph:GetWidth() - LEFT - RIGHT, graph:GetHeight() - TOP - BOTTOM
	if w <= 0 or h <= 0 then
		-- not laid out yet: try again next frame
		frame:SetScript('OnUpdate', function() this:SetScript('OnUpdate', nil) draw() end)
		return
	end
	local n = db().stats_days or 30
	local days, index = days(n)
	local data = sums(days, index)
	view = {days = days, data = data, w = w}

	local on = {}
	local max_gold, max_count = 0, 0
	for _, s in ipairs(SERIES) do
		if shown(s) then
			tinsert(on, s)
			for i = 1, n do
				local v = data[i][s.key] or 0
				if s.gold then max_gold = math.max(max_gold, v) else max_count = math.max(max_count, v) end
			end
		end
	end

	-- grid and axis labels
	for k = 0, 4 do
		local y = BOTTOM + h * k / 4
		c:rect(LEFT, y, w, 1, 1, 1, 1, k == 0 and .25 or .07)
		if max_gold > 0 then c:label(LEFT - 4, y - 5, short_money(max_gold * k / 4), 'RIGHT') end
		if max_count > 0 then c:label(LEFT + w + 4, y - 5, floor(max_count * k / 4 + .5), 'LEFT') end
	end
	local step = math.max(1, floor(n / 7))
	for i = n, 1, -step do
		c:label(LEFT + (i - .5) * w / n, 4, date('%b %d', days[i]), 'CENTER')
	end

	-- bars
	local slot = w / n
	local k = getn(on)
	if k > 0 then
		local bw = math.max(1, (slot * .8) / k)
		for i = 1, n do
			for j, s in ipairs(on) do
				local v = data[i][s.key] or 0
				local top = s.gold and max_gold or max_count
				if v > 0 and top > 0 then
					c:rect(LEFT + (i - 1) * slot + slot * .1 + (j - 1) * bw, BOTTOM, math.max(1, bw - (bw > 3 and 1 or 0)),
						v / top * h, s.color[1], s.color[2], s.color[3], .9)
				end
			end
		end
	end
	if k == 0 then
		c:label(LEFT + w / 2, BOTTOM + h / 2, 'Click a colour above to graph it.', 'CENTER')
	elseif getn(events()) == 0 then
		c:label(LEFT + w / 2, BOTTOM + h / 2, 'Nothing recorded yet: buying, posting and collecting your auction mail fills this in.', 'CENTER')
	end

	-- totals for the range
	local t = {}
	for i = 1, n do
		for key, v in pairs(data[i]) do t[key] = (t[key] or 0) + v end
	end
	local net = (t.earned or 0) + (t.trade_in or 0) + (t.vendor_in or 0)
		- (t.spent or 0) - (t.lost or 0) - (t.trade_out or 0) - (t.vendor_out or 0)
	totals:SetText(format('Last %d Days:  AH Spending %s   AH Sales %s   Deposits Lost %s   Net %s%s\nTrades +%s -%s   Vendor +%s -%s',
		n, gold_text(t.spent), gold_text(t.earned), gold_text(t.lost),
		net < 0 and '-' or '', gold_text(math.abs(net)),
		gold_text(t.trade_in), gold_text(t.trade_out), gold_text(t.vendor_in), gold_text(t.vendor_out)))
end

function M.hover_update()
	if not view then return end
	local x = GetCursorPosition() / graph:GetEffectiveScale() - graph:GetLeft() - LEFT
	local n = getn(view.days)
	local i = floor(x / view.w * n) + 1
	if i < 1 or i > n then GameTooltip:Hide() hover.day = nil if hover.mark then hover.mark:Hide() end return end
	-- same day as before: nothing to redraw, unless another addon (bag tooltips refreshing
	-- on a bag update) took the tooltip meanwhile
	if hover.day == i and GameTooltip:IsOwned(hover) then return end
	hover.day = i
	if not hover.mark then
		hover.mark = hover:CreateTexture(nil, 'BACKGROUND')
		hover.mark:SetTexture(1, 1, 1, .06)
	end
	hover.mark:ClearAllPoints()
	hover.mark:SetPoint('TOPLEFT', graph, 'TOPLEFT', LEFT + (i - 1) * view.w / n, -TOP)
	hover.mark:SetWidth(view.w / n)
	hover.mark:SetHeight(graph:GetHeight() - TOP - BOTTOM)
	hover.mark:Show()
	GameTooltip:SetOwner(hover, 'ANCHOR_CURSOR')
	GameTooltip:AddLine(date('%A %b %d', view.days[i]))
	for _, s in ipairs(SERIES) do
		local v = view.data[i][s.key]
		if v then
			GameTooltip:AddDoubleLine(s.label, s.gold and gold_text(v) or v, s.color[1], s.color[2], s.color[3], 1, 1, 1)
		end
	end
	GameTooltip:Show()
end
