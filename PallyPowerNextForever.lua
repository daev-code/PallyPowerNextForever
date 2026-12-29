-- PallyPower Next Blessing (WoW Forever)
--
-- One button that does the NEXT needed blessing action from your PallyPower assignments in
-- Aegis: RallyPower, one cast per click. The WoW 1.12 version is
-- https://github.com/daev-code/PallyPowerNext.
--
--   1. Your assigned aura and Righteous Fury, when missing.
--   2. Greater Blessings (classes that have individual overrides first). A Greater Blessing
--      also overwrites your blessing on the override members, so all of these go first.
--   3. Individual overrides (PallyPower's per-player "normal blessing" assignments).
--
-- L-click         cast what the button shows
-- Shift L-click   cast the Greater Blessing shown anyway: past anyone not here or out of range,
--                 and over blessings that are still on. On "Individual": same as Shift R-click
-- R-click         overrides first, then the normal blessing on a member missing the Greater one
-- Shift R-click   the same, but also refreshes blessings that are still on (lowest time first)
-- Wheel           picks a step; clicks then work on that one
--
-- Casting is only possible from a secure button on this client. Out of combat, PreClick works
-- out the step and writes it to the button as a macro. In combat nothing may be changed from
-- normal code and buffs are hidden, so the steps are queued when the fight starts and a
-- restricted snippet (COMBAT_CLICK) goes one further with every click. See AGENTS.md.

local REFRESH_BELOW = 5 * 60   -- button turns yellow when less than this is left
local RECENT_GUARD = 5         -- seconds: don't offer the same Greater/normal step again right after casting it
local AURA_CACHE = 0.5         -- seconds between buff scans of the same unit
local AURA_LAG = 2             -- seconds a cast counts as landed before its buff shows up
local TIP_DELAY = 0.5
local MAX_QUEUE = 40

local NOTE_R, NOTE_G, NOTE_B = 0.80, 0.75, 0.55   -- muted status colours
local OK_R, OK_G, OK_B = 0.55, 0.80, 0.55
local RIGHT_R, RIGHT_G, RIGHT_B = 0.62, 0.72, 0.85
local HEAD_R, HEAD_G, HEAD_B = 0.90, 0.80, 0.50
local MISSING_TEXT = "|cffd08a8amissing|r"
local SINGLE_TEXT = "|cffd8c890single|r"  -- has only the normal version

BINDING_HEADER_PPNEXT = "PallyPower Next Blessing"
_G["BINDING_NAME_CLICK PPNextButton:LeftButton"] = "Next blessing (hold Shift: cast anyway)"
_G["BINDING_NAME_CLICK PPNextButton:RightButton"] = "Next normal blessing (hold Shift: refresh)"

PPNext_Settings = PPNext_Settings or {}

local function secret(v) return issecretvalue and issecretvalue(v) or false end
local function me() return (UnitName("player")) end
local function isPaladin() return select(2, UnitClass("player")) == "PALADIN" end

local function feedback(text, r, g, b)
	if PallyPower_ShowFeedback then
		PallyPower_ShowFeedback(text, r, g, b)
	else
		UIErrorsFrame:AddMessage(text, r, g, b)
	end
end

local function blessingName(b) return PallyPower_BlessingID and PallyPower_BlessingID[b] or "blessing " .. tostring(b) end
local function className(c) return PallyPower_ClassID and PallyPower_ClassID[c] or "class " .. tostring(c) end
local function blessingIcon(b) return BlessingIcon and BlessingIcon[b] end

local recent = {}  -- step key -> time it was cast
local function recentlyCast(key) return recent[key] and GetTime() - recent[key] < RECENT_GUARD end

------------------------------------------------------------------------------
-- Reading Aegis: RallyPower's state (its PallyPower engine's globals)
------------------------------------------------------------------------------

local function ready() return AllPallys and AllPallys[me()] and CurrentBuffs and PallyPower_Assignments and true or false end

-- Name of the spell in a spellbook slot.
local function slotName(slot)
	if not slot then return nil end
	local ok, name = pcall(C_SpellBook.GetSpellBookItemName, slot, Enum.SpellBookSpellBank.Player)
	if ok and name and not secret(name) then return name end
end

local function spellsFor(b)
	local mine = AllPallys and AllPallys[me()]
	return mine and mine[b]
end

-- Greater Blessing of b, or nil if not known / regular-blessings mode.
local function greaterSpell(b)
	local s = spellsFor(b)
	if not s or RegularBlessings == true or not s.id or s.id == s.idsmall then return nil end
	return slotName(s.id)
end

local function smallSpell(b)
	local s = spellsFor(b)
	return s and slotName(s.idsmall)
end

local function assigned(value)
	if value == nil or value == -1 then return nil end
	return value
end

local function classAssignment(c)
	local a = PallyPower_Assignments and PallyPower_Assignments[me()]
	return a and assigned(a[c])
end

local function overrideFor(c, name)
	return GetNormalBlessings and assigned(GetNormalBlessings(me(), c, name)) or nil
end

local function salvationOnTank(unit, blessing)
	return PallyPower_CastingSalvationOnTank and PallyPower_CastingSalvationOnTank(unit, -1, blessing) or false
end

------------------------------------------------------------------------------
-- Buffs. known[name] = what the last readable scan found on a player:
--   blessings[b] = { greater = bool, expiry = GetTime() value or nil (unknown), castAt = time }
--   buffs[spell name] = expiry, or 0 when the client gives none (used for your own buffs)
-- In combat the client hides buffs: the last scan then stays, with our own casts added to it.
------------------------------------------------------------------------------

local known = {}

-- "Greater Blessing of Might" -> 1, true
local function blessingOfAura(name)
	local greater, which = true, string.match(name, "^Greater Blessing of (.+)$")
	if not which then greater, which = false, string.match(name, "^Blessing of (.+)$") end
	if not which then return nil end
	for b = 0, 5 do
		if which == blessingName(b) then return b, greater end
	end
end

local function durationOf(greater)
	return greater and (PALLYPOWER_GREATERBLESSINGDURATION or 1800) or (PALLYPOWER_NORMALBLESSINGDURATION or 600)
end

-- All buffs of a unit, or nil when any of it is hidden from addons right now.
local function readAuras(unit)
	if C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret() then return nil end
	local list = {}
	for i = 1, 60 do
		local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HELPFUL")
		if not ok or secret(aura) then return nil end
		if not aura then break end
		if secret(aura.name) then return nil end
		list[i] = aura
	end
	return list
end

local function look(unit, name)
	local now = GetTime()
	local k = known[name]
	if k and now - k.at < AURA_CACHE then return k end
	-- the buffs of someone out of sight can't be read: an empty list means nothing then
	local visible = UnitIsVisible(unit)
	local auras = visible and readAuras(unit)
	if not auras then
		k = k or { blessings = {}, buffs = {} }
		for b, e in pairs(k.blessings) do
			if e.expiry and e.expiry <= now then k.blessings[b] = nil end
		end
		k.at = now
		known[name] = k
		return k
	end
	local new = { at = now, seen = true, blessings = {}, buffs = {} }
	for _, aura in ipairs(auras) do
		local expiry = aura.expirationTime
		if secret(expiry) or (expiry and expiry <= now) then expiry = nil end
		local b, greater = blessingOfAura(aura.name)
		if b then
			local old = k and k.blessings[b]
			if old and old.greater ~= greater then old = nil end
			if not expiry then
				if old then
					expiry = old.expiry and old.expiry > now and old.expiry or nil
				elseif k and k.seen then
					expiry = now + durationOf(greater)  -- wasn't there a moment ago: just cast
				end
			end
			new.blessings[b] = { greater = greater, expiry = expiry, castAt = old and old.castAt }
		end
		new.buffs[aura.name] = expiry or 0
	end
	-- a cast whose buff hasn't arrived yet
	for b, old in pairs(k and k.blessings or {}) do
		if old.castAt and now - old.castAt < AURA_LAG then new.blessings[b] = new.blessings[b] or old end
	end
	if k and k.castBuff and now - k.castAt < AURA_LAG then
		new.castBuff, new.castAt = k.castBuff, k.castAt
		new.buffs[k.castBuff] = new.buffs[k.castBuff] or 0
	end
	known[name] = new
	return new
end

local function blessingOn(m, b) return look(m.unit, m.name).blessings[b] end
local function entryLeft(e) return e and e.expiry and math.max(0, e.expiry - GetTime()) or nil end

