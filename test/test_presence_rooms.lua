--- Tests the esphome_bluetooth_coordinator driver's presence tracking: a device selected only under
--- Select Presence Devices placed in rooms and moving between them, a presence device that advertises
--- no name kept across a restart, and no Away while the license is lapsed.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_presence_rooms.lua

local T = require("testlib")

require("c4_shim")

--- Tests that the esphome_bluetooth_coordinator driver places a device selected
--- only under Select Presence Devices in a room, and fires the room events as it
--- moves between two proxies' rooms. Such a device is never in the device
--- registry, which records RSSI only for devices selected under Select Bluetooth
--- Devices, so its rooms come from the RSSI the presence tracker sees.
---
--- The sections follow one device through one boot, in order.
do
  local H = require("ble_driver_harness")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")

  H.use("esphome_bluetooth_coordinator")

  -- Each item here was added from this build, so Present and Occupied read Opened while active.
  persist:set("ContactsReadOpened", true)

  local PROXIES = 5001
  local KITCHEN, LIVING_ROOM = 801, 802
  local MAC = "02:00:00:00:00:01"
  local TAG = "Test Tag [020000000001]"

  -- The tracker's dwell time and reading age run on os.time; pinned so a test can step it.
  local now = 1000000
  local realTime = os.time
  os.time = function(date) -- luacheck: ignore
    return date and realTime(date) or now
  end

  --- The names of the events fired since the last reset, in order, and the Last
  --- Presence Previous Room that programming on each would read.
  local fired, previousRoomAt = {}, {}
  function C4:FireEventByID(idEvent)
    local name = ShimEvents()[idEvent].name
    table.insert(fired, name)
    previousRoomAt[name] = H.variable("Last Presence Previous Room")
  end

  --- How many times `command` went to a presence binding; none if there is no such binding.
  local function sentTo(command, key)
    local binding = bindings:getDynamicBinding("presence", key)
    return binding and H.count(command, binding.bindingId) or 0
  end

  --- The proxies report the device once a second for `seconds`; a nil RSSI is a
  --- proxy that does not see it.
  local function stay(seconds, kitchenRssi, livingRoomRssi)
    for _ = 1, seconds do
      for _, seen in ipairs({ { KITCHEN, kitchenRssi }, { LIVING_ROOM, livingRoomRssi } }) do
        if seen[2] then
          H.rfp(PROXIES, "BLE_ADVERTISEMENT", {
            proxyId = tostring(seen[1]),
            advertisement = SerializeSafe({ mac = MAC, rssi = seen[2] }),
          })
        end
      end
      now = now + 1
    end
  end

  local values = require("lib.values")

  --- Values kept from before a restart, for a device home in the Kitchen. The restart restores them.
  local function keptInKitchen()
    persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
    persist:set("PresenceStates", { device_020000000001 = "OPENED", room_11 = "OPENED" })
    persist:set("PresenceRooms", { [MAC] = { id = 11, name = "Kitchen" } })
    values:update("Presence " .. TAG .. " Room", "Kitchen", "STRING")
    values:update("Kitchen [11] Occupied", "true", "STRING")
    values:update("Kitchen [11] Occupant Count", "1", "NUMBER")
    values:update("Kitchen [11] Occupants", "Test Tag", "STRING")
    values:update("Last Presence Device MAC", MAC, "STRING")
    values:update("Last Presence Device Name", TAG, "STRING")
    values:update("Last Presence Room", "Kitchen", "STRING")
    values:update("Last Presence Previous Room", "Away", "STRING")
    -- A restart starts a fresh Lua VM, so the tracker remembers nothing of this one.
    package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
  end

  --- Count the values that change from now on; counted() stops and returns their names, in order.
  local counting
  local function countChanges()
    local update = values.update
    counting = { names = {}, update = update }
    values.update = function(self, name, ...)
      local valueChanged, recordChanged = update(self, name, ...)
      if valueChanged then
        table.insert(counting.names, name)
      end
      return valueChanged, recordChanged
    end
  end

  local function counted()
    values.update = counting.update
    return counting.names
  end

  --- The names in `names` backed by a device's state: not a reading, nor the connection.
  local function stateValues(names)
    local out = {}
    for _, name in ipairs(names) do
      if not name:match(" Distance$") and not name:match(" RSSI$") and name ~= "Connected" then
        table.insert(out, name)
      end
    end
    return out
  end

  H.test("a presence-only device is placed in the room with the strongest signal", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
    end)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    T.eq("no device is selected under Select Bluetooth Devices", Properties["Selected Devices"], "0")
    fired = {}
    H.clearSent()

    stay(7, -50, -80)
    T.eq("it is in the Kitchen", H.variable("Presence " .. TAG .. " Room"), "Kitchen")
    T.eq("its room events fire", fired, {
      TAG .. " Home",
      "Kitchen [11] Occupied",
      TAG .. " Entered Room",
      "Any Device Entered Room",
    })
    T.eq("the Kitchen counts it", H.variable("Kitchen [11] Occupants"), "Test Tag")
    T.eq("the Kitchen's binding opens", sentTo("OPENED", "room_11"), 1)
    T.eq("its Present binding opens", sentTo("OPENED", "device_020000000001"), 1)
  end)

  H.test("moving to the Living Room fires the room events for both rooms", function()
    fired = {}
    H.clearSent()

    stay(12, -80, -50)
    T.eq("it is in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")
    T.eq("the room events fire once", fired, {
      "Living Room [12] Occupied",
      "Kitchen [11] Empty",
      TAG .. " Entered Room",
      "Any Device Entered Room",
    })
    T.eq("the previous room is the Kitchen", H.variable("Last Presence Previous Room"), "Kitchen")
    T.eq("the Kitchen is empty", H.variable("Kitchen [11] Occupied"), "false")
    T.eq("the Living Room counts it", H.variable("Living Room [12] Occupants"), "Test Tag")
    T.eq("its RSSI is the Living Room's, in whole dBm", H.variable("Presence " .. TAG .. " RSSI"), -52)
    T.eq("the Kitchen's binding closes", sentTo("CLOSED", "room_11"), 1)
    T.eq("the Living Room's binding opens", sentTo("OPENED", "room_12"), 1)
  end)

  H.test("when the Living Room proxy loses it, its last reading there does not hold it", function()
    fired = {}

    stay(40, -62, nil)
    T.eq("it is in the Kitchen", H.variable("Presence " .. TAG .. " Room"), "Kitchen")
    T.eq("the room events fire once", fired, {
      "Kitchen [11] Occupied",
      "Living Room [12] Empty",
      TAG .. " Entered Room",
      "Any Device Entered Room",
    })
  end)

  H.test("going quiet past the Away Timeout fires Left Room and empties its room", function()
    fired = {}
    H.clearSent()

    now = now + 121
    T.truthy("the away check runs", H.fire("AwayCheck"))
    T.eq("it is Away", H.variable("Presence " .. TAG .. " Room"), "Away")
    T.eq("its room events fire", fired, {
      "Kitchen [11] Empty",
      TAG .. " Away",
      TAG .. " Left Room",
      "Any Device Left Room",
    })
    T.eq("its Present binding closes", sentTo("CLOSED", "device_020000000001"), 1)
  end)

  H.test("back home, it is placed by the proxy that sees it now, not by older readings", function()
    fired = {}

    stay(7, -85, nil)
    T.eq("it is in the Kitchen", H.variable("Presence " .. TAG .. " Room"), "Kitchen")
    T.eq("its room events fire", fired, {
      TAG .. " Home",
      "Kitchen [11] Occupied",
      TAG .. " Entered Room",
      "Any Device Entered Room",
    })
    T.eq("it came from Away", H.variable("Last Presence Previous Room"), "Away")
  end)

  H.test("one weak reading from a proxy that last heard it close by does not move it", function()
    stay(30, -40, nil)
    stay(40, nil, -60)
    T.eq("it is in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")
    fired = {}

    stay(1, -90, -60)
    stay(10, nil, -60)
    T.eq("it is still in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")
    T.eq("no room events fire", fired, {})
    T.eq("its RSSI is the Living Room's", H.variable("Presence " .. TAG .. " RSSI"), -60)
  end)

  H.test("below Minimum Room RSSI it leaves its room and stays home", function()
    Properties["Minimum Room RSSI (dBm)"] = "-75"
    OnPropertyChanged("Minimum Room RSSI (dBm)")
    fired, previousRoomAt = {}, {}
    H.clearSent()

    stay(10, nil, -80)
    T.eq("it is Home", H.variable("Presence " .. TAG .. " Room"), "Home")
    T.eq("its room events fire", fired, {
      TAG .. " Left Room",
      "Any Device Left Room",
      "Living Room [12] Empty",
    })
    T.eq("Any Device Left Room names the room it left", previousRoomAt["Any Device Left Room"], "Living Room")
    T.eq("the Living Room is empty", H.variable("Living Room [12] Occupied"), "false")
    T.eq("its Present binding stays open", sentTo("CLOSED", "device_020000000001"), 0)
  end)

  H.test("back home below Minimum Room RSSI, it is present in no room", function()
    now = now + 121
    H.fire("AwayCheck")
    T.eq("it is Away", H.variable("Presence " .. TAG .. " Room"), "Away")
    fired = {}
    H.clearSent()

    stay(3, nil, -90)
    T.eq("it is Home", H.variable("Presence " .. TAG .. " Room"), "Home")
    T.eq("only Home fires", fired, { TAG .. " Home" })
    T.eq("its Present binding opens", sentTo("OPENED", "device_020000000001"), 1)

    Properties["Minimum Room RSSI (dBm)"] = "-100"
    OnPropertyChanged("Minimum Room RSSI (dBm)")
  end)

  H.test("unbinding its room's proxy keeps the room, the programming on it and the tag in it", function()
    stay(7, nil, -50)
    T.eq("it is in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")
    fired, previousRoomAt = {}, {}
    local deleted, realDelete = {}, C4.DeleteEvent
    C4.DeleteEvent = function(_, id)
      table.insert(deleted, id)
    end

    OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", false, LIVING_ROOM, 1)
    C4.DeleteEvent = realDelete
    T.eq("no event is deleted", deleted, {})
    T.eq("nothing fires, since the tag did not move", fired, {})
    T.eq("it is still in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")
    T.truthy("the Living Room's connection stays", bindings:getDynamicBinding("presence", "room_12"))
    T.truthy(
      "its Occupied event stays",
      Select(require("lib.events"):getEvents(), "presence", "room_12_occupied", "eventId")
    )
    T.eq("its variables stay", H.variable("Living Room [12] Occupants"), "Test Tag")

    OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, LIVING_ROOM, 1)
    H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(LIVING_ROOM), roomId = "12", roomName = "Living Room" })
    stay(7, nil, -50)
    T.eq(
      "bound again and heard there, it is in the Living Room",
      H.variable("Presence " .. TAG .. " Room"),
      "Living Room"
    )
    T.eq("and nothing fires", fired, {})
    T.eq("the Living Room counts it", H.variable("Living Room [12] Occupants"), "Test Tag")
  end)

  H.test("deselecting it while it is in a room empties the room", function()
    fired = {}
    H.clearSent()

    Properties["Select Presence Devices"] = "[X] " .. MAC .. " - Test Tag"
    OnPropertyChanged("Select Presence Devices")
    T.eq("it is no longer tracked", H.variable("Presence " .. TAG .. " Room"), nil)
    T.eq("the Living Room empties", fired, { "Living Room [12] Empty" })
    T.eq("the Living Room is empty", H.variable("Living Room [12] Occupied"), "false")
    T.eq("the Living Room counts no one", H.variable("Living Room [12] Occupant Count"), 0)
    T.eq("the Living Room's binding closes", sentTo("CLOSED", "room_12"), 1)
    T.eq("its room is no longer kept", persist:get("PresenceRooms", {})[MAC], nil)
  end)

  H.test("a device home in the Kitchen before a restart, seen there again, fires nothing", function()
    local ok, err = pcall(function()
      H.boot(nil, function()
        keptInKitchen()
        countChanges()
      end)
      for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
        OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
        H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
      end
      fired = {}
      H.clearSent()
      stay(7, -50, -80)
    end)
    local changed = counted()
    assert(ok, err)
    T.eq("it is in the Kitchen", H.variable("Presence " .. TAG .. " Room"), "Kitchen")
    T.eq("no event fires", fired, {})
    T.eq("no value backed by its state changes, from the start on", stateValues(changed), {})
    T.eq("the Kitchen still counts it", H.variable("Kitchen [11] Occupants"), "Test Tag")
    T.eq("its Present binding, which still shows it home, is told nothing", sentTo("OPENED", "device_020000000001"), 0)
    T.eq("the Kitchen's binding, which still shows it occupied, is told nothing", sentTo("OPENED", "room_11"), 0)
    T.eq("not even silently", sentTo("STATE_OPENED", "room_11"), 0)
  end)

  H.test("a device home in the Kitchen before a restart, heard first in the Living Room, moves there", function()
    H.boot(nil, keptInKitchen)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    fired = {}
    H.clearSent()

    stay(7, -80, -50)
    T.eq("it is in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")
    T.eq("the room events fire for both rooms", fired, {
      "Living Room [12] Occupied",
      "Kitchen [11] Empty",
      TAG .. " Entered Room",
      "Any Device Entered Room",
    })
    T.eq("the previous room is the Kitchen", previousRoomAt[TAG .. " Entered Room"], "Kitchen")
    T.eq("the Kitchen is empty", H.variable("Kitchen [11] Occupied"), "false")
    T.eq("the Kitchen's binding closes", sentTo("CLOSED", "room_11"), 1)
    T.eq("the Living Room is kept as its room", persist:get("PresenceRooms", {})[MAC].name, "Living Room")
  end)

  H.test("a device home in the Kitchen before a restart, not heard again, leaves it and goes away", function()
    H.boot(nil, keptInKitchen)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    fired = {}
    H.clearSent()

    now = now + 121
    H.fire("AwayCheck")
    T.eq("the device is told away", sentTo("CLOSED", "device_020000000001"), 1)
    T.eq("the Kitchen is told empty", sentTo("CLOSED", "room_11"), 1)
    T.eq("the Kitchen empties, and it goes away from it", fired, {
      "Kitchen [11] Empty",
      TAG .. " Away",
      TAG .. " Left Room",
      "Any Device Left Room",
    })
    T.eq("the room it left is the Kitchen", previousRoomAt[TAG .. " Left Room"], "Kitchen")
    T.eq("the Kitchen is empty", H.variable("Kitchen [11] Occupied"), "false")
    T.eq("no room is kept for it", persist:get("PresenceRooms", {})[MAC], nil)
  end)

  H.test("a device that left its room for home before a restart is in no room after it", function()
    local belowKitchen = { ["Minimum Room RSSI (dBm)"] = "-75" }
    H.boot(belowKitchen, keptInKitchen)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    fired = {}
    stay(3, -80, nil)
    T.eq("below Minimum Room RSSI it leaves the Kitchen", fired, {
      TAG .. " Left Room",
      "Any Device Left Room",
      "Kitchen [11] Empty",
    })
    T.eq("no room is kept for it", persist:get("PresenceRooms", {})[MAC], nil)

    H.boot(belowKitchen, function()
      package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
    end)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    fired = {}
    stay(3, -80, nil)
    T.eq("after the restart, heard below it again, nothing fires", fired, {})
  end)

  H.test("a device home and a room occupied before a restart, with no room kept, read away and empty", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
      persist:set("PresenceStates", { device_020000000001 = "OPENED", room_11 = "OPENED" })
      persist:delete("PresenceRooms")
      package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
    end)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    fired = {}
    H.clearSent()

    now = now + 60
    H.fire("AwayCheck")
    T.eq("within the Away Timeout nothing is told", #H.sent, 0)

    now = now + 61
    H.fire("AwayCheck")
    T.eq("past it, the device is told away", sentTo("CLOSED", "device_020000000001"), 1)
    T.eq("the Kitchen is told empty", sentTo("CLOSED", "room_11"), 1)
    T.eq("its Away and the Kitchen's Empty fire", fired, { TAG .. " Away", "Kitchen [11] Empty" })

    H.clearSent()
    now = now + 121
    H.fire("AwayCheck")
    T.eq("and only once", #H.sent, 0)
  end)

  H.test("a tag that goes away from a room with no proxy left empties the room", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
      persist:delete("PresenceStates")
      package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
    end)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    stay(7, -50, -80)
    T.eq("it is in the Kitchen", H.variable("Presence " .. TAG .. " Room"), "Kitchen")

    OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", false, KITCHEN, 1)
    fired = {}
    H.clearSent()
    now = now + 200
    H.fire("AwayCheck")
    T.eq("it is Away", H.variable("Presence " .. TAG .. " Room"), "Away")
    T.eq("the Kitchen reads empty", H.variable("Kitchen [11] Occupied"), "false")
    T.eq("and counts no one", H.variable("Kitchen [11] Occupant Count"), 0)
    T.eq("the Kitchen's connection closes", sentTo("CLOSED", "room_11"), 1)
  end)

  H.test("a tag removed and added again while home starts away", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
      persist:set("PresenceStates", { device_020000000001 = "OPENED" })
      package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
    end)
    local tracker = require("esphome.ble.coordinator.presence_tracker")
    tracker:untrackDevice(MAC)
    tracker:trackDevice(MAC, { mac = MAC, name = "Test Tag" })
    T.eq("its kept state is away", persist:get("PresenceStates").device_020000000001, "CLOSED")
  end)

  H.test("a room renamed while the driver runs: a device entering it keeps the name the proxy gives", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
      persist:delete("PresenceStates")
      persist:delete("PresenceRooms")
      package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
    end)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    stay(7, -80, -50)
    T.eq("it is in the Living Room", H.variable("Presence " .. TAG .. " Room"), "Living Room")

    H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(KITCHEN), roomId = "11", roomName = "Pantry" })
    local rooms = {}
    local ok, err = pcall(function()
      countChanges()
      stay(12, -50, -80)
    end)
    for _, name in ipairs(counted()) do
      if name == "Presence " .. TAG .. " Room" then
        table.insert(rooms, H.variable(name))
      end
    end
    assert(ok, err)
    T.eq(
      "it moves to the Pantry, and its Room reads Pantry from then on",
      H.variable("Presence " .. TAG .. " Room"),
      "Pantry"
    )
    T.eq("its Room changes once", #rooms, 1)
    T.eq("its room is kept as the Pantry", persist:get("PresenceRooms", {})[MAC].name, "Pantry")
  end)

  -- Renames the Kitchen's events for the rest of the file, so it runs last before Reset Driver.
  H.test("a room a proxy reports under a new name after a restart takes it, with the device still in it", function()
    H.boot(nil, keptInKitchen)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Pantry" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    fired = {}
    H.clearSent()

    stay(7, -50, -80)
    T.eq("no event fires", fired, {})
    T.eq("it is in the Pantry", H.variable("Presence " .. TAG .. " Room"), "Pantry")
    T.eq("the Pantry counts it", H.variable("Pantry [11] Occupants"), "Test Tag")
    T.eq("and reads occupied", H.variable("Pantry [11] Occupied"), "true")
    T.eq("its room is kept under the new name", persist:get("PresenceRooms", {})[MAC].name, "Pantry")
  end)

  H.test("Reset Driver removes every room and forgets every presence state told", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag" } })
      persist:delete("PresenceStates")
      package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
    end)
    for proxy, room in pairs({ [KITCHEN] = { "11", "Kitchen" }, [LIVING_ROOM] = { "12", "Living Room" } }) do
      OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, proxy, 1)
      H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(proxy), roomId = room[1], roomName = room[2] })
    end
    stay(7, -50, -80)
    OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", false, KITCHEN, 1)
    T.truthy("the Kitchen keeps its connection with no proxy left", bindings:getDynamicBinding("presence", "room_11"))

    ExecuteCommand("Reset Driver", { ["Are You Sure?"] = "Yes" })
    local events = require("lib.events"):getEvents()
    for _, room in ipairs({ "11", "12" }) do
      T.eq("room " .. room .. "'s connection is gone", bindings:getDynamicBinding("presence", "room_" .. room), nil)
      T.eq("and its Occupied event", Select(events, "presence", "room_" .. room .. "_occupied", "eventId"), nil)
    end
    T.eq("nothing is kept", persist:get("PresenceStates"), nil)
    T.eq("and no room", persist:get("PresenceRooms"), nil)
  end)
