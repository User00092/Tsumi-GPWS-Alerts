-- Alert labels and the debug readout.
--
-- Game logic runs in onUpdate and only Draw.* belongs in onDraw, so onUpdate fills a
-- list for this frame and onDraw renders it ("Overlay" style). The "GTA Native" style
-- draws with GTA's own rect/text natives straight from onUpdate instead.
local M = {}

local BOX_W, BOX_H = 0.07, 0.04          -- box size as a fraction of the screen
local BOX_COLOUR   = 0xC8141496          -- rgba(150, 20, 20, 200) in 0xAABBGGRR
local TEXT_COLOUR  = 0xFFFFFFFF
local DEBUG_BG     = 0xAA000000          -- rgba(0, 0, 0, 170)
local BASE_TEXT_PX = 18
local CHAR_W       = 0.58                -- rough glyph width / text size (no text measuring API)

local labels = {}   -- { x, y, text } in screen fractions (centre of the box)
local debug_text = nil
local style, scale = 1, 1.0

-- Call at the start of every onUpdate.
function M.begin_frame(label_style, text_scale)
    style, scale = label_style, text_scale
    labels = {}
    debug_text = nil
end

local function native_text(x, y, str, s)
    HUD.SET_TEXT_FONT(0)
    HUD.SET_TEXT_SCALE(0.0, s)
    HUD.SET_TEXT_COLOUR(255, 255, 255, 255)
    HUD.SET_TEXT_CENTRE(true)
    HUD.SET_TEXT_OUTLINE()
    HUD.BEGIN_TEXT_COMMAND_DISPLAY_TEXT("STRING")
    HUD.ADD_TEXT_COMPONENT_SUBSTRING_PLAYER_NAME(str)
    HUD.END_TEXT_COMMAND_DISPLAY_TEXT(x, y, 0)
end

-- A red box with centred text at (x, y), given as fractions of the screen.
function M.label(x, y, str)
    if style == 2 then
        GRAPHICS.DRAW_RECT(x, y, BOX_W, BOX_H, 150, 20, 20, 200, false)
        if str and str ~= "" then native_text(x, y - 0.015, str, 0.25 * scale) end
        return
    end
    labels[#labels + 1] = { x = x, y = y, text = str }
end

function M.debug(str)
    debug_text = str
end

-- Call from onDraw.
function M.draw()
    if #labels == 0 and not debug_text then return end
    local sw, sh = Screen.Size()
    local size = BASE_TEXT_PX * scale

    for _, l in ipairs(labels) do
        local w, h = BOX_W * sw, BOX_H * sh
        local tw = 0
        if l.text ~= "" then
            tw = #l.text * size * CHAR_W
            w = math.max(w, tw + 12)
            h = math.max(h, size + 6)
        end
        local cx, cy = l.x * sw, l.y * sh
        Draw.Rectangle(cx - w * 0.5, cy - h * 0.5, cx + w * 0.5, cy + h * 0.5, BOX_COLOUR,
            { filled = true, rounding = 3 })
        if l.text ~= "" then
            Draw.Text(cx - tw * 0.5, cy - size * 0.5, l.text, TEXT_COLOUR, { size = size })
        end
    end

    if debug_text then
        local dsize = BASE_TEXT_PX
        local w = #debug_text * dsize * CHAR_W
        Draw.Rectangle(8, 8, 8 + w + 12, 8 + dsize + 8, DEBUG_BG, { filled = true, rounding = 3 })
        Draw.Text(14, 12, debug_text, TEXT_COLOUR, { size = dsize })
    end
end

return M
