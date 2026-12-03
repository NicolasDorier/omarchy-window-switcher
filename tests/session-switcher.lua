local fixture = assert(loadfile("tests/shortcuts.lua"))("fixture")

local function sessions(count, deferred)
	return fixture(count, deferred, function(f)
		f.records = {}
		for index, window in ipairs(f.windows) do
			f.records[index] = {
				address = "pid:" .. index, target = window, mapped = true,
				focus_history_id = window.focus_history_id, title = "Session " .. index,
				class = "test", workspace = window.workspace, session_state = "idle",
			}
		end
		return {
			modifier = "SUPER", cycle_key = "A", modifier_codes = { 133, 134 },
			shortcut_letters = "QWERTSDFZXCV",
			shortcut_keycodes = { 24, 25, 26, 27, 28, 39, 40, 41, 52, 53, 54, 55 },
			get_windows = function() return f.records end,
			external_starts_recent = true,
			backward_fallback = function() f.fallbacks = (f.fallbacks or 0) + 1 end,
		}
	end)
end

local function open(f, reverse)
	f:key(133, 1)
	f:press(reverse and "SUPER + SHIFT + A" or "SUPER + A")
	f:tick()
	f:tick()
end

local function release(f)
	f:key(133, 0)
	f:tick()
	f:tick()
end

-- The current eligible process is skipped, previews don't become MRU, and
-- committing a physical letter changes the next session's initial target.
local f = sessions(4)
f:press("SUPER + SHIFT + A")
assert(f.fallbacks == 1 and not f.state, "closed switcher stole the normal reverse shortcut")
open(f)
assert(f.active == f.windows[2])
f.events["window.active"](f.active)
f:press("SUPER + A")
f:tick()
assert(f.active == f.windows[3])
f:press("SUPER + SHIFT + A")
f:tick()
assert(f.active == f.windows[2])
assert(f.fallbacks == 1, "reverse cycling launched the closed-switcher action")
f:press("SUPER + code:26")
f:tick()
assert(f.active == f.windows[4])
f:key(134, 1)
f:key(133, 0)
assert(f.state:find('"open":true', 1, true), "one Super release committed too early")
f:key(134, 0)
f:tick()
assert(f.state == '{"version":1,"open":false}')
open(f)
assert(f.active == f.windows[1], "previews reordered session MRU")
assert(not f:press("SUPER + code:38"), "A's physical code conflicts with cycle key")
release(f)
assert(not f:press("SUPER + code:24"), "closed switcher consumed application input")
f:press("SUPER + SHIFT + A")
assert(f.fallbacks == 2 and f.state == '{"version":1,"open":false}',
	"normal reverse shortcut was not restored after closing")

-- From another application use the most recent session, including a singleton;
-- with a current singleton (or no sessions) nothing is opened or focused.
f = sessions(1)
f.active = { address = "browser", monitor = { name = "origin-monitor" } }
open(f)
assert(f.active == f.windows[1])
assert(f.state:find('"monitor":"origin-monitor"', 1, true))
release(f)
local before = f.state
open(f)
assert(f.state == before, "singleton switched to itself")
f = sessions(0)
open(f)
assert(not f.state, "empty scope opened an overlay")
f = sessions(3)
f.active = { address = "browser" }
open(f)
assert(f.active == f.windows[1], "another application did not start at the most recent session")

-- A process focused before its first scanner snapshot still has the correct
-- MRU position when switching later from an unrelated application.
f = sessions(3)
local delayed = table.remove(f.records, 3)
f.active = f.windows[1]
f.events["window.active"](f.active)
f.active = f.windows[3]
f.events["window.active"](f.active)
f.active = { address = "browser" }
f.events["window.active"](f.active)
table.insert(f.records, delayed)
open(f)
assert(f.active == f.windows[3], "scanner latency lost a real session focus")

-- Snapshot refresh changes icons/title and removes dead processes without
-- reassigning letters, adding new rows, or requiring their terminal to close.
f = sessions(5)
open(f)
f.records[3].session_state = "busy"
f.records[3].title = '<img src="https://invalid/">\nNew'
table.remove(f.records, 2)
f:tick()
assert(f.state:find('"title":"<img src=\\"https://invalid/\\">\\nNew"', 1, true))
assert(f.state:find('"shortcut":"W","state":"busy"', 1, true))
assert(not f.state:find('"title":"Session 2"', 1, true))
before = f.state
f:press("SUPER + code:24")
assert(f.state == before, "retired shortcut was recycled")
f.records[#f.records + 1] = {
	address = "new", target = f.windows[2], mapped = true, focus_history_id = 0,
	title = "New session", class = "test", workspace = f.windows[2].workspace, session_state = "attention",
}
f:tick()
assert(not f.state:find('"title":"New session"', 1, true), "new process entered frozen rows")
f:press("SUPER + SHIFT + code:26")
f:tick()
assert(f.active == f.windows[4], "refresh shifted a surviving shortcut")
release(f)
open(f)
assert(f.state:find('"title":"New session"', 1, true), "new process missing from next session")

-- Multiple TUI processes in one client keep separate identities and status;
-- closing the client removes every matching process and releases interception.
f = sessions(3)
f.records[3].target = f.windows[2]
f.records[3].session_state = "attention"
open(f)
assert(f.state:find('"title":"Session 2"', 1, true))
assert(f.state:find('"title":"Session 3"', 1, true))
f:close_window(2)
assert(not f.state:find('"title":"Session 2"', 1, true))
assert(not f.state:find('"title":"Session 3"', 1, true))
f:close_window(1)
assert(f.state == '{"version":1,"open":false}')
assert(not f:press("SUPER + code:24"))

-- A rapid Super release must wait for parked-window preparation, serialized
-- behind the in-flight preview, before promoting the final process.
f = sessions(4, true)
open(f)
f:press("SUPER + code:26")
release(f)
assert(#f.preparations == 1, "parked-window preparations overlapped")
table.remove(f.preparations, 1)(true)
f:tick()
assert(#f.preparations == 1)
table.remove(f.preparations, 1)(true)
f:tick()
assert(f.active == f.windows[4], "Super release lost final asynchronous selection")
print("Session scope preserves process identity, frozen MRU, live metadata, and passive Super commit")
