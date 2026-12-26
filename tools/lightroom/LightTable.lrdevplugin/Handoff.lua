--[[ LightTable plugin: reads the hand-off LightTable writes (Edit in... > Lightroom Classic).

Plain Lua, no Lightroom imports, so LightTable's unit tests can run it with the stock `lua` interpreter.
The file is line-based `key=value` (split at the first '='), with one `file=<absolute path>` line per original.
Versions 1 and 2 (alpha 45: `catalog=`, the Lightroom catalog the photoshoot belongs to, may be empty; alpha 46 adds
`catalogNFD=`, the same path decomposed, which an alpha 45 plugin ignores); a newer version is refused rather than
half-read. ]]

local Handoff = {}

Handoff.notSent = "LightTable hasn't sent anything to Lightroom yet. In LightTable, check the originals and choose Edit in… › Lightroom Classic."

-- Alpha 45: every LightTable collection goes in a top-level collection set of this name.
Handoff.collectionSet = 'LightTable'

function Handoff.parse(text)
	local handoff = { files = {} }
	for line in string.gmatch(text, "[^\r\n]+") do
		local at = string.find(line, "=", 1, true)
		if at then
			local key, value = string.sub(line, 1, at - 1), string.sub(line, at + 1)
			if key == "file" then
				handoff.files[#handoff.files + 1] = value
			else
				handoff[key] = value
			end
		end
	end
	if handoff.version ~= "1" and handoff.version ~= "2" then
		return nil, "This selection was sent by a newer LightTable (hand-off version " .. tostring(handoff.version) .. "). Update the LightTable plugin."
	end
	if not handoff.collection or handoff.collection == "" then
		return nil, "LightTable's list names no collection. Send the selection from LightTable again."
	end
	return handoff
end

local function leaf(path) return string.match(path, "([^/]+)$") or path end

-- Nil when the open catalog is the photoshoot's (or none is recorded), else one sentence. Compared as written and,
-- since macOS disks usually ignore case, without case. Alpha 46: Lua 5.1 cannot normalise Unicode, so LightTable
-- writes the path twice, `catalog=` composed (NFC) and `catalogNFD=` decomposed (NFD), and either form matches.
-- Never switches or opens a catalog.
function Handoff.catalogProblem(handoff, openPath)
	local wanted = handoff.catalog
	if not wanted or wanted == "" then return nil end
	openPath = openPath or ""
	for _, form in ipairs({ wanted, handoff.catalogNFD or "" }) do
		if form ~= "" and (form == openPath or string.lower(form) == string.lower(openPath)) then return nil end
	end
	return "This photoshoot belongs to " .. leaf(wanted) .. ", but " .. leaf(openPath) .. " is open. Open the right catalog in Lightroom, then try again."
end

-- The fixed copy LightTable writes in its own Application Support folder (never Adobe's).
function Handoff.pointer(home)
	return home .. "/Library/Application Support/LightTable/lightroom-handoff.txt"
end

function Handoff.read(path)
	local file = io.open(path, "r")
	if not file then return nil, Handoff.notSent end
	local text = file:read("*a")
	file:close()
	return Handoff.parse(text)
end

return Handoff
