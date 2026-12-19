--- The thermostat library's contract: what a thermostatV2 driver gives the library and what it gets back.
---
--- A driver states its proxy surface once, in driver.xml's capabilities and what they can't hold
--- (ThermostatProfile), writes an adapter for its transport
--- (ThermostatAdapter), declares the facts of each device it connects to (ThermostatDevice) and hands the
--- thermostat every device state (ThermostatReport). The library owns everything the proxy is told.
---
--- Everything above "The library's own shapes" is the contract. A change of meaning there bumps Types.API,
--- and every thermostat driver's adapter follows it; an added optional fact keeps it.
--- tests/thermostat/test_contract.lua holds a hash of that text, so no edit to it goes unnoticed. The shapes
--- below that line are the library's own.
---
--- How the contract grows: every fact states its default, so no field's absence selects a behavior; a new
--- fact names the parts that read it, and the fuzzer covers it.

local Types = {}

--- The contract's version. A profile names it, and Thermostat.new raises on any other.
--- @type integer
Types.API = 2

-----------------------------------------------------------------------------------------------------
-- Values
-----------------------------------------------------------------------------------------------------

--- Every temperature the library takes or gives is in degrees Celsius, unrounded; every humidity is a
--- percent from 0 to 100. The library converts and rounds only what the proxy is told.

--- The setpoints a device has. "single": one setpoint, whatever the mode. "heat": a heat setpoint only.
--- "cool": a cool setpoint only. "dual": a heat and a cool setpoint, with Auto between them. "none": no
--- temperature setpoint, a humidity-only proxy's model.
--- @alias ThermostatSetpoints "single"|"heat"|"cool"|"dual"|"none"

--- @alias ThermostatSetpointKind "heat"|"cool"|"single"
--- @alias ThermostatHumidityKind "humidify"|"dehumidify"
--- @alias ThermostatHolds "device"|"library"
--- @alias ThermostatSchedule "presets"|"entries"
--- @alias ThermostatReportKind "push"|"final"
--- @alias ThermostatCommandKind "state"|"extra"|"entries"|"remote"
--- @alias ThermostatHumiditySetpoints "humidify"|"dehumidify"|"both"

--- The state aspects a command sets and a report carries.
--- @alias ThermostatAspect "hvacMode"|"fanMode"|"holdMode"|"humidityMode"|"heat"|"cool"|"single"|"humidify"|"dehumidify"

--- @class ThermostatRange
--- @field min number
--- @field max number

-----------------------------------------------------------------------------------------------------
-- The profile: what driver.xml's capabilities can't hold, static
-----------------------------------------------------------------------------------------------------

--- The sensor bindings that mirror the device's own readings, by id. Each is a TEMPERATURE_VALUE or
--- HUMIDITY_VALUE provider the driver's driver.xml declares.
--- @class ThermostatOutputs
--- @field temperature integer|nil
--- @field humidity integer|nil

--- What the driver gives Thermostat.new: what driver.xml's capabilities can't hold. Every other fact of the
--- proxy surface is driver.xml's, and the library reads it from there (ThermostatCaps).
--- @class ThermostatProfile
--- @field api integer Must equal Types.API.
--- @field proxy integer|nil The thermostatV2 proxy binding. Default 5001.
--- @field outputs ThermostatOutputs|nil Default none.
--- @field remoteSensor integer|nil A TEMPERATURE_VALUE consumer binding; driver.xml's has_remote_sensor is True with
---   it. Default none.
--- @field setpoints ThermostatSetpoints[]|nil Further setpoint models a device of this driver may declare, beyond the
---   one driver.xml declares. Default none.
--- @field customFanModes boolean|nil A device may offer fan modes beyond driver.xml's fan_modes, each under its own
---   name.
--- @field customHumidityModes boolean|nil A device may offer humidity modes beyond driver.xml's humidity_modes, each
---   under its own name. Without has_humidity True it does nothing.
--- @field misreportHumidityAsTemperature boolean|nil A humidity-only proxy shows its current humidity on Navigator's
---   temperature dial, held as its temperature in the project's scale. The proxy's temperature variables, events and
---   conditions then carry the humidity, not a temperature: see CONTRIBUTING. Ignored, and logged, on any other proxy.
--- @field holds ThermostatHolds|nil "device": the hold is a device aspect, reported and commanded like a mode.
---   "library": the library raises and releases holds over the proxy's preset schedule, which needs
---   can_preset_schedule. Default "device".
--- @field extras ThermostatExtraSection[]|nil The driver's own Extras sections, shown from start on, connected or
---   not, before any device's; a device may add its own. They need has_extras True. Default none.

