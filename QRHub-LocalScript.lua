--[[
	QRHub – LOCALSCRIPT VERZE (všechno v jednom LocalScriptu)
	===========================================================================
	KAM:  StarterPlayer > StarterPlayerScripts -> nový LocalScript -> vlož celý text.
	      Předchozí QRHub (Script i LocalScript) předtím smaž.

	POZOR: LocalScript běží jen v telefonu hráče. Krádež proto vidí jen on, server
	a ostatní hráči ne, a po odpojení zmizí. Opravdová krádež ve hře pro víc hráčů
	musí běžet na serveru – na to je verze QRHub.lua (Script + LocalScript).
]]

local Players = game:GetService("Players")
if not game:IsLoaded() then
	game.Loaded:Wait() -- ať už jsou načtené všechny base
end
local oldGui = Players.LocalPlayer:WaitForChild("PlayerGui"):FindFirstChild("QRHub")
if oldGui then
	oldGui:Destroy()
end

local QRHubClient, QRHubDemo -- panel a demo aréna, jsou níž

-- spojka místo RemoteEventu (ten v samotném LocalScriptu nefunguje)
local function newBridge()
	local bridge = { OnServerEvent = {}, OnClientEvent = {} }
	local toLogic, toPanel = {}, {}
	function bridge.OnServerEvent:Connect(handler)
		table.insert(toLogic, handler)
	end
	function bridge.OnClientEvent:Connect(handler)
		table.insert(toPanel, handler)
	end
	function bridge:FireServer(wanted)
		for _, handler in ipairs(toLogic) do
			task.defer(handler, Players.LocalPlayer, wanted)
		end
	end
	function bridge:FireClient(_, message)
		for _, handler in ipairs(toPanel) do
			task.defer(handler, message)
		end
	end
	return bridge
end

--==========================================================================
-- ČÁST 1/3 – LOGIKA A NASTAVENÍ
--==========================================================================
local function QRHub()
--[[
	QRHub – AUTO STEAL pro TVOJI VLASTNÍ Roblox hru            (serverová část)
	===========================================================================
	KAM:   ServerScriptService (celý objekt QRHub i s tím, co má uvnitř)
	TEST:  prázdný Baseplate -> vlož QRHub -> Play. Ve Studiu se samo postaví demo.

	Proč to běží na serveru: server jediný ví, co komu patří. Telefon hráče posílá
	jen „zapni / vypni“ a nic dalšího se od něj nepřijímá. V cizí hře tenhle skript
	nedělá nic, protože se na její server nedostane.

	Obsah:  1) Nastavení   2) Násobitele   3) Napojení na hru   4) Výběr cíle
	        5) Pravidla krádeže   6) Pohyb   7) Automatika   8) Start
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local PathfindingService = game:GetService("PathfindingService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

--------------------------------------------------------------------------
-- 1) NASTAVENÍ – všechno, co má smysl měnit, je tady
--------------------------------------------------------------------------
local CONFIG = {
	AllowedUserIds = {}, -- prázdné = QRHub mají všichni; jinak jen tahle UserId, např. { 123456 }
	Demo = true, -- demo aréna: JEN ve Studiu a jen když hra nemá žádnou base s tagem QRBase

	-- Výběr cíle:  hodnota = skutečný výdělek x ValueHorizon + cena x SellFactor
	ValueHorizon = 600, -- na kolik sekund dopředu se počítá výdělek
	SellFactor = 0.5, -- jakou část ceny hráč dostane při prodeji
	MutationAffectsPrice = false, -- násobí mutace i cenu?
	RescanDelay = 2, -- pauza, když není co krást (s)
	MaxEmptyScans = 15, -- po tolika prázdných hledáních se vypne
	MaxAttempts = 3, -- po tolika nepovedených pokusech se vypne

	-- Krádež
	StealRange = 9, -- z jaké dálky jde brainrota vzít (studs)
	StealHoldTime = 1.5, -- jak dlouho trvá sebrání (s)
	StandOff = 5, -- jak daleko od podstavce se postaví
	CarryHeight = 5, -- jak vysoko nad postavou se nese
	CarrySpeedFactor = 0.6, -- zpomalení s brainrotem
	GearWhileCarrying = false, -- smí hráč s brainrotem používat gear?

	-- Pohyb
	RootHeight = 3.2, -- výška HumanoidRootPart nad zemí
	FlyingGear = { -- název Toolu = rychlost letu (studs/s); nastav podle své hry
		["Flying Carpet"] = 60,
		["Witch's Broom"] = 70,
		["Cupid's Wings"] = 75,
		["Santa's Sleigh"] = 80,
	},
	CruiseHeight = 22, -- o kolik výš než start a cíl se letí
	PathRetries = 3, -- kolikrát se po zaseknutí hledá nová cesta
	StuckTime = 2, -- po kolika sekundách bez pohybu je postava „zaseknutá“

	-- Cloner: postaví klona u cíle a po SwapDelay s ním hráče prohodí
	Cloner = {
		Enabled = true,
		ToolName = "Quantum Cloner",
		MinRebirths = 7,
		AutoBuy = false, -- true = když ho hráč nemá, koupí se mu za Price
		Price = 3500000,
		SwapDelay = 3,
		Cooldown = 60,
	},
}

--------------------------------------------------------------------------
-- 2) NÁSOBITELE (mutace: hodnoty z průvodců, listopad 2026 – přepiš si je svými)
--------------------------------------------------------------------------
local MUTATIONS = {
	Gold = 1.25,
	Diamond = 1.5,
	Bloodrot = 2,
	Candy = 4,
	Lava = 6,
	Galaxy = 7,
	["Yin Yang"] = 7.5,
	Radioactive = 8.5,
	Cursed = 9,
	Rainbow = 10,
	Divine = 10,
	Cyber = 11,
	Phantom = 12,
	Crystal = 13,
	Eclipse = 14,
}

local TRAITS = { -- doplň traity ze své hry; neznámý trait výdělek nemění
	Taco = 3,
	Tie = 4.75,
}

local RARITY = {
	Common = 1,
	Rare = 2,
	Epic = 3,
	Legendary = 4,
	Mythic = 5,
	["Brainrot God"] = 6,
	Secret = 7,
	OG = 8,
}

--------------------------------------------------------------------------
-- 3) NAPOJENÍ NA HRU – jediné místo, které ví, jak má hra uložená data
--
--    Model s tagem QRBase
--      atributy: OwnerUserId (číslo), OwnerName (text), LockedUntil (serverový čas)
--      CollectZone          Part, kam se brainrot nosí
--      Entrance1, 2, 3      Party před vchodem do 1./2./3. patra (osa Z = ulička)
--      Slots                složka s podstavci (Party, atribut Floor, čelem do uličky)
--        └ Model s tagem QRBrainrot
--            atributy: DisplayName, BaseIncome, Price, Rarity, Mutation, Traits ("Taco,Tie")
--------------------------------------------------------------------------
local Game = {}
local reserved = {} -- podstavce, kam se může vracet nesený brainrot

local function now()
	return Workspace:GetServerTimeNow()
end

function Game.bases()
	local list = {}
	for _, base in ipairs(CollectionService:GetTagged("QRBase")) do
		if base:IsDescendantOf(Workspace) then
			table.insert(list, base)
		end
	end
	return list
end

function Game.baseOf(player)
	for _, base in ipairs(Game.bases()) do
		if base:GetAttribute("OwnerUserId") == player.UserId then
			return base
		end
	end
	return nil
end

function Game.isLocked(base)
	local lockedUntil = base:GetAttribute("LockedUntil")
	return type(lockedUntil) == "number" and lockedUntil > now()
end

function Game.slots(base)
	local folder = base:FindFirstChild("Slots")
	local list = folder and folder:GetChildren() or {}
	table.sort(list, function(a, b)
		return (tonumber(a.Name) or 0) < (tonumber(b.Name) or 0)
	end)
	return list
end

function Game.brainrotIn(slot)
	for _, child in ipairs(slot:GetChildren()) do
		if CollectionService:HasTag(child, "QRBrainrot") then
			return child
		end
	end
	return nil
end

function Game.freeSlot(base)
	for _, slot in ipairs(Game.slots(base)) do
		if not reserved[slot] and not Game.brainrotIn(slot) then
			return slot
		end
	end
	return nil
end

function Game.stat(player, name)
	local stats = player:FindFirstChild("leaderstats")
	local value = stats and stats:FindFirstChild(name)
	return value and value.Value or 0
end

function Game.spend(player, amount)
	local stats = player:FindFirstChild("leaderstats")
	local cash = stats and stats:FindFirstChild("Cash")
	if not cash or cash.Value < amount then
		return false
	end
	cash.Value = cash.Value - amount
	return true
end

