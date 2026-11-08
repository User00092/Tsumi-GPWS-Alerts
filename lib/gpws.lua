-- GPWS core: flight readings, alert conditions, the sound queue and suppress/test.
-- M.tick() runs from onUpdate (it calls natives).
local settings = require("lib.settings")
local jets     = require("lib.jets")
local audio    = require("lib.audio")
local hud      = require("lib.hud")
local notify   = require("lib.notify")

local STATE = settings.STATE

local M = {}

M.VERSION_TEXT = "v1.1"

-- 0 locked down, 1 retracting, 2 retracting (instant), 3 deploying, 4 locked up
local GEAR_DOWN_STATES = { [0] = true, [3] = true }

local LOOKAHEAD_S     = 6.0
local LOOKAHEAD_JET_S = 3.5

-- Aerodynamic stall: forward airspeed (m/s) below which an airborne plane is stalling.
local STALL_SPEED     = 18.0
local STALL_SPEED_JET = 30.0
local STALL_MIN_HAG   = 20.0

-- Shape test flags: map (1) and objects (16).
local RAY_FLAGS = 1 | 16

-- state: 0 = idle, 1 = queued/showing, 2 = disabled.
local ALERTS = {
    [0]  = { label = "PULLUP",   sound = "pull_up",            hold = 1500, key = "alarm_pullup" },
    [1]  = { label = "GEAR DWN", sound = "too_low_gear",       hold = 1500, key = "alarm_gear_dwn" },
    [2]  = { label = "TERRAIN",  sound = "terrain",            hold = 1500, key = "alarm_terrain" },
    [3]  = { label = "GEAR UP",  sound = "retract_gear_alarm", hold = 1000, key = "alarm_gear_up" },
    [4]  = { label = "ENG FIRE", sound = "fire_alarm",         hold = 1500, key = "alarm_eng_fire" },
    [5]  = { label = "STALL",    sound = "stall_alarm",        hold = 1500, key = "alarm_stall" },
    [6]  = { label = "SINK",     sound = "sink_rate",          hold = 1500, key = "alarm_sink" },
    [7]  = { label = "APMIN",    sound = "apmin",              hold = 200,  key = "alarm_apmin" },
    -- Height callouts: no label, no hold time (they chain and overlap).
    [8]  = { label = "", sound = "1000", hold = 0 },
    [9]  = { label = "", sound = "500",  hold = 0 },
    [10] = { label = "", sound = "400",  hold = 0 },
    [11] = { label = "", sound = "300",  hold = 0 },
    [12] = { label = "", sound = "200",  hold = 0 },
    [13] = { label = "", sound = "100",  hold = 0 },
    [14] = { label = "", sound = "50",   hold = 0 },
    [15] = { label = "", sound = "40",   hold = 0 },
    [16] = { label = "", sound = "30",   hold = 0 },
    [17] = { label = "", sound = "20",   hold = 0 },
    [18] = { label = "", sound = "10",   hold = 0 },
}
local ALERT_COUNT = 19
for i = 0, ALERT_COUNT - 1 do ALERTS[i].state = 0 end

M.ALERTS = ALERTS

local COUNTDOWN = {
    { k = 10, alt = 1000 }, { k = 9, alt = 500 }, { k = 8, alt = 400 }, { k = 7, alt = 300 },
    { k = 6,  alt = 200 },  { k = 5, alt = 100 }, { k = 4, alt = 50 },  { k = 3, alt = 40 },
    { k = 2,  alt = 30 },   { k = 1, alt = 20 },  { k = 0, alt = 10 },
}

local G = {
    perm_disabled = false,
    suppressed = false,
    suppress_at = 0,
    suppress_was_held = false,
    ground_phase = true,
    countdown_k = -1,
    queue = {},
    playing = false,
    play_started = 0,
    play_hold = 0,
    test_was_held = false,
    stall_veh = 0,
    lookahead_broken = false,
    dbg = {},
}
M.G = G

-- Set by the "Test Alarms" menu toggle; acts like holding the test key.
M.menu_test = false

local function now_ms()
    return MISC.GET_GAME_TIMER()
end

function M.apply_enabled()
    for i = 0, 7 do
        ALERTS[i].state = STATE[ALERTS[i].key] and 0 or 2
    end
end

