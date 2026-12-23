-- Playback-only devices outrank devices that also capture, when WirePlumber
-- picks the default output (docs/asama.md, "Audio").
--
-- monitor.alsa.rules and monitor.bluez.rules see one node at a time, so they
-- cannot tell that a speaker's device also has a microphone. This hook runs
-- before WirePlumber's own default-node hooks and lowers priority.session by
-- DUPLEX_PENALTY on each output whose device offers a capture profile (a
-- headset, a microphone interface, Bluetooth headphones with a hands-free
-- mode). The stored and configured choices add their bonus on top of the
-- lowered value, so a remembered choice still wins.

local DUPLEX_PENALTY = 500

local cutils = require ("common-utils")
local log = Log.open_topic ("s-nx809j-audio-policy")

-- true when any profile of the device has an Audio/Source
local function device_captures (device)
  for p in device:iterate_params ("EnumProfile") do
    local profile = cutils.parseParam (p, "EnumProfile")
    local classes = profile and profile.classes
    if type (classes) == "table" then
      for _, c in ipairs (classes) do
        if type (c) == "table" and c [1] == "Audio/Source" and (tonumber (c [2]) or 0) > 0 then
          return true
        end
      end
    end
  end
  return false
end

SimpleEventHook {
  name = "nx809j/audio-policy/demote-duplex-outputs",
  before = { "default-nodes/find-selected-default-node",
             "default-nodes/find-stored-default-node",
             "default-nodes/find-best-default-node" },
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-default-node" },
      Constraint { "default-node.type", "=", "audio.sink" },
    },
  },
  execute = function (event)
    local available = event:get_data ("available-nodes")
    available = available and available:parse ()
    if not available then
      return
    end

    local devices_om = cutils.get_object_manager ("device")
    local nodes = {}
    for _, props in ipairs (available) do
      local device_id = props ["device.id"]
      if props ["media.class"] == "Audio/Sink" and device_id and
          props ["device.form-factor"] ~= "internal" then
        local device = devices_om:lookup {
          Constraint { "bound-id", "=", device_id, type = "gobject" },
        }
        if device and device_captures (device) then
          local priority = math.tointeger (tonumber (props ["priority.session"]
              or props ["priority.driver"])) or 0
          props ["priority.session"] = priority - DUPLEX_PENALTY
          log:debug ("demoted " .. tostring (props ["node.name"]) ..
              " to " .. tostring (priority - DUPLEX_PENALTY))
        end
      end
      table.insert (nodes, Json.Object (props))
    end
    event:set_data ("available-nodes", Json.Array (nodes))
  end
}:register ()
