-- Aircraft lists from config/jets.json. Call M.load() from an event callback
-- (it uses MISC.GET_HASH_KEY to turn model names into hashes).
local M = {
    fighter = {},   -- [hash] = true
    included = {},  -- [hash] = true
    height = {},    -- [hash] = metres
}

local FILE = "config/jets.json"

local function to_hash(v)
    if type(v) == "number" then
        local n = math.tointeger(v)
        return n and (n & 0xFFFFFFFF) or nil
    elseif type(v) == "string" and v ~= "" then
        local h = MISC.GET_HASH_KEY(v)
        if type(h) == "number" then return math.tointeger(h) & 0xFFFFFFFF end
    end
    return nil
end

local function to_set(list)
    local set = {}
    if type(list) == "table" then
        for _, v in ipairs(list) do
            local h = to_hash(v)
            if h then set[h] = true end
        end
    end
    return set
end

-- Returns true on success.
function M.load()
    local t = Json.Read(FILE)
    if type(t) ~= "table" then
        print("[GPWS] " .. FILE .. " missing or invalid; no jets listed.")
        M.fighter, M.included, M.height = {}, {}, {}
        return false
    end
    M.fighter = to_set(t.fighterJets)
    M.included = to_set(t.otherIncludedJets)
    M.height = {}
    if type(t.heightAlterations) == "table" then
        for k, v in pairs(t.heightAlterations) do
            -- JSON object keys are strings: a model name, or a number written as text.
            local key = tonumber(k) or k
            local h = to_hash(key)
            if h and type(v) == "number" then M.height[h] = v end
        end
    end
    return true
end

function M.is_fighter(model) return M.fighter[model] == true end
function M.is_included(model) return M.fighter[model] == true or M.included[model] == true end
function M.height_offset(model) return M.height[model] or 0 end

return M
