-- Build A Boat: box select for the Bind tool, select whitelists, Ctrl+Z / Ctrl+Y, Ctrl+D and a Circler mode on the trowel
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local ContextActionService = game:GetService("ContextActionService")
local player = Players.LocalPlayer
local GetBlockInfo = require(game.ReplicatedStorage.Scripts.GetBlockInfo)
local BlockProperties = require(game.ReplicatedStorage.Scripts.BlockProperties)
local BuildingParts = game.ReplicatedStorage.BuildingParts

if getgenv().stopBoxBind then
	getgenv().stopBoxBind()
end

local connections, wraps = {}, {}

local function connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(connections, connection)
	return connection
end

-- swaps one of a tool script's global functions for ours, undone again on stop
local function wrap(env, name, callback)
	local original = env[name]
	table.insert(wraps, {env = env, name = name, original = original})
	env[name] = function(...)
		return callback(original, ...)
	end
end

local function upvalueOfClass(callback, class)
	for _, value in debug.getupvalues(callback) do
		if typeof(value) == "Instance" and value:IsA(class) then
			return value
		end
	end
end

-- whitelist, a name in off[tool] is switched off
local off = {PaintingTool = {}, BindTool = {}, PropertiesTool = {}, TrowelTool = {}}

local function allowed(tool, block)
	return not off[tool][block.Name]
end

local function getTool(name)
	local character = player.Character
	return character and character:FindFirstChild(name) or player.Backpack:FindFirstChild(name)
end

local function ownerFolder()
	local leader = Players:FindFirstChild(player.Team.TeamLeader.Value)
	local owner = player.Settings.ShareBlocks.Value and leader or player
	return workspace.Blocks:FindFirstChild(owner.Name)
end

local function getZone()
	return workspace:FindFirstChild(tostring(player.TeamColor) .. "Zone")
end

-- block states

local handles = setmetatable({}, {__mode = "k"})

local function alive(block)
	return block ~= nil and block.Parent ~= nil and block.Parent.Parent == workspace.Blocks
end

-- history points at handles, so a block that gets placed again keeps its history
local function handleFor(block)
	local handle = handles[block]
	if not handle then
		handle = {block = block, name = block.Name, last = block.PrimaryPart and block.PrimaryPart.Position}
		handles[block] = handle
	end
	return handle
end

local function find(handle)
	if alive(handle.block) then
		return handle.block
	end
	if handle.gone or not handle.last then return end

	-- the game reloaded the plot, pick up the same block again
	local folder = ownerFolder()
	for _, block in folder and folder:GetChildren() or {} do
		local part = block.PrimaryPart
		if block.Name == handle.name and part and not handles[block] and (part.Position - handle.last).Magnitude < 0.05 then
			handle.block = block
			handles[block] = handle
			return block
		end
	end
end

local function propertiesOf(name)
	local list = {}
	for key, property in BlockProperties.All do
		list[key] = property
	end
	for key, property in BlockProperties[name] do
		list[key] = property
	end
	return list
end

local function bindsOf(block)
	local list = {}
	for _, child in block:GetChildren() do
		if child.Name:sub(1, 4) == "Bind" and child:FindFirstChild("ActionName") then
			table.insert(list, child)
		end
	end
	return list
end

-- one ControllerRef for every switch, seat or gate it is bound to
local function controllersOf(block)
	local list = {}
	for _, child in block:GetChildren() do
		if child.Name == "ControllerRef" and alive(child.Value) then
			list[child.Value] = true
		end
	end
	return list
end

local function sameSet(a, b)
	for key in a do
		if not b[key] then return false end
	end
	for key in b do
		if not a[key] then return false end
	end
	return true
end

local function snapshot(block)
	if not (alive(block) and block.PrimaryPart) then return end

	local part = block.PrimaryPart
	local state = {
		name = block.Name,
		cframe = getZone().CFrame:ToObjectSpace(part.CFrame),
		size = part.Size,
		colors = {},
		props = {},
		keys = {},
		controllers = {},
	}
	handleFor(block).last = part.Position

	for _, descendant in block:GetDescendants() do
		if descendant:IsA("BasePart") and not descendant:HasTag("CantPaint") then
			table.insert(state.colors, descendant.Color)
		end
	end

	for name, property in propertiesOf(block.Name) do
		if property.ValueType ~= "numberReadOnly" then
			local ok, value = pcall(property.GetState, block)
			if ok then state.props[name] = value end
		end
	end

	local seated = false
	for controller in controllersOf(block) do
		state.controllers[handleFor(controller)] = true
		seated = seated or controller:HasTag("SeatInput")
	end
	-- only a seat cares about keys, and they stay behind after an unbind
	if seated then
		for _, bind in bindsOf(block) do
			state.keys[bind.ActionName.Value] = bind.Value
		end
	end

	-- ropes, bars and springs have a second end
	local second = block:FindFirstChild("SecondaryPart", true)
	if second and second:IsA("Model") then second = second.PrimaryPart end
	if second then
		state.second = getZone().CFrame:ToObjectSpace(second.CFrame)
	end

	return state
end

local function near(a, b)
	return (a.Position - b.Position).Magnitude < 0.01
		and a.LookVector:Dot(b.LookVector) > 0.99999
		and a.UpVector:Dot(b.UpVector) > 0.99999
end

local function sameValue(a, b)
	if type(a) == "number" and type(b) == "number" then
		return math.abs(a - b) < 0.001
	end
	return a == b
end

local function sameColors(a, b)
	if #a ~= #b then return false end
	for i, color in a do
		local other = b[i]
		if math.abs(color.R - other.R) + math.abs(color.G - other.G) + math.abs(color.B - other.B) > 0.01 then
			return false
		end
	end
	return true
end

local function oneColor(colors)
	for _, color in colors do
		if color ~= colors[1] then return false end
	end
	return true
end

