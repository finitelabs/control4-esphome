-- ShowOnlyInRoom (src/lib/utils.lua): every room's Navigators get the proxy's hidden state, shown in one room only.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_show_only_in_room.lua

local T = require("testlib")

require("c4_shim")
require("lib.utils")

local KITCHEN, OFFICE, GARAGE = 10, 11, 12
local LIGHT, PROXY = 100, 101

ShimSetDevices({
  [KITCHEN] = { deviceName = "Kitchen", driverFileName = "roomdevice.c4i" },
  [OFFICE] = { deviceName = "Office", driverFileName = "roomdevice.c4i" },
  [GARAGE] = { deviceName = "Garage", driverFileName = "roomdevice.c4i" },
  [LIGHT] = { deviceName = "Pendant", driverFileName = "example_light.c4z", roomId = OFFICE },
  [PROXY] = { deviceName = "Pendant", driverFileName = "light_v2.c4i", roomId = OFFICE },
})

local sent = {}
local shimSendToDevice = C4.SendToDevice
function C4:SendToDevice(id, command, params, ...)
  sent[id] = sent[id] or {}
  table.insert(sent[id], { command = command, params = params })
  return shimSendToDevice(self, id, command, params, ...)
end

local function hiddenState(isHidden)
  return {
    { command = "SET_DEVICE_HIDDEN_STATE", params = { PROXY_GROUP = "ALL", DEVICE_ID = PROXY, IS_HIDDEN = isHidden } },
  }
end

T.section("A proxy shown in one of three rooms is hidden in the other two")
ShowOnlyInRoom(PROXY, OFFICE)
T.eq("the office shows it", sent[OFFICE], hiddenState(false))
T.eq("the kitchen hides it", sent[KITCHEN], hiddenState(true))
T.eq("the garage hides it", sent[GARAGE], hiddenState(true))
T.eq("only the rooms are sent to", TableLength(sent), 3)

T.finish()
