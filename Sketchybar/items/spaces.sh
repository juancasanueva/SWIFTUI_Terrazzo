#!/bin/bash
# One item per Terrazzo workspace, 1 to 9, each on the monitor that shows its workspace.

TERRAZZO="/Applications/Terrazzo.app/Contents/MacOS/Terrazzo"

# Terrazzo triggers this event through `onWorkspaceChange` in ~/.config/terrazzo/settings.json.
sketchybar --add event terrazzo_workspace_change

for sid in $(seq 1 9); do
  display=$("$TERRAZZO" list-workspaces --monitor all \
              --format '%{workspace} %{monitor-appkit-nsscreen-screens-id}' \
            | awk -v w="$sid" '$1 == w { print $2 }')

  space=(
    display="${display:-active}"
    icon="$sid"
    icon.padding_left=10
    icon.padding_right=10
    padding_left=2
    padding_right=2
    label.padding_right=20
    icon.highlight_color="$RED"
    background.drawing=on
    background.color="$TRANSPARENT"
    background.height=24
    background.corner_radius=7
    label.font="sketchybar-app-font:Regular:16.0"
    label.background.height=26
    label.background.drawing=on
    label.background.color="$BACKGROUND_2"
    label.background.corner_radius=8
    label.drawing=off
    script="$PLUGIN_DIR/space.sh"
  )

  sketchybar --add item "space.$sid" left \
             --set "space.$sid" "${space[@]}" \
             --subscribe "space.$sid" mouse.clicked terrazzo_workspace_change front_app_switched \
                                      display_change system_woke
done

spaces=(
  background.color="$BACKGROUND_1"
  background.border_color="$BACKGROUND_2"
  background.border_width=2
  background.drawing=on
)

sketchybar --add bracket spaces '/space\..*/' \
           --set spaces "${spaces[@]}"

separator=(
  icon="›"
  icon.font="SF Pro:Bold:20.0"
  icon.y_offset=1
  padding_left=8
  padding_right=8
  label.drawing=off
  background.drawing=off
)

sketchybar --add item space_separator left \
           --set space_separator "${separator[@]}"