local function same(a, b)
	if not a or not b then
		return not a and not b
	end
	for name, value in a.props do
		if not sameValue(value, b.props[name]) then return false end
	end
	for action, key in a.keys do
		if b.keys[action] ~= key then return false end
	end
	return near(a.cframe, b.cframe) and (a.size - b.size).Magnitude < 0.01
		and sameColors(a.colors, b.colors) and sameSet(a.controllers, b.controllers)
end

-- history

local undoStack, redoStack = {}, {}
local busy = false

local function record(entry)
	table.insert(undoStack, entry)
	if #undoStack > 100 then
		table.remove(undoStack, 1)
	end
end

-- picked is what to select again after undoing, for copies
local function push(label, items, picked)
	record({label = label, items = items, picked = picked})
	table.clear(redoStack)
end

-- only keeps the action if something really changed
local function commit(label, items, picked)
	for handle, before in items do
		if not same(snapshot(find(handle)) or false, before) then
			push(label, items, picked)
			return true
		end
	end
	return false
end

local function addBlock(items, block)
	if block and alive(block) then
		items[handleFor(block)] = snapshot(block)
	end
	return items
end

-- blocks bound to this one lose the bind if it gets deleted
local function dependents(block)
	local list = {}
	for _, other in block.Parent:GetChildren() do
		if controllersOf(other)[block] then
			table.insert(list, other)
		end
	end
	return list
end

local claimed = setmetatable({}, {__mode = "k"})

local function newBlocks()
	local folder = ownerFolder()
	local before = {}
	for _, block in folder and folder:GetChildren() or {} do
		before[block] = true
	end

	return function(names)
		local made = {}
		for _, block in folder and folder:GetChildren() or {} do
			if not before[block] and not claimed[block] and names[block.Name] then
				claimed[block] = true
				made[handleFor(block)] = false
			end
		end
		return made
	end
end

-- putting states back, always through the game's own remotes

local function equip(name)
	local character = player.Character
	local tool = character:FindFirstChild(name)
	if not tool then
		tool = player.Backpack:FindFirstChild(name)
		character.Humanoid:EquipTool(tool)
		task.wait(0.2)
	end
	return tool
end

local function deleteBlock(handle)
	local block = find(handle)
	if not block then return end
	equip("DeleteTool").RF:InvokeServer(block)
	handle.gone = true
end

local function placeBlock(handle, state)
	local tool = equip("BuildingTool")
	local zone = getZone()
	local folder = ownerFolder()
	local cframe = zone.CFrame * state.cframe
	local before = {}
	for _, block in folder:GetChildren() do
		before[block] = true
	end

	tool.RF:InvokeServer(state.name, player.Data[state.name].Value, zone, state.cframe,
		state.props.Anchored ~= false, cframe, state.second and zone.CFrame * state.second, false)

	local started = os.clock()
	repeat
		for _, block in folder:GetChildren() do
			local part = block.PrimaryPart
			if not before[block] and block.Name == state.name and part and (part.Position - cframe.Position).Magnitude < 2 then
				handle.block, handle.gone = block, false
				handles[block] = handle
				return
			end
		end
		task.wait()
	until os.clock() - started > 2

	warn("couldn't place " .. state.name .. " back")
end

local function setProperty(block, name, value)
	local property = propertiesOf(block.Name)[name]
	if not property or sameValue(property.GetState(block), value) then return end

	local remote = equip("PropertiesTool").SetPropertieRF
	if property.ValueType == "number+" then
		remote:InvokeServer(name, {block}, tostring(name == "Transparency" and value * 100 or value))
		return
	end

	-- switches and levels only step to the next value
	for _ = 1, 30 do
		remote:InvokeServer(name, {block})
		task.wait(0.1)
		if sameValue(property.GetState(block), value) then return end
	end
end

local function restore(items)
	local want = {}

	for handle, state in items do
		want[handle] = state
		local block = find(handle)
		if not block then continue end

		-- an unpainted block has several colors and paint can only set one, so it gets placed again
		local now = snapshot(block)
		local replace = state and not oneColor(state.colors) and oneColor(now.colors) and not sameColors(state.colors, now.colors)
		if not state or replace then
			if replace then
				for _, other in dependents(block) do
					local otherHandle = handleFor(other)
					if items[otherHandle] == nil then
						want[otherHandle] = snapshot(other)
					end
				end
			end
			deleteBlock(handle)
		end
	end

	for handle, state in want do
		if state and handle.gone and not find(handle) then
			placeBlock(handle, state)
		end
	end

	local moves, paints = {}, {}
	for handle, state in want do
		local block = state and find(handle)
		if not block then continue end

		if state.props.Anchored then
			setProperty(block, "Anchored", true)
		end

		local now = snapshot(block)
		local target = getZone().CFrame * state.cframe
		if block.Name:find("Block") and (now.size - state.size).Magnitude > 0.01 then
			getTool("ScalingTool").RF:InvokeServer(block, state.size, target)
		elseif not near(now.cframe, state.cframe) then
			-- blocks that moved together go back in one call
			local delta = target * block.PrimaryPart.CFrame:Inverse()
			local group
			for _, move in moves do
				if near(move.delta, delta) then group = move end
			end
			if not group then
				group = {delta = delta, blocks = {}}
				table.insert(moves, group)
			end
			table.insert(group.blocks, block)
		end

		if state.colors[1] and oneColor(state.colors) and not sameColors(now.colors, state.colors) then
			table.insert(paints, {block, state.colors[1]})
		end
	end

	for _, move in moves do
		local from = move.blocks[1].PrimaryPart.CFrame
		equip("TrowelTool").OperationRF:InvokeServer(move.blocks, from, move.delta * from, "Move")
	end

	if paints[1] then
		getTool("PaintingTool").RF:InvokeServer(paints)
	end

	-- twice, the gate switches turn each other off
	for _ = 1, 2 do
		for handle, state in want do
			local block = state and find(handle)
			if not block then continue end
			for name, value in state.props do
				setProperty(block, name, value)
			end
		end
	end

	for handle, state in want do
		local block = state and find(handle)
		if not block then continue end

		local wanted, current = {}, controllersOf(block)
		for controller in state.controllers do
			local found = find(controller)
			if found then
				wanted[found] = true
			end
		end

		local keysMatch = true
		if next(state.keys) then
			local now = snapshot(block)
			for action, key in state.keys do
				if now.keys[action] ~= key then keysMatch = false end
			end
		end
		if keysMatch and sameSet(wanted, current) then continue end

		-- unbinding takes every controller off, so only do it when one has to go
		for controller in current do
			if not wanted[controller] or not keysMatch then
				equip("BindTool").UnbindRF:InvokeServer({block})
				current = {}
				break
			end
		end

		local binds, keys = {}, {}
		for _, bind in bindsOf(block) do
			local action = bind.ActionName.Value
			binds[action] = binds[action] or {}
			table.insert(binds[action], bind)
			keys[action] = state.keys[action]
		end

		local plain, seats = {}, {}
		for controller in wanted do
			if not current[controller] then
				table.insert(controller:HasTag("SeatInput") and seats or plain, controller)
			end
		end
		if plain[1] then
			equip("BindTool").RF:InvokeServer(binds, plain, {}, false, false)
		end
		for _, seat in seats do
			equip("BindTool").RF:InvokeServer(binds, {seat}, keys, false, true)
		end
	end
