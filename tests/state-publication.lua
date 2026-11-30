-- Model a watcher reading the published path during every writer operation.
local state_path = "/runtime/omarchy-window-switcher.json"
local files = {}
local bindings = {}
local events = {}
local expected_state
local workspace = { addressable_name = "1" }
local windows = {
	{ address = "a", mapped = true, focus_history_id = 0, title = "First", class = "test", workspace = workspace },
	{ address = "b", mapped = true, focus_history_id = 1, title = "Second", class = "test", workspace = workspace },
}

local function check_reader()
	assert(files[state_path] == expected_state, "reader observed an incomplete state update")
end

local environment = setmetatable({
	io = {
		open = function(path, mode)
			assert(mode == "w")
			files[path] = ""
			check_reader()
			return {
				write = function(self, ...)
					for _, part in ipairs({ ... }) do
						for character in part:gmatch(".") do
							files[path] = files[path] .. character
							check_reader()
						end
					end
					return self
				end,
				close = function()
					check_reader()
					return true
				end,
			}
		end,
	},
	os = {
		getenv = function(name)
			assert(name == "XDG_RUNTIME_DIR")
			return "/runtime"
		end,
		rename = function(source, destination)
			check_reader()
			assert(destination == state_path)
			assert(files[source] and files[source]:sub(-1) == "\n", "published before writing completed")
			files[destination] = files[source]
			files[source] = nil
			expected_state = files[destination]
			return true
		end,
		remove = function(path)
			files[path] = nil
			return true
		end,
	},
	o = {
		bind = function(key, _, callback)
			bindings[key] = callback
		end,
	},
	hl = {
		bind = function()
			return { set_enabled = function() end }
		end,
		unbind = function() end,
		on = function(name, callback) events[name] = callback end,
		get_windows = function() return { windows[1], windows[2] } end,
		get_window = function(selector)
			for _, window in ipairs(windows) do
				if selector == "address:" .. window.address then return window end
			end
		end,
		get_active_window = function() return windows[1] end,
		get_active_workspace = function() return workspace end,
		get_active_monitor = function() return { name = "test-monitor" } end,
		dispatch = function() end,
		timer = function() end,
		dsp = {
			focus = function() end,
			window = { bring_to_top = function() end },
		},
	},
}, { __index = _G })

local module = assert(loadfile(arg[1] or "hypr/window-switcher.lua", "t", environment))()
module.setup()
assert(files[state_path] == nil, "keybinding discovery must not modify live state")
events["config.reloaded"]()
assert(files[state_path] == '{"version":1,"open":false}\n', "initial state was not published")

bindings["ALT + TAB"]()
assert(files[state_path]:find('"open":true', 1, true), "open state was not published")
assert(files[state_path]:find('"selected":1', 1, true), "selection was not published")
bindings["ALT + TAB"]()
assert(files[state_path]:find('"selected":0', 1, true), "updated selection was not published")
local active_state = files[state_path]
module.setup()
assert(files[state_path] == active_state, "keybinding discovery closed an active session")
assert(files[state_path .. ".tmp"] == nil, "temporary state was not cleaned up")
print("State publication is atomic, and keybinding discovery leaves live state untouched")
