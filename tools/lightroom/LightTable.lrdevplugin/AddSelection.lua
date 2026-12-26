--[[ Library > Plug-in Extras > Add LightTable selection.

Reads the hand-off LightTable wrote, adds each `file=` original to this catalog where it is (nothing is copied
or moved; one already in the catalog is used as it is), puts them all in a collection with the hand-off's name
inside the collection set "LightTable" (both made the first time, reused after), shows that collection and selects
them. Alpha 45: when the photoshoot is linked to a catalog and another is open, it adds nothing and says so.
Alpha 46: a camera JPEG sent with its raw is left out with a note (Lightroom keeps it with the raw, which makes the
final), a JPEG Lightroom refuses because its raw is beside it is a note too, and a throw ends in one sentence. ]]

local LrApplication = import 'LrApplication'
local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrFunctionContext = import 'LrFunctionContext'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local Finals = require 'Finals'
local Handoff = require 'Handoff'

local title = 'Add LightTable selection'

local function add()
	-- VERIFY: getStandardFilePath('home') returns the user's home folder.
	local handoff, problem = Handoff.read(Handoff.pointer(LrPathUtils.getStandardFilePath('home')))
	if not handoff then
		LrDialogs.message(title, problem, 'warning')
		return
	end

	local catalog = LrApplication.activeCatalog()
	-- Alpha 45: a photoshoot linked to a catalog adds nothing to any other; the plugin never switches catalogs.
	-- VERIFY: catalog:getPath() is the open catalog's absolute path (the catalog file itself).
	local wrong = Handoff.catalogProblem(handoff, catalog:getPath())
	if wrong then
		LrDialogs.message(title, wrong, 'info')
		return
	end

	local present, missing = {}, {}
	for _, path in ipairs(handoff.files) do
		-- VERIFY: LrFileUtils.exists returns 'file', 'directory' or false.
		if LrFileUtils.exists(path) == 'file' then
			present[#present + 1] = path
		else
			missing[#missing + 1] = LrPathUtils.leafName(path)
		end
	end
	if #present == 0 then
		LrDialogs.message(title, 'None of the ' .. #handoff.files .. ' files LightTable sent is there now. Nothing was added.', 'warning')
		return
	end

	-- VERIFY: by default Lightroom treats a JPEG beside its raw as part of the raw (Preferences > General, "Treat JPEG
	-- files next to raw files as separate photos" off), so addPhoto on the JPEG may fail. Only the raw is added.
	local plan = Finals.addPlan(present)
	local isFile = function(path) return LrFileUtils.exists(path) == 'file' end
	local photos, added, already, failed, leftOut, notAdded = {}, 0, 0, {}, plan.notes, {}

	-- Three separate write gates: an object made inside a gate is only used after that gate has ended.
	-- VERIFY: withWriteAccessDo(actionName, func, { timeout = seconds }) waits up to timeout for write access.
	catalog:withWriteAccessDo(title, function()
		for _, path in ipairs(plan.add) do
			-- VERIFY: findPhotoByPath(path) returns nil for a file not in the catalog.
			local photo = catalog:findPhotoByPath(path)
			if photo then
				already = already + 1
				photos[#photos + 1] = photo
			else
				-- VERIFY: addPhoto(path) adds the file in place (Add, not Copy or Move) and returns the LrPhoto;
				-- LrTasks.pcall (not pcall) because addPhoto may yield.
				local ok, result = LrTasks.pcall(function() return catalog:addPhoto(path) end)
				local sibling = not Finals.isRaw(path) and Finals.rawSibling(path, isFile)
				if ok and result then
					added = added + 1
					photos[#photos + 1] = result
				elseif sibling then
					-- Alpha 47: the JPEG was sent without its raw, so nothing makes a final from it: say so, as a warning.
					-- VERIFY: addPhoto on a JPEG beside its raw, with "Treat JPEG files next to raw files as separate
					-- photos" off, fails (or returns nil) rather than adding the raw in its place.
					notAdded[#notAdded + 1] = Finals.notAdded(LrPathUtils.leafName(path), sibling)
				else
					failed[#failed + 1] = LrPathUtils.leafName(path) .. ' (' .. tostring(result) .. ')'
				end
			end
		end
	end, { timeout = 120 })

	if #photos == 0 then
		if #failed == 0 then
			local said = {}
			for _, note in ipairs(notAdded) do said[#said + 1] = note end
			for _, note in ipairs(leftOut) do said[#said + 1] = note end
			LrDialogs.message(title, 'Nothing was added. ' .. table.concat(said, '. ') .. '.', (#notAdded > 0) and 'warning' or 'info')
			return
		end
		LrDialogs.message(title, 'Lightroom took none of the files: ' .. table.concat(failed, ', '), 'critical')
		return
	end

	-- Alpha 45: the collection goes in the top-level collection set "LightTable", made the first time.
	local set
	catalog:withWriteAccessDo(title, function()
		-- VERIFY: createCollectionSet(name, parent, canReturnPrior) with parent nil (top level) and canReturnPrior
		-- true returns the existing set of that name instead of failing.
		set = catalog:createCollectionSet(Handoff.collectionSet, nil, true)
	end, { timeout = 120 })

	local collection
	catalog:withWriteAccessDo(title, function()
		-- VERIFY: createCollection(name, parent, canReturnPrior) with the set as parent and canReturnPrior true
		-- returns the existing collection of that name in it instead of failing.
		collection = catalog:createCollection(handoff.collection, set, true)
	end, { timeout = 120 })

	catalog:withWriteAccessDo(title, function()
		-- VERIFY: addPhotos ignores photos already in the collection.
		collection:addPhotos(photos)
	end, { timeout = 120 })

	-- Showing and selecting is a convenience: if this Lightroom cannot, the photos are still in the collection.
	-- VERIFY: setActiveSources is in SDK 6; setSelectedPhotos(active, others) selects within the shown source.
	LrTasks.pcall(function()
		catalog:setActiveSources({ collection })
		catalog:setSelectedPhotos(photos[1], photos)
	end)

	local lines = {
		#photos .. ' in the collection "' .. handoff.collection .. '": ' .. added .. ' added, ' .. already .. ' already in this catalog.',
	}
	-- A file that has gone is a note; only one Lightroom would not take is a warning.
	if #missing > 0 then lines[#lines + 1] = 'Not there any more, so left out: ' .. table.concat(missing, ', ') .. '.' end
	for _, note in ipairs(notAdded) do lines[#lines + 1] = note .. '.' end
	for _, note in ipairs(leftOut) do lines[#lines + 1] = note .. '.' end
	if #failed > 0 then lines[#lines + 1] = 'Not added: ' .. table.concat(failed, ', ') .. '.' end
	LrDialogs.message(title, table.concat(lines, '\n'), (#failed > 0 or #notAdded > 0) and 'warning' or 'info')
end

-- VERIFY: catalog writes must run on a task, never on the menu's own call; postAsyncTaskWithContext(name, func) runs
-- func(context) on its own task, and addFailureHandler(handler) calls handler(status, message) when func throws.
LrFunctionContext.postAsyncTaskWithContext(title, function(context)
	context:addFailureHandler(function(_, message)
		LrDialogs.message(title, Finals.stopped('Adding the selection', message), 'warning')
	end)
	add()
end)