end

-- dynamic island

local function make(class, props, parent)
	local object = Instance.new(class)
	for key, value in props do
		object[key] = value
	end
	object.Parent = parent
	return object
end

local function round(object, radius)
	make("UICorner", {CornerRadius = UDim.new(0, radius)}, object)
	return object
end

local function text(props, parent, class)
	props.BackgroundTransparency = props.BackgroundTransparency or 1
	props.Font = props.Font or Enum.Font.GothamMedium
	props.TextColor3 = props.TextColor3 or Color3.new(1, 1, 1)
	props.TextSize = props.TextSize or 13
	return make(class or "TextLabel", props, parent)
end

local gui = make("ScreenGui", {
	Name = "BoxBind", IgnoreGuiInset = true, ResetOnSpawn = false, DisplayOrder = 100,
}, gethui and gethui() or player.PlayerGui)

local box = make("Frame", {
	BackgroundColor3 = Color3.fromRGB(49, 155, 176), BackgroundTransparency = 0.8, BorderSizePixel = 0, Visible = false,
}, gui)
make("UIStroke", {Color = Color3.fromRGB(90, 220, 245)}, box)

local island = round(make("TextButton", {
	Name = "Island", Text = "", AutoButtonColor = false, BackgroundColor3 = Color3.new(), ClipsDescendants = true,
	AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, -60), Size = UDim2.fromOffset(200, 36), Visible = false,
}, gui), 18)
make("UIStroke", {Color = Color3.fromRGB(55, 55, 60), ApplyStrokeMode = Enum.ApplyStrokeMode.Border}, island)

local header = make("TextButton", {Name = "Header", Text = "", BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 36)}, island)
local title = text({Position = UDim2.fromOffset(18, 0), Size = UDim2.new(1, -90, 1, 0), Font = Enum.Font.GothamBold, TextXAlignment = Enum.TextXAlignment.Left}, header)
local count = text({AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -18, 0, 0), Size = UDim2.fromOffset(80, 36),
	TextColor3 = Color3.fromRGB(48, 209, 88), TextXAlignment = Enum.TextXAlignment.Right}, header)

local body = make("Frame", {BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 40), Size = UDim2.new(0, 436, 0, 378), Visible = false}, island)

local search = round(text({BackgroundTransparency = 0, BackgroundColor3 = Color3.fromRGB(28, 28, 30),
	Size = UDim2.new(1, -128, 0, 30), Text = "", PlaceholderText = "Search blocks", ClearTextOnFocus = false}, body, "TextBox"), 10)

local function button(label, x, width, y, parent)
	return round(text({BackgroundTransparency = 0, BackgroundColor3 = Color3.fromRGB(44, 44, 46),
		Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(width, 30), Text = label}, parent, "TextButton"), 10)
end

local allButton = button("All on", 316, 58, 0, body)
local noneButton = button("All off", 378, 58, 0, body)

local groups = {
	{tag = "B1", label = "Switches / seats", color = Color3.fromRGB(175, 80, 195)},
	{tag = "B2", label = "Gate / delay", color = Color3.fromRGB(215, 135, 60)},
	{tag = "B3", label = "Outputs", color = Color3.fromRGB(215, 225, 75)},
}
local chips = make("Frame", {BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 36), Size = UDim2.new(1, 0, 0, 30)}, body)
for i, group in groups do
	group.button = button(group.label, (i - 1) * 147, 142, 0, chips)
	group.button.TextColor3 = group.color
end

local list = make("ScrollingFrame", {BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
	AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new()}, body)
make("UIGridLayout", {CellSize = UDim2.new(0.5, -5, 0, 34), CellPadding = UDim2.fromOffset(6, 6), SortOrder = Enum.SortOrder.LayoutOrder}, list)

local titles = {PaintingTool = "Paint", BindTool = "Bind", PropertiesTool = "Properties", TrowelTool = "Trowel"}
local current, open, message
local rows = {}

local function inventoryItem(name)
	return player.PlayerGui.BuildGui.InventoryFrame.ScrollingFrame.BlocksFrame:FindFirstChild(name)
end

local function displayName(name)
	local item = inventoryItem(name)
	return item and item:FindFirstChild("BlockName") and item.BlockName.Value or name
end

local function groupOf(name)
	local template = BuildingParts:FindFirstChild(name)
	for i, group in groups do
		if template and template:HasTag(group.tag) then return i end
	end
end

local function blocksFor(tool)
	local names, seen = {}, {}
	local source = BuildingParts
	if tool == "PropertiesTool" then
		source = ownerFolder()
	end

	for _, block in source and source:GetChildren() or {} do
		local name = block.Name
		if not seen[name] and (tool ~= "BindTool" or groupOf(name)) then
			seen[name] = true
			table.insert(names, name)
		end
	end

	table.sort(names, function(a, b)
		if tool == "BindTool" and groupOf(a) ~= groupOf(b) then
			return groupOf(a) < groupOf(b)
		end
		return displayName(a) < displayName(b)
	end)
	return names
