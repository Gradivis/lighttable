#!/bin/sh
# Copies the LightTable plugin to the folder Lightroom Classic loads plugins from at startup.
# Run it with Lightroom Classic quit; it refuses while Lightroom runs and never quits it.
# It writes only <Modules>/LightTable.lrdevplugin, and never touches a catalog or anything else of Adobe's.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
source="$here/LightTable.lrdevplugin"
modules="$HOME/Library/Application Support/Adobe/Lightroom/Modules"
target="$modules/LightTable.lrdevplugin"

# By pid: the process named exactly "Adobe Lightroom Classic" (VERIFY: the app's executable name).
if pids=$(pgrep -x "Adobe Lightroom Classic"); then
	echo "Lightroom Classic is running (pid $(echo $pids | tr '\n' ' ')). Quit it, then run this again. Nothing was copied."
	exit 1
fi

if [ ! -f "$source/Info.lua" ]; then
	echo "The plugin isn't at $source. Nothing was copied."
	exit 1
fi

mkdir -p "$modules"
ditto "$source" "$target"
echo "Copied the LightTable plugin to:"
echo "  $target"
echo "Start Lightroom Classic: the plugin's items are under Library > Plug-in Extras."