-- Missing -> needed. On, with an unknown time left -> needed too, so the time is known from
-- then on. Low time left is only shown (yellow + time), not refreshed early.
local function needs(e) return not e or not e.expiry end

-- In a Greater Blessing group, someone with only the normal version counts as covered.
local function memberNeeds(g, m)
	local e = blessingOn(m, g)
	if e and not e.greater then return false end
	return needs(e)
end

-- Known times survive a reload (saved as clock time).
local function saveTimers()
	local now, clock, out = GetTime(), GetServerTime(), {}
	for name, k in pairs(known) do
		for b, e in pairs(k.blessings) do
			if e.expiry and e.expiry > now then
				out[name] = out[name] or {}
				out[name][b] = { greater = e.greater, ends = math.floor(clock + e.expiry - now) }
			end
		end
	end
	PPNext_Settings.timers = next(out) and out or nil
end

local function loadTimers()
	local now, clock = GetTime(), GetServerTime()
	for name, list in pairs(PPNext_Settings.timers or {}) do
		known[name] = { at = -10, blessings = {}, buffs = {} }
		for b, t in pairs(list) do
			if t.ends > clock then known[name].blessings[b] = { greater = t.greater, expiry = now + t.ends - clock } end
		end
	end
	PPNext_Settings.timers = nil
end

------------------------------------------------------------------------------
-- Range. No line-of-sight check exists on this client, and in combat range is hidden.
------------------------------------------------------------------------------

-- "OK", "OOR", "Dead", "Not Here", or "?" (in combat). The client has no range for Greater
-- Blessings, so the normal version's (30 yd) is used for both.
local function unitStatus(m, blessing)
	if UnitIsDeadOrGhost(m.unit) then return "Dead" end
	if m.name == me() then return "OK" end
	if not UnitIsVisible(m.unit) then return "Not Here" end
	if InCombatLockdown() then return "?" end
	local spell = smallSpell(blessing)
	local inRange = spell and C_Spell.IsSpellInRange(spell, m.unit)
	if not secret(inRange) and inRange == false then return "OOR" end
	return "OK"
end

------------------------------------------------------------------------------
-- Building the work list
------------------------------------------------------------------------------

-- Returns:
--   groups:     { { class, blessing, spell, members, plain, hasOverrides } } (Greater Blessings;
--               plain = the members without an override)
--   overrides:  { { unit, name, class, blessing, spell, dead } } (cast one by one)
--   unassigned: members you have nothing to cast on
-- includeDead: also list dead members, only for the display.
local function collect(includeDead)
	local groups, overrides, unassigned = {}, {}, {}
	if not ready() then return groups, overrides, unassigned end

	local pets = PPNext_Settings.pets ~= false
	-- A Greater Blessing on the Warriors also lands on pets.
	local petsMerged = pets and classAssignment(9) ~= nil and classAssignment(9) == classAssignment(0)

	for c = 0, pets and 9 or 8 do
		local g = classAssignment(c)
		if not (c == 9 and petsMerged) then
			-- pets can't take a Greater Blessing different from the Warriors'
			local group = { class = c, blessing = g, spell = g and c ~= 9 and greaterSpell(g) or nil, members = {}, plain = {} }
			local function addBucket(cls)
				for unit, stats in pairs(CurrentBuffs[cls] or {}) do
					local dead = UnitIsDeadOrGhost(unit) and true or false
					if stats.name and UnitExists(unit) and UnitIsConnected(unit) and (includeDead or not dead) then
						table.insert(group.members, { unit = unit, name = stats.name, class = cls, dead = dead })
					end
				end
			end
			addBucket(c)
			if c == 0 and petsMerged then addBucket(9) end
			table.sort(group.members, function(x, y) return x.name < y.name end)

			for _, m in ipairs(group.members) do
				local o = overrideFor(m.class, m.name)
				if o and o ~= g and smallSpell(o) then
					group.hasOverrides = true
					table.insert(overrides, { unit = m.unit, name = m.name, class = m.class, dead = m.dead, blessing = o, spell = smallSpell(o) })
				else
					table.insert(group.plain, m)
				end
			end

			if group.spell then
				if #group.members > 0 then table.insert(groups, group) end
			else
				-- No Greater Blessing for this class (not learned, regular-blessings mode, or
				-- pets): everyone gets the normal version, one by one, like an override.
				local small = g and smallSpell(g)
				for _, m in ipairs(group.plain) do
					if small then
						table.insert(overrides, { unit = m.unit, name = m.name, class = m.class, dead = m.dead, blessing = g, spell = small })
					else
						table.insert(unassigned, m)
					end
				end
			end
		end
	end

	-- Classes with overrides first, then the rest (class order otherwise).
	table.sort(groups, function(a, b)
		if (a.hasOverrides or false) ~= (b.hasOverrides or false) then return a.hasOverrides or false end
		return a.class < b.class
	end)
	return groups, overrides, unassigned
end

-- Your aura (when one is assigned to you) and Righteous Fury (when Aegis's button for it is on
-- and you know it): { name, icon, has, left }.
local function personalList()
	local list = {}
	if not ready() then return list end
	local name = me()
	local buffs = look("player", name).buffs
	local function add(spell, icon)
		if not spell then return end
		local expiry = buffs[spell]
		table.insert(list, { name = spell, icon = icon, has = expiry ~= nil,
			left = expiry and expiry > 0 and math.max(0, expiry - GetTime()) or nil })
	end
	local auraId = PallyPower_AuraAssignments and assigned(PallyPower_AuraAssignments[name])
	local auras = AllPallysAuras and AllPallysAuras[name]
	if auraId and auras and auras[auraId] then add(slotName(auras[auraId].id), AuraIcons and AuraIcons[auraId]) end
	if PP_PerUser and PP_PerUser.showrfbutton == true and hasRighteousFury == true then
		add(nameRighteousFury, PallyPower_RighteousFury)
	end
	return list
end

------------------------------------------------------------------------------
-- Steps. A step is one cast: { kind = "greater" | "normal" | "personal", spell, unit, name,
-- class, blessing, key, text, group / override / personal = what it belongs to }. The try*
-- functions only look; they return a step, or nil and a note on what's in the way.
------------------------------------------------------------------------------

local function greaterStep(group, target)
	local g, c = group.blessing, group.class
	return { kind = "greater", spell = group.spell, unit = target.unit, name = target.name, class = c, blessing = g,
		key = "G" .. g .. ":" .. c, group = group,
		text = string.format("Greater %s -> %s (%s)", blessingName(g), className(c), target.name) }
end

local function normalStep(m, b, spell, group, override)
	return { kind = "normal", spell = spell, unit = m.unit, name = m.name, class = m.class, blessing = b,
		key = "N" .. m.name .. ":" .. b, group = group, override = override,
		text = string.format("%s -> %s", blessingName(b), m.name) }
end

local function personalStep(pp)
	return { kind = "personal", spell = pp.name, unit = "player", name = me(), key = "P" .. pp.name, personal = true, text = pp.name }
end

-- anyway (Shift): cast past anyone out of reach, and when nobody needs it.
local function tryGroup(group, anyway)
	local g, c = group.blessing, group.class
	if recentlyCast("G" .. g .. ":" .. c) then return nil end
	local needing = {}
	for _, m in ipairs(group.plain) do
		if memberNeeds(g, m) then table.insert(needing, m) end
	end
	if #needing == 0 and not anyway then return nil end

	local notHere, outOfReach, reach = 0, 0, {}
	for _, m in ipairs(group.plain) do
		local st = unitStatus(m, g)
		if st == "Not Here" then notHere = notHere + 1 elseif st == "OOR" then outOfReach = outOfReach + 1 end
		reach[m] = st == "OK"
	end
	if notHere + outOfReach > 0 and not anyway then
		local parts = {}
		if notHere > 0 then table.insert(parts, notHere .. " not here") end
		if outOfReach > 0 then table.insert(parts, outOfReach .. " out of range") end
		return nil, string.format("Greater %s (%s): %s - Shift L-click to cast anyway.",
			blessingName(g), className(c), table.concat(parts, ", "))
	end

	-- someone who needs it, else anyone without an override
	for _, from in ipairs({ needing, group.plain }) do
		for _, m in ipairs(from) do
			if reach[m] and not salvationOnTank(m.unit, g) then return greaterStep(group, m) end
		end
	end
	return nil, string.format("Greater %s (%s): nobody in range.", blessingName(g), className(c))
end

