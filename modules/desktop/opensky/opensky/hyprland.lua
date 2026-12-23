-- Opensky's shortcuts and windows (modules/desktop/opensky/opensky.nix). hyprland.lua
-- attaches this where the opensky layer installs it. The rules follow
-- upstream's packaging/omarchy/opensky.lua.
local M = {}

function M.attach()
    hl.bind("SUPER + ALT + O", hl.dsp.exec_cmd("opensky"))
    -- Upstream's Esc needs an X11 window with focus; this works everywhere.
    hl.bind("SUPER + ALT + Escape", hl.dsp.exec_cmd("opensky --stop"))

    hl.window_rule({
        name = "opensky-windows",
        match = { class = "^[Oo]pensky$" },
        float = true,
        -- The overlay is a clear window over the whole screen: blur behind
        -- it would blur everything while a label shows.
        no_blur = true,
        no_shadow = true,
        border_size = 0,
        ["hyprbars:no_bar"] = true,
    })
    hl.window_rule({
        name = "opensky-bar",
        match = { title = "^Opensky$", xwayland = true },
        float = true,
        pin = true,
    })
    -- The overlay covers the screen and takes no input.
    hl.window_rule({
        name = "opensky-overlay",
        match = { title = "^Opensky Overlay$", xwayland = true },
        float = true,
        pin = true,
        no_focus = true,
        no_initial_focus = true,
    })
end

return M
