#!/bin/bash
# Shows the front app, with a small bounce when it changes.

if [ "$SENDER" = "front_app_switched" ]; then
  # Terrazzo takes focus on an empty workspace, where no app should show.
  if [ "$INFO" = "Terrazzo" ]; then
    sketchybar --set "$NAME" drawing=off
    exit 0
  fi

  sketchybar --set "$NAME" drawing=on \
                           icon="$("$HOME/.config/sketchybar/plugins/icon_map.sh" "$INFO")" \
                           label="$INFO" \
             --animate sin 15 --set "$NAME" icon.y_offset=5 icon.y_offset=0 \
                                              label.y_offset=3 label.y_offset=0
fi