local function tryOverride(o, anyway)
	if o.dead or recentlyCast("N" .. o.name .. ":" .. o.blessing) then return nil end
	if not anyway and not needs(blessingOn(o, o.blessing)) then return nil end
	if salvationOnTank(o.unit, o.blessing) then return nil end
	if unitStatus(o, o.blessing) ~= "OK" then
		return nil, string.format("%s (%s): out of range.", blessingName(o.blessing), o.name)
	end
	return normalStep(o, o.blessing, o.spell, nil, o)
end

-- The normal version of a group's blessing on one member who is missing it.
local function tryNormal(group, m, anyway)
	local g = group.blessing
	local spell = smallSpell(g)
	if not spell or m.dead or recentlyCast("N" .. m.name .. ":" .. g) or recentlyCast("G" .. g .. ":" .. group.class) then return nil end
	if blessingOn(m, g) and not anyway then return nil end
	if salvationOnTank(m.unit, g) or unitStatus(m, g) ~= "OK" then return nil end
	return normalStep(m, g, spell, group)
end

local function tryPersonal(pp)
	if pp.has or recentlyCast("P" .. pp.name) then return nil end
	return personalStep(pp)
end

-- R-click order: overrides (of onlyGroup's class when given), then, unless overridesOnly, the
-- members who'd otherwise get the Greater one. anyway: missing first, then unknown time, then
-- lowest time. Returns { { o = } | { group =, m = } }.
local function rightClickPlan(groups, overrides, onlyGroup, overridesOnly, anyway)
	local function sortKey(m, b)
		local e = blessingOn(m, b)
		if not e then return -2 end
		return entryLeft(e) or -1
	end
	local function append(plan, list)
		if anyway then table.sort(list, function(a, b) return a.key < b.key end) end
		for _, e in ipairs(list) do table.insert(plan, e) end
	end
	local plan, olist, mlist = {}, {}, {}
	local cls = onlyGroup and onlyGroup.class
	for _, o in ipairs(overrides) do
		if not cls or o.class == cls or (cls == 0 and o.class == 9) then
			table.insert(olist, { o = o, key = sortKey(o, o.blessing) })
		end
	end
	append(plan, olist)
	if not overridesOnly then
		for _, group in ipairs(groups) do
			if not cls or group.class == cls then
				for _, m in ipairs(group.plain) do
					table.insert(mlist, { group = group, m = m, key = sortKey(m, group.blessing) })
				end
			end
		end
		append(plan, mlist)
	end
	return plan
end

-- First step in the button's order, or nil, the first note and what it is about.
local function preview(anyway)
	local groups, overrides = collect()
	local note, subject
	for _, pp in ipairs(personalList()) do
		local step = tryPersonal(pp)
		if step then return step end
	end
	for _, group in ipairs(groups) do
		local step, n = tryGroup(group, anyway)
		if step then return step end
		if n and not note then note, subject = n, { group = group } end
	end
	for _, o in ipairs(overrides) do
		local step, n = tryOverride(o)
		if step then return step end
		if n and not note then note, subject = n, { override = o } end
	end
	return nil, note, subject
end

-- What a click does. subject = what the button shows; a click never works on anything else.
-- Returns a step, or nil and a note.
local function clickStep(subject, rightClick, shift)
	if not ready() then return nil, "Aegis: RallyPower hasn't scanned your blessings yet." end
	local groups, overrides = collect()
	local personal = personalList()
	if #groups == 0 and #overrides == 0 and #personal == 0 then
		return nil, "No blessings assigned to you in RallyPower."
	end
	if not subject then
		local step, note = preview(shift)
		return step, note or "All blessings are up."
	end
	if subject.personal then
		for _, pp in ipairs(personal) do
			local step = tryPersonal(pp)
			if step then return step end
		end
		return nil, "Your aura and Righteous Fury are up."
	end

	local onlyGroup
	local overridesOnly = not subject.group or subject.override ~= nil
	if not overridesOnly then
		for _, group in ipairs(groups) do
			if group.class == subject.group.class then onlyGroup = group end
		end
		if not onlyGroup then
			return nil, string.format("Greater %s (%s): nobody alive to bless.", blessingName(subject.group.blessing), className(subject.group.class))
		end
	end

	local note
	if rightClick or (overridesOnly and shift) then
		for _, e in ipairs(rightClickPlan(groups, overrides, onlyGroup, overridesOnly, shift)) do
			local step, n
			if e.o then step, n = tryOverride(e.o, shift) else step, n = tryNormal(e.group, e.m, shift) end
			if step then return step end
			note = note or n
		end
		return nil, note or (overridesOnly and "All overrides are up." or "Nobody in range is missing a blessing.")
	elseif onlyGroup then
		local step, n = tryGroup(onlyGroup, shift)
		return step, n or string.format("Greater %s (%s) is up.", blessingName(onlyGroup.blessing), className(onlyGroup.class))
	end
	for _, o in ipairs(overrides) do
		local step, n = tryOverride(o)
		if step then return step end
		note = note or n
	end
	return nil, note or "All overrides are up."
end

------------------------------------------------------------------------------
-- The secure button. "panel" (below) shows everything and isn't secure, so it can change in
-- combat; the button is the clickable area under it.
------------------------------------------------------------------------------

local BUTTON_W = 180
local button = CreateFrame("Button", "PPNextButton", UIParent, "SecureActionButtonTemplate")
button:SetSize(BUTTON_W, 36)
button:SetPoint("CENTER", UIParent, "CENTER", 0, -150)  -- until attached to the bar
button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
button:SetAttribute("useOnKeyDown", false)
button:SetAttribute("type", "macro")
button:SetAttribute("macrotext", "")
button:Hide()

-- A Greater Blessing cast at a unit token lands on the caster on this client, so the player is
-- really targeted and your own target comes back afterwards: #restore# is filled in at the click.
local function stepMacro(step)
	if step.kind == "personal" then return "/cast " .. step.spell end
	local u = step.unit
	if step.kind == "normal" then return "/cast [@" .. u .. ",help,nodead] " .. step.spell end
	return "/stopmacro [@" .. u .. ",noexists][@" .. u .. ",nohelp][@" .. u .. ",dead]\n/target " .. u
		.. "\n/cast " .. step.spell .. "#restore#"
end

local function restoreTarget(unit)
	if not UnitExists("target") then return "\n/cleartarget" end
	local same = UnitIsUnit("target", unit)
	if not secret(same) and same then return "" end
	return "\n/targetlasttarget"
end

-- Runs before every click, also in combat, where it's the only code that may change the button.
-- Queues: L, LS (Shift), R, RS. It casts the queue's current step (skipping the dead) and moves
-- on to the next, wrapping around: it can't see whether a cast worked. Restricted code may not
-- contain braces.
local COMBAT_CLICK = [[
	if not self:GetAttribute("pp-armed") then return end
	local q = "pp-" .. (button == "RightButton" and "R" or "L") .. (IsShiftKeyDown() and "S" or "")
	local n = self:GetAttribute(q .. "-n") or 0
	local i = self:GetAttribute(q .. "-i") or 1
	local macro, cast = "", 0
	for try = 1, n do
		local unit = self:GetAttribute(q .. "-unit-" .. i)
		local usable = UnitExists(unit) and not UnitIsDead(unit) and not UnitIsGhost(unit)
		if usable then
			macro = self:GetAttribute(q .. "-macro-" .. i)
			cast = i
		end
		i = i % n + 1
		if usable then break end
	end
	macro = gsub(macro, "#restore#", UnitExists("target") and "\n/targetlasttarget" or "\n/cleartarget")
	self:SetAttribute(q .. "-i", i)
	self:SetAttribute("macrotext", macro)
	self:CallMethod("CombatClicked", q, cast, i)
]]

local COMBAT_WHEEL = [[
	if not self:GetAttribute("pp-armed") then return end
	local q = "pp-L" .. (IsShiftKeyDown() and "S" or "")
	local n = self:GetAttribute(q .. "-n") or 0
	if n > 0 then
		local i = ((self:GetAttribute(q .. "-i") or 1) - 1 + (offset < 0 and 1 or -1)) % n + 1
		self:SetAttribute(q .. "-i", i)
		self:CallMethod("CombatWheel", q, i)
	end
	return false
]]

local combat = nil      -- while fighting: { queues = { ["pp-L"] = { steps, i } }, rosterChanged }
local pending = nil     -- the step just clicked, until the game says it was cast
local pendingNote = nil
local status = {}
local nextRefresh = 0
local selectedKey = nil -- wheel selection: "personal", a class id, or "ind"
local refreshButton, computeStatus

-- The game confirmed a cast: remember what it did (the buff itself is hidden in combat).
local function noteCast(step)
	local now = GetTime()
	recent[step.key] = now
	if step.kind == "personal" then
		local k = look("player", me())
		k.buffs[step.spell], k.castBuff, k.castAt = 0, step.spell, now
	else
		local greater = step.kind == "greater"
		for _, m in ipairs(greater and step.group.members or { step }) do
			if m.name == step.name or (UnitIsVisible(m.unit) and not UnitIsDeadOrGhost(m.unit)) then
				local k = look(m.unit, m.name)
				-- one blessing per paladin: the ones we cast before are gone
				for b, e in pairs(k.blessings) do
					if e.castAt then k.blessings[b] = nil end
				end
				k.blessings[step.blessing] = { greater = greater, expiry = now + durationOf(greater), castAt = now }
			end
		end
		-- keep Aegis's own countdowns in step
		if greater then
			if LastCast then LastCast[step.blessing .. step.class] = durationOf(true) end
		elseif LastCastPlayer then
			LastCastPlayer[step.name] = durationOf(false)
		end
	end
	feedback(step.text, OK_R, OK_G, OK_B)
	nextRefresh = 0
end

local function onCooldown(spell)
	local cd = C_Spell.GetSpellCooldown(spell)
	if not cd or secret(cd.startTime) or secret(cd.duration) then return false end
	return (cd.startTime or 0) > 0 and (cd.duration or 0) > 0
end

button:SetScript("PreClick", function(self, mouse)
	if InCombatLockdown() then return end
	pending, pendingNote = nil, nil
	self:SetAttribute("macrotext", "")
	if not isPaladin() then return end
	-- a key also works while the button is hidden, when nothing keeps it up to date
	if not self:IsVisible() then status = computeStatus() end
	local step, note = clickStep(status.subject, mouse == "RightButton", IsShiftKeyDown())
	if not step then
		pendingNote = note
	elseif not onCooldown(step.spell) then
		self:SetAttribute("macrotext", (string.gsub(stepMacro(step), "#restore#", restoreTarget(step.unit))))
		pending = { step = step, at = GetTime() }
	end
end)
button:SetScript("PostClick", function()
	if pendingNote then feedback(pendingNote, NOTE_R, NOTE_G, NOTE_B) end
	pendingNote = nil
	nextRefresh = 0
end)

function button:CombatClicked(q, cast, i)
	local queue = combat and combat.queues[q]
	if not queue then return end
	queue.i = i
	local step = queue.steps[cast]
	if step then
		pending = { step = step, at = GetTime() }
	else
		feedback("Nothing queued for this click in combat.", NOTE_R, NOTE_G, NOTE_B)
	end
	nextRefresh = 0
end

function button:CombatWheel(q, i)
	local queue = combat and combat.queues[q]
	if queue then queue.i = i end
	nextRefresh = 0
end

-- The four queues, from what's known when the fight starts. Range isn't considered: people move.
local function buildQueues()
	local groups, overrides = collect()
	local queues = { ["pp-L"] = {}, ["pp-LS"] = {}, ["pp-R"] = {}, ["pp-RS"] = {} }
	local function add(q, step)
		if #queues[q] < MAX_QUEUE then table.insert(queues[q], step) end
	end
	for _, pp in ipairs(personalList()) do
		if not pp.has then add("pp-L", personalStep(pp)) end
	end
	local overwritten = {}  -- classes whose overrides a queued Greater Blessing replaces
	for _, group in ipairs(groups) do
		local needy, any
		for _, m in ipairs(group.plain) do
			if not salvationOnTank(m.unit, group.blessing) then
				any = any or m
				if memberNeeds(group.blessing, m) then needy = needy or m end
			end
		end
		if needy then
			add("pp-L", greaterStep(group, needy))
			for _, m in ipairs(group.members) do overwritten[m.class] = true end
		end
		if any then add("pp-LS", greaterStep(group, needy or any)) end
	end
	for _, shift in ipairs({ false, true }) do
		for _, e in ipairs(rightClickPlan(groups, overrides, nil, false, shift)) do
			local m, b = e.o or e.m, e.o and e.o.blessing or e.group.blessing
			local spell = e.o and e.o.spell or smallSpell(b)
			local have = blessingOn(m, b)
			if spell and not salvationOnTank(m.unit, b) then
				local step = normalStep(m, b, spell, e.group, e.o)
				if shift or (e.o and needs(have)) or (e.m and not have) then add(shift and "pp-RS" or "pp-R", step) end
				if e.o and (shift or needs(have) or overwritten[m.class]) then add(shift and "pp-LS" or "pp-L", step) end
			end
		end
	end
	return queues
end

-- PLAYER_REGEN_DISABLED comes just before the lockdown, so attributes can still be set.
local function enterCombat()
	if InCombatLockdown() or not isPaladin() then return end
	selectedKey = nil
	combat = { queues = {} }
	for q, steps in pairs(buildQueues()) do
		combat.queues[q] = { steps = steps, i = 1 }
		button:SetAttribute(q .. "-n", #steps)
		button:SetAttribute(q .. "-i", 1)
		for i, step in ipairs(steps) do
			button:SetAttribute(q .. "-unit-" .. i, step.unit)
			button:SetAttribute(q .. "-macro-" .. i, stepMacro(step))
		end
	end
	button:SetAttribute("macrotext", "")
	button:SetAttribute("pp-armed", true)
	nextRefresh = 0
end

local function leaveCombat()
	combat = nil
	button:SetAttribute("pp-armed", nil)
	button:SetAttribute("macrotext", "")
	for _, k in pairs(known) do k.at = -10 end  -- buffs are readable again
	nextRefresh = 0
end

-- The step a click casts next in combat (the snippet skips the dead the same way).
local function queuedStep(q)
	local queue = combat.queues[q]
	local n = queue and #queue.steps or 0
	for try = 0, n - 1 do
		local step = queue.steps[(queue.i - 1 + try) % n + 1]
		if UnitExists(step.unit) and not UnitIsDeadOrGhost(step.unit) then return step end
	end
end

------------------------------------------------------------------------------
-- Status: what the button shows
------------------------------------------------------------------------------

local function stepKey(subject)
	if not subject then return nil end
	if subject.personal then return "personal" end
	if subject.group and not subject.override then return subject.group.class end
	return "ind"
end

-- Steps in the order the button works through them.
local function steps()
	local list = {}
	if #personalList() > 0 then table.insert(list, "personal") end
	local groups, overrides = collect(true)
	for _, group in ipairs(groups) do
		if #group.plain > 0 then table.insert(list, group.class) end
	end
	if #overrides > 0 then table.insert(list, "ind") end
	return list
end

computeStatus = function()
	local s = { missing = 0, dead = 0, unknown = 0 }
	if not ready() then return s end
	local groups, overrides, unassigned = collect(true)

	-- counts for the colour, and whatever runs out first
	local totals = {}
	local function count(k) totals[k] = (totals[k] or 0) + 1 end
	local function track(m, b, subject)
		local e = blessingOn(m, b)
		local single = subject.group and e and not e.greater
		local tank = salvationOnTank(m.unit, b)
		if m.dead then count("Dead")
		elseif e then count("Applied")
		elseif tank then count("Tank")
		else
			local st = unitStatus(m, b)
			count((st == "OK" or st == "?") and "Missing" or st)
		end
		-- people out of sight count as fine for the colour, like on Aegis's own buttons
		if not UnitIsVisible(m.unit) or tank then return end
		local left = entryLeft(e)
		if not e then
			if m.dead then s.dead = s.dead + 1 else s.missing = s.missing + 1 end
		elseif m.dead then
			return
		elseif not left then
			if not single then s.unknown = s.unknown + 1 end
		elseif not s.minLeft or left < s.minLeft then
			s.minLeft, s.minSubject = left, subject
		end
	end
	for _, group in ipairs(groups) do
		for _, m in ipairs(group.plain) do track(m, group.blessing, { group = group }) end
	end
	for _, o in ipairs(overrides) do track(o, o.blessing, { override = o }) end
	for _ in ipairs(unassigned) do count("No config") end
	for _, pp in ipairs(personalList()) do
		if not pp.has then s.missing = s.missing + 1 end
	end
	s.totals = totals

	local shift = IsShiftKeyDown() and true or false
	s.shift = shift

	if combat then
		local q = shift and "pp-LS" or "pp-L"
		s.combat = true
		s.leftNext = queuedStep(q)
		s.rightNext = queuedStep(shift and "pp-RS" or "pp-R")
		s.subject = s.leftNext or s.rightNext or s.minSubject
		s.markName = s.leftNext and s.leftNext.name or s.rightNext and s.rightNext.name
		local queue = combat.queues[q]
		if queue and #queue.steps > 0 then s.selIndex, s.selCount = queue.i, #queue.steps end
		return s
	end

	local step, blockedSubject
	step, s.blocked, blockedSubject = preview(shift)
	s.subject = step or blockedSubject or s.minSubject

	if selectedKey then
		local list = steps()
		for i, k in ipairs(list) do
			if k == selectedKey then s.selIndex, s.selCount = i, #list end
		end
		if not s.selIndex then
			selectedKey = nil  -- the step is gone (assignment changed, member left...)
		elseif selectedKey == "personal" then
			s.subject = { personal = true }
		elseif selectedKey == "ind" then
			s.subject = { individual = true }
		else
			for _, group in ipairs(groups) do
				if group.class == selectedKey then s.subject = { group = group } end
			end
		end
	end
	-- an R-click step on a group's member belongs to that group's page
	if s.subject and s.subject.override then s.subject = { override = s.subject.override } end

	-- What the clicks do here, with the modifiers held now. The R-click is only worked out when
	-- an L-click can't do anything, or while Shift is held (both lines are shown then).
	if s.subject then
		s.leftNext = clickStep(s.subject, false, shift)
		if not s.subject.personal and (shift or not s.leftNext) then
			if shift and stepKey(s.subject) == "ind" then
				s.bothClicks = true
			else
				s.rightNext = clickStep(s.subject, true, shift)
			end
		end
	end
	s.markName = s.leftNext and s.leftNext.name or s.rightNext and s.rightNext.name
	return s
end

------------------------------------------------------------------------------
-- The panel: totals, header, list of who the next click is about, click lines
------------------------------------------------------------------------------

local LINE = 12
local STATUS_W, TIME_W, ICON = 44, 44, 12
local STEP_MARK = "|cffe6cc80->|r "   -- tooltip header: the step the button is on
local TARGET_MARK = "|cff8ccf8c>|r "  -- player row: who the next click is cast on
local STATUS_COLOR = {
	["OK"]        = { 0.55, 0.80, 0.55 },
	["OOR"]       = { 0.82, 0.55, 0.55 },
	["Dead"]      = { 0.60, 0.60, 0.60 },
	["Not Here"]  = { 0.62, 0.62, 0.75 },
	["Tank"]      = { 0.60, 0.60, 0.60 },
	["?"]         = { 0.60, 0.60, 0.60 },
	["Applied"]   = { 0.55, 0.80, 0.55 },
	["Missing"]   = { 0.82, 0.54, 0.54 },
	["No config"] = { 0.60, 0.60, 0.60 },
}
local TOTALS = { "Applied", "Missing", "OOR", "Not Here", "Dead", "Tank", "No config" }

local panel = CreateFrame("Frame", "PPNextPanel", button, "BackdropTemplate")
panel:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
panel:SetSize(BUTTON_W, 36)
panel:EnableMouse(false)
panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true, tileSize = 8, edgeSize = 8, insets = { left = 2, right = 2, top = 2, bottom = 2 } })

