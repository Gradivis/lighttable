--[[ Library > Plug-in Extras > Export LightTable collection to Finals.

Exports the photos in the collection the hand-off names into the photoshoot's Finals folder as `<original name>.jpg`:
from the original, full size, at the highest JPEG quality (Finals.jpegQuality), sRGB, 8 bits, no sharpening added,
metadata kept. Each final is rendered into a hidden folder inside Finals, then moved over any earlier final of the same
name, so a final is never half written. It writes nowhere else: nothing added back to the catalog, nothing opened
after. Alpha 45: a raw beside its camera JPEG makes the final and the JPEG is skipped with a note; two photos that
would still make one final export the first and refuse the other; a photoshoot linked to another catalog exports
nothing and says so. It refuses when the Finals folder is not there. It changes nothing in the catalog. Alpha 46: a
throw anywhere ends in one plain sentence (and the hidden export folder, when empty, is removed); a throw while one
photo renders fails that photo only; a master and its virtual copy in the collection make one final, not a refusal.
E6: with any other collection selected in the Collections panel, a folder picker opens every time, on the hand-off's
Finals folder, and that collection is exported into the folder chosen by the same rules; Cancel exports nothing. No
collection selected exports the hand-off collection as before; a smart collection, a collection set or several
collections is refused in one sentence (Finals.source). ]]

local LrApplication = import 'LrApplication'
local LrDialogs = import 'LrDialogs'
local LrExportSession = import 'LrExportSession'
local LrFileUtils = import 'LrFileUtils'
local LrFunctionContext = import 'LrFunctionContext'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local Finals = require 'Finals'
local Handoff = require 'Handoff'

local title = 'Export LightTable collection to Finals'

-- The hidden folder this run renders into, once made, so a failure can remove it when it is empty.
local temporary

local function say(message, kind)
	LrDialogs.message(title, message, kind or 'info')
end

local function named(collections, name)
	for _, candidate in ipairs(collections) do
		if candidate:getName() == name then return candidate end
	end
end

-- In the "LightTable" collection set (alpha 45), else at the top level, where alpha 43 made it.
local function findCollection(catalog, name)
	-- VERIFY: getChildCollectionSets() lists the top-level collection sets, and a set's getChildCollections() the
	-- collections in it.
	local set = named(catalog:getChildCollectionSets(), Handoff.collectionSet)
	-- VERIFY: getChildCollections() lists the top-level collections, and getName() a collection's name.
	return (set and named(set:getChildCollections(), name)) or named(catalog:getChildCollections(), name)
end