--- The device's weekly schedule as driver.xml's schedule_default declares it before a device reports its own.
--- @class ThermostatScheduleDefault
--- @field entries integer Entries per day, 1 or more.
--- @field heat number The default heat setpoint, Celsius.
--- @field cool number The default cool setpoint, Celsius.
--- @field names string[]|nil Each entry's name, in order. Default "Entry 1", "Entry 2"...
--- @field minutes integer[]|nil Each entry's time of day in minutes. Default spread over the day.

-----------------------------------------------------------------------------------------------------
-- The device: the facts of one connection
-----------------------------------------------------------------------------------------------------

--- A humidity the device has.
--- @class ThermostatHumidity
--- @field current boolean|nil It reports the room's humidity. Default false.
--- @field setpoints ThermostatHumiditySetpoints|nil The humidity setpoints it has. Default none.
--- @field step integer|nil Humidity step, a whole percent of 1 or more. Default 1.
--- @field deadband integer|nil Percent between the humidify and dehumidify setpoints, "both" only. Default 10.

--- A remote temperature sensor's handling.
--- @class ThermostatRemote
--- @field timeoutS integer|nil A reading older than this is stale and no longer used. Default 900.
--- @field resendS integer|nil Resend the reading to the device this often while it is used. Default never.

--- How the device's reports behave. Read by the ledger only.
--- @class ThermostatFeedback
--- @field waitMs integer|nil How long a commanded value is shown before a report that disagrees is taken. Default
---   5000.
--- @field retryMs integer|nil Resend a command this often while its value is unconfirmed. Default never.

--- One Extras object, as the proxy shows it.
--- @class ThermostatExtraObject
--- @field type "list"|"button"|"number"|"slider"|"switch"|"checkbox"|"text"
--- @field id string Unique across every section.
--- @field label string
--- @field items string[]|nil "list" only: the choices, each its own value.
--- @field min number|nil "number" and "slider".
--- @field max number|nil "number" and "slider".
--- @field res number|nil "number" and "slider".
--- @field buttontext string|nil "button" only.
--- @field hidden boolean|nil Default false.

--- @class ThermostatExtraSection
--- @field label string
--- @field objects ThermostatExtraObject[]

--- A list a preset carries beside the library's own fields.
--- @class ThermostatPresetField
--- @field id string
--- @field label string
--- @field items string[]

--- The facts of one connection, given to thermostat:declare before its first report and again on any
--- change. A device offers no more than the proxy surface (ThermostatCaps): a fact beyond it is dropped and an
--- error logged.
--- @class ThermostatDevice
--- @field setpoints ThermostatSetpoints|nil One of the surface's. Default the surface's when it names one; else
---   required.
--- @field ranges table<ThermostatSetpointKind, ThermostatRange>|nil The setpoint range of each kind the model has,
---   in Celsius. Default the surface's.
--- @field step number|nil The device's setpoint step, Celsius. Default 0.5.
--- @field reportScale "C"|"F"|nil The proxy is told readings and setpoints in this unit, to two decimals rather
---   than the display's resolution. Default the display scale, rounded to its resolution.
--- @field temperatureStep number|nil The step of its temperature readings, Celsius. Default 0.5.
--- @field deadband number|nil "dual" only: the least gap between the heat and cool setpoints, Celsius. Default
---   none: the device keeps its own.
--- @field hvacModes string[]|nil Its HVAC modes, from the surface's. Default the surface's.
--- @field fanModes string[]|nil From the surface's, or any with customFanModes. Default the surface's; {} for none.
--- @field holdModes string[]|nil From the surface's, "device" holds only. Default the surface's.
--- @field humidityModes string[]|nil From the surface's, or any with customHumidityModes. Default the surface's; {}
---   for none.
--- @field humidity ThermostatHumidity|nil Default none.
--- @field humidityRanges table<ThermostatHumidityKind, ThermostatRange>|nil Percent. Default 0 to 100.
--- @field outdoor boolean|nil It reports an outdoor temperature. Default false.
--- @field presets boolean|nil It takes presets. Default the surface's.
--- @field schedule boolean|nil It runs the surface's schedule. Default the surface's.
--- @field remote ThermostatRemote|nil It takes a remote sensor's reading. Default none.
--- @field presetFields ThermostatPresetField[]|nil Lists presets carry for the driver. Default none.
--- @field extras ThermostatExtraSection[]|nil Its own sections, after the driver's; shown while connected. Default
---   none.
--- @field feedback ThermostatFeedback|nil Default every default.

-----------------------------------------------------------------------------------------------------
-- What comes from the device
-----------------------------------------------------------------------------------------------------