function Game.describe(model, slot, base)
	local traits = {}
	for trait in string.gmatch(model:GetAttribute("Traits") or "", "[^,]+") do
		table.insert(traits, (string.gsub(trait, "^%s*(.-)%s*$", "%1")))
	end
	return {
		model = model,
		slot = slot,
		base = base,
		name = model:GetAttribute("DisplayName") or model.Name,
		income = tonumber(model:GetAttribute("BaseIncome")) or 0,
		price = tonumber(model:GetAttribute("Price")) or 0,
		rarity = model:GetAttribute("Rarity") or "Common",
		mutation = model:GetAttribute("Mutation"),
		traits = traits,
		floor = slot:GetAttribute("Floor") or 1,
		owner = base:GetAttribute("OwnerName") or "?",
	}
end

--------------------------------------------------------------------------
-- 4) VÝBĚR CÍLE
--------------------------------------------------------------------------

-- 1250000 -> "1.25M"
local function short(number)
	local units = { "", "K", "M", "B", "T", "Qa", "Qi" }
	local index = 1
	while number >= 1000 and index < #units do
		number = number / 1000
		index = index + 1
	end
	local text = string.gsub(string.format("%.2f", number), "%.?0+$", "")
	return text .. units[index]
end

-- výdělek = základ x (mutace + součet (trait - 1))
local function evaluate(info)
	local multiplier = MUTATIONS[info.mutation or ""] or 1
	for _, trait in ipairs(info.traits) do
		multiplier = multiplier + (TRAITS[trait] or 1) - 1
	end
	info.multiplier = multiplier
	info.realIncome = info.income * multiplier
	local price = info.price
	if CONFIG.MutationAffectsPrice then
		price = price * multiplier
	end
	info.value = info.realIncome * CONFIG.ValueHorizon + price * CONFIG.SellFactor
	info.rank = RARITY[info.rarity] or 0
	return info
end

-- vyšší hodnota > vyšší rarita > kratší cesta
local function isBetter(a, b)
	if a.value ~= b.value then
		return a.value > b.value
	end
	if a.rank ~= b.rank then
		return a.rank > b.rank
	end
	return a.distance < b.distance
end

local function chooseTarget(player, position, skipped)
	local best = nil
	for _, base in ipairs(Game.bases()) do
		local owner = base:GetAttribute("OwnerUserId") or 0
		if owner ~= 0 and owner ~= player.UserId and not Game.isLocked(base) then
			for _, slot in ipairs(Game.slots(base)) do
				local model = Game.brainrotIn(slot)
				if model and not skipped[model] then
					local info = evaluate(Game.describe(model, slot, base))
					info.distance = (slot.Position - position).Magnitude
					if info.value > 0 and (not best or isBetter(info, best)) then
						best = info
					end
				end
			end
		end
	end
	return best
end

--------------------------------------------------------------------------
-- 5) PRAVIDLA KRÁDEŽE – platí stejně, ať hráče vede automatika, nebo jde sám
--------------------------------------------------------------------------
local Rules = {}
local carrying = {} -- [hráč] = co zrovna nese

local function getContext(player)
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if humanoid and root and humanoid.Health > 0 then
		return { character = character, humanoid = humanoid, root = root }
	end
	return nil
end

local function weld(a, b, list)
	local joint = Instance.new("WeldConstraint")
	joint.Name = "QRHubWeld"
	joint.Part0 = a
	joint.Part1 = b
	joint.Parent = b
	table.insert(list, joint)
end

function Rules.canTake(player, info)
	if carrying[player] then
		return false, "Už jednoho neseš"
	end
	if info.model.Parent ~= info.slot then
		return false, "Cíl už tam není"
	end
	if Game.isLocked(info.base) then
		return false, "Base se zamkla"
	end
	return true, nil
end

function Rules.inRange(root, info)
	return (info.slot.Position - root.Position).Magnitude <= CONFIG.StealRange
end

-- vrátí modelu původní vlastnosti a postaví ho na podstavec
local function putOn(carry, slot)
	for _, joint in ipairs(carry.joints) do
		joint:Destroy()
	end
	for _, saved in ipairs(carry.parts) do
		saved.part.Anchored = saved.anchored
		saved.part.CanCollide = saved.canCollide
		saved.part.Massless = saved.massless
	end
	carry.model.Parent = slot
	carry.model:PivotTo(slot.CFrame * carry.offset)
end

local function endCarry(player, carry, result, why)
	carry.result = result
	carry.why = why
	carrying[player] = nil
	reserved[carry.homeSlot] = nil
	if carry.humanoid.Parent then
		carry.humanoid.WalkSpeed = carry.walkSpeed
	end
end

function Rules.giveBack(player, why)
	local carry = carrying[player]
	if carry then
		putOn(carry, carry.homeSlot)
		endCarry(player, carry, "lost", why)
	end
end

function Rules.deliver(player)
	local carry = carrying[player]
	local base = Game.baseOf(player)
	local slot = base and Game.freeSlot(base)
	if not carry or not slot then
		return false
	end
	putOn(carry, slot)
	endCarry(player, carry, "delivered", nil)
	return true
end

local function isInside(zone, position)
	local offset = zone.CFrame:PointToObjectSpace(position)
	return math.abs(offset.X) <= zone.Size.X / 2 + 1
		and math.abs(offset.Z) <= zone.Size.Z / 2 + 1
		and math.abs(offset.Y) <= 8
end

-- hlídá hráče, který něco nese: zásah = zpátky majiteli, vlastní zóna = doručeno
local function watchCarry(player, carry)
	while carrying[player] == carry do
		local ctx = getContext(player)
		if not ctx or ctx.humanoid ~= carry.humanoid then
			Rules.giveBack(player, "Postava zemřela, brainrot se vrátil")
		elseif ctx.humanoid.Health < carry.health then
			Rules.giveBack(player, "Dostal jsi zásah, brainrot se vrátil")
		else
			carry.health = ctx.humanoid.Health
			if not CONFIG.GearWhileCarrying and ctx.character:FindFirstChildOfClass("Tool") then
				ctx.humanoid:UnequipTools()
			end
			local base = Game.baseOf(player)
			local zone = base and base:FindFirstChild("CollectZone")
			if zone and isInside(zone, ctx.root.Position) then
				Rules.deliver(player)
			end
		end
		task.wait(0.15)
	end
end

-- jediné místo, kde brainrot opustí cizí base; všechny podmínky se ověřují znovu
function Rules.take(player, ctx, info)
	local allowed, why = Rules.canTake(player, info)
	if not allowed then
		return false, why
	end
	if not Rules.inRange(ctx.root, info) then
		return false, "Cíl je moc daleko"
	end
	local model = info.model
	local primary = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart", true)
	if not primary then
		return false, "Brainrot nemá žádný Part"
	end

	local carry = {
		model = model,
		homeSlot = info.slot,
		offset = info.slot.CFrame:ToObjectSpace(model:GetPivot()),
		humanoid = ctx.humanoid,
		health = ctx.humanoid.Health,
		walkSpeed = ctx.humanoid.WalkSpeed,
		parts = {},
		joints = {},
	}
	local connected = { [primary] = true } -- co už drží pohromadě (Motor6D animace), se nesvařuje
	for _, part in ipairs(primary:GetConnectedParts(true)) do
		connected[part] = true
	end
	ctx.humanoid:UnequipTools()
	model.Parent = Workspace
	model:PivotTo(ctx.root.CFrame * CFrame.new(0, CONFIG.CarryHeight, 0))
	for _, item in ipairs(model:GetDescendants()) do
		if item:IsA("BasePart") then
			table.insert(carry.parts, {
				part = item,
				anchored = item.Anchored,
				canCollide = item.CanCollide,
				massless = item.Massless,
			})
			item.CanCollide = false
			item.Massless = true
			if not connected[item] then
				weld(primary, item, carry.joints)
			end
		end
	end
	weld(ctx.root, primary, carry.joints)
	for _, saved in ipairs(carry.parts) do
		saved.part.Anchored = false -- až po svaření, ať nic nespadne
	end

	ctx.humanoid.WalkSpeed = carry.walkSpeed * CONFIG.CarrySpeedFactor
	reserved[info.slot] = true
	carrying[player] = carry
	task.spawn(watchCarry, player, carry)
	return true, nil
end

--------------------------------------------------------------------------
-- 6) POHYB (chůze, let, cloner). Každé čekání jde okamžitě přerušit.
--------------------------------------------------------------------------
local remote = newBridge() -- LocalScript verze: panel a logika se volají přímo

local sessions = {} -- [hráč] = běžící automatika
local clonerReadyAt = {}

local function report(session, phase, text, progress, final)
	if not session.active and not final then
		return -- dobíhající vlákno po vypnutí už do panelu nepíše
	end
	local info = session.target
	local target = nil
	if info then
		local detail = info.rarity
		if info.mutation then
			detail = detail .. " · " .. info.mutation
		end
		target = {
			name = info.name,
			income = "$" .. short(info.realIncome) .. "/s",
			detail = detail .. " · " .. info.floor .. ". patro",
		}
	end
	remote:FireClient(session.player, {
		on = session.active,
		phase = phase,
		text = text,
		progress = progress or 0,
		target = target,
	})