end

local function updateCount()
	local names = blocksFor(current)
	local on = 0
	for _, name in names do
		if not off[current][name] then on += 1 end
	end
	count.Text = on .. "/" .. #names
end

local function paintSwitch(row)
	local on = not off[current][row.name]
	row.switch.BackgroundColor3 = on and Color3.fromRGB(48, 209, 88) or Color3.fromRGB(72, 72, 74)
	row.knob.Position = UDim2.fromOffset(on and 14 or 2, 2)
end

local function shownNames()
	local shown = {}
	local query = search.Text:lower()
	for _, name in blocksFor(current) do
		if query == "" or displayName(name):lower():find(query, 1, true) or name:lower():find(query, 1, true) then
			table.insert(shown, name)
		end
	end
	return shown
end

local function refreshSwitches()
	for _, row in rows do
		paintSwitch(row)
	end
	updateCount()
end

local function buildRows()
	for _, row in rows do
		row.frame:Destroy()
	end
	rows = {}

	for i, name in shownNames() do
		local frame = round(make("TextButton", {Text = "", AutoButtonColor = false, LayoutOrder = i, BackgroundColor3 = Color3.fromRGB(28, 28, 30)}, list), 10)
		local item = inventoryItem(name)
		make("ImageLabel", {BackgroundTransparency = 1, Position = UDim2.fromOffset(6, 5), Size = UDim2.fromOffset(24, 24), Image = item and item.Image or ""}, frame)
		text({Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -80, 1, 0), Text = displayName(name), TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
			TextColor3 = current == "BindTool" and groups[groupOf(name)].color or Color3.new(1, 1, 1)}, frame)
		local switch = round(make("Frame", {AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(30, 18)}, frame), 9)
		local knob = round(make("Frame", {Size = UDim2.fromOffset(14, 14), BackgroundColor3 = Color3.new(1, 1, 1)}, switch), 7)

		local row = {frame = frame, name = name, switch = switch, knob = knob}
		rows[name] = row
		paintSwitch(row)
		frame.MouseButton1Click:Connect(function()
			off[current][name] = not off[current][name] or nil
			paintSwitch(row)
			updateCount()
		end)
	end

	list.CanvasPosition = Vector2.zero
end

local function tween(goal)
	TweenService:Create(island, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), goal):Play()
end

-- calling the game's modules takes away our access to the gui, this gives it back
local identity = getthreadidentity()

local function unlockGui()
	setthreadidentity(identity)
end

local function showIsland()
	unlockGui()
	local shown = message or current
	if not shown then
		body.Visible = false
		tween({Position = UDim2.new(0.5, 0, 0, -60), Size = UDim2.fromOffset(200, 36)})
		task.delay(0.35, function()
			if not (message or current) then island.Visible = false end
		end)
		return
	end

	island.Visible = true
	local expanded = open and current and not message
	body.Visible = expanded and true or false

	if message then
		title.Text, count.Text = message, ""
		tween({Position = UDim2.new(0.5, 0, 0, 10), Size = UDim2.fromOffset(280, 36)})
		return
	end

	title.Text = titles[current] .. " whitelist  " .. (expanded and "▲" or "▼")
	updateCount()
	tween({Position = UDim2.new(0.5, 0, 0, 10), Size = expanded and UDim2.fromOffset(460, 430) or UDim2.fromOffset(230, 36)})

	if expanded then
		chips.Visible = current == "BindTool"
		local top = chips.Visible and 72 or 36
		list.Position = UDim2.fromOffset(0, top)
		list.Size = UDim2.new(1, 0, 1, -top)
		buildRows()
	end
end

local toastId = 0
local function toast(label, time)
	toastId += 1
	local id = toastId
	message = label
	showIsland()
	task.delay(time or 1.6, function()
		if id == toastId then
			message = nil
			showIsland()
		end
	end)
end

header.MouseButton1Click:Connect(function()
	if message then return end
	open = not open
	showIsland()
end)
search:GetPropertyChangedSignal("Text"):Connect(function()
	if current and open then buildRows() end
end)

local function setShown(on)
	for _, name in shownNames() do
		off[current][name] = not on or nil
	end
	refreshSwitches()
end
allButton.MouseButton1Click:Connect(function() setShown(true) end)
noneButton.MouseButton1Click:Connect(function() setShown(false) end)

for i, group in groups do
	group.button.MouseButton1Click:Connect(function()
		local names, anyOn = {}, false
		for _, name in blocksFor(current) do
			if groupOf(name) == i then
				table.insert(names, name)
				anyOn = anyOn or not off[current][name]
			end
		end
		for _, name in names do
			off[current][name] = anyOn or nil
		end
		refreshSwitches()
	end)
end

-- selections, so a stray click can be undone too
local selections = setmetatable({}, {__mode = "k"})
local settled, settledTool

local function heldSelection()
	local character = player.Character
	local tool = character and character:FindFirstChildOfClass("Tool")
	if tool and selections[tool] then
		return selections[tool], tool
	end
end

local function blockSet(selection)
	local set = {}
	for _, block in selection.get() do
		if alive(block) then set[block] = true end
	end
	return set
end

local function handleSet(blocks)
	local set = {}
	for block in blocks do
		if alive(block) then set[handleFor(block)] = true end
	end
	return set
end

local function keyDown(left, right)
	return UserInputService:IsKeyDown(left) or UserInputService:IsKeyDown(right)
end

local function ctrlDown()
	return keyDown(Enum.KeyCode.LeftControl, Enum.KeyCode.RightControl)
end

local function settle()
	local selection, tool = heldSelection()
	settled, settledTool = selection and blockSet(selection), tool
end

local function rememberLost(tool, before, after)
	local had, lost = 0, 0
	for block in before do
		had += 1
		if alive(block) and not after[block] then lost += 1 end
	end
	-- shift clicking one off is on purpose, losing the lot isn't
	local shift = ctrlDown() or keyDown(Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift)
	if lost == 0 or (next(after) and (had < 2 or shift)) then return end

	record({tool = tool.Name, select = handleSet(before)})
