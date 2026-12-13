# dmgbuild settings for the Presence installer. Run via scripts/dmg.sh, which
# passes `app` and `background` as defines.
#
# Coordinates are the icon centres in points, and must match where
# design/render.swift draws the wells and arrow on the background.

import os

app = defines["app"]  # noqa: F821 — injected by dmgbuild
app_name = os.path.basename(app)

format = "UDZO"  # zlib: opens on every macOS, unlike ULMO
filesystem = "HFS+"
size = None

files = [app]
symlinks = {"Applications": "/Applications"}

# The volume shows the app's own icon when mounted.
icon = os.path.join(app, "Contents", "Resources", "AppIcon.icns")

background = defines["background"]  # noqa: F821
window_rect = ((200, 120), (640, 420))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

# "Presence", not "Presence.app".
hide_extensions = [app_name]

icon_size = 128
text_size = 13
arrange_by = None
icon_locations = {
    app_name: (180, 172),
    "Applications": (460, 172),
}