--- The device's state aspects. A nil field is one not carried.
--- @class ThermostatValues
--- @field hvacMode string|nil
--- @field fanMode string|nil
--- @field holdMode string|nil "device" holds only.
--- @field humidityMode string|nil
--- @field heat number|nil
--- @field cool number|nil
--- @field single number|nil
--- @field humidify number|nil
--- @field dehumidify number|nil

--- One device state. A partial report is taken aspect by aspect: one that fails its check is dropped with an
--- error and the rest still apply.
--- @class ThermostatReport : ThermostatValues
--- @field kind ThermostatReportKind "push": unasked, or a re-push that may predate the newest command. "final":
---   the device's settled answer, which ends every window it carries.
--- @field temperature number|nil The room temperature.
--- @field outdoor number|nil
--- @field humidity number|nil The room humidity.
--- @field hvacState string|nil
--- @field fanState string|nil
--- @field humidityState string|nil
--- @field extras table<string, string>|nil Extras object values by id.
--- @field hidden table<string, boolean>|nil Extras objects hidden by id.
--- @field message string|nil The banner; "" clears it. One banner with thermostat:show's: the newest wins.
--- @field fields table<string, string>|nil The values of the device's presetFields by id, matched against presets.
--- @field waits integer|nil The id of a command the device has taken but not yet applied: its windows stay open
---   until a report without it.

--- What the driver shows in its own Extras sections and the banner.
--- @class ThermostatShown
--- @field extras table<string, string>|nil Values by object id, of the profile's sections only.
--- @field hidden table<string, boolean>|nil Objects hidden by id, of the profile's sections only.
--- @field message string|nil The banner; "" clears it.

-----------------------------------------------------------------------------------------------------
-- What goes to the adapter
-----------------------------------------------------------------------------------------------------

--- One entry of a weekly schedule.
--- @class ThermostatEntry
--- @field day integer 0 Sunday to 6 Saturday.
--- @field index integer 0-based within the day.
--- @field minutes integer Time of day.
--- @field enabled boolean
--- @field heat number|nil Celsius.
--- @field cool number|nil Celsius.

--- One command. A "state" command carries the full target state of every aspect the device has, so no
--- adapter keeps a base; `sets` names the aspects it changes.
--- @class ThermostatCommand : ThermostatValues
--- @field id integer Increasing per thermostat.
--- @field kind ThermostatCommandKind
--- @field sets table<ThermostatAspect, boolean> "state" only.
--- @field preset string|nil "state" only: the preset that made it.
--- @field fields table<string, string>|nil "state" only, with preset: the preset's presetFields values by id.
--- @field extra ThermostatExtraCommand|nil "extra" only.
--- @field entries ThermostatEntry[]|nil "entries" only: the entries that changed.
--- @field remote ThermostatRemoteCommand|nil "remote" only.

--- @class ThermostatExtraCommand
--- @field id string The object's id.
--- @field value string
--- @field params table<string, string> Everything else the proxy sent.

--- @class ThermostatRemoteCommand
--- @field inUse boolean Use the reading: false hands the device back its own sensor.
--- @field celsius number|nil The reading while in use.

-----------------------------------------------------------------------------------------------------
-- The adapter
-----------------------------------------------------------------------------------------------------

--- The driver's adapter: a plain class with both methods. Thermostat.new raises if one is missing.
---
--- An adapter holds transport state only: queues, the request in flight, the wire form it last sent and
--- memos it persists under keys of its own. It keeps no mode, setpoint or hold the library keeps.
--- @class ThermostatAdapter
--- @field send fun(self: ThermostatAdapter, cmd: ThermostatCommand) Put one command on the wire. It must not raise:
---   one it cannot deliver is logged and dropped, or refused with thermostat:refused(cmd.id), here or later.
---   Called only while online, except an "extra" command on an object of the profile's own sections.
--- @field refresh fun(self: ThermostatAdapter) Ask for the whole state, which comes back through
---   thermostat:report. Called once by start, by reset and by bound.