end

--- Tests that the esphome_bluetooth_coordinator driver starts after a restart with a
--- presence device that advertises no name selected, and keeps tracking it under its
--- MAC address, as when it was selected.
do
  local H = require("ble_driver_harness")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")

  H.use("esphome_bluetooth_coordinator")

  local PROXIES = 5001
  local KITCHEN = 801
  local MAC = "02:00:00:00:00:01"
  local NAME = MAC .. " [020000000001]"

  -- The tracker's dwell time runs on os.time; pinned so a test can step it.
  local now = 1000000
  local realTime = os.time
  os.time = function(date) -- luacheck: ignore
    return date and realTime(date) or now
  end

  local fired = {}
  function C4:FireEventByID(idEvent)
    table.insert(fired, ShimEvents()[idEvent].name)
  end

  H.test("a presence device with no name is tracked again after a restart", function()
    H.boot(nil, function()
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, addressType = 0 } })
    end)
    T.truthy("the coordinator finishes starting", gInitialized)
    T.eq("Driver Status reads Running", Properties["Driver Status"], "Running")
    T.truthy("the away check runs", H.armed("AwayCheck"))
    T.truthy("its presence binding is back", bindings:getDynamicBinding("presence", "device_020000000001"))
    T.eq("its room variable is back under its address", H.variable("Presence " .. NAME .. " Room"), "")
  end)

  H.test("it goes home and into the room it is heard in", function()
    OnBindingChanged(PROXIES, "ESPHOME_BLUETOOTH", true, KITCHEN, 1)
    H.rfp(PROXIES, "PROXY_CONNECTED", { proxyId = tostring(KITCHEN), roomId = "11", roomName = "Kitchen" })
    fired = {}
    for _ = 1, 7 do
      H.rfp(PROXIES, "BLE_ADVERTISEMENT", {
        proxyId = tostring(KITCHEN),
        advertisement = SerializeSafe({ mac = MAC, rssi = -50 }),
      })
      now = now + 1
    end
    T.eq("it is in the Kitchen", H.variable("Presence " .. NAME .. " Room"), "Kitchen")
    T.truthy("its Home event fires", table.concat(fired, "\n"):find(NAME .. " Home", 1, true))
  end)

  H.test("Select Presence Devices takes a change", function()
    Properties["Select Presence Devices"] = "[X] " .. MAC .. " - " .. MAC
    OnPropertyChanged("Select Presence Devices")
    T.eq("it is no longer tracked", H.variable("Presence " .. NAME .. " Room"), nil)
    T.eq("it is no longer selected", persist:get("PresenceDevices"), nil)
  end)
