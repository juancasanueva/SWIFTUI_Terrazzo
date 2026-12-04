#!/bin/bash
# The app in front, with its icon.

front_app=(
  script="$PLUGIN_DIR/front_app.sh"
  icon.font="sketchybar-app-font:Regular:16.0"
  icon.color="$WHITE"
  icon.padding_right=4
  padding_left=0
  label.color="$WHITE"
  label.font="$FONT:Black:12.0"
  associated_display=active
  updates=on # Keep the script running while hidden, or the item could never show again.
)

sketchybar --add item front_app left \
           --set front_app "${front_app[@]}" \
           --subscribe front_app front_app_switched