local function newText(justify, font)
	local fs = panel:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	fs:SetJustifyH(justify)
	fs:SetHeight(LINE)
	fs:SetWordWrap(false)
	return fs
end
local function newClickLine()
	local fs = newText("LEFT")
	fs:SetWidth(BUTTON_W - 12)
	fs:SetWordWrap(true)
	return fs
end
local function newIcon()
	local t = panel:CreateTexture(nil, "OVERLAY")
	t:SetSize(ICON, ICON)
	t:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	return t
end

local measure = newText("LEFT")
measure:Hide()
local totalTexts = {}
local separator = panel:CreateTexture(nil, "OVERLAY")
separator:SetColorTexture(0.6, 0.6, 0.6, 0.35)
separator:SetSize(BUTTON_W - 12, 1)
local headerIcons = { newIcon(), newIcon() }
local headerText = newText("LEFT", "GameFontNormalSmall")
local headerTime = newText("RIGHT")
headerTime:SetWidth(50)
local colHead = newText("RIGHT")
colHead:SetTextColor(0.6, 0.6, 0.6)
colHead:SetText("Can cast?")
local rows = {}
local clickLines = {}

local function row(i)
	if not rows[i] then
		rows[i] = { name = newText("LEFT"), icon = newIcon(), time = newText("RIGHT"), status = newText("RIGHT") }
		rows[i].time:SetWidth(TIME_W)
		rows[i].status:SetWidth(STATUS_W)
	end
	return rows[i]
