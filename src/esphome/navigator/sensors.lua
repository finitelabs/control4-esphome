--- Contacts and relays as a panel shows them. What one is comes from the proxy its driver uses: a door, a gate, a
--- lock, a lift, a fan, or a plain relay. That decides the menu a navigator files it under, the words for its two
--- states, and whether it can be switched.

require("lib.utils")

local Devices = require("esphome.navigator.devices")

--- @class SensorKind
--- @field menu "security"|"comfort"|"watch"|"shades" The menu a navigator files it under.
--- @field words string[] What it says at 0 and at 1.
--- @field lit integer The state a person would call on: open, unlocked, down.
--- @field pictures string[] The name of its picture at 0 and at 1.

--- @class SensorInfo
--- @field menu "security"|"comfort"|"watch"|"shades" The menu a navigator files it under.
--- @field relay boolean Can be switched, rather than only read.
--- @field text string|nil What it says now, when it has said.
--- @field on boolean Whether it is in the state a person would call on.
--- @field picture string The name of its picture for the state it is in: the one for the state it is not lit in,
--- until it says.

local Sensors = {}

--- The variable a contact or relay keeps its state in: 0 opened, 1 closed.
Sensors.STATE = 1000

local OFF_ON, OPEN_CLOSED = { "Off", "On" }, { "Open", "Closed" }
--- A detector says so while it detects, and nothing otherwise.
local ALERT = { "Alert", "" }

--- What a contact or relay proxy is, by a word in its name. The first word found decides.
--- @type { [1]: string, [2]: SensorKind }[]
local KINDS = {
  {
    "doorlock",
    {
      menu = "security",
      words = { "Locked", "Unlocked" },
      lit = 1,
      pictures = { "door-lock-locked", "door-lock-unlocked" },
    },
  },
  {
    "motorizedlift",
    {
      menu = "watch",
      words = { "Up", "Down" },
      lit = 0,
      pictures = { "motorized-lift-active", "motorized-lift-inactive" },
    },
  },
  {
    "motorized",
    { menu = "watch", words = { "Up", "Down" }, lit = 1, pictures = { "screen-inactive", "screen-active" } },
  },
  { "drapes", { menu = "shades", words = OPEN_CLOSED, lit = 0, pictures = { "shades_open", "shades_closed" } } },
  { "doorbell", { menu = "security", words = OFF_ON, lit = 1, pictures = { "doorbell-inactive", "doorbell-active" } } },
  {
    "heater",
    { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "driveway-heater-inactive", "driveway-heater-active" } },
  },
  {
    "fan",
    { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "extractorfan-inactive", "extractorfan-active" } },
  },
  {
    "fireplace",
    { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "fireplace-inactive", "fireplace-active" } },
  },
  { "fountain", { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "fountain-inactive", "fountain-active" } } },
  { "pump", { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "pump-inactive_1", "pump-active_1" } } },
  {
    "radiantfloor",
    { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "radiant-floor-inactive", "radiant-floor-active" } },
  },
  {
    "sprinkler",
    { menu = "comfort", words = OFF_ON, lit = 1, pictures = { "sprinkler-inactive", "sprinkler-active" } },
  },
  { "garage", { menu = "security", words = OPEN_CLOSED, lit = 0, pictures = { "garage-open", "garage-closed" } } },
  {
    "door",
    { menu = "security", words = OPEN_CLOSED, lit = 0, pictures = { "door-sensor-open", "door-sensor-closed" } },
  },
  { "gate", { menu = "security", words = OPEN_CLOSED, lit = 0, pictures = { "gate-open", "gate-closed" } } },
  {
    "window",
    {
      menu = "security",
      words = OPEN_CLOSED,
      lit = 0,
      pictures = { "window-contact-sensor-open", "window-contact-sensor-closed" },
    },
  },
  {
    "drivewaysensor",
    { menu = "security", words = OPEN_CLOSED, lit = 0, pictures = { "driveway-active", "driveway-inactive" } },
  },
  {
    "contactswitch",
    {
      menu = "security",
      words = OPEN_CLOSED,
      lit = 0,
      pictures = { "contact-switch-active", "contact-switch-inactive" },
    },
  },
  {
    "carbonmonoxide",
    { menu = "security", words = ALERT, lit = 0, pictures = { "detect-co-active", "detect-co-inactive" } },
  },
  {
    "glassbreak",
    { menu = "security", words = ALERT, lit = 0, pictures = { "glass-break-active", "glass-break-inactive" } },
  },
  {
    "heatdetector",
    { menu = "security", words = ALERT, lit = 0, pictures = { "heat-sensor-active", "heat-sensor-inactive" } },
  },
  {
    "humidity",
    { menu = "security", words = ALERT, lit = 0, pictures = { "detect-humidity-active", "detect-humidity-inactive" } },
  },
  { "irbeam", { menu = "security", words = ALERT, lit = 0, pictures = { "irbeam-active", "irbeam-inactive" } } },
  {
    "motionsensor",
    { menu = "security", words = ALERT, lit = 0, pictures = { "motion-sensor-active", "motion-sensor-inactive" } },
  },
  {
    "pressure",
    { menu = "security", words = ALERT, lit = 0, pictures = { "pressure-sensor-active", "pressure-sensor-inactive" } },
  },
  {
    "smoke",
    { menu = "security", words = ALERT, lit = 0, pictures = { "detect-smoke-active", "detect-smoke-inactive" } },
  },
  {
    "water",
    { menu = "security", words = ALERT, lit = 0, pictures = { "detect-water-active", "detect-water-inactive" } },
  },
}
--- A relay that names nothing else is a plain switch, and a contact that names nothing else a plain contact.
local PLAIN_RELAY = { menu = "security", words = OFF_ON, lit = 1, pictures = { "relay-inactive", "relay-active" } }
local PLAIN_CONTACT =
  { menu = "security", words = OPEN_CLOSED, lit = 0, pictures = { "contact-switch-active", "contact-switch-inactive" } }

--- What a contact or relay is, by its proxy's name.
--- @param proxy string The proxy's name, in lower case.
--- @return SensorKind|nil kind Nil for a contact of a kind a navigator does not show.
local function kindOf(proxy)
  for _, kind in ipairs(KINDS) do
    if proxy:find(kind[1], 1, true) then
      return kind[2]
    end
  end
  if proxy:find("relay", 1, true) then
    return PLAIN_RELAY
  end
  return (proxy == "control4_contactsingle" or proxy == "contactsingle") and PLAIN_CONTACT or nil
end

--- A contact or relay as a panel shows it.
--- @param device integer The contact or relay.
--- @return SensorInfo|nil info Nil for one a navigator does not show.
function Sensors.read(device)
  local proxy = Devices.proxy(device):lower()
  local kind = kindOf(proxy)
  if kind == nil then
    return nil
  end
  local state = tointeger(C4:GetDeviceVariable(device, Sensors.STATE))
  local text = state ~= nil and kind.words[state + 1] or nil
  return {
    menu = kind.menu,
    relay = proxy:find("relay", 1, true) ~= nil or proxy == "fireplace",
    text = not IsEmpty(text) and text or nil,
    on = state == kind.lit,
    picture = kind.pictures[(state or (1 - kind.lit)) + 1],
  }
end

return Sensors
