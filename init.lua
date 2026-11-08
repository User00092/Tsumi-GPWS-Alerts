-- GPWS: Ground Proximity Warning System alerts for planes.
-- Ported from the Lexis gpws.lua to the Tsumi Lua API (v2).
--
--   lib/gpws.lua      alert conditions, sound queue, suppress/test
--   lib/hud.lua       alert labels and debug readout
--   lib/audio.lua     GTA sounds, or mp3 voice alerts through listener/
--   lib/settings.lua  config/settings.json
--   lib/jets.lua      config/jets.json
local settings = require("lib.settings")
local jets     = require("lib.jets")
local audio    = require("lib.audio")
local hud      = require("lib.hud")
local notify   = require("lib.notify")
local gpws     = require("lib.gpws")

local STATE = settings.STATE

settings.load()

-- Menu callbacks that need natives run at the start of the next update anyway, but
-- these flags keep all game work inside onUpdate.
local pending = {
    apply_enabled = true,
    reload_jets = false,
}

---------
-- MENU
---------

local handles = {} -- STATE key -> option handle, for refreshing after Load Settings

local page = Menu.Page("misc", "GPWS", { tip = "Ground proximity warning system alerts for planes." })
local view = page.View

local function round(v) return math.tointeger(math.floor(v + 0.5)) or 0 end

local function toggle(label, key, tip, after)
    handles[key] = Menu.Toggle(view, label, { value = STATE[key], tip = tip }, function(on)
        STATE[key] = on
        if after then after(on) end
        settings.changed()
    end)
end

local function int_slider(label, key, min, max, tip)
    handles[key] = Menu.IntSlider(view, label, { min = min, max = max, step = 1, value = STATE[key], tip = tip },
        function(v)
            STATE[key] = round(v)
            settings.changed()
        end)
end

toggle("GPWS Enabled", "master_enabled", "Master switch for every alert")

Menu.Button(view, "Suppress Alarms", { tip = "Same as the suppress key: mute everything for the suppress duration" },
    function()
        if not gpws.G.perm_disabled then gpws.suppress_press() end
    end)

Menu.Button(view, "Re-enable Alarms", { tip = "Turn alarms back on after a suppress or a permanent disable" },
    function()
        gpws.reenable()
    end)

local test_toggle = Menu.Toggle(view, "Test Alarms", { value = false,
    tip = "Same as holding the test key while in a plane. Suppress first, then test, to turn the alarms off until re-enabled." },
    function(on)
        gpws.menu_test = on
    end)
gpws.on_test_cleared = function() test_toggle.Set(false) end

Menu.Break(view, "Alarms")

local ALARM_INFO = {
    { "alarm_pullup",   "PULLUP",   "Takeoff roll: gear down, fast and still on the ground" },
    { "alarm_gear_dwn", "GEAR DWN", "Close to the ground while descending with the gear up" },
    { "alarm_terrain",  "TERRAIN",  "Gear up and heading into terrain" },
    { "alarm_gear_up",  "GEAR UP",  "Climbing above 80 m with the gear down" },
    { "alarm_eng_fire", "ENG FIRE", "Engine health below 200" },
    { "alarm_stall",    "STALL",    "Airspeed too low in flight, or engine off while airborne" },
    { "alarm_sink",     "SINK",     "Sink rate too high" },
    { "alarm_apmin",    "APMIN",    "Approaching minimums: gear down, descending through 160-185 m" },
}
for _, a in ipairs(ALARM_INFO) do
    toggle(a[2], a[1], a[3], function() pending.apply_enabled = true end)
end

toggle("Look-ahead Terrain", "terrain_lookahead",
    "TERRAIN also warns when your flight path hits terrain or a building within about 6 s "
    .. "(3.5 s in the fighter jets listed in config/jets.json). Off = the original straight-down check only.")
toggle("Height Callouts", "height_countdown", "1000 ... 10 callouts while descending with the gear down")

Menu.Break(view, "Options")