end

-- Kdo počítá fyziku postavy: za letu server, jinak hráčův telefon.
local function serverDrives() end -- LocalScript verze: postavu vede vždycky telefon hráče

-- vrátí důvod, proč skončit, nebo nil
local function interrupted(session, check)
	if not session.active then
		return "Vypnuto"
	end
	local ctx = session.ctx
	if ctx.humanoid.Health <= 0 or not ctx.root:IsDescendantOf(Workspace) then
		return "Postava zemřela"
	end
	return check and check() or nil
end

local function pause(session, seconds, check)
	local stopAt = os.clock() + seconds
	while os.clock() < stopAt do
		local why = interrupted(session, check)
		if why then
			return false, why
		end
		task.wait(0.1)
	end
	return true, nil
end

-- překážky = všechno pevné kromě postav a brainrotů
local function obstacleParams()
	local ignore = CollectionService:GetTagged("QRBrainrot")
	for _, player in ipairs(Players:GetPlayers()) do
		if player.Character then
			table.insert(ignore, player.Character)
		end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.RespectCanCollide = true
	return params
end

local function isClear(from, to, params)
	local direction = to - from
	if direction.Magnitude < 0.1 then
		return true
	end
	if direction.Magnitude > 1000 then -- delší Spherecast engine nedovolí
		return Workspace:Raycast(from, direction, params) == nil
	end
	return Workspace:Spherecast(from, 1.6, direction, params) == nil
end

-- místo v uličce před podstavcem, čelem k brainrotovi
local function standCFrame(info)
	local slot = info.slot
	local spot = slot.Position + slot.CFrame.LookVector * CONFIG.StandOff
	local hit = Workspace:Raycast(spot + Vector3.new(0, 3, 0), Vector3.new(0, -16, 0), obstacleParams())
	local ground = hit and hit.Position.Y or slot.Position.Y
	spot = Vector3.new(spot.X, ground + CONFIG.RootHeight, spot.Z)
	return CFrame.lookAt(spot, Vector3.new(slot.Position.X, spot.Y, slot.Position.Z))
end

---- chůze --------------------------------------------------------------
local function findPath(from, to)
	local path = PathfindingService:CreatePath({
		AgentRadius = 2,
		AgentHeight = 5,
		AgentCanJump = true,
		WaypointSpacing = 6,
	})
	local ok = pcall(function()
		path:ComputeAsync(from, to)
	end)
	if not ok or path.Status ~= Enum.PathStatus.Success then
		return nil
	end
	return path:GetWaypoints()
end

local function pathLength(waypoints)
	local length = 0
	for i = 2, #waypoints do
		length = length + (waypoints[i].Position - waypoints[i - 1].Position).Magnitude
	end
	return length
end

local STUCK = "Cesta je zablokovaná"

