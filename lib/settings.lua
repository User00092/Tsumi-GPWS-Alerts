-- Persistent settings for GPWS (config/settings.json).
local M = {}

local FILE = "config/settings.json"
local SAVE_DELAY = 1.0 -- seconds after the last change before an auto save

M.LABEL_STYLES = { "Overlay", "GTA Native" }

-- Defaults. Keys match the Lexis version's settings.json.
local DEFAULTS = {
    master_enabled     = true,
    alarm_pullup       = true,
    alarm_gear_dwn     = true,
    alarm_terrain      = true,
    alarm_gear_up      = true,
    alarm_eng_fire     = true,
    alarm_stall        = true,
    alarm_sink         = true,
    alarm_apmin        = true,
    height_countdown   = true,
    enable_ui          = true,
    only_fighter_jets  = false,
    suppress_duration  = 10,   -- seconds
    suppress_key       = 212,  -- GTA control: INPUT_FRONTEND_SOCIAL_CLUB (HOME)
    test_key           = 214,  -- GTA control: INPUT_FRONTEND_DELETE (DELETE)
    terrain_lookahead  = true,
    debug_readout      = false,
    label_text_scale   = 1.0,
    label_style        = 1,    -- 1 = Overlay, 2 = GTA Native
    force_gta_sounds   = false,
    mute_audio         = false,
    auto_save_settings = true,
}

-- Keys that must stay whole numbers.
local INTEGER_KEYS = { suppress_duration = true, suppress_key = true, test_key = true, label_style = true }

M.STATE = {}
for k, v in pairs(DEFAULTS) do M.STATE[k] = v end

local save_timer = nil -- seconds left until an auto save, or nil

-- Copy valid values from a decoded table into STATE. Returns true if anything was read.
local function apply(t)
    if type(t) ~= "table" then return false end
    local S = M.STATE
    for k, def in pairs(DEFAULTS) do
        local v = t[k]
        if v ~= nil and type(v) == type(def) then
            if INTEGER_KEYS[k] then
                v = math.tointeger(math.floor(v + 0.5))
            end
            if v ~= nil then S[k] = v end
        end
    end
    if S.label_style < 1 or S.label_style > #M.LABEL_STYLES then S.label_style = 1 end
    if S.label_text_scale < 0.5 then S.label_text_scale = 0.5 end
    if S.label_text_scale > 4.0 then S.label_text_scale = 4.0 end
    if S.suppress_duration < 1 then S.suppress_duration = 1 end
    return true
end

function M.load()
    return apply(Json.Read(FILE))
end

function M.save()
    local out = {}
    for k in pairs(DEFAULTS) do out[k] = M.STATE[k] end
    Json.Write(FILE, out)
    save_timer = nil
end

-- Call after the player changes a value.
function M.changed()
    if M.STATE.auto_save_settings then save_timer = SAVE_DELAY end
end

-- Call from onUpdate.
function M.update(dt)
    if save_timer then
        save_timer = save_timer - dt
        if save_timer <= 0 then M.save() end
    end
end

-- Save now if an auto save is pending (used on shutdown).
function M.flush()
    if save_timer then M.save() end
end

return M
