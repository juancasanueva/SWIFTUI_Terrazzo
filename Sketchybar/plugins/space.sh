#!/bin/bash
# Updates one workspace item: its app icons, whether it is focused, and the monitor it sits on.
# A click goes to that workspace.

source "$HOME/.config/sketchybar/colors.sh"

TERRAZZO="/Applications/Terrazzo.app/Contents/MacOS/Terrazzo"

sid="${NAME#space.}"

if [ "$SENDER" = "mouse.clicked" ]; then
  "$TERRAZZO" workspace "$sid"
  exit 0
fi

# Moves the item to the monitor that shows its workspace now, so items follow Terrazzo when a
# monitor is unplugged or plugged back in.
update_display() {
  display=$("$TERRAZZO" list-workspaces --monitor all \
              --format '%{workspace} %{monitor-appkit-nsscreen-screens-id}' \
            | awk -v w="$sid" '$1 == w { print $2 }')
  sketchybar --set "$NAME" display="${display:-active}"
}

if [ "$SENDER" = "display_change" ] || [ "$SENDER" = "system_woke" ]; then
  update_display
  # Terrazzo moves workspaces right after the change; check again once it has settled.
  (sleep 2 && update_display) &
fi

apps="$("$TERRAZZO" list-windows --workspace "$sid" --format '%{app-name}' | sort -u)"

if [ -n "$apps" ]; then
  icon_strip=" "
  while IFS= read -r app; do
    icon_strip+=" $("$HOME/.config/sketchybar/plugins/icon_map.sh" "$app")"
  done <<< "$apps"
  sketchybar --set "$NAME" label="$icon_strip" label.drawing=on
else
  sketchybar --set "$NAME" label.drawing=off
fi

# FOCUSED_WORKSPACE comes with terrazzo_workspace_change; other events ask Terrazzo.
focused="${FOCUSED_WORKSPACE:-$("$TERRAZZO" list-workspaces --focused)}"

if [ "$sid" = "$focused" ]; then
  # RED at 25% opacity, so the pill stands apart from the app icons.
  sketchybar --animate sin 15 --set "$NAME" icon.highlight=on \
               background.color=0x40ed8796 \
               icon.y_offset=3 icon.y_offset=0
else
  sketchybar --animate sin 15 --set "$NAME" icon.highlight=off \
               background.color="$TRANSPARENT"
fi