end

local function colored(label, text)
	local c = STATUS_COLOR[label]
	return string.format("|cff%02x%02x%02x%s|r", c[1] * 255, c[2] * 255, c[3] * 255, text)
end

-- "Applied (6)  Missing (2) ...", wrapped between categories to maxW (nil: one line).
local function totalsLines(totals, maxW)
	local lines, plain = {}, ""
	totals = totals or {}
	local allUp = not (totals["Missing"] or totals["OOR"] or totals["Not Here"])
	for _, label in ipairs(TOTALS) do
		local n = totals[label]
		if n then
			local text = (label == "Applied" and allUp and "All applied" or label) .. " (" .. n .. ")"
			measure:SetText(plain .. "  " .. text)
			if #lines == 0 or (maxW and measure:GetStringWidth() > maxW) then
				table.insert(lines, colored(label, text))
				plain = text
			else
				lines[#lines] = lines[#lines] .. "  " .. colored(label, text)
				plain = plain .. "  " .. text
			end
		end
	end
	return lines
end

local function classColor(unit)
	local token = select(2, UnitClass(unit))
	local cc = not secret(token) and token and RAID_CLASS_COLORS[token]
	if cc then return cc.r, cc.g, cc.b end
	return 1, 1, 1
end

-- A time close to the group's (in the header) isn't repeated.
local function timeText(e, headerLeft)
	if not e then return MISSING_TEXT end
	local left = entryLeft(e)
	if left and headerLeft and math.abs(left - headerLeft) < 3 then return "" end
	return "|cffd8d8d8" .. (left and PallyPower_FormatTime(left) or "no timer") .. "|r"
end

-- Header and rows of one step (page): a group, the overrides, or your own buffs.
local function pageFor(subject)
	local page = { icons = {}, rows = {}, right = "" }
	local key = stepKey(subject)
	if key == "personal" then
		page.text = "Personal"
		for _, pp in ipairs(personalList()) do
			table.insert(page.rows, { unit = "player", text = pp.name, icon = pp.icon, status = "OK", needed = not pp.has,
				time = not pp.has and MISSING_TEXT or "|cffd8d8d8" .. (pp.left and PallyPower_FormatTime(pp.left) or "on") .. "|r" })
		end
	elseif key == "ind" then
		page.text = "Individual"
		local _, overrides = collect(true)
		for _, o in ipairs(overrides) do
			local e = blessingOn(o, o.blessing)
			table.insert(page.rows, { unit = o.unit, name = o.name, text = o.name, icon = blessingIcon(o.blessing), blessing = o.blessing,
				time = timeText(e), needed = needs(e), status = salvationOnTank(o.unit, o.blessing) and "Tank" or unitStatus(o, o.blessing) })
		end
	elseif key then
		local grp = subject.group
		for _, full in ipairs((collect(true))) do  -- the same group, with dead members
			if full.class == grp.class then grp = full end
		end
		local g, c = grp.blessing, grp.class
		local low, anyHas
		for _, m in ipairs(grp.plain) do
			local e = blessingOn(m, g)
			local left = entryLeft(e)
			anyHas = anyHas or e ~= nil
			if left and (not low or left < low) then low = left end
		end
		page.icons = { PallyPower_ClassTexture and PallyPower_ClassTexture[c], blessingIcon(g) }
		page.text = string.format("G. %s - %s", blessingName(g), className(c))
		page.right = not anyHas and MISSING_TEXT or low and PallyPower_FormatTime(low) or "no timer"
		for _, m in ipairs(grp.plain) do
			local e = blessingOn(m, g)
			table.insert(page.rows, { unit = m.unit, name = m.name, text = m.name, blessing = g,
				time = e and not e.greater and SINGLE_TEXT or timeText(e, low), needed = memberNeeds(g, m),
				status = salvationOnTank(m.unit, g) and "Tank" or unitStatus(m, g) })
		end
	else
		page.text = "Nothing assigned"
	end
	return page
end

-- The click lines, for the panel and the tooltip: { text, r, g, b }.
local function clickTexts(tooltip)
	local s, out = status, {}
	local shift = s.shift and "Shift " or ""
	local function add(text, r, g, b) table.insert(out, { text, r, g, b }) end
	if s.combat and combat and combat.rosterChanged then
		add("Group changed: check who a click is for", NOTE_R, NOTE_G, NOTE_B)
	end
	if s.leftNext and (s.shift or s.combat or tooltip) then
		add(shift .. (s.bothClicks and "L/R-click: " or "L-click: ") .. string.gsub(s.leftNext.text, "^Greater ", "G. "), OK_R, OK_G, OK_B)
	elseif s.shift and s.subject and not s.leftNext then
		add("Shift L-click: nothing to cast here", 0.6, 0.6, 0.6)
	elseif s.combat then
		add("L-click: nothing was owed", 0.6, 0.6, 0.6)
	elseif tooltip and s.blocked and not selectedKey then
		add(s.blocked, 0.82, 0.55, 0.55)
	end
	if s.rightNext then add(shift .. "R-click: " .. s.rightNext.text, RIGHT_R, RIGHT_G, RIGHT_B) end
	return out
end

local function drawPanel()
	local page = pageFor(status.subject)
	if PPNext_Settings.list == false then page.rows = {} end
	local y = 3
	local function place(region, x, right)
		local point = right and "TOPRIGHT" or "TOPLEFT"
		region:ClearAllPoints()
		region:SetPoint(point, panel, point, right and -x or x, -y)
		region:Show()
	end

	local lines = totalsLines(status.totals, BUTTON_W - 14)
	for i = 1, math.max(#lines, #totalTexts) do
		totalTexts[i] = totalTexts[i] or newText("LEFT")
		if lines[i] then
			totalTexts[i]:SetText(lines[i])
			place(totalTexts[i], 6)
			y = y + LINE
		else
			totalTexts[i]:Hide()
		end
	end
	separator:SetShown(#lines > 0)
	if #lines > 0 then
		y = y + 1
		place(separator, 6)
		y = y + 3
	end

	local x = 6
	for i, tex in ipairs(headerIcons) do
		tex:SetShown(page.icons[i] ~= nil)
		if page.icons[i] then
			tex:SetTexture(page.icons[i])
			place(tex, x)
			x = x + ICON + 2
		end
	end
	headerText:SetText(page.text .. (status.selIndex and " |cff9db8d8" .. status.selIndex .. "/" .. status.selCount .. "|r" or ""))
	headerText:SetWidth(BUTTON_W - x - 58)
	place(headerText, x + 1)
	headerTime:SetText(page.right)
	place(headerTime, 6, true)
	y = y + LINE + 2

	colHead:SetShown(#page.rows > 0)
	if #page.rows > 0 then
		place(colHead, 6, true)
		y = y + LINE
	end
	for i = 1, math.max(#page.rows, #rows) do
		local r, line = page.rows[i], row(i)
		for _, region in pairs(line) do region:SetShown(r ~= nil) end
		if r then
			line.name:SetText((r.name and r.name == status.markName and TARGET_MARK or "") .. r.text)
			line.name:SetWidth(BUTTON_W - 20 - STATUS_W - TIME_W - (r.icon and ICON + 3 or 0))
			if r.needed then line.name:SetTextColor(classColor(r.unit)) else line.name:SetTextColor(0.5, 0.5, 0.5) end
			line.time:SetText(r.time)
			line.status:SetText(r.status)
			line.status:SetTextColor(unpack(STATUS_COLOR[r.status]))
			place(line.name, 6)
			place(line.time, 6 + STATUS_W + 4, true)
			place(line.status, 6, true)
			if r.icon then
				line.icon:SetTexture(r.icon)
				place(line.icon, 6 + STATUS_W + 4 + TIME_W + 3, true)
			else
				line.icon:Hide()
			end
			y = y + LINE
		end
	end
	if #page.rows > 0 then y = y + 2 end

	local texts = clickTexts()
	for i = 1, math.max(#texts, #clickLines) do
		clickLines[i] = clickLines[i] or newClickLine()
		local fs, t = clickLines[i], texts[i]
		if t then
			measure:SetText(t[1])
			local h = measure:GetStringWidth() > BUTTON_W - 14 and 2 * LINE or LINE
			fs:SetHeight(h)
			fs:SetText(t[1])
			fs:SetTextColor(t[2], t[3], t[4])
			place(fs, 6)
			y = y + h
		else
			fs:Hide()
		end
	end

	panel:SetHeight(y + 3)
	-- the clickable area can only follow out of combat
	if not InCombatLockdown() and math.abs(button:GetHeight() - (y + 3)) > 0.5 then button:SetHeight(y + 3) end
end

refreshButton = function()
	status = computeStatus()
	local alpha = PP_PerUser and PP_PerUser.transparency or 0.5
	-- red = something missing, yellow = unknown time, under 5 minutes, or someone dead without
	-- it, green = all good
	if status.missing > 0 then
		panel:SetBackdropColor(1, 0, 0, alpha)
	elseif status.dead > 0 or status.unknown > 0 or (status.minLeft and status.minLeft < REFRESH_BELOW) then
		panel:SetBackdropColor(1, 1, 0.5, alpha)
	else
		panel:SetBackdropColor(0, 1, 0, alpha)
	end
	drawPanel()
end

------------------------------------------------------------------------------
-- Tooltip: everyone, in the order the button works through them
------------------------------------------------------------------------------

local function iconText(path) return path and "|T" .. path .. ":13:13:0:0:64:64:4:60:4:60|t " or "" end

local function showTooltip()
	GameTooltip:SetOwner(button, "ANCHOR_TOPLEFT")
	GameTooltip:SetText("PallyPower Next Blessing")
	for _, line in ipairs(totalsLines(status.totals)) do GameTooltip:AddLine(line, 1, 1, 1) end
	for _, t in ipairs(clickTexts(true)) do GameTooltip:AddLine(t[1], t[2], t[3], t[4], true) end
	if status.combat then
		GameTooltip:AddLine("In combat the game hides buffs and range. Clicks step through what was queued when the fight started.", 0.6, 0.6, 0.6, true)
	end

	local groups, overrides = collect(true)
	local pages = {}
	if #personalList() > 0 then table.insert(pages, { personal = true }) end
	for _, group in ipairs(groups) do
		if #group.plain > 0 then table.insert(pages, { group = group }) end
	end
	if #overrides > 0 then table.insert(pages, { individual = true }) end
	for _, subject in ipairs(pages) do
		local page = pageFor(subject)
		GameTooltip:AddLine(" ")
		local mark = stepKey(subject) == stepKey(status.subject) and STEP_MARK or ""
		GameTooltip:AddDoubleLine(mark .. iconText(page.icons[1]) .. iconText(page.icons[2]) .. page.text, page.right,
			HEAD_R, HEAD_G, HEAD_B, 0.8, 0.8, 0.8)
		for _, r in ipairs(page.rows) do
			local text = "   " .. (r.name and r.name == status.markName and TARGET_MARK or "") .. iconText(r.icon) .. r.text .. "  " .. r.time
			if PPNext_Settings.others == true and r.name then
				local on = look(r.unit, r.name).blessings
				for b = 0, 5 do
					if b ~= r.blessing and on[b] then
						local left = entryLeft(on[b])
						text = text .. "  " .. iconText(blessingIcon(b)) .. "|cff9d9d9d" .. (left and PallyPower_FormatTime(left) or "no timer") .. "|r"
					end
				end
			end
			local cr, cg, cb = 0.5, 0.5, 0.5
			if r.needed then cr, cg, cb = classColor(r.unit) end
			local sc = STATUS_COLOR[r.status]
			GameTooltip:AddDoubleLine(text, r.status, cr, cg, cb, sc[1], sc[2], sc[3])
		end
	end
	GameTooltip:Show()
end

-- Tooltips come after a short delay and only while the Tooltips setting is on.
local tipFor, tipAt, tipShow
local function delayTip(frame, show)
	if PPNext_Settings.tooltips == false then return end
	tipFor, tipAt, tipShow = frame, GetTime() + TIP_DELAY, show
end
local function endTip(frame)
	tipFor = nil
	if GameTooltip:IsOwned(frame) then GameTooltip:Hide() end
end

button:SetScript("OnEnter", function(self) delayTip(self, showTooltip) end)
button:SetScript("OnLeave", function(self)
	endTip(self)
	if selectedKey then
		selectedKey = nil  -- back to following the next action
		nextRefresh = 0
	end
end)

-- Wheel out of combat: down = further along the order, up = back, wrapping.
button:EnableMouseWheel(true)
button:SetScript("OnMouseWheel", function(_, delta)
	if InCombatLockdown() or not ready() then return end
	local list = steps()
	if #list == 0 then return end
	local cur, idx = selectedKey or stepKey(status.subject), nil
	for i, k in ipairs(list) do
		if k == cur then idx = i end
	end
	if delta < 0 then idx = (idx or 0) + 1 else idx = (idx or #list + 1) - 1 end
	selectedKey = list[(idx - 1) % #list + 1]
	refreshButton()
	if GameTooltip:IsOwned(button) then showTooltip() end
end)

SecureHandlerWrapScript(button, "OnClick", button, COMBAT_CLICK)
SecureHandlerWrapScript(button, "OnMouseWheel", button, COMBAT_WHEEL)

------------------------------------------------------------------------------
-- Aegis's buff bar: this button sits on it. Its own buttons fold away until you hover the title,
-- the "below" layout makes it grow upwards, and it fades out of combat. The bar holds secure
-- buttons, so apart from the fade none of this can change during a fight.
------------------------------------------------------------------------------

local COLLAPSE_GRACE = 0.3
local BAR_PARTS = { "RF", "Aura", "Seal", "ResizeButton" }
for i = 1, 10 do table.insert(BAR_PARTS, "Buff" .. i) end
local bar, title = PallyPowerBuffBar, PallyPowerBuffBarTitle
local barOpen, leftBarAt = true, nil

local function collapseOn() return PPNext_Settings.collapse ~= false end

-- Faded and click-through instead of hidden: Aegis shows and hides them on every update.
local function setBarOpen(open)
	if InCombatLockdown() then return end
	barOpen = open
	for _, part in ipairs(BAR_PARTS) do
		local f = _G["PallyPowerBuffBar" .. part]
		if f then
			f:SetAlpha(open and 1 or 0)
			f:EnableMouse(open)
		end
	end
	bar:EnableMouse(open)
end

local function anchorBarBottom(x, y)
	bar:ClearAllPoints()
	bar:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
	PPNext_Settings.barPos = { x, y }
end

local function saveBarPos()
	if PPNext_Settings.below and not InCombatLockdown() and bar:GetLeft() and bar:GetBottom() then
		anchorBarBottom(bar:GetLeft(), bar:GetBottom())
	end
end

-- switching: the bar is moved so its title stays where it is on screen.
local function applyLayout(switching)
	if InCombatLockdown() then return end
	button:SetParent(bar)
	button:SetFrameLevel(bar:GetFrameLevel() + 5)
	title:ClearAllPoints()
	button:ClearAllPoints()
	if PPNext_Settings.below then
		title:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, 0)
		button:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 5, -2)
		if switching and bar:GetTop() then
			anchorBarBottom(bar:GetLeft(), bar:GetTop() - 5)
		elseif PPNext_Settings.barPos then
			anchorBarBottom(PPNext_Settings.barPos[1], PPNext_Settings.barPos[2])
		else
			saveBarPos()
		end
	else
		title:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, -5)
		button:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 5, 2)
		if switching and bar:GetBottom() then
			local x, y = bar:GetLeft(), bar:GetBottom() + 5
			bar:ClearAllPoints()
			bar:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
		end
	end
end

local function updateVisibility()
	if not InCombatLockdown() then button:SetShown(isPaladin() and not PPNext_Settings.hidden) end
end

local function oocAlpha() return math.min(1, math.max(0.1, tonumber(PPNext_Settings.oocAlpha) or 0.7)) end

local function updateBar(now)
	if not bar:IsVisible() then return end
	local over = bar:IsMouseOver() or title:IsMouseOver()
	if collapseOn() and barOpen and not InCombatLockdown() then
		if over then
			leftBarAt = nil
		elseif not leftBarAt then
			leftBarAt = now
		elseif now - leftBarAt >= COLLAPSE_GRACE then
			leftBarAt = nil
			setBarOpen(false)
		end
	end
	local a = (over or UnitAffectingCombat("player") or button:IsMouseOver() or panel:IsMouseOver()) and 1 or oocAlpha()
	if math.abs(bar:GetAlpha() - a) > 0.001 then bar:SetAlpha(a) end
end

------------------------------------------------------------------------------
-- Settings: a section at the bottom of the "Buttons" tab in Aegis's options window
------------------------------------------------------------------------------

local setters = {
	shown = function(on) PPNext_Settings.hidden = not on or nil; updateVisibility() end,
	collapse = function(on) PPNext_Settings.collapse = on; setBarOpen(not on) end,
	below = function(on)
		if (PPNext_Settings.below or false) == on then return end
		PPNext_Settings.below = on  -- false is kept: nil means "default (on)"
		applyLayout(true)
	end,
	list = function(on) PPNext_Settings.list = on; nextRefresh = 0 end,
	tooltips = function(on) PPNext_Settings.tooltips = on end,
	others = function(on) PPNext_Settings.others = on end,
	pets = function(on) PPNext_Settings.pets = on; nextRefresh = 0 end,
}
local getters = {
	shown = function() return not PPNext_Settings.hidden end,
	collapse = collapseOn,
	below = function() return PPNext_Settings.below or false end,
	list = function() return PPNext_Settings.list ~= false end,
	tooltips = function() return PPNext_Settings.tooltips ~= false end,
	others = function() return PPNext_Settings.others == true end,
	pets = function() return PPNext_Settings.pets ~= false end,
}

local SETTING_ROWS = {
	{ "shown", "Show the Next Blessing button", "Shows the button that casts your next blessing on the buff bar. Its key bindings work either way." },
	{ "collapse", "Collapse: show buttons on title mouseover",
		"RallyPower's own bar buttons stay hidden until you hover the \"Rally Buffs\" title, and fold away 0.3 s after the mouse leaves the bar. The bar stays folded during combat." },
	{ "below", "Button below the title, bar grows upwards", "Puts this button under the title and makes the bar grow upwards, so opening it never moves the title or the button." },
	{ "list", "Target list in the button", "Lists who the next click is about: time left, and whether a cast would reach them (OK, OOR, Dead, Not Here, Tank)." },
	{ "tooltips", "Tooltips (button and settings)", "The button's tooltip (everyone, in the order the button works through them) and these explainers." },
	{ "others", "Other blessing types in the tooltip", "Also lists each player's other blessing types in the button's tooltip. Off by default." },
	{ "pets", "Include pets", "Counts pets that have a blessing assigned. On by default. Turn it off if a pet keeps showing as missing." },
}
local OPACITY_TIP = "Fades the whole buff bar out of combat. Fully visible in combat and while the mouse is over it. 100% = off, 70% by default."

local HELP = {
	"Every click works on what the button shows.",
	" ",
	"|cffe6cc80L-click|r: your aura / Righteous Fury first when missing, then the next missing blessing: Greater Blessings first (classes with overrides first), then your individual overrides. Low time left only shows on the button (yellow + time).",
	"|cffe6cc80Shift L-click|r: cast the Greater Blessing shown anyway, even if some of the class is not here or out of range, or everyone already has it. On Individual it's the same as Shift R-click.",
	"|cffe6cc80R-click|r: overrides first, then the normal (single) blessing on one member missing their Greater Blessing per click.",
	"|cffe6cc80Shift R-click|r: also refresh blessings that are still on, the one that runs out first first.",
	"|cffe6cc80Mouse wheel|r: pick a step; clicks then work on that one, until the mouse leaves the button.",
	" ",
	"|cffe6cc80In combat|r the game hides buffs and range from addons. The button then steps through what was owed when the fight started, one per click, and starts over at the end. A click counts even if the cast fails; use the wheel to go back. Someone who loses a blessing during the fight isn't added until it's over.",
	" ",
	"|cffe6cc80List|r: OK, OOR (out of range), Dead, Not Here, Tank (never gets Salvation), ? (hidden in combat). Grey names already have it. > marks who the click is cast on.",
	"|cffe6cc80Keys|r: Options > Keybindings > AddOns has one for each mouse button.",
}

local helpFrame
local function toggleHelp()
	if not helpFrame then
		local f = CreateFrame("Frame", "PPNextHelpFrame", UIParent, "BackdropTemplate")
		f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
		f:SetFrameStrata("DIALOG")
		f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
		f:SetBackdropColor(0.05, 0.05, 0.05, 0.95)
		f:SetBackdropBorderColor(0.3, 0.3, 0.3, 1)
		f:EnableMouse(true)
		f:SetMovable(true)
		f:RegisterForDrag("LeftButton")
		f:SetScript("OnDragStart", f.StartMoving)
		f:SetScript("OnDragStop", f.StopMovingOrSizing)
		local head = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		head:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
		head:SetText("PallyPower Next Blessing")
		local text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		text:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -32)
		text:SetWidth(396)
		text:SetJustifyH("LEFT")
		text:SetText(table.concat(HELP, "\n"))
		local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
		f:SetSize(420, text:GetStringHeight() + 46)
		f:Hide()
		table.insert(UISpecialFrames, "PPNextHelpFrame")
		helpFrame = f
	end
	helpFrame:SetShown(not helpFrame:IsShown())
end

local controls = {}
local function refreshControls()
	for _, refresh in ipairs(controls) do refresh() end
end

local function settingTip(f, heading, text)
	f:SetScript("OnEnter", function(self)
		delayTip(self, function()
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(heading, 1, 1, 1)
			GameTooltip:AddLine(text, 0.85, 0.85, 0.85, true)
			GameTooltip:Show()
		end)
	end)
	f:SetScript("OnLeave", endTip)
end

-- p: the tab's content frame. Aegis keeps its content height in p.contentH.
local function buildSection(p)
	p.ppNextSection = true
	local x, y = 14, -(p.contentH or 0)
	local header = p:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	header:SetPoint("TOPLEFT", p, "TOPLEFT", x - 2, y - 4)
	header:SetText("PallyPower Next")
	local line = p:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(0.8, 0.65, 0.2, 0.35)
	line:SetHeight(1)
	line:SetPoint("TOPLEFT", p, "TOPLEFT", x - 2, y - 20)
	line:SetPoint("TOPRIGHT", p, "TOPRIGHT", -(x - 2), y - 20)
	local help = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
	help:SetSize(60, 18)
	help:SetPoint("TOPRIGHT", p, "TOPRIGHT", -(x - 2), y)
	help:SetText("Help")
	help:SetScript("OnClick", toggleHelp)
	y = y - 26

	for _, r in ipairs(SETTING_ROWS) do
		local key = r[1]
		local check = CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate")
		check:SetSize(24, 24)
		check:SetPoint("TOPLEFT", p, "TOPLEFT", x, y)
		local label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		label:SetPoint("LEFT", check, "RIGHT", 2, 0)
		label:SetText(r[2])
		check:SetScript("OnClick", function(self) setters[key](self:GetChecked() and true or false) end)
		settingTip(check, r[2], r[3])
		table.insert(controls, function() check:SetChecked(getters[key]()) end)
		y = y - 24
	end

	local slider = CreateFrame("Slider", "PPNextOpacitySlider", p, "OptionsSliderTemplate")
	slider:SetSize(200, 16)
	slider:SetPoint("TOPLEFT", p, "TOPLEFT", x + 4, y - 16)
	slider:SetMinMaxValues(0.1, 1)
	slider:SetValueStep(0.05)
	slider:SetObeyStepOnDrag(true)
	PPNextOpacitySliderLow:SetText("10%")
	PPNextOpacitySliderHigh:SetText("100%")
	local function label() PPNextOpacitySliderText:SetText("Out-of-combat opacity: " .. math.floor(oocAlpha() * 100 + 0.5) .. "%") end
	slider:SetScript("OnValueChanged", function(_, value, userInput)
		if userInput then PPNext_Settings.oocAlpha = math.floor(value * 20 + 0.5) / 20 end
		label()
	end)
	settingTip(slider, "Out-of-combat opacity", OPACITY_TIP)
	table.insert(controls, function() slider:SetValue(oocAlpha()); label() end)
	p.contentH = -(y - 48)
end

-- Aegis's options code is all local, so this works from outside: the window is created the first
-- time it opens; its tab buttons have a "label", its content frames get "built" set once filled.
-- Running the tab's click again after adding our rows makes the window grow to fit them.
local tabClick
local function addSection()
	local f = AegisRP_OptionsFrame
	if not f then return end
	if not f.ppNextHooked then
		f.ppNextHooked = true
		for _, k in ipairs({ f:GetChildren() }) do
			if k.label and k.label.GetText and k.label:GetText() == "Buttons" then
				tabClick = k:GetScript("OnClick")
				k:HookScript("OnClick", addSection)
			end
		end
		f:HookScript("OnShow", addSection)
	end
	if not isPaladin() or not f:IsShown() or not (AegisRP_Settings and AegisRP_Settings.optLastTab == 2) then return end
	for _, k in ipairs({ f:GetChildren() }) do
		if k.built and not k.label and k:IsShown() then
			if not k.ppNextSection then
				buildSection(k)
				if tabClick then tabClick() end
			end
			refreshControls()
		end
	end
end
if AegisRP_OptionsToggle then hooksecurefunc("AegisRP_OptionsToggle", addSection) end

SLASH_PPNEXT1 = "/ppnext"
SlashCmdList["PPNEXT"] = function(msg)
	msg = string.lower(string.match(msg or "", "^%s*(%S*)"))
	if msg == "help" then
		toggleHelp()
	elseif msg == "options" then
		if AegisRP_OptionsToggle and AegisRP_Settings then
			AegisRP_Settings.optLastTab = 2
			if AegisRP_OptionsFrame and AegisRP_OptionsFrame:IsShown() then AegisRP_OptionsFrame:Hide() end
			AegisRP_OptionsToggle()
		end
	elseif InCombatLockdown() then
		feedback("The button can't be shown or hidden in combat.", NOTE_R, NOTE_G, NOTE_B)
	else
		local on = not getters.shown()
		if msg == "show" then on = true elseif msg == "hide" then on = false end
		setters.shown(on)
		refreshControls()
	end
end

------------------------------------------------------------------------------
-- Events and timers
------------------------------------------------------------------------------

local started = false
local function start()
	if InCombatLockdown() then return end  -- logged in while fighting: done when it ends
	updateVisibility()
	if not isPaladin() then return end
	if not started then
		started = true
		title:HookScript("OnEnter", function()
			if collapseOn() then
				leftBarAt = nil
				setBarOpen(true)
			end
		end)
		hooksecurefunc("PallyPowerBuffBar_MouseUp", saveBarPos)
		hooksecurefunc("PallyPower_ScaleFrame", saveBarPos)
		if collapseOn() then setBarOpen(false) end
	end
	if PPNext_Settings.below == nil then
		PPNext_Settings.below = true
		applyLayout(true)
	else
		applyLayout()
	end
end

local events = CreateFrame("Frame")
for _, e in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_LOGOUT",
	"PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "GROUP_ROSTER_UPDATE" }) do
	events:RegisterEvent(e)
end
events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
events:SetScript("OnEvent", function(_, event, arg1, _, spellID)
	if event == "UNIT_SPELLCAST_SUCCEEDED" then
		if not pending then return end
		local step, age = pending.step, GetTime() - pending.at
		-- in combat even the spell can be hidden: then the first cast right after the click is ours
		local match
		if secret(spellID) then
			match = age < 0.6
		else
			local name = C_Spell.GetSpellName(spellID)
			match = age < 1.5 and not secret(name) and name == step.spell
		end
		if match then
			pending = nil
			noteCast(step)
		end
	elseif event == "ADDON_LOADED" then
		if arg1 == "PallyPowerNextForever" then loadTimers() end
	elseif event == "PLAYER_LOGOUT" then
		saveTimers()
	elseif event == "PLAYER_REGEN_DISABLED" then
		if collapseOn() then setBarOpen(false) end
		enterCombat()
	elseif event == "PLAYER_REGEN_ENABLED" then
		leaveCombat()
		start()
	elseif event == "GROUP_ROSTER_UPDATE" then
		if combat then combat.rosterChanged = true end
	else
		start()
	end
end)

local nextBar, shiftWasDown = 0, false
events:SetScript("OnUpdate", function()
	local now = GetTime()
	-- Shift changes what a click does: show it at once
	local shift = IsShiftKeyDown() and true or false
	if shift ~= shiftWasDown then shiftWasDown, nextRefresh = shift, 0 end
	if now >= nextRefresh and button:IsVisible() then
		nextRefresh = now + 1
		refreshButton()
		if GameTooltip:IsOwned(button) and button:IsMouseOver() then showTooltip() end
	end
	if now >= nextBar then
		nextBar = now + 0.1
		if started then updateBar(now) end
	end
	if tipFor and now >= tipAt then
		local f, show = tipFor, tipShow
		tipFor = nil
		if f:IsMouseOver() then show() end
	end
end)