-----------------------------------------------------------------------------------------------------
-- The driver's calls
-----------------------------------------------------------------------------------------------------
--
-- Thermostat.new(adapter, profile): Thermostat
--   Once, at the driver chunk's top level. Raises on a profile.api other than Types.API, a profile field
--   driver.xml holds, a profile that fails its checks, or an adapter without send and refresh. driver.xml
--   declares every thermostat capability itself. The library reads them from its proxy with
--   C4:GetCapabilityById, or C4:GetCapability on a Director without it, the first time it needs them, from
--   OnDriverLateInit on, and holds them to its checks: an error is logged, and capabilities that leave no thermostat
--   to run leave it taking nothing.
--
-- values:restoreValues()
--   From OnDriverInit: the library writes the Connected variable, and only one restored there keeps its id
--   and the programming on it across a Director restart.
--
-- thermostat:start()
--   From OnDriverLateInit. Tells the proxy the display scale and that the thermostat is not connected, and
--   asks refresh() once. Reports given before it are taken then, in order.
--
-- thermostat:declare(device)
--   Each connection, before its first report, and on any change. The same facts do nothing.
--
-- thermostat:report(report)
--   Every device state. The first report after declare makes the thermostat connected: the proxy is told
--   everything, then CONNECTION. A report made inside send or refresh waits until the library is free.
--
-- thermostat:entries(entries)
--   The device's weekly schedule, whole or the entries that changed. Schedule "entries" only.
--
-- thermostat:refused(id)
--   The device refused command id: its values are no longer shown, and the proxy is told the device's.
--
-- thermostat:show(shown)
--   Any time, connected or not, before start too: the values of the profile's own Extras objects and the
--   banner. Told even while not connected; it never makes the thermostat connected, and lost, reset and bound
--   keep it.
--
-- thermostat:lost()
--   The connection is gone. The proxy is told so and keeps the values it shows; commands are refused until
--   the next report. Idempotent.
--
-- thermostat:reset()
--   Reset Driver. Ends the windows, tells the proxy the thermostat is not connected until the next report,
--   and asks refresh() once. Presets, the schedule and the display scale stay.
--
-- thermostat:bound()
--   At a bind, in a driver whose device is on a connection: another one may follow, so the readings, modes and
--   setpoints reported are forgotten. The rest is as reset, and show's values stay.
--
-----------------------------------------------------------------------------------------------------
-- What the library owns, and a driver never does
-----------------------------------------------------------------------------------------------------
--
-- Bindings. The library sets RFP[profile.proxy], RFP for each output and RFP[profile.remoteSensor], with
-- the native signature. A driver sets none of them, and no command-keyed RFP for a command the library
-- handles (Handlers.COMMANDS).
--
-- Notifies. Every notify to the proxy and to the outputs: CONNECTION, DYNAMIC_CAPABILITIES_CHANGED,
-- ALLOWED_*_MODES_CHANGED, SCALE_CHANGED, every value and state, PRESET_*, SCHEDULE_ENTRY_CHANGED,
-- EXTRAS_SETUP_CHANGED, EXTRAS_STATE_CHANGED, MESSAGE_CHANGED, REMOTE_SENSOR_CHANGED and FORCE_INFO.
--
-- State. The thermostat's modes, setpoints, holds, presets, schedule, display scale and what the proxy was
-- told, and its Connected variable. No driver or adapter keeps a copy of any of them.
--
-- Persist keys. An adapter's own keys never take one of these names:
--   thermostat_scale, Presets, Schedule, ScheduledPreset, Hold, RemoteReading, RemoteSensorInUse

-----------------------------------------------------------------------------------------------------
-- The library's own shapes
-----------------------------------------------------------------------------------------------------

--- One static capability, as driver.xml must declare it.
--- @class ThermostatCapRow
--- @field key string
--- @field value string

--- The whole proxy surface: the driver's profile and what driver.xml's capabilities hold, checked, with its
--- defaults filled. Every boolean defaults to false.
--- @class ThermostatCaps : ThermostatProfile
--- @field setpoints ThermostatSetpoints[] can_heat, can_cool and has_single_setpoint's model first, then the
---   profile's.
--- @field ranges table<ThermostatSetpointKind, ThermostatRange> setpoint_{heat,cool,single}_{min,max}_c.
--- @field hvacModes string[] hvac_modes.
--- @field hvacStates string[] hvac_states.
--- @field fanModes string[]|nil fan_modes.
--- @field fanStates string[]|nil fan_states.
--- @field holdModes string[]|nil hold_modes, under holds "device". "Off" is always first.
--- @field humidityModes string[]|nil humidity_modes.
--- @field humidityStates string[]|nil humidity_states.
--- @field humidity boolean has_humidity.
--- @field humidityOnly boolean has_temperature False with has_humidity True: model "none", and no temperature,
---   scale, HVAC mode or hold.
--- @field outdoor boolean has_outdoor_temperature.
--- @field presets boolean can_preset.
--- @field schedule ThermostatSchedule|nil "presets" with can_preset_schedule, "entries" with scheduling.
--- @field scheduleDefault ThermostatScheduleDefault|nil schedule_default, "entries" only.
--- @field extras boolean|ThermostatExtraSection[] has_extras, or the profile's sections with it.

--- @alias ThermostatDynamicCaps table<string, boolean|number>

--- The resolutions the proxy is told for one step, per scale.
--- @class ThermostatResolution
--- @field c number
--- @field f number

--- A range as the proxy is told it, per scale.
--- @class ThermostatBounds
--- @field minC number
--- @field maxC number
--- @field minF number
--- @field maxF number

return Types