end

local function reselect(selection, picked)
	-- runs like one of the game's own threads, what it connects here has to keep working
	task.spawn(function()
		setthreadidentity(2)
		selection.clear()
		for handle in picked do
			local block = find(handle)
			if block then selection.add(block) end
		end
		selection.refresh()
	end)
end

local duplicating = false

local function step(from, to, verb, past)
	if busy or duplicating then return end

	local selection, tool = heldSelection()
	local picked = selection and handleSet(blockSet(selection))

	local entry
	while #from > 0 and not entry do
		local top = table.remove(from)
		if top.select then
			-- only means something while you hold the tool it was made with
			if selection and tool.Name == top.tool then
				local found = {}
				for handle in top.select do
					if find(handle) then found[handle] = true end
				end
				if (next(found) or not next(top.select)) and not sameSet(found, picked) then
					entry = top
				end
			end
		else
			for handle, state in top.items do
				local now = snapshot(find(handle)) or false
				if (now or handle.gone) and not same(now, state) then
					entry = top
					break
				end
			end
		end
	end
	if not entry then
		toast("Nothing to " .. verb:lower())
		return
	end

	if entry.select then
		table.insert(to, {tool = entry.tool, select = picked})
		reselect(selection, entry.select)
		settle()
		local total = 0
		for handle in entry.select do
			if find(handle) then total += 1 end
		end
		toast(total == 0 and "Deselected" or "Selected " .. total .. (total == 1 and " block" or " blocks"))
		return
	end

	busy = true
	toast(verb .. "ing " .. entry.label:lower() .. "...", 30)

	local reverse = {}
	for handle in entry.items do
		reverse[handle] = snapshot(find(handle)) or false
	end

	local held = player.Character:FindFirstChildOfClass("Tool")
	local ok, err = pcall(restore, entry.items)
	table.insert(to, {label = entry.label, items = reverse, picked = entry.picked and picked})

	local humanoid = player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		if held and held.Parent then
			humanoid:EquipTool(held)
		else
			humanoid:UnequipTools()
		end
	end
	-- switching tools drops the selection, put it back
	if selection and tool.Parent then
		task.wait(0.1)
		reselect(selection, entry.picked or picked)
	end
	settle()
	busy = false

	if ok then
		toast(past .. " " .. entry.label:lower())
	else
		warn(err)
		toast("Couldn't " .. verb:lower() .. " all of it")
	end
end

local function undo()
	step(undoStack, redoStack, "Undo", "Undid")
end

local function redo()
	step(redoStack, undoStack, "Redo", "Redid")
end

-- box select on the Bind tool

local function selectBox(a, b)
	local character = player.Character
	local tool = character and character:FindFirstChild("BindTool")
	if not tool then return end

	-- the game's own selection functions, so binding works like normal afterwards
	local env = getsenv(tool.BindLocalScript)
	local camera = workspace.CurrentCamera
	local low, high = a:Min(b), a:Max(b)

	local found = {B1 = {}, B2 = {}, B3 = {}}
	local selected = {}

	for tag, blocks in found do
		for _, block in CollectionService:GetTagged(tag) do
			if block:FindFirstChild("BindingSB") then
				table.insert(selected, {block = block, tag = tag})
			elseif block:IsDescendantOf(workspace) and allowed("BindTool", block) and env.canSelect(block) then
				local pos = camera:WorldToViewportPoint(block:GetPivot().Position)
				if pos.Z > 0 and pos.X >= low.X and pos.X <= high.X and pos.Y >= low.Y and pos.Y <= high.Y then
					table.insert(blocks, block)
				end
			end
		end
	end

	-- one kind of block per box: thrusters, pistons etc. come first, then gates/delays, then levers/seats
	local kind = #found.B3 > 0 and "B3" or #found.B2 > 0 and "B2" or "B1"

	-- a switch or gate was picked first and you boxed blocks it can drive: bind them straight away
	local controller
	local first = selected[1]
	if #selected == 1 and ((first.tag == "B1" and kind ~= "B1") or (first.tag == "B2" and kind == "B3")) then
		controller = first.block
	elseif first then
		kind = first.tag
	end

	if #found[kind] == 0 then return end

	if controller then
		env.toggleSelected(controller)
	end

	for _, block in found[kind] do
		env.toggleSelected(block)
	end

	if controller then
		for _, v in workspace:GetChildren() do
			-- the tool's hover outline, active() "clicks" whatever it is on
			if v:IsA("SelectionBox") and v.Color3 == Color3.fromRGB(49, 155, 176) then
				v.Adornee = controller
				env.active()
				return
			end
		end
		env.toggleSelected(controller)
	end

	env.updateVisuals()
end

-- hooks into each tool

local stroke
local watched = setmetatable({}, {__mode = "k"})

local function once(object)
	if watched[object] then return false end
	watched[object] = true
	return true
end

local modes = {"Move", "Rotate", "Clone", "Mirror", "Circler"}
local muted, ring = {}, nil

-- the game's mode button only knows its own four, so ours takes over the clicking
local function addCircler()
	local display = player.PlayerGui.TrowelToolDisplayGui
	local button = display.ModeButton
	if not once(button) then return end

	for _, native in getconnections(button.MouseButton1Click) do
		native:Disable()
		table.insert(muted, native)
	end
	connect(button.MouseButton1Click, function()
		display.Mode.Value = modes[(table.find(modes, display.Mode.Value) or 0) % #modes + 1]
	end)

	local icon = display.ModeImage.ModeImage
	ring = round(make("Frame", {
		BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.75, 0.75), Visible = false,
	}, icon), 20)
	make("UIStroke", {Color = Color3.new(1, 1, 1), Thickness = 4}, ring)

	local mine = ring
	connect(display.Mode.Changed, function(mode)
		unlockGui()
		mine.Visible = mode == "Circler"
		if mode == "Circler" then
			icon.Image = ""
			toast("Circler: select 2 blocks, press F", 3)
		end
	end)