local function trigger(i)
    local q = G.queue
    q[#q + 1] = i
    ALERTS[i].state = 1
end

local function evaluate(i, cond)
    local a = ALERTS[i]
    if a.state == 2 then return end
    if cond then
        if a.state ~= 1 then trigger(i) end
    else
        a.state = 0
    end
end

local function countdown_band(alt)
    if alt <= 10 then return -1 end
    if alt <= 20 then return 1 end
    if alt <= 30 then return 2 end
    if alt <= 40 then return 3 end
    if alt <= 50 then return 4 end
    if alt <= 100 then return 5 end
    if alt <= 200 then return 6 end
    if alt <= 300 then return 7 end
    if alt <= 400 then return 8 end
    if alt <= 500 then return 9 end
    return 10
end

-- Line-of-sight ray from a to b against the map and objects, ignoring `ignore`.
-- Returns the hit position as x, y, z; nil for no hit; false if the shape test API
-- didn't return what we expect (look-ahead is then switched off).
local function raycast(ax, ay, az, bx, by, bz, ignore)
    local handle = SHAPETEST.START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE(
        ax, ay, az, bx, by, bz, RAY_FLAGS, ignore, 7)
    if type(handle) ~= "number" then return false end
    -- GET_SHAPE_TEST_RESULT(handle, BOOL* hit, Vector3* end, Vector3* normal, Entity* ent)
    local _, hit, hit_pos = SHAPETEST.GET_SHAPE_TEST_RESULT(handle, nil, nil, nil, nil)
    local did_hit = hit == true or (type(hit) == "number" and hit ~= 0)
    if not did_hit then return nil end
    if type(hit_pos) ~= "table" or type(hit_pos.x) ~= "number" then return false end
    return hit_pos.x, hit_pos.y, hit_pos.z
end

local function evaluate_alerts(veh, model, f)
    local gs = VEHICLE.GET_LANDING_GEAR_STATE(veh)
    local gear_up = not GEAR_DOWN_STATES[gs]
    local is_jet = jets.is_fighter(model)
    local dbg = G.dbg
    dbg.gs, dbg.gear_up, dbg.ttc = gs, gear_up, nil

    -- 0 PULLUP
    evaluate(0, G.ground_phase and not gear_up and not ENTITY.IS_ENTITY_IN_AIR(veh)
        and f.speed > 40 and f.hag < 10 and f.vz < 2)

    -- 2 TERRAIN
    local terrain = false
    if gear_up then
        if is_jet then
            terrain = (f.vz < 0 and f.hag / math.abs(f.vz) < 5.4) or f.hag < 15
        else
            terrain = (f.vz < 0 and f.hag / math.abs(f.vz) < 10.4) or f.hag < 80
        end
    end

    -- Look along the flight path for terrain or buildings ahead.
    if STATE.terrain_lookahead and not G.lookahead_broken and not terrain
        and not G.ground_phase and f.speed > 20 and f.hag > 15
        and not ((not gear_up) and f.hag < 150 and f.vz > -6) then
        local secs = is_jet and LOOKAHEAD_JET_S or LOOKAHEAD_S
        local hx, hy, hz = raycast(f.x, f.y, f.z,
            f.x + f.vx * secs, f.y + f.vy * secs, f.z + f.vz * secs, veh)
        if hx == false then
            G.lookahead_broken = true
            print("[GPWS] look-ahead terrain disabled: unexpected shape test result.")
        elseif hx then
            local dx, dy, dz = hx - f.x, hy - f.y, hz - f.z
            local ttc = math.sqrt(dx * dx + dy * dy + dz * dz) / f.speed
            dbg.ttc = ttc
            if ttc < secs then terrain = true end
        end
    end
    evaluate(2, terrain)

    -- 1 GEAR DWN: descending below 10 m with the gear up, after takeoff.
    evaluate(1, not G.ground_phase and gear_up and f.alt < 10 and f.vz < -1)

    -- 3 GEAR UP
    evaluate(3, f.alt > 80 and not gear_up and f.vz > 0.5)

    -- 4 ENG FIRE
    evaluate(4, VEHICLE.GET_VEHICLE_ENGINE_HEALTH(veh) < 200)

    -- 5 STALL: engine off and falling, or low forward airspeed in flight (not hovering).
    local engine_off = not VEHICLE.GET_IS_VEHICLE_ENGINE_RUNNING(veh)
    local nozzle = VEHICLE.GET_VEHICLE_FLIGHT_NOZZLE_POSITION(veh)
    local hovering = type(nozzle) == "number" and nozzle > 0.1
    local stall_speed = is_jet and STALL_SPEED_JET or STALL_SPEED
    local low_speed = not G.ground_phase and not hovering
        and f.hag > STALL_MIN_HAG and f.fwd < stall_speed
    dbg.fwd, dbg.hover = f.fwd, hovering
    evaluate(5, (engine_off and f.hag > 5 and f.vz < -2) or low_speed)

    -- 6 SINK
    local sink
    if not G.ground_phase and f.vz < -10 then
        sink = ENTITY.GET_ENTITY_PITCH(veh) > 0 or f.vz < -60
    else
        sink = f.vz < -60
    end
    evaluate(6, sink)

    -- 7 APMIN
    evaluate(7, f.alt > 160 and f.alt < 185 and not gear_up and f.vz < -0.5)

    -- 8-18 Height callouts: gear down, counting down 1000 -> 10.
    if not gear_up and STATE.height_countdown then
        for _, c in ipairs(COUNTDOWN) do
            if f.alt <= c.alt and G.countdown_k == c.k then
                local idx = 18 - c.k
                local st = ALERTS[idx].state
                if st ~= 1 and st ~= 2 then trigger(idx) end
                G.countdown_k = G.countdown_k - 1
            end
        end
        -- Re-arm after climbing back above a callout with the gear down.
        local rearm = countdown_band(f.alt - ((f.alt > 120) and 25 or 8))
        if rearm > G.countdown_k + 1 then G.countdown_k = rearm - 1 end
    else
        G.countdown_k = countdown_band(f.alt)
    end
end

local function draw_alert_labels(now)
    if not STATE.enable_ui then return end
    if (now % 1000) >= 500 or G.suppressed then return end
    -- Each alert has a fixed slot (by index), so a label never shifts when others come and go.
    for i = 0, ALERT_COUNT - 1 do
        local a = ALERTS[i]
        if a.state == 1 and a.label ~= "" then
            hud.label(i * 0.075 + 0.2, 0.05, a.label)
        end
    end
end

local function pump_sound(now)
    if not G.playing and #G.queue > 0 and not G.suppressed then
        local i = table.remove(G.queue, 1)
        local a = ALERTS[i]
        if a.state == 1 then
            audio.play(STATE, a.sound)
            G.play_hold = a.hold
            a.state = 0
            G.play_started = now
            G.playing = true
        end
    end
    if now > G.play_started + G.play_hold then
        G.playing = false
    end
end

local function draw_status_tag(now)
    if G.perm_disabled then
        hud.label(0.5, 0.02, "GPWS OFF")
    elseif G.suppressed then
        local left = math.max(0, (G.suppress_at + STATE.suppress_duration * 1000 - now + 999) // 1000)
        hud.label(0.5, 0.02, "GPWS MUTED " .. math.tointeger(left) .. "s")
    end
end

local function draw_debug(f)
    if not STATE.debug_readout then return end
    local d = G.dbg
    hud.debug(string.format(
        "gear=%s (%s)  alt=%.0f  hag=%.0f  vz=%.1f  spd=%.0f  fwd=%.0f%s  ttc=%s  ground=%s  k=%d  %s",
        tostring(d.gs), d.gear_up and "UP" or "DOWN", f.alt, f.hag, f.vz, f.speed,
        d.fwd or 0, d.hover and " VTOL" or "",
        d.ttc and string.format("%.1f", d.ttc) or "-", G.ground_phase and "y" or "n",
        G.countdown_k, G.perm_disabled and "OFF" or (G.suppressed and "MUTED" or "armed")))
end

local function control_held(control)
    return PAD.IS_DISABLED_CONTROL_PRESSED(0, control) == true
end

-- Suppress key / "Suppress Alarms": mute for the suppress duration, or, when the alarms
-- are permanently off, turn them back on.
function M.suppress_press()
    if G.perm_disabled then
        G.perm_disabled = false
        G.suppressed = false
        notify.toast("Alarms re-enabled.")
    else
        M.apply_enabled()
        G.suppressed = true
        G.suppress_at = now_ms()
    end
end

function M.reenable()
    if G.perm_disabled or G.suppressed then notify.toast("Alarms re-enabled.") end
    G.perm_disabled, G.suppressed = false, false
end

function M.tick()
    local now = now_ms()

    local suppress_held = control_held(STATE.suppress_key)
    if suppress_held and not G.suppress_was_held then M.suppress_press() end
    G.suppress_was_held = suppress_held

    -- In a vehicle that isn't wrecked.
    local ped = PLAYER.PLAYER_PED_ID()
    local veh = PED.GET_VEHICLE_PED_IS_USING(ped)
    if not veh or veh == 0 or VEHICLE.GET_VEHICLE_BODY_HEALTH(veh) < 50 then return end

    -- Unsigned, to match the hashes in jets.json.
    local model = (math.tointeger(ENTITY.GET_ENTITY_MODEL(veh)) or 0) & 0xFFFFFFFF
    local is_plane = VEHICLE.IS_THIS_MODEL_A_PLANE(model)

    -- Permanently disabled
    if G.perm_disabled then
        if is_plane then draw_status_tag(now) end
        return
    end

    -- Fighter jets only
    if STATE.only_fighter_jets and not jets.is_included(model) then return end

    -- Must be a plane, and the player must be alive and in control
    if not is_plane then return end
    local player = PLAYER.PLAYER_ID()
    if not ENTITY.DOES_ENTITY_EXIST(ped) or not PLAYER.IS_PLAYER_CONTROL_ON(player)
        or ENTITY.IS_ENTITY_DEAD(ped) or PLAYER.IS_PLAYER_BEING_ARRESTED(player, true) then
        return
    end

    -- End the suppression when its time is up
    if G.suppressed and (G.suppress_at + STATE.suppress_duration * 1000) < now then
        G.suppressed = false
    end

    -- Flight readings
    local vel = ENTITY.GET_ENTITY_VELOCITY(veh)
    local c = ENTITY.GET_ENTITY_COORDS(veh)
    if type(vel) ~= "table" or type(c) ~= "table" then return end
    local f = {
        vx = vel.x, vy = vel.y, vz = vel.z,
        x = c.x, y = c.y, z = c.z,
        speed = ENTITY.GET_ENTITY_SPEED(veh),
        hag   = ENTITY.GET_ENTITY_HEIGHT_ABOVE_GROUND(veh),
    }
    -- relative = true: velocity in the plane's own frame, y = forward.
    local sv = ENTITY.GET_ENTITY_SPEED_VECTOR(veh, true)
    f.fwd = (type(sv) == "table" and type(sv.y) == "number") and sv.y or f.speed
    f.alt = c.z - ((c.y >= 800) and 41 or 15)
    f.alt = f.alt + jets.height_offset(model)

    if f.hag > 85 then G.ground_phase = false end
    if f.hag < 5 and f.speed < 30 then G.ground_phase = true end

    if audio.using_gta(STATE) and STATE.alarm_stall
        and not STATE.mute_audio and G.stall_veh ~= veh then
        AUDIO.ENABLE_STALL_WARNING_SOUNDS(veh, true)
        G.stall_veh = veh
    end

    evaluate_alerts(veh, model, f)

    -- Test key (or the "Test Alarms" menu toggle).
    local test_held = M.menu_test or control_held(STATE.test_key)
    if test_held then
        if G.suppressed then
            -- Suppress key then test key: disable until the suppress key is pressed again.
            G.perm_disabled = true
            G.test_was_held = false
            M.menu_test = false
            notify.toast("Alarms OFF. Press the suppress key or use Re-enable Alarms to turn them back on.")
            if M.on_test_cleared then M.on_test_cleared() end
            return
        end

        if not G.test_was_held then
            for i = 0, 7 do
                local st = ALERTS[i].state
                if st ~= 1 and st ~= 2 then trigger(i) end
            end
        end
        hud.label(0.5, 0.105, "TEST " .. M.VERSION_TEXT)
        for i = 0, ALERT_COUNT - 1 do
            if ALERTS[i].state ~= 2 then ALERTS[i].state = 1 end
        end
    elseif G.test_was_held then
        for i = 8, ALERT_COUNT - 1 do
            if ALERTS[i].state == 1 then ALERTS[i].state = 0 end
        end
    end
    G.test_was_held = test_held

    draw_alert_labels(now)
    draw_status_tag(now)
    draw_debug(f)
    pump_sound(now)
end

return M
