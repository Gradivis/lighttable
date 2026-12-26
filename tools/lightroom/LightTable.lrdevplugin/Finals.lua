--[[ LightTable plugin: which photos make finals, and putting each final in place (alpha 45, alpha 46).

Plain Lua, no Lightroom imports, so LightTable's unit tests can run it with the stock `lua` interpreter.
The same rules as LightTable's own Export to Finals with LightCraft (LightTable/Model/LightCraft.swift). ]]

local Finals = {}

-- The finals' JPEG quality, 0 to 1: Lightroom's highest. Change it here, in this one line.
Finals.jpegQuality = 1.0

local rawExtensions = { 'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw', 'srf', 'sr2', 'raf', 'orf', 'rw2', 'pef', 'dng' }
local raw = {}
for _, ext in ipairs(rawExtensions) do raw[ext] = true end

local function leaf(path) return string.match(path, '([^/]+)$') or path end
local function stem(name) return string.match(name, '^(.+)%.[^%./]+$') or name end
local function extension(name) return string.match(name, '%.([^%./]+)$') end
local function parent(path) return string.match(path, '^(.*)/[^/]*$') or '' end

function Finals.isRaw(name)
	local ext = extension(name)
	return ext ~= nil and raw[string.lower(ext)] == true
end

-- For the photos' absolute paths: which to export (indices into `paths`), notes, pair skips and refusals.
-- `copies[i]` (optional) is `{ virtual = true|false, name = '<copy name>' }` for photo i (alpha 46).
-- One file in the collection more than once (a master and its virtual copies): one makes the final, a virtual copy
-- before the master, then by copy name, and the others are noted. The order is total (path, virtual first, copy
-- name, position), so the same collection always gives the same plan.
-- A raw beside a non-raw of the same stem in the same folder makes the final, and the other is skipped; its note
-- is written after the export (Finals.skipNote), so it only says the raw made the final when it did.
-- Two photos that would still make one final (two raws, two non-raws, or one name in two folders): the first by
-- path is exported and the other refused, never overwriting it.
function Finals.plan(paths, copies)
	copies = copies or {}
	local function copy(i) return copies[i] or {} end
	local order = {}
	for i = 1, #paths do order[i] = i end
	table.sort(order, function(a, b)
		if paths[a] ~= paths[b] then return paths[a] < paths[b] end
		local va, vb = copy(a).virtual and 1 or 0, copy(b).virtual and 1 or 0
		if va ~= vb then return va > vb end
		local na, nb = copy(a).name or '', copy(b).name or ''
		if na ~= nb then return na < nb end
		return a < b
	end)

	local function label(i)
		if copy(i).virtual then return leaf(paths[i]) .. ' (virtual copy "' .. (copy(i).name or '') .. '")' end
		return leaf(paths[i]) .. ' (master)'
	end

	local raws = {}
	for _, i in ipairs(order) do
		local key = string.lower(stem(paths[i]))
		if Finals.isRaw(paths[i]) and not raws[key] then raws[key] = paths[i] end
	end

	local plan, seen, chosen = { export = {}, notes = {}, skipped = {}, refused = {} }, {}, {}
	for _, i in ipairs(order) do
		local name = leaf(paths[i])
		local pair = raws[string.lower(stem(paths[i]))]
		if chosen[paths[i]] and not Finals.isRaw(name) and pair then
			-- Alpha 47: another copy of a JPEG skipped for its raw is skipped for the raw too, and says so (it is the
			-- raw, not the JPEG's other copy, that makes the final).
			plan.skipped[#plan.skipped + 1] = { name = label(i), raw = leaf(pair), rawPath = pair }
		elseif chosen[paths[i]] then
			plan.notes[#plan.notes + 1] = label(i) .. ' skipped: ' .. label(chosen[paths[i]]) .. ' makes the final'
		elseif not Finals.isRaw(name) and pair then
			chosen[paths[i]] = i
			plan.skipped[#plan.skipped + 1] = { name = name, raw = leaf(pair), rawPath = pair }
		else
			chosen[paths[i]] = i
			local final = stem(name) .. '.jpg'
			if seen[string.lower(final)] then
				plan.refused[#plan.refused + 1] = name .. ': another photo is also exported as ' .. final
			else
				seen[string.lower(final)] = true
				plan.export[#plan.export + 1] = i
			end
		end
	end
	return plan
end

-- E6: which collection Export LightTable collection to Finals exports, from the sources selected in Lightroom, each
-- `{ kind = 'collection'|'smart'|'set'|'other', id = <collection id> }`. 'handoff' for the hand-off collection
-- (`handoffId`), and, as before E6, when no collection is selected at all (a folder, All Photographs); 'other' and the
-- source's index for any other collection, which goes to a folder chosen each time; else nil and one sentence.
function Finals.source(sources, handoffId)
	local chosen
	for i, source in ipairs(sources) do
		if source.kind ~= 'other' then
			if chosen then return nil, 'Several collections are selected: select one. Nothing was exported.' end
			chosen = i
		end
	end
	if not chosen then return 'handoff', nil end
	local source = sources[chosen]
	if source.kind == 'smart' then
		return nil, "A smart collection can't be exported from here: select a collection. Nothing was exported."
	elseif source.kind == 'set' then
		return nil, "A collection set can't be exported from here: select one collection in it. Nothing was exported."
	elseif handoffId ~= nil and source.id == handoffId then
		return 'handoff', chosen
	end
	return 'other', chosen
end

-- The note for a camera JPEG skipped for its raw: true only once the raw's final is in place (alpha 46).
function Finals.skipNote(name, rawName, made)
	if made then return name .. ' skipped: ' .. rawName .. ' makes the final' end
	return name .. ' skipped with ' .. rawName .. ', which did not export'
end

-- Add LightTable selection (alpha 46): Lightroom by default keeps a camera JPEG beside its raw as part of the raw,
-- so adding it may fail. When a raw and a non-raw of one stem in one folder are both sent, only the raw is added
-- (it makes the final) and the other is noted.
function Finals.addPlan(paths)
	local raws = {}
	for _, path in ipairs(paths) do
		local key = string.lower(stem(path))
		if Finals.isRaw(path) and not raws[key] then raws[key] = leaf(path) end
	end
	local plan = { add = {}, notes = {} }
	for _, path in ipairs(paths) do
		local pair = raws[string.lower(stem(path))]
		if not Finals.isRaw(path) and pair then
			plan.notes[#plan.notes + 1] = Finals.leftOut(leaf(path), pair)
		else
			plan.add[#plan.add + 1] = path
		end
	end
	return plan
end

function Finals.leftOut(name, rawName)
	return name .. ' left out: Lightroom keeps it with ' .. rawName .. ', which makes the final'
end

-- Alpha 47: a camera JPEG sent alone that Lightroom refused because its raw is beside it on disk. Nothing was added
-- for it, and its raw was not sent, so nothing says the raw makes the final: the raw is what to send.
function Finals.notAdded(name, rawName)
	return name .. ' not added: Lightroom treats it as the companion of ' .. rawName .. ' beside it. Send ' .. rawName
		.. ' from LightTable to add the photo'
end

-- The raw beside `path` with the same stem, by name, or nil; `exists(path)` says whether a file is there. Upper case
-- first, as cameras name them (on a disk that ignores case either spelling is found, and only the note's name differs).
function Finals.rawSibling(path, exists)
	local base = parent(path) .. '/' .. stem(leaf(path))
	for _, ext in ipairs(rawExtensions) do
		for _, cased in ipairs({ string.upper(ext), ext }) do
			if exists(base .. '.' .. cased) then return leaf(base .. '.' .. cased) end
		end
	end
	return nil
end

-- "Exported N", then only the counts that are not zero.
function Finals.counts(exported, noted, failed)
	local text = 'Exported ' .. exported
	if noted > 0 then text = text .. ', ' .. noted .. ' noted' end
	if failed > 0 then text = text .. ', ' .. failed .. ' failed' end
	return text
end

-- One sentence for a run that Lightroom stopped with an error (alpha 46).
function Finals.stopped(what, message)
	local why = string.gsub(tostring(message or 'no reason given'), '[%s%.]+$', '')
	return what .. ' stopped because Lightroom reported a problem: ' .. why .. '.'
end

-- A hidden folder inside Finals that Lightroom renders into; LightTable does not list hidden files.
function Finals.temporaryFolder(finals, token)
	return string.gsub(finals, '/+$', '') .. '/.lighttable-export-' .. token
end

-- Whether `rendered` is a file directly in the temporary folder. Compared as written, then ignoring case, then (alpha
-- 46) by its folder's own name, which carries a time and a random number: Lightroom may give the path back with its
-- accented letters composed differently from LightTable's (Unicode NFC or NFD), and Lua 5.1 cannot normalise.
local function inTemporary(rendered, temporary)
	local prefix = temporary .. '/'
	if string.sub(rendered, 1, #prefix) == prefix then return true end
	if string.lower(string.sub(rendered, 1, #prefix)) == string.lower(prefix) then return true end
	return leaf(parent(rendered)) == leaf(temporary) and string.find(leaf(temporary), '^%.lighttable%-export%-') ~= nil
end

-- Whether anything (a file, a folder or a link, not followed) is at `path`: renaming a path to itself succeeds exactly
-- then, and changes nothing.
local function taken(path)
	return os.rename(path, path) == true
end

-- Moves one rendered final from the temporary folder to `<Finals>/<name>`. Nothing is ever overwritten (no-overwrite
-- B): when that name is taken the final gets the first free `<stem>-2.<ext>`, `-3` ..., as the app's exporter numbers.
-- A rename on one disk moves the file whole, so it is never half written. Plain Lua has no rename that refuses a taken
-- name, so the check comes just before the rename. Returns the final's path, or nil and why.
function Finals.place(rendered, temporary, finals)
	if not inTemporary(rendered, temporary) then
		return nil, leaf(rendered) .. " was written outside LightTable's export folder, so it was left there"
	end
	local folder, name = string.gsub(finals, '/+$', ''), leaf(rendered)
	local stem, ext = string.match(name, '^(.+)(%.[^.]*)$')
	if not stem then stem, ext = name, '' end
	for n = 1, 9999 do
		local target = folder .. '/' .. (n == 1 and name or stem .. '-' .. n .. ext)
		if not taken(target) then
			local ok, why = os.rename(rendered, target)
			if not ok then return nil, tostring(why) end
			return target
		end
	end
	return nil, 'no free file name for ' .. name
end

-- Removes the temporary folder once it is empty; one that still holds anything is left as it is.
function Finals.removeFolder(folder)
	return os.remove(folder) and true or false
end

return Finals