end

local function selectedBindBlocks(items)
	for _, group in groups do
		for _, block in CollectionService:GetTagged(group.tag) do
			if block:FindFirstChild("BindingSB") then
				addBlock(items, block)
			end
		end
	end
	return items
end

local hooks = {}

hooks.BuildingTool = {"placeBlock", function(env)
	wrap(env, "placeBlock", function(original, ...)
		if busy then return original(...) end
		local made = newBlocks()
		local name = player.PlayerGui.BuildGui.InventoryFrame.ScrollingFrame.BlocksFrame.Selected.Value
		original(...)
		commit("Place", made({[name] = true}))
	end)
end}

hooks.DeleteTool = {"active", function(env)
	wrap(env, "active", function(original, ...)
		local hover = upvalueOfClass(original, "SelectionBox")
		local block, _, mine = GetBlockInfo(hover and hover.Adornee, player)
		if busy or not (mine and alive(block)) then return original(...) end

		local items = addBlock({}, block)
		for _, other in dependents(block) do
			addBlock(items, other)
		end
		local handle = handleFor(block)
		original(...)
		handle.gone = not alive(block)
		commit("Delete", items)
	end)
end}

hooks.PaintingTool = {"active", function(env)
	wrap(env, "active", function(original, ...)
		local hover = upvalueOfClass(original, "SelectionBox")
		local block = hover and hover.Adornee
		if block then
			if not allowed("PaintingTool", block) then return end
			-- one Ctrl+Z takes back the whole stroke
			if not busy and alive(block) then
				stroke = stroke or {}
				if stroke[handleFor(block)] == nil then
					addBlock(stroke, block)
				end
			end
		end
		return original(...)
	end)

	wrap(env, "mouseMove", function(original, ...)
		original(...)
		local hover = upvalueOfClass(original, "SelectionBox")
		if hover and hover.Adornee and not allowed("PaintingTool", hover.Adornee) then
			hover.Adornee = nil
		end
	end)
end}

hooks.TrowelTool = {"performServerOperatoin", function(env, tool)
	addCircler()

	local add = env.addSelection
	selections[tool] = {
		env = env,
		watch = true,
		get = function() return env.getSelectedModels() end,
		clear = function() env.clearSelected() end,
		add = add,
		refresh = function()
			env.updateBoundingBox()
			env.updateHandles()
		end,
	}

	wrap(env, "addSelection", function(original, block)
		-- only the drag box is filtered, clicking a block still selects it
		local frame = player.PlayerGui.TrowelToolDisplayGui.SelectionBox
		if frame.Visible and not allowed("TrowelTool", block) then return end
		return original(block)
	end)

	wrap(env, "performServerOperatoin", function(original, ...)
		if busy then return original(...) end
		local mode = player.PlayerGui.TrowelToolDisplayGui.Mode.Value
		local items, names = {}, {}
		for _, block in env.getSelectedModels() do
			addBlock(items, block)
			names[block.Name] = true
		end

		local picked = handleSet(blockSet(selections[tool]))
		local made = newBlocks()
		original(...)
		local copied = mode == "Clone" or mode == "Mirror"
		if copied then
			for handle in made(names) do
				items[handle] = false
			end
		end
		commit(mode, items, copied and picked or nil)
		settle()
	end)
end}

hooks.ScalingTool = {"active", function(env)
	wrap(env, "active", function(original, ...)
		original(...)
		local grips = upvalueOfClass(original, "Handles")
		if not (grips and once(grips)) then return end

		local items
		connect(grips.MouseButton1Down, function()
			local part = grips.Adornee
			items = part and addBlock({}, part.Parent)
		end)
		connect(grips.MouseButton1Up, function()
			if items and not busy then commit("Resize", items) end
			items = nil
		end)
	end)
end}

hooks.PropertiesTool = {"showProperties", function(env, tool)
	local clicking = false

	local add = env.addSelection
	selections[tool] = {
		env = env,
		watch = true,
		get = function() return env.getSelectedModels() end,
		clear = function() env.clearSelected() end,
		add = add,
		refresh = function()
			env.hideProperties()
			env.showProperties()
		end,
	}

	wrap(env, "active", function(original, ...)
		clicking = true
		original(...)
		clicking = false
	end)

	-- the drag box and Select All follow the whitelist, clicks don't
	wrap(env, "addSelection", function(original, block)
		if not clicking and not allowed("PropertiesTool", block) then return end
		return original(block)
	end)

	local function remember()
		if busy then return end
		local items = {}
		for _, block in env.getSelectedModels() do
			addBlock(items, block)
		end
		if next(items) then push("Property", items) end
	end

	wrap(env, "showProperties", function(original, ...)
		original(...)
		for _, row in player.PlayerGui.PropertiesToolDisplayGui.ScrollingFrame:GetChildren() do
			if row:IsA("GuiButton") and row.Visible and row.Name ~= "Total mass" and once(row) then
				connect(row.MouseButton1Click, remember)
				if row:FindFirstChild("ArrowNext") then connect(row.ArrowNext.MouseButton1Click, remember) end
				if row:FindFirstChild("TextNum") and row.TextNum:IsA("TextBox") then connect(row.TextNum.FocusLost, remember) end
			end
		end
	end)
end}

hooks.BindTool = {"active", function(env, tool)
	-- no watching here, the game empties this one itself after every bind
	selections[tool] = {
		env = env,
		get = function()
			local list = {}
			for _, group in groups do
				for _, block in CollectionService:GetTagged(group.tag) do
					if block:FindFirstChild("BindingSB") then table.insert(list, block) end
				end
			end
			return list
		end,
		clear = function() env.clearSelected() end,
		add = function(block) env.toggleSelected(block) end,
		refresh = function() env.updateVisuals() end,
	}

	wrap(env, "active", function(original, ...)
		if busy then return original(...) end
		local hover = upvalueOfClass(original, "SelectionBox")
		local items = selectedBindBlocks({})
		local before = blockSet(selections[tool])
		if hover and hover.Adornee then
			addBlock(items, hover.Adornee)
		end
		original(...)
		if not commit("Bind", items) and tool.Parent == player.Character then
			rememberLost(tool, before, blockSet(selections[tool]))
		end
	end)

	local unbind = player.PlayerGui.BindToolDisplayGui.UnbindAll
	if once(unbind) then
		connect(unbind.MouseButton1Click, function()
			local items = selectedBindBlocks({})
			if not busy and next(items) then push("Unbind", items) end
		end)
	end
end}

