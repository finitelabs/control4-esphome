--- The rig interface: what a repo's test/thermostat_rigs.lua gives the thermostat conformance run. A rig loads
--- its driver as it ships and fakes only its transport, and the cases drive and read the device it returns.
--- A change to the fields below raises Rig.VERSION, and every repo's rigs follow it.

local Rig = {}

--- The version of the rig interface. A rig file names it.
--- @type integer
Rig.VERSION = 1

--- The device's state, as a case reads and sets it: the state aspects (temperatures in Celsius) and the room
--- temperature.
--- @class ThermostatRigState : ThermostatValues
--- @field temperature number|nil

--- The device a rig fakes, as the cases drive and read it.
--- @class ThermostatRigDevice
--- @field state fun(): ThermostatRigState Where the device is now.
--- @field set fun(state: ThermostatRigState) Another hand's change, which the device reports.
--- @field drop fun() The connection is lost, and the driver calls thermostat:lost().
--- @field back fun() The connection is back.

--- What one case holds.
--- @class ThermostatRigHarness
--- @field clock table F.virtualClock's clock.
--- @field proxy ThermostatFakeProxy
--- @field thermostat Thermostat|nil The thermostat the driver's chunk made.
--- @field device ThermostatRigDevice
--- @field errors string[] What the library and the driver logged as errors.
--- @field done fun() Puts back what the case installed.

--- A rig for one thermostatV2 driver.
--- @class ThermostatRig
--- @field name string|nil What its checks are named by. Default the folder and the rig's index.
--- @field folder string The driver folder, which the runner sets.
--- @field load fun(h: ThermostatRigHarness, state: ThermostatRigState|nil): ThermostatRigDevice Load the driver on
---   h.clock behind h.proxy with the device in `state` (nil: the rig's own start), run OnDriverInit and
---   OnDriverLateInit, and return the device.
--- @field settleMs integer|nil How long the device takes to answer a command and the driver to report it, less
---   5 s. Default 12000.

--- What test/thermostat_rigs.lua returns.
--- @class ThermostatRigFile
--- @field version integer Rig.VERSION, as the file was written for.
--- @field rigs table<string, ThermostatRig[]> The rigs for each thermostatV2 driver folder.

return Rig
