local M = {}

function M.setup(options)
	options = options or {}
	local prepare_focus = options.prepare_focus or function(window, callback)
		callback(true, window)
	end

	local modifier = options.modifier or "ALT"
	local cycle_key = options.cycle_key or "TAB"
	local forward = modifier .. " + " .. cycle_key
	local backward = modifier .. " + SHIFT + " .. cycle_key
	hl.unbind(forward)
	hl.unbind(backward)

	local LEFT_MODIFIER = options.modifier_codes and options.modifier_codes[1] or 64
	local RIGHT_MODIFIER = options.modifier_codes and options.modifier_codes[2] or 108
	local shortcut_letters = options.shortcut_letters or "QWERTASDFZXCV"
	-- XKB keycodes keep these shortcuts on physical QWERTY positions.
	local shortcut_keycodes = options.shortcut_keycodes or { 24, 25, 26, 27, 28, 38, 39, 40, 41, 52, 53, 54, 55 }
	local shortcut_bindings = {}
	local order = {}
	local session
	local origin_address
	local preparation_active = false
	local queued_focus
	local finalizing = false
	local modifier_keys_down = {}
	local state_path = options.state_path or ((os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/omarchy-window-switcher.json")
	local entries = {}
	local focus_clock = 0
	local entry_ranks = {}
	local window_ranks = {}

	local function target(window)
		return options.get_windows and window.target or window
	end

	local function remove_address(list, address)
		for index, candidate in ipairs(list or {}) do
			if candidate == address then
				table.remove(list, index)
				return index
			end
		end
	end

	local function promote(address)
		remove_address(order, address)
		table.insert(order, 1, address)
		if options.get_windows then
			focus_clock = focus_clock + 1
			entry_ranks[address] = focus_clock
		end
	end

	local function get_window(address)
		local window
		if options.get_windows then
			window = entries[address]
			-- Re-resolve the actual client after asynchronous lifecycle preparation.
			local client = window and hl.get_window("address:" .. target(window).address)
			if client and client.mapped then
				window.target = client
				window.workspace = client.workspace
				window.monitor = client.monitor
			else
				return nil
			end
		else
			window = address and hl.get_window("address:" .. address) or nil
		end
		if window and window.mapped then
			return window
		end
	end

	local function active_entry(active)
		if not options.get_windows then
			return active
		end
		for _, address in ipairs(order) do
			local entry = get_window(address)
			if entry and active and target(entry).address == active.address then
				return entry
			end
		end
	end

	local function workspace_selector(workspace)
		local name = workspace.addressable_name
		if name:match("^%d+$") or name:match("^special:") then
			return name
		end

		return "name:" .. name
	end

	local function workspace_is_active(workspace)
		local active = hl.get_active_workspace()
		if active and active.addressable_name == workspace.addressable_name then
			return true
		end

		local active_special = hl.get_active_special_workspace()
		return active_special and active_special.addressable_name == workspace.addressable_name
	end

	local function json_string(value)
		local escapes = {
			['"'] = '\\"',
			["\\"] = "\\\\",
			["\b"] = "\\b",
			["\f"] = "\\f",
			["\n"] = "\\n",
			["\r"] = "\\r",
			["\t"] = "\\t",
		}
		return '"'
			.. tostring(value or ""):gsub('[%z\1-\31\\"]', function(character)
				return escapes[character] or string.format("\\u%04x", string.byte(character))
			end)
			.. '"'
	end

	local function write_state(content)
		pcall(function()
			-- FileView can reload as soon as a write starts. Replace the complete
			-- document atomically so it never reads a truncated intermediate state.
			local temporary_path = state_path .. ".tmp"
			local file = io.open(temporary_path, "w")
			if file then
				local written = file:write(content, "\n")
				local closed = file:close()
				if written and closed then
					os.rename(temporary_path, state_path)
				end
				os.remove(temporary_path)
			end
		end)
	end

	local function close_overlay()
		for _, binding in pairs(shortcut_bindings) do
			if tostring(binding) ~= "HL.Keybind(expired)" then
				binding:set_enabled(false)
			end
		end
		write_state('{"version":1,"open":false}')
	end

	local function publish_overlay()
		if not session then
			close_overlay()
			return
		end

		local rows = {}
		local selected_index = 0
		for index, address in ipairs(session.history) do
			local window = get_window(address)
			if window then
				table.insert(
					rows,
					'{"title":' .. json_string(window.title)
						.. ',"className":' .. json_string(window.class)
						.. ',"shortcut":' .. json_string(session.shortcuts[address])
						.. (options.get_windows and window.session_state and (',"state":' .. json_string(window.session_state)) or "") .. "}"
				)
				if index == session.index then
					selected_index = #rows - 1
				end
			end
		end

		if #rows == 0 then
			close_overlay()
			return
		end

		write_state(
			'{"version":1,"open":true,"monitor":'
				.. json_string(session.monitor)
				.. ',"selected":'
				.. selected_index
				.. ',"windows":['
				.. table.concat(rows, ",")
				.. "]}"
		)
	end

	local function safely_publish_overlay()
		pcall(publish_overlay)
	end

	local function sync_order()
		local windows = options.get_windows and options.get_windows() or hl.get_windows({ mapped = true })
		if options.get_windows then
			entries = {}
			for _, window in ipairs(windows) do
				entries[window.address] = window
			end
		end
		table.sort(windows, function(left, right)
			if options.get_windows and left.focus_history_id == right.focus_history_id then
				return left.address < right.address
			end
			return left.focus_history_id < right.focus_history_id
		end)

		local eligible = {}
		for _, window in ipairs(windows) do
			if window.focus_history_id >= 0 then
				eligible[window.address] = true
			end
		end

		local synced = {}
		for _, address in ipairs(order) do
			if eligible[address] then
				table.insert(synced, address)
				eligible[address] = nil
			end
		end
		for _, window in ipairs(windows) do
			if eligible[window.address] then
				if options.get_windows then
					-- A newly scanned process may have been focused before its
					-- first snapshot arrived. Retain that observed focus rank,
					-- rather than treating discovery time as MRU.
					local rank = window_ranks[target(window).address] or -window.focus_history_id
					entry_ranks[window.address] = rank
					local position = #synced + 1
					for index, address in ipairs(synced) do
						if rank > (entry_ranks[address] or -math.huge) then
							position = index
							break
						end
					end
					table.insert(synced, position, window.address)
				else
					table.insert(synced, window.address)
				end
			end
		end
		order = synced
	end

	local run_focus_request

	local function finish_focus_request(request, success)
		preparation_active = false
		if request.completed then
			request.completed(success)
		end

		local next_request = queued_focus
		queued_focus = nil
		if next_request then
			run_focus_request(next_request)
		end
	end

	local function wait_for_focus(request)
		local attempts = 0
		local timer
		timer = hl.timer(function()
			attempts = attempts + 1
			local active = hl.get_active_window()
			local selected = get_window(request.address)
			if active and selected and active.address == target(selected).address then
				timer:set_enabled(false)
				finish_focus_request(request, true)
			elseif attempts >= 20 or not get_window(request.address) then
				timer:set_enabled(false)
				finish_focus_request(request, false)
			end
		end, { timeout = 50, type = "repeat" })
	end

	run_focus_request = function(request)
		preparation_active = true
		local selected = get_window(request.address)
		if not selected then
			finish_focus_request(request, false)
			return
		end

		prepare_focus(target(selected), function(ready)
			if not ready then
				finish_focus_request(request, false)
				return
			end

			local current = get_window(request.address)
			if not current or not current.workspace then
				finish_focus_request(request, false)
				return
			end

			if not workspace_is_active(current.workspace) then
				hl.dispatch(hl.dsp.focus({ workspace = workspace_selector(current.workspace) }))
			end
			hl.dispatch(hl.dsp.focus({ window = target(current) }))
			hl.dispatch(hl.dsp.window.bring_to_top())
			wait_for_focus(request)
		end)
	end

	local function request_focus(window, completed)
		local request = { address = window.address, completed = completed }
		if preparation_active then
			queued_focus = request
		else
			run_focus_request(request)
		end
	end

	local function focus_selection(current_session, completed)

		while #current_session.history > 0 do
			local selected = get_window(current_session.history[current_session.index])
			if selected then
				request_focus(selected, completed)
				return selected
			end

			table.remove(current_session.history, current_session.index)
			if #current_session.history == 0 then
				return
			elseif current_session.direction == 1 then
				current_session.index = ((current_session.index - 1) % #current_session.history) + 1
			else
				current_session.index = ((current_session.index - 2) % #current_session.history) + 1
			end
		end
	end

	local function begin_session(direction)
		sync_order()
		local origin = origin_address and hl.get_window("address:" .. origin_address)
		if not origin or not origin.mapped then origin = hl.get_active_window() end
		local active = active_entry(origin)
		if active then
			promote(active.address)
			if #order < 2 then
				return nil
			end

			local history = { active.address }
			for _, address in ipairs(order) do
				if address ~= active.address then
					table.insert(history, address)
				end
			end
			local monitor = active.monitor or hl.get_active_monitor()
			return {
				history = history,
				index = direction == 1 and 2 or #history,
				direction = direction,
				monitor = monitor and monitor.name or "",
				origin = active.address,
			}
		end

		if #order == 0 then
			return nil
		end

		local monitor = origin and origin.monitor or hl.get_active_monitor()
		return {
			history = { table.unpack(order) },
			index = (direction == 1 or options.external_starts_recent) and 1 or #order,
			direction = direction,
			monitor = monitor and monitor.name or "",
			origin = nil,
		}
	end

	local function select_shortcut(letter)
		if not session or finalizing then
			return
		end
		for index, address in ipairs(session.history) do
			if session.shortcuts[address] == letter and get_window(address) then
				session.index = index
				focus_selection(session)
				safely_publish_overlay()
				return
			end
		end
	end

	local function enable_shortcuts()
		session.shortcuts = {}
		for index, address in ipairs(session.history) do
			if index > 1 and index <= #shortcut_letters + 1 then
				session.shortcuts[address] = shortcut_letters:sub(index - 1, index - 1)
			end
		end
		for index, keycode in ipairs(shortcut_keycodes) do
			local letter = shortcut_letters:sub(index, index)
			for _, modifiers in ipairs({ modifier, modifier .. " + SHIFT" }) do
				local chord = modifiers .. " + code:" .. keycode
				local binding = shortcut_bindings[chord]
				if not binding or tostring(binding) == "HL.Keybind(expired)" then
					binding = hl.bind(chord, function()
						select_shortcut(letter)
					end)
					shortcut_bindings[chord] = binding
				end
				binding:set_enabled(true)
			end
		end
	end

	local function switch_by_history(direction)
		if finalizing then
			return
		end

		if not session then
			session = begin_session(direction)
			if not session then
				return
			end
			enable_shortcuts()
		else
			session.index = ((session.index - 1 + direction) % #session.history) + 1
			session.direction = direction
		end

		focus_selection(session)
		safely_publish_overlay()
	end

	local function end_session()
		if not session then
			return
		end

		local completed = session
		finalizing = true
		local selected_address
		local selected = focus_selection(completed, function(success)
			if success and selected_address then
				promote(selected_address)
			end
			finalizing = false
		end)
		selected_address = selected and selected.address or nil
		if not selected then
			finalizing = false
		end
		session = nil
		close_overlay()
	end

	-- Omarchy also evaluates this config in a stubbed Lua process to discover
	-- keybindings. Only the real compositor's reload event may clear live state.
	hl.on("config.reloaded", close_overlay)

	o.bind(forward, options.description or "Cycle windows by recent use", function()
		switch_by_history(1)
	end)
	o.bind(backward, (options.description or "Cycle windows by recent use") .. " in reverse", function()
		if not session and options.backward_fallback then
			options.backward_fallback()
		else
			switch_by_history(-1)
		end
	end)

	hl.on("window.active", function(window)
		if not session and not preparation_active and not finalizing and window then
			if options.get_windows then
				focus_clock = focus_clock + 1
				window_ranks[window.address] = focus_clock
				sync_order()
			end
			local entry = active_entry(window)
			if entry then promote(entry.address) end
		end
	end)

	local function remove_window(address)
		remove_address(order, address)
		entry_ranks[address] = nil
		if not session then
			return
		end

		local removed_index = remove_address(session.history, address)
		if not removed_index then
			return
		elseif #session.history == 0 then
			session = nil
			close_overlay()
		elseif removed_index < session.index then
			session.index = session.index - 1
			safely_publish_overlay()
		elseif removed_index == session.index then
			if session.direction == 1 then
				session.index = ((session.index - 1) % #session.history) + 1
			else
				session.index = ((session.index - 2) % #session.history) + 1
			end
			local current_session = session
			hl.timer(function()
				if session == current_session then
					focus_selection(current_session)
					safely_publish_overlay()
				end
			end, { timeout = 1, type = "oneshot" })
		else
			safely_publish_overlay()
		end
	end

	hl.on("window.close", function(window)
		if options.get_windows then
			window_ranks[window.address] = nil
			local removed = {}
			for address, entry in pairs(entries) do
				if target(entry).address == window.address then table.insert(removed, address) end
			end
			for _, address in ipairs(removed) do
				entries[address] = nil
				remove_window(address)
			end
		else
			remove_window(window.address)
		end
	end)

	if options.get_windows then
		-- Refresh metadata without admitting new rows or reassigning letters.
		hl.timer(function()
			if not session then return end
			sync_order()
			local removed = {}
			for _, address in ipairs(session.history) do
				if not get_window(address) then table.insert(removed, address) end
			end
			for _, address in ipairs(removed) do remove_window(address) end
			safely_publish_overlay()
		end, { timeout = 200, type = "repeat" })
	end

	-- Raw releases end a session even when the cycle binding consumes the press.
	hl.on("input.keyboard.key", function(keycode, _, key_state)
		if keycode ~= LEFT_MODIFIER and keycode ~= RIGHT_MODIFIER then
			return
		end

		if key_state ~= 0 and not modifier_keys_down[LEFT_MODIFIER] and not modifier_keys_down[RIGHT_MODIFIER] then
			local active = hl.get_active_window()
			origin_address = active and active.address or nil
		end
		modifier_keys_down[keycode] = key_state ~= 0
		if key_state == 0 and not modifier_keys_down[LEFT_MODIFIER] and not modifier_keys_down[RIGHT_MODIFIER] then
			end_session()
			origin_address = nil
		end
	end)
end

return M