-- Projde jednu cestu a hlídá postup. Kráčí telefon hráče (dostane celou cestu najednou,
-- takže chůze necuká), nebo server, kdyby telefon neposlechl.
local function followPath(session, waypoints, byServer, phase, text, check)
	local player, ctx = session.player, session.ctx
	local humanoid, root = ctx.humanoid, ctx.root

	local function leave(ok, why)
		if session.active then
			if byServer then
				humanoid:MoveTo(root.Position)
				serverDrives(player, ctx, false)
			else
				remote:FireClient(player, { path = {} }) -- prázdná cesta = stůj
			end
		end
		return ok, why
	end

	if byServer then
		serverDrives(player, ctx, true)
	else
		local path = {}
		for index = 2, #waypoints do
			table.insert(path, {
				at = waypoints[index].Position,
				jump = waypoints[index].Action == Enum.PathWaypointAction.Jump,
			})
		end
		remote:FireClient(player, { path = path })
	end

	local index = 2
	while index <= #waypoints do
		local waypoint = waypoints[index]
		report(session, phase, text, index / #waypoints)
		if byServer then
			humanoid:MoveTo(waypoint.Position)
			if waypoint.Action == Enum.PathWaypointAction.Jump then
				humanoid.Jump = true
			end
		end
		local reach = math.max(1.8, humanoid.WalkSpeed * 0.12)
		local closest, lastProgress = math.huge, os.clock()
		local function distanceTo(point)
			local delta = point.Position - root.Position
			return math.abs(delta.Y) < 6 and Vector3.new(delta.X, 0, delta.Z).Magnitude or math.huge
		end
		while true do
			local why = interrupted(session, check)
			if why then
				return leave(false, why)
			end
			-- telefon může být o bod dva napřed, proto se zkouší i následující body
			local reached = nil
			for ahead = byServer and index or math.min(index + 2, #waypoints), index, -1 do
				if distanceTo(waypoints[ahead]) < reach then
					reached = ahead
					break
				end
			end
			if reached then
				index = reached + 1
				break
			end
			local distance = distanceTo(waypoint)
			if distance < closest - 0.5 then
				closest, lastProgress = distance, os.clock()
			elseif os.clock() - lastProgress > CONFIG.StuckTime then
				-- výskok a krok zpátky; nová cesta se pak hledá odjinud než z rohu
				local back = waypoints[index - 1].Position
				if byServer then
					humanoid:MoveTo(back)
					humanoid.Jump = true
				else
					remote:FireClient(player, { path = { { at = back, jump = true } } })
				end
				local free, reason = pause(session, 0.6, check)
				return leave(false, free and STUCK or reason)
			end
			task.wait(0.05)
		end
	end
	return leave(true, nil)
end

local function walk(session, goal, phase, text, check)
	for try = 1, CONFIG.PathRetries do
		local waypoints = findPath(session.ctx.root.Position, goal)
		local stop = interrupted(session, check) -- hledání cesty chvíli trvá, mezitím mohl hráč vypnout
		if stop then
			return false, stop
		end
		if not waypoints then
			return false, "Nevede tam cesta"
		end
		local ok, why = followPath(session, waypoints, try % 2 == 0, phase, text, check)
		if ok or why ~= STUCK then
			return ok, why
		end
	end
	return false, STUCK
end

---- let ----------------------------------------------------------------
local function findFlyingGear(player, ctx)
	local best, bestSpeed = nil, 0
	local function look(container)
		if container then
			for _, tool in ipairs(container:GetChildren()) do
				local speed = tool:IsA("Tool") and CONFIG.FlyingGear[tool.Name] or 0
				if speed > bestSpeed then
					best, bestSpeed = tool, speed
				end
			end
		end
	end
	look(ctx.character)
	look(player:FindFirstChildOfClass("Backpack"))
	return best, bestSpeed
end

-- nahoru -> nad vchod -> dolů ke vchodu správného patra -> uličkou -> k podstavci
local function findFlight(player, ctx, info, stand)
	local entrance = info.base:FindFirstChild("Entrance" .. info.floor)
	if not entrance then
		return nil
	end
	local door = entrance.Position
	local inside = entrance.CFrame:PointToObjectSpace(stand)
	local aisle = entrance.CFrame:PointToWorldSpace(Vector3.new(0, inside.Y, inside.Z))
	local params = obstacleParams()

	local starts = { ctx.root.Position }
	local home = Game.baseOf(player)
	for floor = 1, 3 do
		local exit = home and home:FindFirstChild("Entrance" .. floor)
		if exit then
			table.insert(starts, exit.Position) -- pod střechou: nejdřív ven vlastním vchodem
		end
	end

	for index, start in ipairs(starts) do
		for try = 1, 3 do
			local top = math.max(start.Y, door.Y) + CONFIG.CruiseHeight * (0.3 + 0.7 * try)
			local points = {
				Vector3.new(start.X, top, start.Z),
				Vector3.new(door.X, top, door.Z),
				door,
				aisle,
				stand,
			}
			if index > 1 then
				table.insert(points, 1, start)
			end
			local from, length, clear = ctx.root.Position, 0, true
			for _, point in ipairs(points) do
				if not isClear(from, point, params) then
					clear = false
					break
				end
				length = length + (point - from).Magnitude
				from = point
			end
			if clear then
				return points, length
			end
		end
	end
	return nil
end

local function startFlight(session, tool, speed)
	local ctx = session.ctx
	local root, humanoid = ctx.root, ctx.humanoid
	if tool.Parent ~= ctx.character then
		humanoid:EquipTool(tool)
	end

	local attachment = Instance.new("Attachment")
	attachment.Name = "QRHubFlight"
	attachment.Parent = root

	local mover = Instance.new("AlignPosition")
	mover.Name = "QRHubMover"
	mover.Mode = Enum.PositionAlignmentMode.OneAttachment
	mover.Attachment0 = attachment
	mover.MaxForce = math.huge
	mover.MaxVelocity = speed
	mover.Responsiveness = 80
	mover.Position = root.Position
	mover.Parent = root

	local turner = Instance.new("AlignOrientation")
	turner.Name = "QRHubTurner"
	turner.Mode = Enum.OrientationAlignmentMode.OneAttachment
	turner.Attachment0 = attachment
	turner.MaxTorque = math.huge
	turner.Responsiveness = 25
	turner.CFrame = root.CFrame.Rotation
	turner.Parent = root

	local mat = Instance.new("Part") -- koberec pod nohama, jen na pohled
	mat.Name = "QRHubMat"
	mat.Size = Vector3.new(5, 0.3, 4)
	mat.Color = Color3.fromRGB(139, 92, 246)
	mat.Material = Enum.Material.Fabric
	mat.CanCollide = false
	mat.CanTouch = false
	mat.CanQuery = false
	mat.Massless = true
	mat.CFrame = root.CFrame * CFrame.new(0, -3.2, 0)
	mat.Parent = ctx.character
	weld(root, mat, {})

	humanoid.PlatformStand = true

	serverDrives(session.player, ctx, true)
	local flight = { stopped = false }
	function flight.aim(point)
		mover.Position = point
		local flat = Vector3.new(point.X - root.Position.X, 0, point.Z - root.Position.Z)
		if flat.Magnitude > 1 then
			turner.CFrame = CFrame.lookAt(Vector3.new(0, 0, 0), flat)
		end
	end
	function flight.stop()
		if flight.stopped then
			return
		end
		flight.stopped = true
		mover:Destroy()
		turner:Destroy()
		attachment:Destroy()
		mat:Destroy()
		if humanoid.Parent then
			humanoid.PlatformStand = false
			humanoid:UnequipTools()
		end
		if root.Parent then
			root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
		end
		if session.player.Parent then
			serverDrives(session.player, ctx, false)
		end
	end
	session.flight = flight -- díky tomu let uklidí i vypnutí nebo chyba
	return flight
end

local function fly(session, points, length, tool, speed, text, check)
	local root = session.ctx.root
	local flight = startFlight(session, tool, speed)
	local done, lastReport = 0, 0
	for _, point in ipairs(points) do
		local leg = (point - root.Position).Magnitude
		local deadline = os.clock() + leg / speed * 2 + 3
		flight.aim(point)
		while true do
			local left = (point - root.Position).Magnitude
			if left < 2 then
				break
			end
			local why = interrupted(session, check)
			if not why and os.clock() > deadline then
				why = "Let se zasekl"
			end
			if why then
				flight.stop()
				return false, why
			end
			if os.clock() - lastReport > 0.25 then
				lastReport = os.clock()
				report(session, "travel", text, math.min(1, (done + leg - left) / length))
			end
			task.wait(0.05)
		end
		done = done + leg
	end
	flight.stop()
	return true, nil
end

---- cloner -------------------------------------------------------------
-- vrátí true / "buy" (jde koupit), nebo false a důvod, proč se přeskočí
local function clonerState(player, ctx)
	local cloner = CONFIG.Cloner
	if not cloner.Enabled then
		return false, "vypnutý v nastavení"
	end
	local rebirths = Game.stat(player, "Rebirths")
	if rebirths < cloner.MinRebirths then
		return false, "chce Rebirth " .. cloner.MinRebirths .. ", máš " .. rebirths
	end
	if (clonerReadyAt[player] or 0) > os.clock() then
		return false, "ještě se nabíjí"
	end
	local backpack = player:FindFirstChildOfClass("Backpack")
	if ctx.character:FindFirstChild(cloner.ToolName) or (backpack and backpack:FindFirstChild(cloner.ToolName)) then
		return true, nil
	end
	if not cloner.AutoBuy then
		return false, "nevlastníš ho"
	end
	if Game.stat(player, "Cash") < cloner.Price then
		return false, "nemáš na něj peníze"
	end
	return "buy", nil
end

local function makeGhost(character, cframe)
	local archivable = character.Archivable
	character.Archivable = true
	local ghost = character:Clone()
	character.Archivable = archivable
	if not ghost then
		return nil
	end
	ghost.Name = "QRHubClone"
	for _, item in ipairs(ghost:GetDescendants()) do
		if item:IsA("LuaSourceContainer") or item:IsA("Tool") then
			item:Destroy()
		elseif item:IsA("Humanoid") then
			item.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		elseif item:IsA("BasePart") then
			item.Anchored = true
			item.CanCollide = false
			item.CanTouch = false
			item.CanQuery = false
			if item.Name ~= "HumanoidRootPart" then
				item.Transparency = 0.5
			end
		end
	end
	ghost:PivotTo(cframe)
	ghost.Parent = Workspace
	return ghost
end

local function useCloner(session, cframe, text, check)
	local player, ctx, cloner = session.player, session.ctx, CONFIG.Cloner
	local state, why = clonerState(player, ctx)
	if not state then
		return false, "Cloner: " .. why
	end
	if state == "buy" then
		local backpack = player:FindFirstChildOfClass("Backpack")
		if not backpack or not Game.spend(player, cloner.Price) then
			return false, "Nákup Cloneru neprošel"
		end
		local tool = Instance.new("Tool")
		tool.Name = cloner.ToolName
		tool.RequiresHandle = false
		tool.Parent = backpack
	end

	local ghost = makeGhost(ctx.character, cframe)
	if not ghost then
		return false, "Klona se nepodařilo vytvořit"
	end
	local started = os.clock()
	local ok = true
	while ok and os.clock() - started < cloner.SwapDelay do
		report(session, "travel", text, (os.clock() - started) / cloner.SwapDelay)
		ok, why = pause(session, 0.25, check)
	end
	ghost:Destroy()
	if not ok then
		return false, why
	end
	clonerReadyAt[player] = os.clock() + cloner.Cooldown
	ctx.character:PivotTo(cframe)
	task.wait(0.1)
	if (ctx.root.Position - cframe.Position).Magnitude > CONFIG.StealRange then
		return false, "Prohození s klonem se nepovedlo" -- úspěch se hlásí, jen když opravdu nastal
	end
	return true, nil
end

---- plán: všechny dostupné způsoby seřazené od nejrychlejšího -----------
local function planTrip(session, info, check)
	local player, ctx = session.player, session.ctx
	local options = {}
	local stand = standCFrame(info)
	local spot = stand.Position

	local tool, speed = findFlyingGear(player, ctx)
	if tool then
		local points, length = findFlight(player, ctx, info, spot)
		if points then
			local text = "Letím k base: " .. info.owner
			table.insert(options, {
				kind = "fly",
				time = length / speed + #points * 0.15,
				go = function()
					return fly(session, points, length, tool, speed, text, check)
				end,
			})
		end
	end

	if clonerState(player, ctx) then
		table.insert(options, {
			kind = "clone",
			time = CONFIG.Cloner.SwapDelay + 0.2,
			go = function()
				return useCloner(session, stand, "Klon se připravuje u cíle", check)
			end,
		})
	end

	local waypoints = findPath(ctx.root.Position, spot)
	if waypoints then
		table.insert(options, {
			kind = "walk",
			time = pathLength(waypoints) / math.max(1, ctx.humanoid.WalkSpeed),
			go = function()
				return walk(session, spot, "travel", "Jdu k base: " .. info.owner, check)
			end,
		})
	end

	table.sort(options, function(a, b)
		return a.time < b.time
	end)
	return options
end

--------------------------------------------------------------------------
-- 7) AUTOMATIKA:  hledání -> cesta -> krádež -> návrat -> OFF
--------------------------------------------------------------------------
local function travelTo(session, info, check)
	local options = planTrip(session, info, check)
	if #options == 0 then
		return false, "K cíli nevede žádná cesta"
	end
	local why = nil
	for _, option in ipairs(options) do
		local stop = interrupted(session, check)
		if stop then
			return false, stop -- vypnuto nebo cíl zmizel: jiný způsob dopravy nepomůže
		end
		local ok
		ok, why = option.go()
		if ok then
			return true, nil
		end
	end
	return false, why
end

local function steal(session, info, check)
	local started = os.clock()
	while true do
		local why = interrupted(session, check)
		if why then
			return false, why
		end
		if not Rules.inRange(session.ctx.root, info) then
			return false, "Cíl je moc daleko"
		end
		local progress = (os.clock() - started) / CONFIG.StealHoldTime
		if progress >= 1 then
			return Rules.take(session.player, session.ctx, info)
		end
		report(session, "steal", "Beru ho…", progress)
		task.wait(0.1)
	end
end

local function bringHome(session)
	local player = session.player
	local carry = carrying[player]
	local base = Game.baseOf(player)
	local zone = base and base:FindFirstChild("CollectZone")
	if not carry then
		return false, "Brainrota už nemáš"
	end
	if not zone then
		return false, "Tvoje base nemá CollectZone"
	end
	local function finished()
		return carry.result
	end
	local goal = zone.Position + Vector3.new(0, CONFIG.RootHeight, 0)
	local _, why = walk(session, goal, "return", "Nesu ho domů", finished)
	pause(session, 1, finished) -- pravidla hry kontrolují zónu každých 0,15 s
	if carry.result == "delivered" then
		return true, nil
	end
	return false, carry.why or why or "Doručení se nepovedlo"
end

local function attempt(session, info)
	local function targetGone()
		local _, why = Rules.canTake(session.player, info)
		return why
	end
	local ok, why = travelTo(session, info, targetGone)
	if ok then
		ok, why = steal(session, info, targetGone)
	end
	if ok then
		ok, why = bringHome(session)
	end
	return ok, why
end

-- vrátí text a fázi, se kterou automatika skončila
local function runSession(session)
	local player = session.player
	local skipped, emptyScans, failures = {}, 0, 0

	while session.active do
		local ctx = getContext(player)
		local base = Game.baseOf(player)
		if not ctx then
			return "Postava není ve hře", "stopped"
		end
		if not base then
			return "Nemáš vlastní base", "stopped"
		end
		if ctx.humanoid.Sit then
			return "Nejdřív vstaň", "stopped"
		end
		session.ctx = ctx

		local info = nil
		if not carrying[player] then
			if not Game.freeSlot(base) then
				return "Máš plnou base", "stopped"
			end
			session.target = nil
			report(session, "scan", "Hledám nejlepší cíl…")
			info = chooseTarget(player, ctx.root.Position, skipped)
		end

		if info or carrying[player] then
			local ok, why
			if info then
				session.target = info
				ok, why = attempt(session, info)
			else
				ok, why = bringHome(session) -- zapnuto s brainrotem v ruce
			end
			if session.active then
				if ok then
					return "Hotovo, je tvůj!", "done"
				end
				failures = failures + 1
				if info then
					skipped[info.model] = true -- na stejný cíl se nezkouší dokola
				end
				if failures >= CONFIG.MaxAttempts then
					return why, "stopped"
				end
				report(session, "scan", why)
				pause(session, 1)
			end
		else
			emptyScans = emptyScans + 1
			if emptyScans >= CONFIG.MaxEmptyScans then
				return "Teď není co krást", "stopped"
			end
			skipped = {}
			report(session, "scan", "Není co krást, čekám…")
			pause(session, CONFIG.RescanDelay)
		end
	end
	return "Vypnuto", "off"
end

local function stopAuto(player, text, phase)
	local session = sessions[player]
	if not session then
		return
	end
	sessions[player] = nil
	session.active = false -- smyčky to uvidí do 0,1 s a samy skončí
	if session.flight then
		session.flight.stop()
	end
	local ctx = session.ctx
	if ctx and ctx.humanoid.Parent and ctx.root:IsDescendantOf(Workspace) then
		ctx.humanoid:MoveTo(ctx.root.Position)
		if player.Parent then
			serverDrives(player, ctx, false)
		end
	end
	if player.Parent then
		player:SetAttribute("QRHubActive", nil)
		report(session, phase, text, phase == "done" and 1 or 0, true)
	end
end

local function startAuto(player)
	if sessions[player] then
		return
	end
	local session = { player = player, active = true }
	sessions[player] = session
	player:SetAttribute("QRHubActive", true) -- pro tvůj anti-cheat: tohohle hráče teď vede server
	task.spawn(function()
		local ok, text, phase = pcall(runSession, session)
		if not ok then
			warn("[QRHub] " .. tostring(text))
			text, phase = "Chyba, podívej se do Output", "stopped"
		end
		if sessions[player] == session then
			stopAuto(player, text, phase)
		end
	end)
end

--------------------------------------------------------------------------
-- 8) START
--------------------------------------------------------------------------
local lastStart = {}