local function exportInto(collection, finals)
	local photos = collection:getPhotos()
	if #photos == 0 then
		return say('The collection "' .. collection:getName() .. '" is empty. Nothing was exported.')
	end

	local paths, copies = {}, {}
	for i, photo in ipairs(photos) do
		-- VERIFY: getRawMetadata('path') is the original's absolute path (a virtual copy gives its master's file).
		paths[i] = photo:getRawMetadata('path')
		-- VERIFY: getRawMetadata('isVirtualCopy') is true for a virtual copy, and getFormattedMetadata('copyName') its
		-- name ("Copy 1"); only used to choose one of a master and its copies, by the same rule every time.
		copies[i] = { virtual = photo:getRawMetadata('isVirtualCopy') == true, name = tostring(photo:getFormattedMetadata('copyName') or '') }
	end
	local plan = Finals.plan(paths, copies)
	local chosen = {}
	for _, i in ipairs(plan.export) do chosen[#chosen + 1] = photos[i] end

	local exported, failed, placed = 0, {}, {}
	for _, refused in ipairs(plan.refused) do failed[#failed + 1] = refused end
	if #chosen > 0 then
		temporary = Finals.temporaryFolder(finals, tostring(os.time()) .. '-' .. tostring(math.random(100000, 999999)))
		-- VERIFY: LrFileUtils.createDirectory(path) makes the folder.
		LrFileUtils.createDirectory(temporary)
		local session = LrExportSession({
			photosToExport = chosen,
			exportSettings = {
				-- VERIFY: the hard-drive export service, so nothing is uploaded anywhere.
				LR_exportServiceProvider = 'com.adobe.ag.export.file',
				LR_export_destinationType = 'specificFolder',
				LR_export_destinationPathPrefix = temporary,
				LR_export_useSubfolder = false,
				LR_format = 'JPEG',
				LR_jpeg_quality = Finals.jpegQuality,
				LR_jpeg_useLimitSize = false,
				LR_export_colorSpace = 'sRGB',
				LR_export_bitDepth = 8,
				LR_size_doConstrain = false,
				-- VERIFY: output sharpening off (no sharpening added) and all metadata kept, EXIF included.
				LR_outputSharpeningOn = false,
				LR_embeddedMetadataOption = 'all',
				-- VERIFY: 'rename' numbers a second render of one name in the temporary folder, so no file is ever replaced.
				LR_collisionHandling = 'rename',
				-- VERIFY: '{{image_name}}' is the Filename token (the original's name without its extension), and
				-- LR_extensionCase 'lowercase' gives `.jpg`. If not, LR_renamingTokensOn = false also keeps the name.
				LR_renamingTokensOn = true,
				LR_tokens = '{{image_name}}',
				LR_tokenCustomString = '',
				LR_extensionCase = 'lowercase',
				LR_reimportExportedPhoto = false,
				LR_removeLocationMetadata = false,
				-- VERIFY: nothing is opened or shown after the export.
				LR_export_postProcessing = 'doNothing',
				-- VERIFY: no watermark, whatever the last manual export used.
				LR_useWatermark = false,
			},
		})

		-- VERIFY: renditions() starts the export on this task and waitForRender() returns success and the written
		-- path (or a message on failure).
		for _, rendition in session:renditions() do
			local path = rendition.photo:getRawMetadata('path')
			local name = LrPathUtils.leafName(path)
			-- VERIFY: LrTasks.pcall (not pcall: waitForRender yields) returns false and the message when it throws.
			local ran, ok, pathOrMessage = LrTasks.pcall(function() return rendition:waitForRender() end)
			if not ran then
				failed[#failed + 1] = name .. ': ' .. tostring(ok)
			elseif ok then
				-- VERIFY: os.rename is available to plugins, as in plain Lua on macOS. Finals.place never replaces a
				-- final already there: a taken name gives the new one `<stem>-2.jpg`, `-3` ...
				local final, why = Finals.place(pathOrMessage, temporary, finals)
				if final then
					exported = exported + 1
					placed[path] = true
				else
					failed[#failed + 1] = name .. ': ' .. why
				end
			else
				failed[#failed + 1] = name .. ': ' .. tostring(pathOrMessage)
			end
		end
		-- Empty unless a render was left in it; then it stays, hidden, for a look.
		Finals.removeFolder(temporary)
	end

	local notes = {}
	for _, note in ipairs(plan.notes) do notes[#notes + 1] = note end
	for _, skip in ipairs(plan.skipped) do notes[#notes + 1] = Finals.skipNote(skip.name, skip.raw, placed[skip.rawPath]) end
	local lines = { Finals.counts(exported, #notes, #failed) .. ', into ' .. finals .. '.' }
	for _, note in ipairs(notes) do lines[#lines + 1] = note end
	if #failed > 0 then lines[#lines + 1] = 'Not exported: ' .. table.concat(failed, '; ') .. '.' end
	say(table.concat(lines, '\n'), #failed > 0 and 'warning' or 'info')
end

-- E6: a selected source as Finals.source reads it.
local function describe(source)
	if type(source) ~= 'table' then return { kind = 'other' } end
	-- VERIFY: an SDK object's :type() names its class ('LrCollection', 'LrCollectionSet', 'LrFolder', ...); the special
	-- sources (All Photographs and the like) are not tables.
	local ok, class = pcall(function() return source:type() end)
	if not ok then return { kind = 'other' } end
	if class == 'LrCollectionSet' then return { kind = 'set' } end
	if class ~= 'LrCollection' then return { kind = 'other' } end
	-- VERIFY: isSmartCollection() is true for a smart collection, and localIdentifier is the same number for one
	-- collection however it was found.
	if source:isSmartCollection() then return { kind = 'smart' } end
	return { kind = 'collection', id = source.localIdentifier }
end

local function exportFinals()
	local handoff, problem = Handoff.read(Handoff.pointer(LrPathUtils.getStandardFilePath('home')))

	local catalog = LrApplication.activeCatalog()
	if handoff then
		-- VERIFY: catalog:getPath() is the open catalog's absolute path (the catalog file itself).
		local wrong = Handoff.catalogProblem(handoff, catalog:getPath())
		if wrong then return say(wrong) end
	end
	local handoffCollection = handoff and findCollection(catalog, handoff.collection)

	-- VERIFY: getActiveSources() lists what is selected in the left panels: collections, collection sets, folders,
	-- or a special source such as All Photographs.
	local active = catalog:getActiveSources() or {}
	local sources = {}
	for i, source in ipairs(active) do sources[i] = describe(source) end
	local which, detail = Finals.source(sources, handoffCollection and handoffCollection.localIdentifier)
	if not which then return say(detail) end

	if which == 'other' then
		local collection = active[detail]
		local finals = handoff and handoff.finals
		local start = finals and LrFileUtils.exists(finals) == 'directory' and finals or nil
		-- VERIFY: runOpenPanel returns an array of the chosen paths, or nil on Cancel, and initialDirectory opens it
		-- in that folder.
		local chosen = LrDialogs.runOpenPanel({
			title = 'Export "' .. collection:getName() .. '" to a folder',
			prompt = 'Export',
			canChooseFiles = false,
			canChooseDirectories = true,
			canCreateDirectories = true,
			allowsMultipleSelection = false,
			initialDirectory = start,
		})
		if not chosen or not chosen[1] then return end
		return exportInto(collection, chosen[1])
	end

	if not handoff then return say(problem, 'warning') end
	local finals = handoff.finals
	if not finals or string.sub(finals, 1, 1) ~= '/' then
		return say('This photoshoot names no Finals folder in LightTable. Nothing was exported.', 'warning')
	end
	if LrFileUtils.exists(finals) ~= 'directory' then
		return say('The Finals folder isn\'t there: ' .. finals .. '. Nothing was exported.', 'warning')
	end
	if not handoffCollection then
		return say('There is no collection "' .. handoff.collection .. '" in this catalog. Choose Add LightTable selection first.')
	end
	exportInto(handoffCollection, finals)
end

-- VERIFY: postAsyncTaskWithContext(name, func) runs func(context) on its own task, and the context's
-- addFailureHandler(handler) calls handler(status, message) when func throws, instead of Lightroom's own error box.
LrFunctionContext.postAsyncTaskWithContext(title, function(context)
	context:addFailureHandler(function(_, message)
		if temporary then Finals.removeFolder(temporary) end
		say(Finals.stopped('The export', message), 'warning')
	end)
	exportFinals()
end)
