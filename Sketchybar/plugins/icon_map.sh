#!/usr/bin/env bash
# Prints the sketchybar-app-font glyph for an app name. icon_map_upstream.sh is the font's own map:
# https://github.com/kvndrsslr/sketchybar-app-font/releases/latest/download/icon_map.sh
source "$HOME/.config/sketchybar/plugins/icon_map_upstream.sh"
__icon_map "$1"

# Apps the font has no glyph for can borrow another one here, for example:
# case "$1" in
# "My Terminal") icon_result=":terminal:" ;;
# esac

# shellcheck disable=SC2154 # icon_result is set by __icon_map.
echo "$icon_result"