end

--- Tests that the Bluetooth Coordinator does not mark a device Away while the
--- license is lapsed. A lapse disconnects every ESPHome device, so their
--- proxies stop forwarding advertisements while the device may still be in the
--- room; an Away then would run the Away, Left Room and Room Empty Programming.
do
  -- Persist outlives H.boot, so the rooms tests above leave the flag set; these expect an item added before this build.
  require("lib.persist"):delete("ContactsReadOpened")
  local H = require("ble_driver_harness")
  local persist = require("lib.persist")

  H.use("esphome_bluetooth_coordinator")

  local PROXY_BINDING = 5001
  local SCANNER = 101 -- an ESPHome device's driver, bound to the coordinator as a proxy
  local MAC = "AA:BB:CC:DD:EE:01"
  local AWAY_TIMEOUT = 120

  -- The away clock reads os.time, so the test moves it by hand.
  local clock = 1000000
  os.time = function() -- luacheck: ignore
    return clock
  end

  local fired = {}
  function C4:FireEventByID(id)
    fired[#fired + 1] = id
  end

  --- The keys of the presence events fired since the last call.
  local function events()
    local names = {}
    for key, event in pairs(Select(require("lib.events"):getEvents(), "presence") or {}) do
      names[event.eventId] = key
    end
    local out = {}
    for _, id in ipairs(fired) do
      out[#out + 1] = names[id] or tostring(id)
    end
    fired = {}
    return out
  end

  local function advertise()
    H.rfp(PROXY_BINDING, "BLE_ADVERTISEMENT", {
      proxyId = tostring(SCANNER),
      advertisement = SerializeSafe({ mac = MAC, rssi = -60 }),
    })
  end

  local function awayCheck()
    TimerFunctions[Timer.AwayCheck](Timer.AwayCheck, 0)
  end

  --- Run `n` of the license gate's 10 s reads with the cloud client's DC_X at `x`.
  local function licenseChecks(n, x)
    DC_X = x
    local gate = require("lib.drivercentral")
    for _ = 1, n do
      gate:_check()
    end
  end

  --- A coordinator with one scanner in the Kitchen and a BTHome tag it has placed there. Only a device selected
  --- under Select Bluetooth Devices too is placed in a room.
  local function tagInKitchen()
    H.boot({ ["Away Timeout (seconds)"] = tostring(AWAY_TIMEOUT) }, function()
      for _, name in ipairs({ "presence_tracker", "proxy_registry", "device_registry", "router" }) do
        package.loaded["esphome.ble.coordinator." .. name] = nil
      end
      persist:set("SelectedDevices", {
        [MAC] = {
          mac = MAC,
          name = "Test Tag",
          deviceType = "BTHome V2",
          bindingClass = "ESPHOME_BTHOME",
          passive = true,
        },
      })
      persist:set("PresenceDevices", { [MAC] = { mac = MAC, name = "Test Tag", type = "device", txPower = -59 } })
    end)
    OBC[PROXY_BINDING](PROXY_BINDING, "ESPHOME_BLUETOOTH", true, SCANNER, 1)
    H.rfp(PROXY_BINDING, "PROXY_CONNECTED", {
      proxyId = tostring(SCANNER),
      roomId = "20",
      roomName = "Kitchen",
      connectionSlots = "3",
      freeSlots = "3",
      featureFlags = "0",
    })
    advertise()
    clock = clock + 6 -- past the room's dwell time
    advertise()
    events()
    H.clearSent()
  end

  local function opened()
    return H.count("OPENED")
  end

  H.test("a tag no proxy hears for the Away Timeout is Away", function()
    tagInKitchen()
    clock = clock + AWAY_TIMEOUT + 30
    awayCheck()
    T.eq("it fires Away, Left Room and the Kitchen's Empty", events(), {
      "room_20_empty",
      "device_AABBCCDDEE01_away",
      "device_AABBCCDDEE01_left_room",
      "any_device_left_room",
    })
    T.eq("and its contact and the Kitchen's open", opened(), 2)
  end)

  H.test("a lapsed license holds the tag home, and Away runs again once the license is active", function()
    tagInKitchen()
    -- A lapse as the ESPHome drivers act on it: 30 reads in a row at 0, five minutes.
    licenseChecks(30, 0)
    T.eq("Driver Status says why", Properties["Driver Status"], "No active license")
    for _ = 1, 20 do
      clock = clock + 30
      awayCheck()
    end
    T.eq("ten minutes lapsed: no presence event fires", events(), {})
    T.eq("and its contact and the Kitchen's stay closed", opened(), 0)
    T.eq("it is still in the Kitchen", H.variable("Presence Test Tag [AABBCCDDEE01] Room"), "Kitchen")

    licenseChecks(1, 1)
    T.eq("relicensed, Driver Status is back", Properties["Driver Status"], "Running")
    clock = clock + 30
    awayCheck()
    clock = clock + AWAY_TIMEOUT
    awayCheck()
    T.eq("relicensed, the proxies get a whole Away Timeout from the first check to be heard", events(), {})
    clock = clock + 30
    awayCheck()
    T.eq("past it, the tag is Away", events(), {
      "room_20_empty",
      "device_AABBCCDDEE01_away",
      "device_AABBCCDDEE01_left_room",
      "any_device_left_room",
    })
    DC_X = nil
  end)

  H.test("a tag heard again after the lapse stays home", function()
    tagInKitchen()
    licenseChecks(30, 0)
    clock = clock + 600
    awayCheck()
    licenseChecks(1, 1)
    clock = clock + 30
    awayCheck()
    clock = clock + 20
    advertise()
    clock = clock + AWAY_TIMEOUT
    awayCheck()
    T.eq("no presence event fires", events(), {})
    DC_X = nil
  end)

  H.test("a 0 that does not last five minutes, as at a boot or a Cloud driver update, holds nothing", function()
    tagInKitchen()
    licenseChecks(29, 0)
    clock = clock + AWAY_TIMEOUT + 30
    awayCheck()
    T.eq("a tag no proxy hears for the Away Timeout is still Away", events(), {
      "room_20_empty",
      "device_AABBCCDDEE01_away",
      "device_AABBCCDDEE01_left_room",
      "any_device_left_room",
    })
    DC_X = nil
  end)
end

T.finish()
