local function fixture(count, deferred, configure)
	local f = { bindings = {}, events = {}, timers = {}, windows = {}, preparations = {} }
	local workspace = { addressable_name = "1" }
	for index = 1, count do
		f.windows[index] = {
			address = tostring(index), mapped = true, focus_history_id = index - 1,
			title = "Window " .. index, class = "test", workspace = workspace,
		}
	end
	f.active = f.windows[1]
	local environment = setmetatable({
		io = {
			open = function()
				return {
					write = function(self, content) f.state = content; return self end,
					close = function() return true end,
				}
			end,
		},
		os = {
			getenv = function() return "/runtime" end,
			rename = function() return true end,
			remove = function() return true end,
		},
		o = {
			bind = function(chord, _, callback)
				f.bindings[chord] = { enabled = true, callback = callback }
			end,
		},
		hl = {
			bind = function(chord, callback)
				local binding = { enabled = true, callback = callback }
				function binding:set_enabled(enabled) self.enabled = enabled end
				f.bindings[chord] = binding
				return binding
			end,
			unbind = function() end,
			on = function(name, callback) f.events[name] = callback end,
			get_windows = function()
				local result = {}
				for _, window in ipairs(f.windows) do
					if window.mapped then table.insert(result, window) end
				end
				return result
			end,
			get_window = function(selector)
				for _, window in ipairs(f.windows) do
					if selector == "address:" .. window.address then return window end
				end
			end,
			get_active_window = function() return f.active end,
			get_active_workspace = function() return workspace end,
			get_active_monitor = function() return { name = "test" } end,
			dispatch = function(action)
				if action and action.window then f.active = action.window end
			end,
			timer = function(callback, options)
				local timer = { enabled = true, callback = callback, once = options.type == "oneshot" }
				function timer:set_enabled(enabled) self.enabled = enabled end
				table.insert(f.timers, timer)
				return timer
			end,
			dsp = {
				focus = function(options) return options end,
				window = { bring_to_top = function() end },
			},
		},
	}, { __index = _G })
	local module = assert(loadfile(arg[1] or "hypr/window-switcher.lua", "t", environment))()
	local options = {
		prepare_focus = function(_, callback)
			if deferred then table.insert(f.preparations, callback) else callback(true) end
		end,
	}
	for key, value in pairs(configure and configure(f) or {}) do options[key] = value end
	module.setup(options)
	function f:press(chord)
		local binding = self.bindings[chord]
		if binding and binding.enabled then binding.callback(); return true end
		return false
	end
	function f:key(code, state) self.events["input.keyboard.key"](code, nil, state) end
	function f:tick()
		local timers = { table.unpack(self.timers) }
		for _, timer in ipairs(timers) do
			if timer.enabled then
				if timer.once then timer.enabled = false end
				timer.callback()
			end
		end
	end
	function f:open()
		self:key(64, 1)
		self:press("ALT + TAB")
		self:tick()
	end
	function f:close_window(index)
		self.windows[index].mapped = false
		self.events["window.close"](self.windows[index])
		self:tick()
	end
	return f
end

if ... == "fixture" then return fixture end

-- All thirteen physical positions, including Shift, select without closing.
local codes = { 24, 25, 26, 27, 28, 38, 39, 40, 41, 52, 53, 54, 55 }
local letters = "QWERTASDFZXCV"
local f = fixture(15)
assert(not f:press("ALT + code:24"), "inactive shortcuts stole application input")
f:open()
assert(f.state:find('"title":"Window 1","className":"test","shortcut":""', 1, true))
assert(f.state:find('"title":"Window 15","className":"test","shortcut":""', 1, true))
for index, code in ipairs(codes) do
	local letter = letters:sub(index, index)
	assert(f.state:find('"title":"Window ' .. (index + 1) .. '","className":"test","shortcut":"' .. letter .. '"', 1, true))
	assert(f:press("ALT + code:" .. code))
	f:tick()
	assert(f.active == f.windows[index + 1], "shortcut selected the wrong window")
	assert(f.state:find('"open":true', 1, true), "letter closed the switcher")
	f:press("ALT + SHIFT + code:" .. code)
	f:tick()
	assert(f.active == f.windows[index + 1], "Shift changed shortcut target")
end
f:key(108, 1)
f:key(64, 0)
assert(f.state:find('"open":true', 1, true), "closed while the other Alt was held")
f:key(108, 0)
f:tick()
assert(f.state == '{"version":1,"open":false}', "Alt release did not close")
assert(not f:press("ALT + code:24"), "shortcuts stayed enabled after Alt release")
f:open()
assert(f.state:find('"title":"Window 14","className":"test","shortcut":""', 1, true),
	"committed window was not promoted for the next session")

-- Removing rows never reassigns their letters, including the skipped origin.
f = fixture(5)
f:open()
f:close_window(2)
local before = f.state
assert(f:press("ALT + code:24"), "retired letter must still be consumed")
assert(f.state == before, "retired letter selected another row")
f:close_window(1)
f:press("ALT + code:26")
f:tick()
assert(f.active == f.windows[4], "row removal changed a surviving letter")
assert(f.state:find('"selected":1', 1, true), "selection did not follow compacted rows")
assert(f.state:find('"title":"Window 3","className":"test","shortcut":"W"', 1, true))
before = f.state
assert(f:press("ALT + code:55"), "unassigned letter must be consumed")
assert(f.state == before, "unassigned letter changed selection")

-- Letter previews and Alt-release finalization share the serialized focus queue.
f = fixture(4, true)
f:open()
f:press("ALT + code:25")
f:press("ALT + code:26")
assert(#f.preparations == 1, "focus preparations overlapped")
f:key(64, 0)
assert(f.state == '{"version":1,"open":false}')
table.remove(f.preparations, 1)(true)
f:tick()
assert(#f.preparations == 1, "latest request was not queued")
table.remove(f.preparations, 1)(true)
f:tick()
assert(f.active == f.windows[4], "Alt release lost the latest letter selection")
assert(not f:press("ALT + code:26"))

-- Closing every window releases interception even without an Alt release.
f = fixture(2)
f:open()
f:close_window(2)
f:close_window(1)
assert(not f:press("ALT + code:24"), "empty session kept intercepting keys")
print("Physical shortcuts preview, retain assignments, and commit only on Alt release")
