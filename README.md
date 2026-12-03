# Omarchy Window Switcher

A Windows-style MRU Alt-Tab switcher with a passive, theme-aware Omarchy
overlay.

Its intent is to replicate the Alt-Tab behavior of Windows.

The switcher freezes the current window history when Alt-Tab starts, previews
each selection immediately, and promotes only the final selection when Alt is
released. Alt-Shift-Tab cycles in reverse.

While the switcher is open, hold Alt and press a key in `QWERTASDFZXCV` to
select and preview its window; releasing Alt still commits the selection.
These use physical QWERTY positions regardless of keyboard layout and also
work with Shift held. Labels appear left of the icons: the first row is
unassigned, rows 2–14 receive letters, and later rows remain unassigned.
Assignments stay fixed until the switcher closes; closing a window retires its
letter for that session. Unused letters do nothing while switching. Outside
the switcher, normal Alt-letter shortcuts are unaffected.

## Requirements

- Omarchy with the Quickshell overlay plugin system
- Hyprland with Lua configuration support

## Install

Install and enable the Omarchy plugin:

```bash
omarchy plugin add https://github.com/NicolasDorier/omarchy-window-switcher.git --enable
```

Load the switching behavior from your Hyprland Lua configuration:

```lua
local config_home = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
local window_switcher = dofile(config_home .. "/omarchy/plugins/nicolasdorier.window-switcher/hypr/window-switcher.lua")
window_switcher.setup()
```

`setup` accepts an optional `prepare_focus(window, callback)` adapter. This lets
another Hyprland module prepare special windows asynchronously without teaching
the switcher about their storage or lifecycle:

```lua
window_switcher.setup({ prepare_focus = floating_terminal.prepare_focus })
```

Reload Hyprland after adding the loader:

```bash
hyprctl reload
hyprctl configerrors
```

## Uninstall

Remove the Lua loader from your Hyprland configuration, then remove the plugin:

```bash
omarchy plugin remove nicolasdorier.window-switcher
```

## Validation

```bash
omarchy plugin validate .
qmllint -I /usr/share/omarchy/shell WindowSwitcher.qml
luac -p hypr/window-switcher.lua
lua tests/state-publication.lua
lua tests/shortcuts.lua
lua tests/session-switcher.lua
```

The OpenCode Sessions plugin can configure a second controller for Super+A.
Both overlays use `SwitcherSurface.qml`, so dimensions, scrim, scrolling, and
passive input behavior stay identical. See its
[setup guide](https://github.com/NicolasDorier/omarchy-opencode-sessions#readme).

See [docs/architecture.md](docs/architecture.md) for the integration design,
runtime state format, reload behavior, and troubleshooting.

## License

MIT
