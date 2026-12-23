-- lua hyprland.test.lua <opensky.lua> <hyprland.lua>
-- The two shortcuts run Opensky, and the main config binds neither.
local binds, rules = {}, {}
hl = {
    bind = function(keys, action) binds[keys] = action end,
    window_rule = function(rule) rules[rule.name] = rule end,
    dsp = { exec_cmd = function(command) return command end },
}

dofile(arg[1]).attach()
assert(binds["SUPER + ALT + O"] == "opensky")
assert(binds["SUPER + ALT + Escape"] == "opensky --stop")
assert(rules["opensky-overlay"].no_focus, "the overlay must not take focus")
assert(rules["opensky-windows"].no_blur, "the overlay must not blur the screen")

local file = assert(io.open(arg[2]))
local config = file:read("*a")
file:close()
assert(config:find('require("opensky").attach()', 1, true), "hyprland.lua must attach opensky.lua")
for line in config:gmatch("[^\n]+") do
    local bind = line:match("^%s*hl%.bind%((.-),")
    assert(not (bind and bind:find("ALT", 1, true) and (bind:find("O\"", 1, true) or bind:find("Escape", 1, true))),
        "hyprland.lua already binds " .. tostring(bind))
end
print("opensky hyprland: passed")
