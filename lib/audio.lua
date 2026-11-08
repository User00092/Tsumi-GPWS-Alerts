-- Sound output: built-in GTA frontend sounds, or the mp3 voice alerts through the
-- external sound listener (listener/gpws_listener.ps1).
--
-- Tsumi scripts can only read and write .json files in their own folder, so the
-- script and the listener talk through two JSON files in listener/:
--   queue.json      written by this script: { session, items = { { id, sound }, ... } }.
--                   Holds the last few requests; the listener plays every item whose id
--                   is newer than the last one it played. Writes are batched so the
--                   10-saves-a-second limit is never reached.
--   heartbeat.json  written by the listener: { beat = n }, n going up every 500 ms. It
--                   replaces the file in one step, so a read never sees half a file.
--   quit.json       written by this script to ask the listener to exit.
local notify = require("lib.notify")

local M = {}

local QUEUE_FILE     = "listener/queue.json"
local HEARTBEAT_FILE = "listener/heartbeat.json"
local QUIT_FILE      = "listener/quit.json"

local KEEP_ITEMS     = 16    -- requests kept in queue.json
local FLUSH_INTERVAL = 0.15  -- seconds between queue writes
local CHECK_INTERVAL = 1.0   -- seconds between heartbeat reads
local DEAD_AFTER     = 3.0   -- seconds without a new beat before the listener counts as gone

M.GTA_SOUNDS = {
    pull_up            = { "Beep_Red", "DLC_HEIST_HACKING_SNAKE_SOUNDS" },
    too_low_gear       = { "TIMER_STOP", "HUD_MINI_GAME_SOUNDSET" },
    terrain            = { "CHECKPOINT_MISSED", "HUD_MINI_GAME_SOUNDSET" },
    retract_gear_alarm = { "OTHER_TEXT", "HUD_AWARDS" },
    fire_alarm         = { "5_SEC_WARNING", "HUD_MINI_GAME_SOUNDSET" },
    stall_alarm        = { "ERROR", "HUD_FRONTEND_DEFAULT_SOUNDSET" },
    sink_rate          = { "Beep_Green", "DLC_HEIST_HACKING_SNAKE_SOUNDS" },
    apmin              = { "CONFIRM_BEEP", "HUD_MINI_GAME_SOUNDSET" },
    callout            = { "NAV_UP_DOWN", "HUD_FRONTEND_DEFAULT_SOUNDSET" },
}

M.listener_alive = false

local session = 0       -- set on init, so a restarted script never reuses old ids
local next_id = 0
local items = {}
local dirty = false
local flush_in = 0
local check_in = 0
local last_beat = nil
local since_beat = math.huge

function M.init()
    session = math.tointeger(MISC.GET_GAME_TIMER()) or 0
    next_id = 0
    items = {}
    dirty = false
    check_in = 0
    last_beat = nil
    since_beat = math.huge
    M.listener_alive = false
end

local function play_gta(sound_name)
    local s = M.GTA_SOUNDS[sound_name] or M.GTA_SOUNDS.callout
    AUDIO.PLAY_SOUND_FRONTEND(-1, s[1], s[2], true)
end

-- True if GTA sounds are what's playing right now (used for the stall warning sounds).
function M.using_gta(state)
    return state.force_gta_sounds or not M.listener_alive
end

function M.play(state, sound_name)
    if state.mute_audio then return end
    if state.force_gta_sounds or not M.listener_alive then
        play_gta(sound_name)
        return
    end
    next_id = next_id + 1
    items[#items + 1] = { id = next_id, sound = sound_name }
    while #items > KEEP_ITEMS do table.remove(items, 1) end
    dirty = true
end

function M.stop_listener()
    Json.Write(QUIT_FILE, { quit = true })
end

function M.status(state)
    if state.mute_audio then return "muted" end
    if state.force_gta_sounds then return "forced GTA sounds" end
    if M.listener_alive then return "mp3 voice alerts via the sound listener" end
    return "GTA sounds. Run listener\\Start GPWS Sound Listener.bat for the voice alerts."
end

local function check_heartbeat(dt)
    since_beat = since_beat + dt
    check_in = check_in - dt
    if check_in > 0 then return end
    check_in = CHECK_INTERVAL

    local hb = Json.Read(HEARTBEAT_FILE)
    local beat = (type(hb) == "table" and type(hb.beat) == "number") and hb.beat or nil
    if beat ~= nil and beat ~= last_beat then
        if last_beat ~= nil then since_beat = 0 end -- first sighting may be a stale file
        last_beat = beat
    end

    local alive = since_beat < DEAD_AFTER
    if alive ~= M.listener_alive then
        M.listener_alive = alive
        if not alive then items, dirty = {}, false end
        notify.toast(alive and "Sound listener connected: playing the mp3 voice alerts."
            or "Sound listener not running: using GTA sounds.")
    end
end

-- Call every onUpdate.
function M.update(dt)
    check_heartbeat(dt)
    flush_in = flush_in - dt
    if dirty and flush_in <= 0 then
        Json.Write(QUEUE_FILE, { session = session, items = items })
        dirty = false
        flush_in = FLUSH_INTERVAL
    end
end

return M