local function isAllowed(player)
	if #CONFIG.AllowedUserIds == 0 then
		return true
	end
	for _, id in ipairs(CONFIG.AllowedUserIds) do
		if id == player.UserId then
			return true
		end
	end
	return false
end

remote.OnServerEvent:Connect(function(player, wanted)
	if wanted == false then
		stopAuto(player, "Vypnuto", "off") -- vypnout jde vždycky a hned
	elseif wanted == true and isAllowed(player) and not sessions[player] then
		if os.clock() - (lastStart[player] or -1) >= 0.5 then
			lastStart[player] = os.clock()
			startAuto(player)
		else
			remote:FireClient(player, { on = false, phase = "off", text = "Moc rychle, zkus to znovu", progress = 0 })
		end
	end
end)

local function onPlayer(player)
	player.CharacterRemoving:Connect(function()
		Rules.giveBack(player, "Postava zemřela, brainrot se vrátil")
		stopAuto(player, "Postava zemřela", "stopped")
	end)
	if not isAllowed(player) then
		return
	end
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if playerGui and not playerGui:FindFirstChild("QRHub") then
		local gui = Instance.new("ScreenGui")
		gui.Name = "QRHub"
		gui.ResetOnSpawn = false
		gui.DisplayOrder = 20
		gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		gui.Parent = playerGui
		task.spawn(QRHubClient, gui, remote)
	end
end

if #Game.bases() == 0 then
	if CONFIG.Demo and RunService:IsStudio() then
		QRHubDemo(Game, evaluate)
	else
		warn("[QRHub] Ve hře není žádná base s tagem QRBase. Jak hru napojit, je popsané v sekci 3.")
	end
end

task.spawn(onPlayer, Players.LocalPlayer)

Players.PlayerRemoving:Connect(function(player)
	Rules.giveBack(player, "Hráč odešel")
	stopAuto(player, "Hráč odešel", "off")
	lastStart[player] = nil
	clonerReadyAt[player] = nil
end)
end

