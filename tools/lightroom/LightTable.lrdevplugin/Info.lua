--[[ LightTable plugin for Lightroom Classic (alpha 43).

Two items under Library > Plug-in Extras: add the originals LightTable sent (in place, nothing copied) to a
collection named after the photoshoot, and export that collection as full-size sRGB 8-bit JPEGs into the
photoshoot's Finals folder. Installed by tools/lightroom/install-plugin.sh while Lightroom is closed. ]]

return {
	LrSdkVersion = 6.0,
	LrSdkMinimumVersion = 6.0,
	LrToolkitIdentifier = 'com.hyperhumans.lighttable',
	LrPluginName = 'LightTable',
	-- VERIFY: LrLibraryMenuItems entries show under Library > Plug-in Extras (SDK Guide, "Adding custom menu items").
	LrLibraryMenuItems = {
		{ title = 'Add LightTable selection', file = 'AddSelection.lua' },
		{ title = 'Export LightTable collection to Finals', file = 'ExportToFinals.lua' },
	},
	VERSION = { major = 0, minor = 43, revision = 0, build = 1 },
}
