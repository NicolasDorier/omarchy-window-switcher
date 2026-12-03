# Architecture

## Components

`hypr/window-switcher.lua` returns a module whose `setup` function owns the
Alt-Tab bindings, MRU history, selection, and focus changes.
`WindowSwitcher.qml` hosts passive `SwitcherSurface.qml` instances for normal
windows and OpenCode sessions. Both only render state; neither captures keyboard
or pointer input.

When an Alt-Tab session starts, the Lua code freezes the current history with
the active window first. Regular Alt-Tab selects the second entry, while
Alt-Shift-Tab starts from the end. Releasing Alt promotes only the final
selection while preserving the relative order of every other window.

One `session` table contains the frozen history, selection, direction, origin,
and monitor, plus shortcut labels keyed by window address. A `nil` session
means Alt-Tab is inactive. Physical Alt-letter bindings (including Shift
variants) are enabled only during a session, without changing submaps.
Letters use the same asynchronous preview pipeline as Tab and never commit
the session. Address-based assignments survive row removals without reuse.

The switcher has no knowledge of floating-terminal tags or parking workspaces.
Callers can inject an asynchronous `prepare_focus(window, callback)` function
through `setup`. The callback must receive a truthy first argument when the
window is ready to focus. Without an adapter, preparation completes immediately.

The dotfiles integration injects `floating_terminal.prepare_focus`. That module
restores parked terminals and hides a workspace's visible terminal before a
different window there is focused. Keeping those rules in their owning module
prevents the switcher and terminal state machines from diverging.

## Runtime State

### Scoped Controllers

`setup` can configure another instance through `modifier`, `cycle_key`,
`modifier_codes` (left/right raw XKB codes), `shortcut_letters`,
`shortcut_keycodes`, `state_path`, and `description`. Defaults retain normal
Alt-Tab behavior. `external_starts_recent` starts at the first scoped entry even
when the initial chord is reversed and the origin is outside the scope.

An optional `get_windows()` supplies window-shaped entries whose `address` is a
stable identity, with `target` pointing to the actual Hyprland client.
They supply `mapped`, `focus_history_id`, `title`, `class`, `workspace`, and
`monitor`; optional `session_state` replaces the application icon with the
session state indicator. This keeps multiple processes in one window distinct
without changing the shared focus queue or lifecycle adapter.

Scoped controllers refresh metadata and remove ineligible entries every 200 ms
while open, without admitting new rows or changing shortcut assignments. Each
instance owns its MRU and publishes to its own state file. The OpenCode adapter
owns process validation and scanner decoding, not this controller.

### Overlay Document

The Lua code writes the current selection to:

```text
$XDG_RUNTIME_DIR/omarchy-window-switcher.json
```

The version 1 document contains the overlay visibility, origin monitor,
selected zero-based index, and visible windows:

```json
{
  "version": 1,
  "open": true,
  "monitor": "eDP-1",
  "selected": 1,
  "windows": [
    {
      "title": "Terminal",
      "className": "com.mitchellh.ghostty",
      "shortcut": ""
    }
  ]
}
```

Outside an Alt-Tab session, the file contains:

```json
{"version":1,"open":false}
```

The writer stages each update in a sibling temporary file, then atomically
renames it over the published file. This prevents the QML `FileView` watcher
from reading a partial document and briefly closing the overlay while Alt is
still held. Invalid documents still close the overlay rather than leaving stale
state visible. The overlay is click-through, appears only on the origin monitor,
and uses Omarchy's current menu colors, spacing, typography, and borders.

## Window Icons

Icons are resolved from matching desktop entries before falling back to the
window class. Brave tabs whose titles identify Gmail or GitHub use the bundled
site icons.

## Reloading

`setup` registers handlers without writing runtime state: Omarchy also evaluates
the Lua config with stubbed Hyprland APIs to discover keybindings. Clearing the
overlay during that scan would hide an active Alt-Tab session. The real
compositor's `config.reloaded` event clears any stale overlay after a reload.

Hyprland automatically reloads Lua configuration changes. Validate a reload
with:

```bash
hyprctl reload
hyprctl configerrors
```

Omarchy detects local plugin changes, but loaded QML can remain cached. Restart
the shell after changing `WindowSwitcher.qml`:

```bash
omarchy restart shell
```

A rescan is sufficient when only plugin discovery changed:

```bash
omarchy-shell shell rescanPlugins
```

If the overlay does not appear, verify that the runtime state becomes
`"open":true` while Alt is held and that Omarchy reports the plugin as enabled:

```bash
omarchy plugin list --json | jq \
  '.[] | select(.id == "nicolasdorier.window-switcher")'
```