--==========================================================================
-- ČÁST 2/3 – PANEL
--==========================================================================
function QRHubClient(gui, remote)
--[[
	QRHub – panel na obrazovce (LocalScript). Kreslí, posílá „zapni / vypni“ a projde
	cestu, kterou dostane od serveru. O cíli, krádeži i doručení rozhoduje jen server.
	Do hráčova PlayerGui ho dává sám skript QRHub.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")


local TEXT = { -- všechny nápisy panelu na jednom místě
	title = "QRHub",
	button = "AUTO STEAL",
	on = "ON",
	off = "OFF",
	ready = "Připraveno",
	hint = "Klepni a najdu nejlepší cíl",
	starting = "Zapínám…",
	stopping = "Vypínám…",
}

local COLOR = {
	night = Color3.fromRGB(23, 16, 43),
	plum = Color3.fromRGB(45, 27, 84),
	row = Color3.fromRGB(58, 37, 104),
	violet = Color3.fromRGB(146, 98, 255),
	gold = Color3.fromRGB(255, 201, 74),
	coral = Color3.fromRGB(255, 122, 112),
	text = Color3.fromRGB(246, 241, 255),
	soft = Color3.fromRGB(184, 170, 219),
	idle = Color3.fromRGB(96, 78, 146),
}

local CARD = Vector2.new(228, 160)
local BUBBLE = 46

local function make(class, properties, parent)
	local object = Instance.new(class)
	for name, value in pairs(properties) do
		object[name] = value
	end
	object.Parent = parent
	return object
end

local function round(parent, radius)
	return make("UICorner", { CornerRadius = UDim.new(0, radius) }, parent)
end

local function tween(object, seconds, goal, style, direction)
	local info = TweenInfo.new(seconds, style or Enum.EasingStyle.Quint, direction or Enum.EasingDirection.Out)
	local animation = TweenService:Create(object, info, goal)
	animation:Play()
	return animation
end

local function gradient(parent, from, to, rotation)
	return make("UIGradient", { Color = ColorSequence.new(from, to), Rotation = rotation or 0 }, parent)
end

local function label(parent, text, size, font, color, position, area, align)
	return make("TextLabel", {
		BackgroundTransparency = 1,
		Font = font,
		Text = text,
		TextSize = size,
		TextColor3 = color,
		TextXAlignment = align or Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = position,
		Size = area,
	}, parent)
end

--------------------------------------------------------------------------
-- Znak: malý QR kód. Když automatika běží, přejíždí po něm skenovací linka.
--------------------------------------------------------------------------
local function makeGlyph(parent, position)
	local glyph = make("Frame", {
		Name = "Glyph",
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Position = position,
		Size = UDim2.fromOffset(22, 22),
	}, parent)
	local function pixel(x, y, size, color)
		return make("Frame", {
			BackgroundColor3 = color,
			BorderSizePixel = 0,
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(size, size),
		}, glyph)
	end
	for _, corner in ipairs({ { 0, 0 }, { 13, 0 }, { 0, 13 } }) do
		local frame = pixel(corner[1], corner[2], 9, COLOR.gold)
		round(frame, 2)
		pixel(corner[1] + 2, corner[2] + 2, 5, COLOR.night)
		pixel(corner[1] + 3, corner[2] + 3, 3, COLOR.gold)
	end
	for _, dot in ipairs({ { 13, 13 }, { 19, 13 }, { 16, 16 }, { 13, 19 }, { 19, 19 } }) do
		pixel(dot[1], dot[2], 3, COLOR.violet)
	end
	local beam = make("Frame", {
		Name = "Beam",
		BackgroundColor3 = COLOR.text,
		BorderSizePixel = 0,
		Position = UDim2.fromScale(0, 0),
		Size = UDim2.new(1, 0, 0, 2),
		Visible = false,
	}, glyph)
	local sweep = TweenService:Create(
		beam,
		TweenInfo.new(0.9, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Position = UDim2.new(0, 0, 1, -2) }
	)
	return function(running)
		beam.Visible = running
		if running then
			sweep:Play()
		else
			sweep:Cancel()
			beam.Position = UDim2.fromScale(0, 0)
		end
	end
end

--------------------------------------------------------------------------
-- Karta
--------------------------------------------------------------------------
local card = make("Frame", {
	Name = "Card",
	Active = true,
	BackgroundColor3 = Color3.new(1, 1, 1),
	BorderSizePixel = 0,
	Size = UDim2.fromOffset(CARD.X, CARD.Y),
}, gui)
round(card, 16)
gradient(card, COLOR.plum, COLOR.night, 60)
local cardScale = make("UIScale", { Scale = 0 }, card)
local cardEdge = make("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1.5, Transparency = 0.25 }, card)
local edgeGradient = gradient(cardEdge, COLOR.violet, COLOR.gold, 30)

local header = make("Frame", {
	Name = "Header",
	Active = true,
	BackgroundTransparency = 1,
	Size = UDim2.new(1, -44, 0, 42),
}, card)
local scanCard = makeGlyph(header, UDim2.fromOffset(12, 10))
label(header, TEXT.title, 17, Enum.Font.GothamBold, COLOR.text, UDim2.fromOffset(43, 0), UDim2.new(1, -43, 1, 0))

local minimize = make("TextButton", {
	Name = "Minimize",
	AnchorPoint = Vector2.new(1, 0),
	AutoButtonColor = false,
	BackgroundTransparency = 1,
	Position = UDim2.new(1, 0, 0, 0),
	Size = UDim2.fromOffset(44, 42), -- velká dotyková plocha, malá čárka
	Text = "",
}, card)
local dash = make("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundColor3 = COLOR.soft,
	BorderSizePixel = 0,
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(14, 3),
}, minimize)
round(dash, 2)

-- hlavní tlačítko: klepnout jde na celý řádek
local toggle = make("TextButton", {
	Name = "AutoSteal",
	AnchorPoint = Vector2.new(0.5, 0.5),
	AutoButtonColor = false,
	BackgroundColor3 = COLOR.row,
	BorderSizePixel = 0,
	Position = UDim2.new(0.5, 0, 0, 65),
	Size = UDim2.new(1, -20, 0, 46),
	Text = "",
}, card)
round(toggle, 12)
local toggleScale = make("UIScale", { Scale = 1 }, toggle)
label(toggle, TEXT.button, 14, Enum.Font.GothamBold, COLOR.text, UDim2.fromOffset(14, 0), UDim2.new(1, -84, 1, 0))
local flash = make("Frame", {
	Name = "Flash",
	BackgroundColor3 = COLOR.gold,
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	Size = UDim2.fromScale(1, 1),
}, toggle)
round(flash, 12)

local switch = make("Frame", {
	Name = "Switch",
	AnchorPoint = Vector2.new(1, 0.5),
	BackgroundColor3 = COLOR.idle,
	BorderSizePixel = 0,
	Position = UDim2.new(1, -10, 0.5, 0),
	Size = UDim2.fromOffset(58, 28),
}, toggle)
round(switch, 14)
local switchText = make("TextLabel", {
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	Text = TEXT.off,
	TextColor3 = COLOR.text,
	TextSize = 11,
	Position = UDim2.fromOffset(25, 0),
	Size = UDim2.new(0, 28, 1, 0),
}, switch)
local knob = make("Frame", {
	Name = "Knob",
	AnchorPoint = Vector2.new(0, 0.5),
	BackgroundColor3 = COLOR.text,
	BorderSizePixel = 0,
	Position = UDim2.new(0, 3, 0.5, 0),
	Size = UDim2.fromOffset(22, 22),
}, switch)
round(knob, 11)

-- stav: co se právě děje, koho loví, kolik vydělává a jaký je
local status = label(card, TEXT.ready, 12, Enum.Font.GothamMedium, COLOR.text, UDim2.fromOffset(14, 95), UDim2.new(1, -28, 0, 16))
local targetName = label(card, TEXT.hint, 11, Enum.Font.Gotham, COLOR.soft, UDim2.fromOffset(14, 112), UDim2.new(1, -28, 0, 14))
local targetIncome = label(
	card,
	"",
	11,
	Enum.Font.GothamBold,
	COLOR.gold,
	UDim2.new(1, -84, 0, 112),
	UDim2.fromOffset(70, 14),
	Enum.TextXAlignment.Right
)
local targetDetail = label(card, "", 10, Enum.Font.Gotham, COLOR.soft, UDim2.fromOffset(14, 126), UDim2.new(1, -28, 0, 14))
local track = make("Frame", {
	Name = "Track",
	BackgroundColor3 = COLOR.row,
	BorderSizePixel = 0,
	Position = UDim2.new(0, 14, 1, -13),
	Size = UDim2.new(1, -28, 0, 4),
}, card)
round(track, 2)
local bar = make("Frame", {
	Name = "Bar",
	BackgroundColor3 = Color3.new(1, 1, 1),
	BorderSizePixel = 0,
	Size = UDim2.fromScale(0, 1),
}, track)
round(bar, 2)
gradient(bar, COLOR.violet, COLOR.gold, 0)

--------------------------------------------------------------------------
-- Bublina (minimalizovaný panel)
--------------------------------------------------------------------------
local bubble = make("Frame", {
	Name = "Bubble",
	Active = true,
	BackgroundColor3 = COLOR.night,
	BorderSizePixel = 0,
	Size = UDim2.fromOffset(BUBBLE, BUBBLE),
	Visible = false,
}, gui)
round(bubble, 15)
local bubbleScale = make("UIScale", { Scale = 0 }, bubble)
local bubbleEdge = make("UIStroke", { Color = COLOR.violet, Thickness = 2 }, bubble)
local scanBubble = makeGlyph(bubble, UDim2.fromOffset(12, 12))

--------------------------------------------------------------------------
-- Velikost podle displeje, posouvání, minimalizace
--------------------------------------------------------------------------
local scale = 1
local open = true
local placed = false

local function clamp(value, low, high)
	return math.max(low, math.min(math.max(low, high), value))
end

local function place(frame, x, y)
	local screen = gui.AbsoluteSize
	local width, height = frame.Size.X.Offset * scale, frame.Size.Y.Offset * scale
	frame.Position = UDim2.fromOffset(clamp(x, 6, screen.X - width - 6), clamp(y, 6, screen.Y - height - 6))
end

local function fitScreen()
	local screen = gui.AbsoluteSize
	if screen.X < 1 or screen.Y < 1 then
		return
	end
	scale = clamp(math.min(screen.X / 780, screen.Y / 380), 0.82, 1.3)
	if not placed then
		placed = true
		place(card, screen.X, 12) -- vpravo nahoře: mimo joystick i tlačítko skoku
		tween(cardScale, 0.45, { Scale = scale }, Enum.EasingStyle.Back)
	else
		cardScale.Scale = open and scale or 0
		bubbleScale.Scale = open and 0 or scale
		place(card, card.Position.X.Offset, card.Position.Y.Offset)
	end
	place(bubble, bubble.Position.X.Offset, bubble.Position.Y.Offset)
end

-- posouvání prstem i myší; krátké klepnutí bez pohybu zavolá onTap
local function draggable(handle, frame, onTap)
	local held, startInput, startX, startY, moved = nil, nil, 0, 0, false
	handle.InputBegan:Connect(function(input)
		local kind = input.UserInputType
		if held or (kind ~= Enum.UserInputType.MouseButton1 and kind ~= Enum.UserInputType.Touch) then
			return
		end
		held, startInput, moved = input, input.Position, false
		startX, startY = frame.Position.X.Offset, frame.Position.Y.Offset
		local connection
		connection = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End or input.UserInputState == Enum.UserInputState.Cancel then
				connection:Disconnect()
				held = nil
				if onTap and not moved then
					onTap()
				end
			end
		end)
	end)
	UserInputService.InputChanged:Connect(function(input)
		if not held then
			return
		end
		local sameFinger = input == held
		local mouse = held.UserInputType == Enum.UserInputType.MouseButton1
			and input.UserInputType == Enum.UserInputType.MouseMovement
		if not sameFinger and not mouse then
			return -- jiný prst, třeba na joysticku
		end
		local delta = input.Position - startInput
		if moved or delta.Magnitude > 8 then
			moved = true
			place(frame, startX + delta.X, startY + delta.Y)
		end
	end)
end

local function setOpen(value)
	if open == value then
		return
	end
	open = value
	local from, to = card, bubble
	local fromScale, toScale = cardScale, bubbleScale
	if open then
		from, to, fromScale, toScale = bubble, card, bubbleScale, cardScale
	end
	-- pravé horní rohy karty a bubliny na sebe sedí
	local x = from.Position.X.Offset + (from.Size.X.Offset - to.Size.X.Offset) * scale
	place(to, x, from.Position.Y.Offset)
	to.Visible = true
	tween(toScale, 0.35, { Scale = scale }, Enum.EasingStyle.Back)
	local shrink = tween(fromScale, 0.2, { Scale = 0 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	shrink.Completed:Connect(function(state)
		if state == Enum.PlaybackState.Completed then
			from.Visible = false
		end
	end)
end

--------------------------------------------------------------------------
-- Chůze po cestě ze serveru. Novější cesta ruší starší, prázdná = stůj.
--------------------------------------------------------------------------
local walkNumber = 0

local function followPath(path)
	walkNumber = walkNumber + 1
	local mine = walkNumber
	local character = Players.LocalPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root then
		return
	end
	for _, step in ipairs(path) do
		humanoid:MoveTo(step.at)
		if step.jump then
			humanoid.Jump = true
		end
		local reach = math.max(1, humanoid.WalkSpeed * 0.06)
		local giveUp = os.clock() + 6
		while os.clock() < giveUp do
			if mine ~= walkNumber or humanoid.Health <= 0 then
				return
			end
			local delta = step.at - root.Position
			if Vector3.new(delta.X, 0, delta.Z).Magnitude < reach then
				break
			end
			task.wait()
		end
	end
	humanoid:MoveTo(root.Position)
end

--------------------------------------------------------------------------
-- Stav ze serveru -> obrazovka
--------------------------------------------------------------------------
local running = false

local function showSwitch(on)
	tween(knob, 0.25, { Position = on and UDim2.new(1, -25, 0.5, 0) or UDim2.new(0, 3, 0.5, 0) })
	tween(switch, 0.25, { BackgroundColor3 = on and COLOR.gold or COLOR.idle })
	switchText.Text = on and TEXT.on or TEXT.off
	switchText.TextColor3 = on and COLOR.night or COLOR.text
	switchText.Position = UDim2.fromOffset(on and 5 or 25, 0)
	tween(bubbleEdge, 0.25, { Color = on and COLOR.gold or COLOR.violet })
	scanCard(on)
	scanBubble(on)
end

local function show(state)
	if state.on ~= running then
		running = state.on
		showSwitch(running)
		if not running then
			followPath({})
		end
	end
	status.Text = state.text
	if state.phase == "stopped" then
		status.TextColor3 = COLOR.coral
	elseif state.phase == "done" then
		status.TextColor3 = COLOR.gold
	else
		status.TextColor3 = COLOR.text
	end
	local target = state.target
	targetName.Size = UDim2.new(1, target and -104 or -28, 0, 14)
	targetName.Text = target and target.name or TEXT.hint
	targetName.TextColor3 = target and COLOR.text or COLOR.soft
	targetIncome.Text = target and target.income or ""
	targetDetail.Text = target and target.detail or ""
	tween(bar, 0.25, { Size = UDim2.fromScale(clamp(state.progress, 0, 1), 1) }, Enum.EasingStyle.Linear)
end

remote.OnClientEvent:Connect(function(message)
	if message.path then
		followPath(message.path)
	else
		show(message)
	end
end)

toggle.Activated:Connect(function()
	toggleScale.Scale = 0.95
	tween(toggleScale, 0.3, { Scale = 1 }, Enum.EasingStyle.Back)
	flash.BackgroundTransparency = 0.6
	tween(flash, 0.4, { BackgroundTransparency = 1 })
	status.Text = running and TEXT.stopping or TEXT.starting
	status.TextColor3 = COLOR.soft
	if running then
		followPath({}) -- zastaví hned, ještě než odpoví server
	end
	remote:FireServer(not running)
end)

minimize.Activated:Connect(function()
	setOpen(false)
end)
draggable(header, card)
draggable(bubble, bubble, function()
	setOpen(true)
end)

gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitScreen)
fitScreen()

-- pomalé přelévání fialové do zlaté po okraji karty
TweenService:Create(
	edgeGradient,
	TweenInfo.new(6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
	{ Rotation = 210 }
):Play()
end

--==========================================================================
-- ČÁST 3/3 – DEMO ARÉNA
--==========================================================================
QRHubDemo = (function()
--[[
	QRHub – demo aréna (jen pro zkoušení ve Studiu)
	Postaví 6 basí se dvěma patry, boty s brainroty, dá hráči koberec, cloner a peníze.
	Zároveň je to živá ukázka, jak mají vypadat base a brainroti pro napojení (sekce 3).
	Až bude QRHub napojený na tvoji hru, můžeš tenhle modul smazat.
]]

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local ORIGIN = CFrame.new(0, 300, 0) -- vysoko nad mapou, ať nic nepřekáží
local FLOOR = { 0.4, 16.4 } -- výška podlahy 1. a 2. patra
local START = { Rebirths = 7, Cash = 5000000 }

local RARITY_COLOR = {
	Common = Color3.fromRGB(120, 200, 120),
	Rare = Color3.fromRGB(80, 160, 255),
	Epic = Color3.fromRGB(180, 90, 255),
	Legendary = Color3.fromRGB(255, 190, 60),
	Mythic = Color3.fromRGB(255, 80, 90),
	["Brainrot God"] = Color3.fromRGB(255, 120, 220),
	Secret = Color3.fromRGB(60, 60, 75),
	OG = Color3.fromRGB(255, 225, 120),
}

-- jméno, rarita, cena, výdělek/s, mutace, traity, patro
local BOTS = {
	{ "Bot Karel", {
		{ "Rohlíček Rolíček", "Common", 25, 1, nil, nil, 1 },
		{ "Knedlík Turbo", "Rare", 4000, 30, "Gold", nil, 1 },
		{ "Utopenec Kapitán", "Legendary", 250000, 1200, "Diamond", nil, 2 },
	} },
	{ "Bot Jarmila", {
		{ "Smažák Šampion", "Epic", 30000, 220, nil, "Taco", 1 },
		{ "Tvarůžek Titán", "Brainrot God", 15000000, 60000, nil, nil, 2 },
		{ "Knedlík Turbo", "Rare", 4000, 30, nil, nil, 1 },
	} },
	{ "Bot Standa", {
		-- nejdražší na serveru, ale bez mutace: nejlepší cíl to NENÍ
		{ "Zlatý Párek", "OG", 400000000, 900000, nil, nil, 1 },
		{ "Rohlíček Rolíček", "Common", 25, 1, "Rainbow", nil, 1 },
	} },
	{ "Bot Vlasta", {
		-- levnější, ale Rainbow + Taco = 12x: skutečně nejlepší cíl
		{ "Bramborák Blackhole", "Secret", 150000000, 250000, "Rainbow", "Taco", 2 },
		{ "Smažák Šampion", "Epic", 30000, 220, "Candy", nil, 1 },
	} },
	{ "Bot Ferda", {
		{ "Svíčková Strašidla", "Mythic", 1500000, 9000, "Galaxy", "Taco,Tie", 1 },
		{ "Utopenec Kapitán", "Legendary", 250000, 1200, nil, nil, 2 },
	} },
}

local function make(class, properties, parent)
	local object = Instance.new(class)
	for name, value in pairs(properties) do
		object[name] = value
	end
	object.Parent = parent
	return object
end

local function block(parent, name, size, cframe, color, extra)
	local part = make("Part", {
		Name = name,
		Anchored = true,
		Size = size,
		CFrame = cframe,
		Color = color,
		Material = Enum.Material.SmoothPlastic,
		TopSurface = Enum.SurfaceType.Smooth,
		BottomSurface = Enum.SurfaceType.Smooth,
	})
	for property, value in pairs(extra or {}) do
		part[property] = value
	end
	part.Parent = parent
	return part
end

local function sign(parent, height, lines)
	local board = make("BillboardGui", {
		Name = "Label",
		Size = UDim2.new(9, 0, 1.3 * #lines, 0),
		StudsOffsetWorldSpace = Vector3.new(0, height, 0),
		MaxDistance = 140,
		LightInfluence = 0,
	}, parent)
	for index, line in ipairs(lines) do
		make("TextLabel", {
			Name = "Line" .. index,
			BackgroundTransparency = 1,
			Position = UDim2.fromScale(0, (index - 1) / #lines),
			Size = UDim2.fromScale(1, 1 / #lines),
			Font = Enum.Font.GothamBold,
			Text = line[1],
			TextColor3 = line[2],
			TextScaled = true,
			TextStrokeTransparency = 0.4,
		}, board)
	end
	return board
end

local function buildBase(arena, cframe, ownerId, ownerName)
	local base = make("Model", { Name = "Base_" .. ownerName })
	local wall = Color3.fromRGB(70, 45, 120)
	local floor = Color3.fromRGB(112, 84, 176)
	local gold = Color3.fromRGB(255, 201, 74)
	local hidden = { Transparency = 1, CanCollide = false, CanQuery = false, CanTouch = false }

	local function put(name, x, y, z, sx, sy, sz, color, extra)
		return block(base, name, Vector3.new(sx, sy, sz), cframe * CFrame.new(x, y, z), color, extra)
	end

	-- čelo base míří do ulice (-Z), dovnitř se jde po +Z
	put("Floor1", 0, 0.2, 22, 40, 0.4, 44, floor)
	put("Floor2", 4, 15.9, 22, 32, 1, 44, floor)
	put("Floor2Back", -16, 15.9, 40, 8, 1, 8, floor)
	put("WallLeft", -20.5, 16.2, 22, 1, 32.4, 44, wall)
	put("WallRight", 20.5, 16.2, 22, 1, 32.4, 44, wall)
	put("WallBack", 0, 16.2, 44.5, 42, 32.4, 1, wall)
	put("Roof", 0, 32.9, 22, 42, 1, 45, gold)

	-- rampa do 2. patra: 32 studs délka, 16 výška (27°)
	local angle = math.atan(16 / 32)
	block(
		base,
		"Ramp",
		Vector3.new(8, 1, math.sqrt(32 * 32 + 16 * 16)),
		cframe
			* CFrame.new(-16, 8.4 - 0.5 * math.cos(angle), 20 + 0.5 * math.sin(angle))
			* CFrame.Angles(-angle, 0, 0),
		gold
	)

	put("RampRail", -11.75, 17.9, 17.5, 0.5, 3, 35, gold) -- zábradlí, ať se nejde z rampy zkratkou

	put("CollectZone", 4, 0.5, 2.5, 14, 0.2, 5, Color3.fromRGB(90, 230, 140), {
		CanCollide = false,
		CanQuery = false,
		Material = Enum.Material.Neon,
		Transparency = 0.4,
	})
	for level, height in ipairs(FLOOR) do
		put("Entrance" .. level, 4, height + 3.2, -6, 6, 6, 1, gold, hidden)
	end
	put("Laser", 0, 16.2, -0.3, 40, 32.4, 0.3, Color3.fromRGB(255, 70, 90), {
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		Material = Enum.Material.Neon,
		Transparency = 1,
	})

	local slots = make("Folder", { Name = "Slots" }, base)
	local count = 0
	for level, height in ipairs(FLOOR) do
		for _, spot in ipairs({ { 14, 8 }, { 14, 18 }, { 14, 28 }, { 14, 38 }, { -6, 8 }, { -6, 18 }, { -6, 28 } }) do
			count = count + 1
			local turn = spot[1] > 4 and math.pi / 2 or -math.pi / 2 -- čelem do uličky
			local slot = block(
				slots,
				tostring(count),
				Vector3.new(5, 1, 5),
				cframe * CFrame.new(spot[1], height + 0.5, spot[2]) * CFrame.Angles(0, turn, 0),
				gold
			)
			slot:SetAttribute("Floor", level)
		end
	end

	base:SetAttribute("OwnerUserId", ownerId)
	base:SetAttribute("OwnerName", ownerName)
	base:SetAttribute("LockedUntil", 0)
	sign(put("Sign", 0, 34, 0, 1, 1, 1, gold, hidden), 4, { { ownerName, Color3.new(1, 1, 1) } })
	CollectionService:AddTag(base, "QRBase")
	base.Parent = arena
	return base
end

local function buildBrainrot(Game, evaluate, base, slot, data)
	local color = RARITY_COLOR[data[2]]
	local model = make("Model", { Name = data[1] })
	local top = slot.CFrame * CFrame.new(0, 0.5, 0)
	local body = block(model, "Body", Vector3.new(3, 3.4, 2.4), top * CFrame.new(0, 1.7, 0), color)
	local white = Color3.new(1, 1, 1)
	for _, side in ipairs({ -0.7, 0.7 }) do
		block(model, "Eye", Vector3.new(0.8, 0.8, 0.2), top * CFrame.new(side, 2.4, -1.25), white)
		block(model, "Pupil", Vector3.new(0.35, 0.35, 0.1), top * CFrame.new(side, 2.35, -1.38), Color3.new(0, 0, 0))
	end
	model.PrimaryPart = body
	model:SetAttribute("DisplayName", data[1])
	model:SetAttribute("Rarity", data[2])
	model:SetAttribute("Price", data[3])
	model:SetAttribute("BaseIncome", data[4])
	model:SetAttribute("Mutation", data[5])
	model:SetAttribute("Traits", data[6])
	CollectionService:AddTag(model, "QRBrainrot")

	local info = evaluate(Game.describe(model, slot, base))
	local kind = data[2] .. (data[5] and (" · " .. data[5]) or "") .. (data[6] and (" · " .. data[6]) or "")
	sign(body, 4, {
		{ data[1], white },
		{ kind, color },
		{ string.format("$%.0f/s", info.realIncome), Color3.fromRGB(120, 255, 140) },
	})
	model.Parent = slot
	return model
end

return function(Game, evaluate)
	-- Persistent: aréna se hráči nahraje celá předem, i když má místo zapnutý StreamingEnabled
	local arena = make("Model", { Name = "QRHubDemo", ModelStreamingMode = Enum.ModelStreamingMode.Persistent })
	block(arena, "Ground", Vector3.new(200, 2, 190), ORIGIN * CFrame.new(0, -1, 0), Color3.fromRGB(58, 52, 74))

	-- dvě řady po třech, ulice mezi nimi; první base je pro hráče
	local places = {}
	for _, x in ipairs({ 0, -52, 52 }) do
		table.insert(places, ORIGIN * CFrame.new(x, 0, 30))
		table.insert(places, ORIGIN * CFrame.new(x, 0, -30) * CFrame.Angles(0, math.pi, 0))
	end
	local home = buildBase(arena, places[1], 0, "Volná base")
	local botBases = {}
	for index, bot in ipairs(BOTS) do
		local base = buildBase(arena, places[index + 1], -1000 - index, bot[1]) -- záporné Id nemá žádný hráč
		botBases[index] = base
		for _, data in ipairs(bot[2]) do
			for _, slot in ipairs(Game.slots(base)) do
				if slot:GetAttribute("Floor") == data[7] and not Game.brainrotIn(slot) then
					buildBrainrot(Game, evaluate, base, slot, data)
					break
				end
			end
		end
	end
	arena.Parent = Workspace

	-- boti svoje base střídavě zamykají: 15 s zamčeno, 45 s otevřeno
	for index, base in ipairs(botBases) do
		task.spawn(function()
			task.wait(index * 12)
			while base.Parent do
				base:SetAttribute("LockedUntil", Workspace:GetServerTimeNow() + 15)
				base.Laser.Transparency = 0.6
				task.wait(15)
				base.Laser.Transparency = 1
				task.wait(45)
			end
		end)
	end

	local function onCharacter(player, character)
		character:WaitForChild("HumanoidRootPart", 10)
		local backpack = player:WaitForChild("Backpack", 10)
		for _, name in ipairs({ "Flying Carpet", "Quantum Cloner" }) do
			if backpack and not backpack:FindFirstChild(name) then
				make("Tool", { Name = name, RequiresHandle = false, CanBeDropped = false }, backpack)
			end
		end
		task.wait(0.3) -- Roblox postavu po spawnu ještě jednou přesune na SpawnLocation
		local spot = places[1] * CFrame.new(4, 4, -10)
		pcall(function()
			player:RequestStreamAroundAsync(spot.Position, 5) -- ať se hráč nepropadne nenačtenou zemí
		end)
		if character.Parent then
			character:PivotTo(spot)
		end
	end

	local function onPlayer(player)
		if home:GetAttribute("OwnerUserId") == 0 then
			home:SetAttribute("OwnerUserId", player.UserId)
			home:SetAttribute("OwnerName", player.Name)
			home.Sign.Label.Line1.Text = "TVOJE BASE"
		end
		local stats = make("Folder", { Name = "leaderstats" })
		for name, value in pairs(START) do
			make("NumberValue", { Name = name, Value = value }, stats)
		end
		stats.Parent = player
		player.CharacterAdded:Connect(function(character)
			onCharacter(player, character)
		end)
		if player.Character then
			onCharacter(player, player.Character)
		end
	end
	task.spawn(onPlayer, Players.LocalPlayer)

	-- brainroti v base vydělávají
	task.spawn(function()
		while arena.Parent do
			task.wait(1)
			for _, player in ipairs(Players:GetPlayers()) do
				local base = Game.baseOf(player)
				local stats = player:FindFirstChild("leaderstats")
				if base and stats then
					for _, slot in ipairs(Game.slots(base)) do
						local model = Game.brainrotIn(slot)
						if model then
							stats.Cash.Value = stats.Cash.Value + evaluate(Game.describe(model, slot, base)).realIncome
						end
					end
				end
			end
		end
	end)
	print("[QRHub] Demo běží. Zapni AUTO STEAL v panelu QRHub.")
end
end)()

QRHub()