local function hookTool(tool)
	local hook = hooks[tool.Name]
	local code = tool:FindFirstChildOfClass("LocalScript")
	if not (hook and code) then return end

	task.spawn(function()
		for _ = 1, 30 do
			local ok, env = pcall(getsenv, code)
			if ok and env and env[hook[1]] then
				if once(code) then hook[2](env, tool) end
				return
			end
			task.wait(0.1)
		end
		warn("couldn't hook " .. tool.Name)
	end)
end

local function toolChanged()
	local character = player.Character
	local tool = character and character:FindFirstChildOfClass("Tool")
	if tool then hookTool(tool) end
	if busy then return end

	local name = tool and titles[tool.Name] and tool.Name or nil
	if name ~= current then
		current = name
		if not name then open = false end
		search.Text = ""
		showIsland()
	end
end

local function watchCharacter(character)
	connect(character.ChildAdded, function(child)
		if child:IsA("Tool") then
			hookTool(child)
			task.defer(toolChanged)
		end
	end)
	connect(character.ChildRemoved, function(child)
		if child:IsA("Tool") then task.defer(toolChanged) end
	end)
	toolChanged()
end

connect(player.CharacterAdded, watchCharacter)
if player.Character then watchCharacter(player.Character) end

-- Ctrl+D on the trowel

local function duplicate(tool)
	local env = selections[tool].env
	local blocks = env.getSelectedModels()
	if busy or duplicating or #blocks == 0 then return end

	duplicating = true
	local mode = player.PlayerGui.TrowelToolDisplayGui.Mode
	local previous = mode.Value
	local cframe = blocks[1].PrimaryPart.CFrame
	local folder = ownerFolder()
	local count = #folder:GetChildren()

	task.spawn(function()
		setthreadidentity(2)
		-- the game's own copy, moved by nothing so it lands on the original and ends up selected
		local ok, err = pcall(function()
			env.updateBoundingBox()
			mode.Value = "Clone"
			env.performServerOperatoin(cframe, cframe)
		end)
		-- the game drops back to Move after a clone, let that land before switching back
		task.wait()
		mode.Value = previous
		duplicating = false

		if not ok then warn(err) end
		local made = #folder:GetChildren() - count
		toast(made > 0 and "Duplicated " .. made .. (made == 1 and " block" or " blocks") or "Couldn't duplicate")
	end)
end

-- sinking D keeps you from walking off while pressing it
ContextActionService:BindActionAtPriority("BabftDuplicate", function(_, state)
	local character = player.Character
	local tool = character and character:FindFirstChild("TrowelTool")
	if state ~= Enum.UserInputState.Begin or not ctrlDown() or not (tool and selections[tool]) then
		return Enum.ContextActionResult.Pass
	end
	duplicate(tool)
	return Enum.ContextActionResult.Sink
end, false, 3000, Enum.KeyCode.D)

-- Circler: turns the selection around its middle, a copy at a time, until it closes into a circle

local function halfWidth(part, direction)
	local cframe, size = part.CFrame, part.Size
	return (math.abs(direction:Dot(cframe.RightVector)) * size.X
		+ math.abs(direction:Dot(cframe.UpVector)) * size.Y
		+ math.abs(direction:Dot(cframe.LookVector)) * size.Z) / 2
end

local function turnAround(center, axis, angle)
	return CFrame.new(center) * CFrame.fromAxisAngle(axis, angle) * CFrame.new(-center)
end

-- the circle has to hold every block, out of the ways that do, the one facing the camera wins
local function circleAxis(blocks, pivot)
	local look = workspace.CurrentCamera.CFrame.LookVector
	local best, bestScore = nil, -math.huge

	for _, axis in {pivot.RightVector, pivot.UpVector, pivot.LookVector} do
		local depth = 0
		for _, block in blocks do
			depth = math.max(depth, math.abs((block.PrimaryPart.Position - pivot.Position):Dot(axis)))
		end

		local score = math.abs(look:Dot(axis)) - (depth > 0.1 and 10 + depth or 0)
		if score > bestScore then
			best, bestScore = axis, score
		end
	end
	return best
end

-- widest turn that leaves no gap, where the outer corners of two copies just touch
local function widestTurn(blocks, center, axis)
	local widest
	for _, block in blocks do
		local part = block.PrimaryPart
		local out = part.Position - center
		out -= axis * out:Dot(axis)

		if out.Magnitude > 0.1 then
			local edge = out.Magnitude + halfWidth(part, out.Unit)
			local angle = 2 * math.atan2(halfWidth(part, axis:Cross(out.Unit)), edge)
			widest = math.min(widest or angle, angle)
		end
	end
	return widest
end

local function sides(cframe, size)
	return {{cframe.RightVector, size.X}, {cframe.UpVector, size.Y}, {cframe.LookVector, size.Z}}
end

-- same space, a block turned onto its own side still counts
local function covers(part, cframe, size)
	if (part.Position - cframe.Position).Magnitude > 0.05 then return false end

	local own = sides(part.CFrame, part.Size)
	for _, side in sides(cframe, size) do
		local found = false
		for _, other in own do
			if math.abs(side[1]:Dot(other[1])) > 0.999 and math.abs(side[2] - other[2]) < 0.05 then found = true end
		end
		if not found then return false end
	end
	return true
end

