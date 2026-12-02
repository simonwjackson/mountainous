-- Asama's panel under Myoko's desktop (hyprland.lua loads this as
-- host-outputs; lib/nx809j/system/hyprland-session.nix installs it).
--
-- The panel, DSI-1 (1216x2688, portrait), sits at the origin like Myoko's
-- eDP-1, with the dock monitor above it by hyprland.lua's own
-- EM160TP-A rule. Without a rule Hyprland placed the panel right of the
-- dock monitor (1920x0) and moved it to 0x0 on unplug. Quickshell's
-- bars and desktop stayed at 1920x0, off the panel, and the panel showed
-- only black (2026-12-02). A fixed position never moves.
--
-- The preferred mode (1216x2688@60). Scale 8/3, a logical 456x1008:
-- Simon found 2 (608x1344, Hyprland's own choice) too small in hand
-- (2026-12-02). Hyprland needs whole logical pixels, so the legal scales
-- here are N/120 with N dividing 120 * gcd(1216, 2688) = 7680: from 2,
-- the next ones up are 2.133333, 2.666667 and 3.2 (hypr-scale steps them).
local M = {}

function M.attach()
    hl.monitor({
        output   = "DSI-1",
        mode     = "preferred",
        position = "0x0",
        scale    = "2.666667",
    })
end

return M
