<!-- Copyright 2026 Finite Labs, LLC. Licensed under the GNU AGPL-3.0. -->

<style>
@media print {
   .noprint {
      visibility: hidden;
      display: none;
   }
   * {
        -webkit-print-color-adjust: exact;
        print-color-adjust: exact;
    }
}
</style>

<img alt="ESPHome Climate" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or ESPHome.

This driver provides specialized support for ESPHome devices with climate and
water heater entities, allowing them to be controlled through the Control4
thermostat proxy.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Features](#features)
- [Compatibility](#compatibility)
- [Installer Setup](#installer-setup)
  - [Adding the Driver](#adding-the-driver)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
  - [Connections](#connections)
- [Setpoints](#setpoints)
- [Presets and Scheduling](#presets-and-scheduling)
  - [Scheduling](#scheduling)
  - [Holds](#holds)
- [Vane Control](#vane-control)
- [Remote Temperature Sensor](#remote-temperature-sensor)
  - [ESPHome Configuration](#esphome-configuration)
- [Water Heater Support](#water-heater-support)

<!-- #ifdef DRIVERCENTRAL -->

- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+
- ESPHome driver configured and connected to an ESPHome device with a climate or
  water heater entity

# <span style="color:#17BCF2">Features</span>

- Control4 ThermostatV2 proxy integration for native thermostat control
- HVAC mode control (Off, Heat, Cool, Auto, Fan Only, Dry)
- Setpoint model matched to the device: one setpoint for devices that hold a
  single target, separate heat and cool setpoints for devices that hold two
- Presets storing setpoint, HVAC mode, fan mode and vane position
- Preset scheduling by weekday and time, with holds
- Vane control through the thermostat Extras section
- Fan mode control (standard and custom ESPHome fan modes)
- Humidity monitoring and setpoint control
- Water heater entity support with operating mode selection via extras
- Remote temperature sensor support via ESPHome user-defined services
- Dynamic capability reporting based on ESPHome device features
- Temperature values communicated in Celsius, displayed in the project's
  temperature scale, with a per-thermostat Celsius/Fahrenheit override available
  in Composer
- Connection status reported to the thermostat proxy, so Navigator shows the
  thermostat as unavailable while the ESPHome device is offline

# <span style="color:#17BCF2">Compatibility</span>

This driver works with any ESPHome device that exposes a `climate` or
`water_heater` entity. Tested configurations include:

- **ESPHome `thermostat` platform** - Full-featured climate control with
  heat/cool/auto modes, dual setpoints, fan modes, and humidity
- **ESPHome `bang_bang` platform** - Simple on/off climate control
- **ESPHome `water_heater` platform** - Water heater control with operating
  modes (Eco Mode, Electric, Performance, Heat Pump, High Demand, Gas)
- **ESPHome `mitsubishi_cn105` platform** - Mitsubishi mini-splits over the
  CN105 connector, with a single target temperature, vane control, and the
  Middle and Quiet fan speeds

Compatible third-party ESPHome components:

- **[esphome-mitsubishiheatpump](https://github.com/geoffdavis/esphome-mitsubishiheatpump)**
  \- Mitsubishi mini-split heat pumps via CN105 connector
- **[MitsubishiCN105ESPHome](https://github.com/echavet/MitsubishiCN105ESPHome)**
  \- Alternative Mitsubishi CN105 component
- **[esphome-econet](https://github.com/esphome-econet/esphome-econet)** -
  Rheem/Ruud EcoNet water heaters and HVAC systems

# <span style="color:#17BCF2">Installer Setup</span>

Refer to the main ESPHome driver documentation for initial setup. Once the main
driver is connected to your ESPHome device, it adds and binds one of these
drivers for each climate and water heater entity, so you usually don't add this
driver yourself. A thermostat shows in every room's Navigators, and is the
thermostat of every room that has none, until you run its
[Show Only in This Room](#show-only-in-this-room) action.

## Adding the Driver

To add one by hand instead:

1. In Composer Pro, add the ESPHome Climate driver to your project.
1. Bind the `ESPHome Climate` connection to the climate or water heater entity
   exposed by the main ESPHome driver.
1. The driver will automatically synchronize its state and capabilities once
   bound.

## Driver Properties

<!-- #ifdef DRIVERCENTRAL -->

### Cloud Settings

#### Cloud Status (read-only)

Displays the DriverCentral cloud license status.

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates via DriverCentral. Changing it on
any ESPHome driver or sub-driver changes it on all of them.

<!-- #endif -->

### Driver Settings

#### Driver Status (read-only)

Displays the current status of the driver.

#### Driver Version (read-only)

Displays the current version of the driver.

<!-- #ifdef DRIVERCENTRAL -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

Sets the logging level. Default is `3 - Info`. While a Support Code has
Composer's Lua tab open, it also offers `5 - Trace` and `6 - Ultra`.

<!-- #else -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

<!-- #endif -->

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`. It goes back to `Off` after 3 hours.

#### Remote Temperature Service

> Only visible when the ESPHome device exposes user-defined services. Used for
> the [Remote Temperature Sensor](#remote-temperature-sensor) feature.

The ESPHome user-defined service that accepts a remote temperature reading. This
service must accept a `float` parameter named `temperature` (in Celsius).
Selecting a service creates a **Remote Temperature Sensor** binding on the
driver for connecting an external Control4 temperature sensor.

Set to `(Select)` to disable the remote sensor feature and remove the binding.

#### Internal Temperature Service

> Only visible when the ESPHome device exposes user-defined services. Used for
> the [Remote Temperature Sensor](#remote-temperature-sensor) feature.

The ESPHome user-defined service to call when reverting to the device's internal
temperature sensor. This service should take no parameters. Called when the
remote sensor is disabled via the thermostat UI.

Leave as `None` if your ESPHome device automatically reverts to its internal
sensor when remote temperature updates stop (most devices have a configurable
timeout for this).

#### Remote Temperature Timeout \[ Disabled | 5 Minutes | 10 Minutes | **_30 Minutes_** | 1 Hour | 1.5 Hours | 2 Hours \]

> Only visible once a **Remote Temperature Service** is selected.

How long the bound sensor can go without a new reading before the driver stops
sending it and the device goes back to its own sensor. An ESPHome sensor sends
its reading again each time the device reports, at most every two minutes, even
when the temperature holds steady, so pick a time longer than how often the
device reports. Many other sensors report only when the temperature changes, so
pick a longer time for one that can sit still, or **Disabled** to never time
out. With **Disabled**, a sensor that goes silent keeps its last reading in use
until you unbind it or turn off **Use Remote Temperature Sensor**. Default is
`30 Minutes`.

<!-- #ifdef DRIVERCENTRAL -->

#### Support Code

Leave it blank unless Finite Labs support gives you a code: for an hour, it
opens Composer's Lua tab to this driver and adds `5 - Trace` and `6 - Ultra` to
Log Level.

#### Cloud Monitoring \[ Disabled | **_Enabled_** \]

When Enabled, the driver sends Finite Labs a short report once an hour, and a
report of each error it hits, at most 10 a minute, so problems in the driver can
be found and fixed. Set it to Disabled to send nothing.

A report holds the controller's MAC address and OS version, the driver's name,
version, device ID and DriverCentral license status, how much memory the driver
uses, and the sizes of its largest internal tables. An error report also holds
the error message and where in the driver it happened. Before a message is sent,
anything in it that looks like a password, token, key, network address or email
address is removed.

The Diagnostics Snapshot action prints a report in the Lua output, and sends it
only while Cloud Monitoring is Enabled.

<!-- #endif -->

## Driver Actions

### Show Only in This Room

Shows this thermostat in the Navigators of the room it is in, and hides it in
every other room. It also makes it the thermostat of that room alone, and of
that room only when the room has none. Run it once the ESPHome driver has added
it, and again after moving it to another room. The Lua output says what it did.

## Programming Variables

| Variable  | Type | Description                                            |
| --------- | ---- | ------------------------------------------------------ |
| Connected | BOOL | True while the driver is talking to the ESPHome device |

Use `Connected` in Programming to react to the device going offline, for example
to drive a custom Navigator element or send a notification. The driver also
reports its connection state to the Thermostat proxy, so Navigator marks the
device unavailable on its own.

## Connections

### Thermostat (provider)

The Control4 ThermostatV2 proxy connection. Automatically managed by the driver.

### ESPHome Climate (consumer)

Bind this to the climate or water heater entity exposed by the main ESPHome
driver.

### Remote Temperature Sensor (consumer, dynamic)

A `TEMPERATURE_VALUE` input connection that appears when you select a **Remote
Temperature Service** in the driver properties. Bind any Control4 temperature
sensor to this connection to feed external temperature readings to the ESPHome
device. Bind another device's sensor here. Composer also lists this thermostat's
own **Temperature** outputs, but those carry the device's own reading.

### Temperature (provider)

Outputs the climate device's current temperature reading to other Control4
drivers via a `TEMPERATURE_VALUE` connection. Sends both Celsius and Fahrenheit
values. It stays the device's own reading while a remote sensor is in use.

### Humidity (provider)

Outputs the climate device's current humidity reading to other Control4 drivers
via a `HUMIDITY_VALUE` connection.

# <span style="color:#17BCF2">Setpoints</span>

The number of setpoints the thermostat shows is taken from the climate entity
itself, not from the modes the device offers.

- **Single setpoint**: the device holds one target temperature and decides
  internally whether to heat or cool toward it. Most mini-splits, heat pumps and
  infrared controlled units work this way. The thermostat shows one setpoint in
  every mode, including Auto.
- **Heat and cool setpoints**: the device holds two independent targets. The
  ESPHome `thermostat` platform is the usual example. The thermostat shows a
  heat setpoint and a cool setpoint, with a deadband enforced between them.

A device that lists both Heat and Cool among its modes does not necessarily hold
two setpoints, so the mode list is not used to decide this.

> **Note:** On a single setpoint device, presets saved by an earlier version of
> this driver stored a separate heat and cool value. Those presets still work:
> the driver uses whichever of the two suits the mode. The preset editor now
> shows a single setpoint field, so re-saving one of these presets keeps just
> that value.

# <span style="color:#17BCF2">Presets and Scheduling</span>

A preset stores a complete comfort setting and applies it in one step. Presets
are created and edited from the thermostat in the Control4 app or Navigator.

Each preset can carry:

- **Setpoint**: one target temperature, or a heat and cool pair, matching what
  the device holds (see [Setpoints](#setpoints))
- **HVAC mode**: Off, Heat, Cool, Auto, Fan Only or Dry, limited to the modes
  the device reports
- **Fan mode**: any speed the device reports, including device specific speeds
  such as Middle and Quiet
- **Vane position**: the swing setting, on devices that report one

A preset applies only the fields it defines. Leaving a field unset leaves that
aspect of the device untouched.

## Scheduling

Presets can be scheduled by weekday and time. Control4 keeps the schedule and
announces each scheduled event to the driver, which applies the event's preset.
A schedule change that alters which preset is in force applies that preset
straight away and ends any hold; a change that leaves it unchanged applies
nothing. Every scheduled event runs, including one that re-selects the preset
already in force.

## Holds

Changing the thermostat by hand while a scheduled preset is in force raises a
hold. The thermostat shows **Until Next**, and the change stays in place until
the next scheduled event, which releases the hold and applies its preset. An
event that re-selects the preset already in force releases it too.

Choosing a preset by hand does the same thing. The preset is applied and held
until the next scheduled event, and the schedule is not disturbed: clearing the
preset before that event returns the thermostat to the preset the schedule has
in force.

Returning the thermostat to the values of the preset in force clears a hold
raised by changing values by hand, without waiting for the next event. A hold
raised by choosing a preset by hand is not cleared this way; it lasts until the
next scheduled event.

Deleting every scheduled event also clears a hold the driver raised, including
one set by hand, since there is no longer a next event to hold until. A
Permanent hold is deliberate and still survives.

The hold options themselves appear only once a schedule exists. With no
scheduled events there is no next event for a hold to run until, so the
thermostat offers none.

# <span style="color:#17BCF2">Vane Control</span>

Climate devices that report swing modes expose a vane selector in the
thermostat's **Extras** section in the Control4 UI. The positions offered come
from the device, and are typically Off, Vertical, Horizontal and Both.

The vane position can also be stored in a preset, so a scheduled preset can set
the vane along with the setpoint, mode and fan speed.

Devices that report fewer than two vane positions show no vane selector. A
single position is not a choice, so nothing is offered.

# <span style="color:#17BCF2">Remote Temperature Sensor</span>

The remote temperature sensor feature allows a Control4 temperature sensor
(e.g., a room sensor, an outdoor weather station) to override the climate
device's built-in temperature reading. This is useful for devices like
Mitsubishi mini-splits where the built-in sensor is located near the unit rather
than in the living space.

This feature relies on **user-defined services** in the ESPHome device's YAML
configuration. The driver discovers these services automatically and exposes
them as configurable properties.

## ESPHome Configuration

Your ESPHome device YAML must define at least one API service for receiving
remote temperature readings. An optional second service can be defined for
reverting to the internal sensor.

**Example for Mitsubishi mini-split
([MitsubishiCN105ESPHome](https://github.com/echavet/MitsubishiCN105ESPHome)):**

```yaml
api:
  services:
    - service: set_remote_temperature
      variables:
        temperature: float
      then:
        - lambda: |-
            id(my_climate).set_remote_temperature(temperature);

    - service: use_internal_temperature
      then:
        - lambda: |-
            id(my_climate).set_remote_temperature(0);
```

**Example for ESPHome `thermostat` platform:**

```yaml
api:
  services:
    - service: set_remote_temperature
      variables:
        temperature: float
      then:
        - lambda: |-
            id(room_temp_override).publish_state(temperature);

    - service: use_internal_temperature
      then:
        - lambda: |-
            id(room_temp_override).publish_state(NAN);
```

Service requirements:

- **Remote temperature service** (required): Must accept a `float` parameter
  named `temperature` (in Celsius). The driver calls this when the bound
  Control4 sensor's reading moves by 0.25 °C or more, or by less once the
  reading in use is five minutes old. It calls it again every minute while the
  sensor is in use, since most devices drop a remote reading that is not
  refreshed. If the sensor sends no new reading within the **Remote Temperature
  Timeout**, the driver stops, calls the **Internal Temperature Service** (if
  configured) and shows the device's own reading until the sensor reports again.
- **Internal temperature service** (optional): Takes no parameters. The driver
  calls this when the remote sensor is disabled. If your device automatically
  reverts when remote updates stop, you can leave the **Internal Temperature
  Service** property set to `None`.

> **Note:** The service names are not fixed. You can name them anything. The
> driver discovers all user-defined services during connection and populates the
> property dropdowns so you can select the correct ones.

Once the **Remote Temperature Service** is selected and a Control4 temperature
sensor is bound to the **Remote Temperature Sensor** connection, turn on **Use
Remote Temperature Sensor** on the thermostat's **Settings** tab in Composer to
begin forwarding readings. While it is on, the thermostat shows the bound
sensor's reading. Turning it off calls the **Internal Temperature Service** (if
configured) so the device reverts to its built-in sensor, and the thermostat
shows the device's own reading again. On a thermostat with no **Remote
Temperature Service** selected, the setting turns itself back off.

# <span style="color:#17BCF2">Water Heater Support</span>

ESPHome water heater entities are supported as single-setpoint thermostat
devices. The driver automatically detects water heater entities and configures
the thermostat proxy accordingly:

- **HVAC modes**: Off and Heat
- **Single setpoint**: One target temperature (no separate heat/cool setpoints)
- **Operating modes**: Water heater modes (Eco Mode, Electric, Performance, Heat
  Pump, High Demand, Gas) are exposed via the thermostat's **Extras** section in
  the Control4 UI
- **Temperature ranges and resolution**: Set dynamically from the ESPHome
  device's configuration

When switching the thermostat from Off to Heat, the driver restores the last
selected water heater operating mode.

<!-- #ifdef DRIVERCENTRAL -->

# <span style="color:#17BCF2">Developer Information</span>

<p align="center">
<img alt="Finite Labs" src="./images/finite-labs-logo.png" width="400"/>
</p>

Copyright © 2026 Finite Labs LLC

All information contained herein is, and remains the property of Finite Labs LLC
and its suppliers, if any. The intellectual and technical concepts contained
herein are proprietary to Finite Labs LLC and its suppliers and may be covered
by U.S. and Foreign Patents, patents in process, and are protected by trade
secret or copyright law. Dissemination of this information or reproduction of
this material is strictly forbidden unless prior written permission is obtained
from Finite Labs LLC. For the latest information, please visit
https://drivercentral.io/platforms/control4-drivers/utility/esphome

<!-- #endif -->

# <span style="color:#17BCF2">Support</span>

<!-- #ifdef DRIVERCENTRAL -->

If you have any questions or issues integrating this driver with Control4 or
ESPHome, you can contact us at [%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__) or
call/text us at [%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__).

<!-- #else -->

If you have any questions or issues integrating this driver with Control4, you
can file an issue on GitHub:

https://github.com/finitelabs/control4-esphome/issues/new

<a href="https://www.buymeacoffee.com/derek.miller" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>

<!-- #endif -->

<!-- #embed-changelog -->
