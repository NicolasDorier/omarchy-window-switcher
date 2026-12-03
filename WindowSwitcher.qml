import QtQuick
import Quickshell

Item {
  id: root
  property var shell: null
  property var manifest: null

  SwitcherSurface {
    shell: root.shell
    manifest: root.manifest
  }

  SwitcherSurface {
    shell: root.shell
    manifest: root.manifest
    statePath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarchy-opencode-switcher.json"
    surfaceNamespace: "nicolasdorier-opencode-switcher"
  }
}
