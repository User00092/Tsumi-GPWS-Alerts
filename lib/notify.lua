-- Messages: printed to the F8 console and shown as a GTA feed ticker.
-- M.toast must be called from an event or menu callback (it uses natives).
local M = {}

function M.toast(msg)
    print("[GPWS] " .. msg)
    HUD.BEGIN_TEXT_COMMAND_THEFEED_POST("STRING")
    HUD.ADD_TEXT_COMPONENT_SUBSTRING_PLAYER_NAME("~b~GPWS~s~ " .. msg)
    HUD.END_TEXT_COMMAND_THEFEED_POST_TICKER(false, false)
end

return M