-- how often the selection already repeats around the circle, so nothing lands on top of itself
local function repeatsOf(blocks, center, axis)
	for times = #blocks, 2, -1 do
		local turn = turnAround(center, axis, 2 * math.pi / times)
		local all = true

		for _, block in blocks do
			local moved, size = turn * block.PrimaryPart.CFrame, block.PrimaryPart.Size
			local found = false
			for _, other in blocks do
				if covers(other.PrimaryPart, moved, size) then
					found = true
					break
				end
			end
			if not found then
				all = false
				break
			end
		end

		if all then return times end
	end
	return 1
end

local function circle()
	local character = player.Character
	local tool = character and character:FindFirstChild("TrowelTool")
	if busy or duplicating or not (tool and selections[tool]) then return end
	if player.PlayerGui.TrowelToolDisplayGui.Mode.Value ~= "Circler" then return end

	local selection = selections[tool]
	local env = selection.env
	local blocks = env.getSelectedModels()
	if #blocks < 2 then
		toast("Select 2 blocks, one straight above the other", 3)
		return
	end

	local pivot = env.GetBoundingBox(blocks, blocks[1].PrimaryPart.CFrame.Rotation)
	local center = pivot.Position
	local axis = circleAxis(blocks, pivot)
	local widest = widestTurn(blocks, center, axis)
	if not widest then
		toast("Those blocks are all in the middle of the circle", 3)
		return
	end

	local repeats = repeatsOf(blocks, center, axis)
	local steps = math.ceil(math.ceil(2 * math.pi / widest - 0.001) / repeats) * repeats
	local angle = 2 * math.pi / steps
	local copies = steps / repeats - 1
	if copies < 1 then
		toast("That's already a full circle")
		return
	end

	local need = {}
	for _, block in blocks do
		need[block.Name] = (need[block.Name] or 0) + env.getBlockValue(block) * copies
	end
	local data = Players[ownerFolder().Name].Data
	for name, amount in need do
		local stock = data:FindFirstChild(name)
		if stock and stock.Value < stock.Used.Value + amount then
			toast("Needs " .. math.ceil(amount) .. " more " .. displayName(name), 3)
			return
		end
	end

	local zone = getZone()
	for i = 1, copies do
		local turn = turnAround(center, axis, angle * i)
		for _, block in blocks do
			if not env.isPartInZone(turn * block.PrimaryPart.CFrame, zone) then
				toast("The circle would leave your plot", 3)
				return
			end
		end
	end

	busy = true
	local items, whole = {}, blockSet(selection)
	local picked = handleSet(whole)
	local done = 0

	for i = 1, copies do
		if tool.Parent ~= player.Character then break end
		toast("Circling " .. i .. "/" .. copies, 30)

		local turn = turnAround(center, axis, angle * i)
		local ok, made = pcall(tool.OperationRF.InvokeServer, tool.OperationRF, blocks, pivot, turn * pivot, "Clone")
		if not (ok and made and #made > 0) then
			if not ok then warn(made) end
			break
		end

		for _, block in made do
			items[handleFor(block)] = false
			whole[block] = true
		end
		done = i
	end

	if next(items) then push("Circle", items, picked) end
	-- the whole circle stays selected, ready to be moved
	if tool.Parent == player.Character then reselect(selection, handleSet(whole)) end
	settle()
	busy = false
	toolChanged()

	local degrees = string.format("%.4g°", math.deg(angle))
	toast(done == copies and "Circle done, every " .. degrees or "Only made " .. done .. " of " .. copies .. " copies", 3)
end

-- a click or drag is judged once the button is let go
connect(RunService.Heartbeat, function()
	if busy or duplicating or UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then return end

	local before, beforeTool = settled, settledTool
	settle()
	if before and settled and settledTool == beforeTool and selections[settledTool].watch then
		rememberLost(settledTool, before, settled)
	end
	unlockGui()
end)

-- input

local start

connect(UserInputService.InputBegan, function(input, processed)
	if input.UserInputType == Enum.UserInputType.MouseButton1 and not processed then
		local character = player.Character
		if character and character:FindFirstChild("BindTool") then
			start = UserInputService:GetMouseLocation()
		end
		return
	end

	if input.KeyCode == Enum.KeyCode.F and not processed then
		circle()
		return
	end

	if not ctrlDown() or UserInputService:GetFocusedTextBox() then return end

	if input.KeyCode == Enum.KeyCode.Z then
		undo()
	elseif input.KeyCode == Enum.KeyCode.Y then
		redo()
	end
end)

connect(UserInputService.InputChanged, function(input)
	if not start or input.UserInputType ~= Enum.UserInputType.MouseMovement then return end

	local mouse = UserInputService:GetMouseLocation()
	local low, size = start:Min(mouse), (mouse - start):Abs()

	box.Position = UDim2.fromOffset(low.X, low.Y)
	box.Size = UDim2.fromOffset(size.X, size.Y)
	box.Visible = size.Magnitude > 6
end)

connect(UserInputService.InputEnded, function(input)
	local kind = input.UserInputType
	if kind ~= Enum.UserInputType.MouseButton1 and kind ~= Enum.UserInputType.Touch then return end

	if stroke then
		local items = stroke
		stroke = nil
		commit("Paint", items)
	end

	if start then
		unlockGui()
		local from, dragged = start, box.Visible
		start = nil
		box.Visible = false
		if dragged then
			selectBox(from, UserInputService:GetMouseLocation())
		end
	end
end)

getgenv().stopBoxBind = function()
	for _, connection in connections do
		connection:Disconnect()
	end
	for i = #wraps, 1, -1 do
		local hooked = wraps[i]
		hooked.env[hooked.name] = hooked.original
	end
	ContextActionService:UnbindAction("BabftDuplicate")
	unlockGui()
	for _, native in muted do
		pcall(native.Enable, native)
	end
	if ring then ring:Destroy() end
	local display = player.PlayerGui:FindFirstChild("TrowelToolDisplayGui")
	if display and display.Mode.Value == "Circler" then
		display.Mode.Value = "Move"
	end
	gui:Destroy()
end

getgenv().babft = {undo = undo, redo = redo, select = selectBox, circle = circle, off = off, history = undoStack}
