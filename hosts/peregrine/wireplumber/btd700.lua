-- Sennheiser BTD 700: pin the stereo-only profile and never restore it muted.
--
-- The "+input:mono-fallback" profile enables the dongle's mic, which drops the
-- Bluetooth link to the voice-call codec. WirePlumber's stored-profile restore
-- (and find-best-profile on a fresh plug) both prefer that profile, so pick
-- ours *before* device/find-stored-profile gets a say.

local DEVICE_NAME = "alsa_card.usb-Sennheiser_BTD_700_09B88CA9F6AC9AAB3C08-02"
local PROFILE = "output:analog-stereo"

cutils = require ("common-utils")
log = Log.open_topic ("s-btd700")

local function is_btd700 (device)
  return device and device.properties["device.name"] == DEVICE_NAME
end

SimpleEventHook {
  name = "btd700/force-profile",
  before = "device/find-stored-profile",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-profile" },
    },
  },
  execute = function (event)
    local device = event:get_subject ()
    if not is_btd700 (device) then
      return
    end

    for p in device:iterate_params ("EnumProfile") do
      local profile = cutils.parseParam (p, "EnumProfile")
      if profile and profile.name == PROFILE and profile.available ~= "no" then
        log:info (device, "forcing profile " .. PROFILE)
        event:set_data ("selected-profile", profile)
        return
      end
    end
    log:warning (device, PROFILE .. " not available, leaving profile selection alone")
  end
}:register ()

-- The dongle sometimes comes back with its route stored as muted, which
-- silently kills playback. Clear mute on whatever routes are about to be
-- applied (profile change / replug), but leave later manual mutes alone.
SimpleEventHook {
  name = "btd700/unmute-routes",
  after = "device/apply-route-props",
  before = "device/apply-routes",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-routes" },
    },
  },
  execute = function (event)
    if not is_btd700 (event:get_subject ()) then
      return
    end

    local routes = event:get_data ("selected-routes")
    if not routes then
      return
    end

    local unmuted = {}
    for device_id, route in pairs (routes) do
      -- route is the JSON string built by device/apply-route-props
      unmuted[device_id] = route:gsub ('"mute"%s*:%s*true', '"mute":false')
    end
    event:set_data ("selected-routes", unmuted)
  end
}:register ()