toggle("Debug Readout", "debug_readout",
    "Shows gear state, altitude, height above ground, vertical speed, speed and look-ahead "
    .. "time to impact at the top left while flying")
toggle("UI Alerts", "enable_ui", "Flashing red label boxes at the top of the screen")

handles.label_style = Menu.Dropdown(view, "Label Style", { items = settings.LABEL_STYLES, value = STATE.label_style,
    tip = "Overlay = Tsumi drawing (recommended), GTA Native = GTA's own text. Use Test Alarms to compare." },
    function(index)
        STATE.label_style = index
        settings.changed()
    end)

handles.label_text_scale = Menu.Slider(view, "Label Text Size", { min = 0.5, max = 4.0, step = 0.1,
    value = STATE.label_text_scale, format = "%.1f",
    tip = "Size of the text in the alert boxes. Use Test Alarms in a plane to preview." },
    function(v)
        STATE.label_text_scale = v
        settings.changed()
    end)

toggle("Fighter Jets Only", "only_fighter_jets",
    "Only the aircraft listed in config/jets.json (fighterJets and otherIncludedJets)")

Menu.Button(view, "Reload Jets", { tip = "Re-read config/jets.json (fighter jets, included jets, height corrections)" },
    function()
        pending.reload_jets = true
    end)

int_slider("Suppress Duration (s)", "suppress_duration", 1, 120, "How long the suppress key mutes the alarms")
int_slider("Suppress Key (GTA control)", "suppress_key", 0, 360,
    "GTA control index. 212 = HOME (default). See the FiveM controls list for others.")
int_slider("Test Key (GTA control)", "test_key", 0, 360,
    "GTA control index, hold it to test. 214 = DELETE (default).")

Menu.Break(view, "Audio")

Menu.Button(view, "Show Audio Status", {}, function()
    notify.toast("Audio: " .. audio.status(STATE))
end)

Menu.Button(view, "Play Test Sound", { tip = "Plays PULLUP through the current output" }, function()
    audio.play(STATE, "pull_up")
end)

toggle("Force GTA Sounds", "force_gta_sounds", "Use built-in GTA sounds even if the sound listener is running")
toggle("Mute Audio", "mute_audio", "Visual alerts only")

Menu.Button(view, "Stop Sound Listener", { tip = "Closes the external listener (it also closes when GTA exits)" },
    function()
        audio.stop_listener()
        notify.toast("Asked the sound listener to stop.")
    end)

Menu.Break(view, "Settings")

Menu.Button(view, "Save Settings", {}, function()
    settings.save()
    notify.toast("Settings saved.")
end)

Menu.Button(view, "Load Settings", {}, function()
    if settings.load() then
        for key, h in pairs(handles) do h.Set(STATE[key]) end
        pending.apply_enabled = true
        notify.toast("Settings loaded.")
    else
        notify.toast("No saved settings found.")
    end
end)

handles.auto_save_settings = Menu.Toggle(view, "Auto Save Settings", { value = STATE.auto_save_settings },
    function(on)
        STATE.auto_save_settings = on
        settings.save()
    end)

-----------
-- EVENTS
-----------

registerForEvent("onInit", function()
    jets.load()
    audio.init()
    gpws.apply_enabled()
    pending.apply_enabled = false
    notify.toast("Loaded. Audio: " .. audio.status(STATE))
end)

registerForEvent("onUpdate", function(dt)
    hud.begin_frame(STATE.label_style, STATE.label_text_scale)

    if pending.apply_enabled then
        pending.apply_enabled = false
        gpws.apply_enabled()
    end
    if pending.reload_jets then
        pending.reload_jets = false
        if jets.load() then notify.toast("Reloaded config/jets.json.") end
    end

    audio.update(dt)
    settings.update(dt)

    if STATE.master_enabled then
        gpws.tick()
    end
end)

registerForEvent("onDraw", function()
    hud.draw()
end)

registerForEvent("onShutdown", function()
    if STATE.auto_save_settings then settings.flush() end
end)
