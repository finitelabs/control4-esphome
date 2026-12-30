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

<img alt="ESPHome" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or ESPHome.

Integrate [ESPHome-based devices](https://devices.esphome.io) into Control4.
ESPHome is an open-source system that transforms common microcontrollers, like
ESP8266 and ESP32, into smart home devices through simple YAML configuration.
ESPHome devices can be set up, monitored, and controlled using a web browser,
Home Assistant, or other compatible platforms. This driver monitors and controls
ESPHome devices directly from your Control4 system.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Features](#features)
- [Compatibility](#compatibility)
  - [Verified Devices](#verified-devices)
  - [Supported Bluetooth Devices](#supported-bluetooth-devices)
  - [Supported ESPHome Entities](#supported-esphome-entities)
- [Installer Setup](#installer-setup)
  <!-- #ifdef DRIVERCENTRAL -->
  - [DriverCentral Cloud Setup](#drivercentral-cloud-setup)
  <!-- #endif -->
  - [Driver Installation](#driver-installation)
  - [Driver Setup](#driver-setup)
    - [Driver Properties](#driver-properties)
      - [Cloud Settings](#cloud-settings)
      - [Driver Settings](#driver-settings)
      - [Device Settings](#device-settings)
      - [Bluetooth Proxy Settings](#bluetooth-proxy-settings)
      - [Device Info](#device-info)
    - [Driver Actions](#driver-actions)
  - [Connections](#connections)
  - [Programming Reference](#programming-reference)
- [Configuration Guides](#configuration-guides)
  - [Garage Door Configuration Guide](#garage-door-configuration-guide)
  - [Somfy RTS Configuration Guide](#somfy-rts-configuration-guide)
  - [Bluetooth Proxy Configuration Guide](#bluetooth-proxy-configuration-guide)
  <!-- #ifdef DRIVERCENTRAL -->
- [Developer Information](#developer-information)
  <!-- #endif -->
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+

# <span style="color:#17BCF2">Features</span>

- Local network communication requiring no cloud services
- Real-time updates from all [supported entities](#supported-esphome-entities)
  exposed by the device
- Supports encrypted connections using the device encryption key
- Variable Programming Support
- Companion drivers for lights, locks, climate, fans, shades and selected
  Bluetooth devices, added and connected by the driver itself
- ESPHome touch panels as room remotes with the ESPHome Navigator driver

# <span style="color:#17BCF2">Compatibility</span>

## Verified Devices

This driver will generically work with any ESPHome device, but we have tested
extensively with the following devices:

- [ratgdo](https://ratcloud.llc)
- konnected Smart Garage Door Opener -
  [blaQ](https://konnected.io/products/smart-garage-door-opener-blaq-myq-alternative)
  / [White](https://konnected.io/products/smart-garage-door-opener)

Both are relay-based garage door controllers - see the
[Garage Door Configuration Guide](#garage-door-configuration-guide).

If you try this driver on a product listed above, and it works, let us know!

## Supported Bluetooth Devices

When used as a Bluetooth proxy, this driver supports the following BLE device
types through sub-drivers:

| Protocol    | Sub-Driver          | Example Devices                                      |
| ----------- | ------------------- | ---------------------------------------------------- |
| SwitchBot   | ESPHome SwitchBot   | Bot, Plug Mini, Relay Switch, Meter, Motion, Contact |
| BTHome      | ESPHome BTHome      | Shelly BLU Button/Door/Motion/H&T, DIY sensors       |
| Govee       | ESPHome Govee       | Temperature/humidity monitors, meat thermometers     |
| Yale/August | ESPHome Yale        | Yale and August smart locks                          |
| SereneScent | ESPHome SereneScent | Homedics SereneScent Diffuser                        |

See the individual sub-driver documentation for device-specific details.

## Supported ESPHome Entities

<div style="font-size: small">

| Entity Type         | Supported                          |
| ------------------- | ---------------------------------- |
| Alarm Control Panel | ❌                                 |
| API Noise           | ✅                                 |
| Binary Sensor       | ✅                                 |
| Bluetooth Proxy     | ✅                                 |
| Button              | ✅                                 |
| Camera              | ❌                                 |
| Climate             | ✅                                 |
| Cover               | ✅                                 |
| Date                | ✅                                 |
| Datetime            | ✅                                 |
| Event               | ✅                                 |
| Fan                 | ✅                                 |
| Light               | ✅                                 |
| Lock                | ✅                                 |
| Media Player        | ❌                                 |
| Number              | ✅                                 |
| Select              | ✅                                 |
| Sensor              | ✅                                 |
| Siren               | ❌                                 |
| Switch              | ✅                                 |
| Text                | ✅                                 |
| Text Sensor         | ✅                                 |
| Time                | ✅                                 |
| Update              | ✅                                 |
| Valve               | ❌                                 |
| Voice Assistant     | ❌ ([note](#voice-assistant-note)) |
| Water Heater        | ✅                                 |

</div>

<a id="voice-assistant-note"></a>

> **Note:** Voice Assistant requires a speech-to-text and intent processing
> pipeline (e.g. Home Assistant Assist). Control4 does not natively provide
> voice intent handling, so this entity type is not supported.

# <span style="color:#17BCF2">Installer Setup</span>

> ⚠️ Only a **_single_** driver instance is required per ESPHome device.
> Multiple instance of this driver connected to the same device will have
> unexpected behavior. However, you can have multiple instances of this driver
> connected to **_different_** ESPHome devices.

<!-- #ifdef DRIVERCENTRAL -->

## DriverCentral Cloud Setup

> If you already have the
> [DriverCentral Cloud driver](https://drivercentral.io/platforms/control4-drivers/utility/drivercentral-cloud-driver/)
> installed in your project you can continue to
> [Driver Installation](#driver-installation).

This driver relies on the DriverCentral Cloud driver to manage licensing and
automatic updates. If you are new to using DriverCentral you can refer to their
[Cloud Driver](https://help.drivercentral.io/407519-Cloud-Driver) documentation
for setting it up.

<!-- #endif -->

## Driver Installation

<!-- #ifdef DRIVERCENTRAL -->

1. Download the latest `control4-esphome.zip` from
   [DriverCentral](https://drivercentral.io/platforms/control4-drivers/utility/esphome).

1. Extract and
   [install](https://www.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/adding_drivers_manually.htm)
   all `.c4z` files.

1. Use the "Search" tab to find the "ESPHome" driver and add it to your project.

   > ⚠️ A **_single_** driver instance is required per ESPHome device.

1. Select the newly added driver in the "System Design" tab. You will notice
   that the `Cloud Status` reflects the license state. If you have purchased a
   license it will show `License Activated`, otherwise `Trial Running` and
   remaining trial duration.

1. You can refresh license status by selecting the "DriverCentral Cloud" driver
   in the "System Design" tab and perform the "Check Drivers" action.
   <br><img alt="Check Drivers" src="./images/check-drivers.png" width="300"/>

1. Configure the [Device Settings](#device-settings) with the connection
   information.

1. After a few moments the [`Driver Status`](#driver-status-read-only) will
   display `Connected`. If the driver fails to connect, set the
   [`Log Mode`](#log-mode--off--print--log--print-and-log-) property to `Print`
   and run the [`Reconnect`](#reconnect) action. Then check the lua output
   window for more information.

1. Once connected, the driver will automatically create variables and connection
   bindings for each supported entity type.

1. The first time the device lists its entities, the driver adds a companion
   driver for each light, lock, climate, water heater, fan and shade, and each
   device selected in [`Select Bluetooth Devices`](#select-bluetooth-devices),
   and connects it. Each is named after its entity or device. A climate's driver
   goes in the room its name names, as "Living Room" for "Living Room Heat", and
   every other goes in this driver's room.
   [`Driver Status`](#driver-status-read-only) shows the progress, and names any
   driver file that isn't on the controller yet. No driver is added for an
   entity ESPHome marks as configuration, diagnostic or disabled by default, a
   cover whose Open, Close or Stop relay is connected, or a fan with more than 6
   speeds. The driver does this once for each entity: a companion driver you
   delete isn't added back unless you run [`Auto Setup`](#auto-setup), and an
   entity added to the device later gets one the next time it connects. A driver
   updated from an earlier version adds none for the entities and devices it
   already had.

1. To add one by hand instead, use the "Search" tab to find the "ESPHome
   Climate", "ESPHome Light", "ESPHome Fan", "ESPHome Lock" or "ESPHome Blind"
   driver. For fans, choose the speed variant that matches your fan (e.g.,
   "ESPHome Fan (3 Speed)"). Water heater entities use the "ESPHome Climate"
   driver, and covers other than garage doors, gates and doors can use the
   "ESPHome Blind" driver. In the "Connections" tab, select the "ESPHome" driver
   and bind the entity to the new driver.

1. The driver can't tell what a switch entity turns on and off, so it adds no
   light for one. To use a switch, plug or relay as a light in Control4, add an
   "ESPHome Light" driver by hand and bind it to the switch's
   [`{name} Light`](#switch-light-note) connection.

1. To make an ESPHome touch panel a room's remote, add this driver to that room.
   It adds the "ESPHome Navigator" driver to the same room and connects it. If
   you add that driver by hand, bind its `ESPHome Device` connection to this
   driver's [`Companion Drivers`](#companion-drivers-provider) connection. The
   ESPHome Navigator's documentation covers the panel's firmware.

<!-- #else -->

1. Download the latest `control4-esphome.zip` from
   [Github](https://github.com/finitelabs/control4-esphome/releases/latest).

1. Extract and
   [install](https://www.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/adding_drivers_manually.htm)
   all `.c4z` files.

1. Use the "Search" tab to find the "ESPHome" driver and add it to your project.

   > ⚠️ A **_single_** driver instance is required per ESPHome device.

1. Configure the [Device Settings](#device-settings) with the connection
   information.

1. After a few moments the [`Driver Status`](#driver-status-read-only) will
   display `Connected`. If the driver fails to connect, set the
   [`Log Mode`](#log-mode--off--print--log--print-and-log-) property to `Print`
   and run the [`Reconnect`](#reconnect) action. Then check the lua output
   window for more information.

1. Once connected, the driver will automatically create variables and connection
   bindings for each supported entity type.

1. The first time the device lists its entities, the driver adds a companion
   driver for each light, lock, climate, water heater, fan and shade, and each
   device selected in [`Select Bluetooth Devices`](#select-bluetooth-devices),
   and connects it. Each is named after its entity or device. A climate's driver
   goes in the room its name names, as "Living Room" for "Living Room Heat", and
   every other goes in this driver's room.
   [`Driver Status`](#driver-status-read-only) shows the progress, and names any
   driver file that isn't on the controller yet. No driver is added for an
   entity ESPHome marks as configuration, diagnostic or disabled by default, a
   cover whose Open, Close or Stop relay is connected, or a fan with more than 6
   speeds. The driver does this once for each entity: a companion driver you
   delete isn't added back unless you run [`Auto Setup`](#auto-setup), and an
   entity added to the device later gets one the next time it connects. A driver
   updated from an earlier version adds none for the entities and devices it
   already had.

1. To add one by hand instead, use the "Search" tab to find the "ESPHome
   Climate", "ESPHome Light", "ESPHome Fan", "ESPHome Lock" or "ESPHome Blind"
   driver. For fans, choose the speed variant that matches your fan (e.g.,
   "ESPHome Fan (3 Speed)"). Water heater entities use the "ESPHome Climate"
   driver, and covers other than garage doors, gates and doors can use the
   "ESPHome Blind" driver. In the "Connections" tab, select the "ESPHome" driver
   and bind the entity to the new driver.

1. The driver can't tell what a switch entity turns on and off, so it adds no
   light for one. To use a switch, plug or relay as a light in Control4, add an
   "ESPHome Light" driver by hand and bind it to the switch's
   [`{name} Light`](#switch-light-note) connection.

1. To make an ESPHome touch panel a room's remote, add this driver to that room.
   It adds the "ESPHome Navigator" driver to the same room and connects it. If
   you add that driver by hand, bind its `ESPHome Device` connection to this
   driver's [`Companion Drivers`](#companion-drivers-provider) connection. The
   ESPHome Navigator's documentation covers the panel's firmware.

<!-- #endif -->

## Driver Setup

### Driver Properties

#### Cloud Settings

<!-- #ifdef DRIVERCENTRAL -->

##### Cloud Status (read-only)

Displays the DriverCentral cloud license status. Without an active license,
Driver Status reads `No active license`: the driver disconnects from the device
and shows its lights, fans, locks, shades and thermostats offline, a light at
the level it had, until a license is active again. The driver stops once five
minutes pass without a license, and connects again as soon as one is active.

<!-- #endif -->

##### Automatic Updates \[ Off | **_On_** \]

<!-- #ifdef DRIVERCENTRAL -->

Enables or disables automatic driver updates via DriverCentral. Changing it on
any ESPHome driver or sub-driver changes it on all of them.

<!-- #else -->

Enables or disables automatic driver updates from GitHub releases. Changing it
on any ESPHome driver changes it on all of them.

##### Update Channel \[ **_Production_** | Prerelease \]

Sets the update channel for which releases are considered during automatic
updates from GitHub releases. Changing it on any ESPHome driver changes it on
all of them.

<!-- #endif -->

#### Driver Settings

##### Driver Status (read-only)

Displays the current status of the driver.

##### Driver Version (read-only)

Displays the current version of the driver.

<!-- #ifdef DRIVERCENTRAL -->

##### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

Sets the logging level. Default is `3 - Info`. While a Support Code has
Composer's Lua tab open, it also offers `5 - Trace` and `6 - Ultra`.

<!-- #else -->

##### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

<!-- #endif -->

##### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`. It goes back to `Off` after 3 hours.

##### Device Log Forwarding \[ **_Off_** | On \]

Forward ESPHome device logs to the driver's Lua output at the current Log Level.
Changing Log Level or disabling Log Mode will reconnect to apply the new
settings; a light keeps its level while it does.

<!-- #ifdef DRIVERCENTRAL -->

##### Support Code

Leave it blank unless Finite Labs support gives you a code: for an hour, it
opens Composer's Lua tab to this driver and adds `5 - Trace` and `6 - Ultra` to
Log Level.

##### Cloud Monitoring \[ Disabled | **_Enabled_** \]

When Enabled, the driver sends Finite Labs a short report once an hour, and a
report of each error it hits, at most 10 a minute, so problems in the driver can
be found and fixed. Set it to Disabled to send nothing.

A report holds the controller's MAC address and OS version, the driver's name,
version, device ID and DriverCentral license status, how much memory the driver
uses, and the sizes of its largest internal tables. An error report also holds
the error message and where in the driver it happened. Before a message is sent,
anything in it that looks like a password, token, key, network address or email
address is removed.

<!-- #endif -->

#### Device Settings

##### IP Address

Sets the device IP address (e.g. `192.168.1.30`). Domain names are allowed as
long as they can be resolved to an accessible IP address by the controller.
HTTPS is not supported.

> ⚠️ If you are using an IP address, you should ensure it will not change by
> assigning a static IP or creating a DHCP reservation.

##### Port \[ 1 - 65535, default: **_6053_** \]

Sets the device port. The default port for ESPHome devices is `6053`.

##### Authentication Mode \[ **_None_** | Password | Encryption Key | Automatic Encryption \]

Selects the authentication method for connecting to the ESPHome device.

- **None**: No authentication required.
- **Password**: Use a password for authentication (see below).
- **Encryption Key**: Use an encryption key for secure communication (see
  below).
- **Automatic Encryption**: Use an encryption key that the driver creates and
  sends to the device (see below).

> **Note:** `Automatic Encryption` is only listed when the device supports it,
> which the driver checks when it connects with `None`. It requires ESPHome
> 2026.7 or later and an `encryption` block with no `key` in the ESPHome `api:`
> configuration.

> ⚠️ With `Automatic Encryption`, the device only accepts connections from this
> driver, so do not use it for a device that is shared with another system. The
> key is not shown and is lost when the driver is deleted. The device must then
> be erased and flashed again before another driver can connect to it. After
> erasing a device that is still in the project, set Authentication Mode to
> `None` and then back to `Automatic Encryption`.

> **Tip:** For ESPHome devices used primarily as Bluetooth proxies, consider
> configuring the firmware without API encryption. In busy BLE environments, the
> volume of proxy traffic combined with the controller's limited cryptographic
> performance can cause significant CPU load. BLE traffic is inherently
> over-the-air, and sensitive protocols (such as Yale/August lock commands) use
> their own end-to-end encryption between the driver and the device, making it
> safe to relay through an unencrypted proxy. To disable encryption, omit the
> `encryption` block from the ESPHome `api:` configuration and set
> Authentication Mode to `None`.

##### Password

Shown only if
[Authentication Mode](#authentication-mode--none--password--encryption-key--automatic-encryption-)
is set to `Password`. Sets the device password. This must match the password
configured on the ESPHome device.

##### Encryption Key

Shown only if
[Authentication Mode](#authentication-mode--none--password--encryption-key--automatic-encryption-)
is set to `Encryption Key`. Sets the device encryption key for secure
communication. This must match the encryption key configured on the ESPHome
device.

##### Use OpenSSL \[ **_Yes_** | No \]

Use OpenSSL for encryption. This should typically be left at the default value
of `Yes` for better performance and compatibility.

#### Bluetooth Proxy Settings

> The Bluetooth Proxy feature requires an ESP32 device with the
> `bluetooth_proxy` component configured in ESPHome. See the
> [ESPHome Bluetooth Proxy documentation](https://esphome.io/components/bluetooth_proxy.html)
> for firmware configuration.

##### Bluetooth Proxy Status (read-only)

Shows the current state of the Bluetooth proxy. The format is a pipe-separated
list of status components:

**Standalone Mode:** `Standalone Mode | Scanning (Passive) | 1/4 Active`

**Coordinator Mode:**
`Coordinator Mode | Scanning (Passive) | 0/3 Active | MAC Filter: 5 device(s)`

Components explained:

- **Mode** - "Standalone Mode" or "Coordinator Mode" depending on whether the
  driver is connected to a Bluetooth Coordinator
- **Scanner State** - Current state (Scanner Idle, Starting Scan, Scanning,
  Stopping Scan, Scanner Stopped or Scan Failed) and mode (Passive or Active)
- **Connection Slots** - Shows "used/total Active" slots (e.g., "1/4 Active"
  means 1 slot in use out of 4 available). Passive devices use no slot, and a
  device that connects only briefly frees its slot after each exchange. If you
  select more active devices than available slots, "(Oversubscribed)" is
  appended (see [Oversubscription](#oversubscription))
- **MAC Filter** - (Coordinator mode only) Shows how many device MACs are being
  filtered for, or "none" if forwarding all advertisements
- **Not Recovering - Power Cycle Device** - The proxy is wedged and only a
  restart of the ESP32 will clear it: the scanner has stopped receiving
  advertisements and the driver cannot restart it, or a device the proxy still
  holds connected has stopped answering. Bound devices report "Bluetooth proxy
  needs a restart". Press the device's Restart button or power cycle it, or let
  [Restart Bluetooth Proxy When Stuck](#restart-bluetooth-proxy-when-stuck) do
  it

##### Bluetooth Proxy Capabilities (read-only)

Displays a comma-separated list of capabilities supported by this ESPHome
Bluetooth proxy:

- **Scan** - Can receive BLE advertisements (passive scanning)
- **Connect** - Can establish GATT connections to devices (active connections)
- **Cache** - Caches GATT service data remotely
- **Pair** - Can pair with devices requiring authentication
- **Raw** - Can receive raw advertisement data

##### Select Bluetooth Devices

> Only visible in **Standalone Mode** (hidden when connected to a Bluetooth
> Coordinator, as device selection is done there instead).

A dropdown list showing discovered BLE devices. Select "Refresh List" to start a
new scan.

**During scanning:**

- The dropdown displays "-- Scanning..." while the scan is in progress
- Select "-- Stop Scan" to stop early and keep newly discovered devices
- Select "-- Abort Scan" to stop early and discard newly discovered devices
- When complete, the dropdown repopulates with discovered devices

**Device list shows:**

- MAC Address
- Device Name (if available)
- Device Type (BTHome, SwitchBot, Govee, etc.)
- Connection Type (Active/Passive)

After selecting a device, a connection binding is automatically created for the
appropriate sub-driver, and the sub-driver is added and bound to it, as in
[Driver Installation](#driver-installation).

> **Tip:** Some BLE devices (buttons, sensors with long advertisement intervals)
> may be in sleep mode. Wake them by pressing buttons, triggering motion
> sensors, or opening/closing contact sensors during the scan to ensure they
> appear in the device list.

##### Bluetooth Scan Duration \[ 5 - 60, default: **_30_** \]

> Only visible in **Standalone Mode**.

Sets how long (in seconds) to scan for BLE devices when refreshing the device
list. Longer scans may discover more devices with long advertisement intervals.

##### Bluetooth Proxy Room

> Only visible in **Coordinator Mode** (when connected to a Bluetooth
> Coordinator).

Sets the room where this Bluetooth proxy is physically located. This is used for
presence tracking to determine which room a device is in based on signal
strength.

##### Minimum Room RSSI Override (dBm) \[ -100 - -40, default: **_-100_** \]

> Only visible in **Coordinator Mode** (when connected to a Bluetooth
> Coordinator).

Overrides the coordinator's global "Minimum Room RSSI" setting for this proxy's
room. Use this when a room has different size or characteristics than others.

- **-100 (default)** - Use the coordinator's global setting
- **-85** - More permissive; allow detection from further away (large rooms)
- **-60** - More restrictive; require closer proximity (small rooms)

**Examples:**

- Large living room: Set to `-85` to allow detection from further away
- Small bathroom: Set to `-60` to require closer proximity
- Leave at `-100` to use the coordinator's global setting

> **Note:** Only affects room assignment for this proxy. The value is sent to
> the Bluetooth Coordinator when this proxy connects or when the setting
> changes.

##### Restart Bluetooth Proxy When Stuck

> Only visible when the ESPHome device has a `restart` button with its default
> icon.

The restart button to press when the proxy is wedged (see
[Bluetooth Proxy Status](#bluetooth-proxy-status-read-only)): its scanner has
been stuck for about 15 minutes, or a device it holds connected has failed
service discovery three times in a row. The button is pressed at most once every
6 hours.

- **Off (default)** - Only report the condition in Bluetooth Proxy Status
- **_button name_** - Press this button

Only buttons that report the `restart` device class, the config entity category
and the `mdi:restart` icon are offered, so ESPHome's Safe Mode and Factory Reset
buttons never are. A Restart button whose icon the YAML overrides is not offered
either.

#### Device Info

##### Name (read-only)

Displays the name of the connected ESPHome device.

##### Model (read-only)

Displays the model of the connected ESPHome device.

##### Manufacturer (read-only)

Displays the manufacturer of the connected ESPHome device.

##### MAC Address (read-only)

Displays the MAC address of the connected ESPHome device.

##### Firmware Version (read-only)

Displays the firmware version of the connected ESPHome device.

##### Firmware Update (read-only)

> Only visible when the ESPHome device offers firmware updates.

Displays the firmware update status of the connected ESPHome device. The
`Firmware Update` variable holds the same text.

| Text                            | Meaning                                                  |
| ------------------------------- | -------------------------------------------------------- |
| `Not checked yet`               | The device has not checked for firmware since it started |
| `Up to date (1.2)`              | The device runs the latest version                       |
| `Version 1.3 is available`      | Version 1.3 can be installed with Update Firmware        |
| `Installing 1.3`                | The device is installing version 1.3                     |
| `Checking for an update`        | The device is checking for new firmware                  |
| `Could not check for an update` | The device did not answer the check within 30 seconds    |

### Driver Actions

<!-- #ifndef DRIVERCENTRAL -->

#### Update Drivers

Trigger the driver to update from the latest release on GitHub, regardless of
the current version.

<!-- #endif -->

#### Auto Setup

Adds a companion driver for every entity, and every device selected in
[`Select Bluetooth Devices`](#select-bluetooth-devices), that doesn't have one,
as the driver does by itself for a new one, and connects it. A touch panel gets
the ESPHome Navigator driver the same way. A companion driver bound to nothing
that has the name a new one would get is connected again instead. Run it to
bring back a companion driver you deleted.

#### Reconnect

Drops the connection to the device, if there is one, and connects again right
away with the current [Device Settings](#device-settings).

#### Update Firmware

Installs the version shown in [`Firmware Update`](#firmware-update-read-only).
The device downloads it over the network and restarts. If no new version is
shown, the device checks for one instead.

#### Reset Driver

> ⚠️ This will remove all connection bindings and delete the variables and
> events, along with any programming on them.

Resets the driver to its initial state, removing all dynamically created
connections, variables and events. It disconnects every ESPHome Navigator from
the Companion Drivers connection, forgets the Bluetooth proxy's restart button
and returns the settings to their defaults. The device's address and login stay.
The update settings stay as they are too, since every ESPHome item shares them.
This is useful if you change the connected ESPHome device or there are stale
connections or variables. The next time the device connects, every entity gets a
companion driver again, as on a new item: a companion driver left with the name
it was given is connected again, so none is doubled.

<!-- #ifdef DRIVERCENTRAL -->

It also turns Cloud Monitoring back on, as a fresh install has it.

<!-- #endif -->

**Parameters:**

- **Are You Sure?** \[ **_No_** | Yes \] - Confirmation to reset the driver.

<!-- #ifdef DRIVERCENTRAL -->

#### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Connections

### Companion Drivers (provider)

Bind an **ESPHome Navigator** driver's `ESPHome Device` connection here to make
this device's touch panel a room's remote.

### Names Ending in DELETE

Earlier versions of this driver added a second set of connections, events and
companion drivers when a device was updated to ESPHome 2026.12. The driver now
moves everything back to the original set the next time the device connects, and
removes the second one. What it can't remove, it renames to end in `- DELETE`:

- **A companion driver**, such as `Porch Light - DELETE`. Delete it in Composer.
  One that is used in programming keeps its name and still works.
- **A button connection**, when each copy is connected to a different load. The
  original has the load that was working. Disconnect the other load from the
  renamed connection.
- **An event**, when both copies have programming. The original has the
  programming that was running. Delete the renamed event's programming, after
  copying anything you still need to the original.

The driver removes a renamed connection or event the next time the device
connects after nothing uses it.

## Programming Reference

Once connected, the driver automatically creates variables and bindings for each
supported ESPHome entity. Use this reference for Control4 programming.

### Driver Variables

In addition to per-entity variables, the driver publishes the following
device-level variables. `Connected` tracks the live connection; the rest mirror
the matching read-only Device Info properties.

| Variable     | Type   | Description                                    |
| ------------ | ------ | ---------------------------------------------- |
| Connected    | BOOL   | True while the driver is talking to the device |
| Name         | STRING | Friendly name reported by the ESPHome device   |
| Model        | STRING | Device model string reported by ESPHome        |
| Manufacturer | STRING | Manufacturer string reported by ESPHome        |
| MAC Address  | STRING | ESPHome device MAC address                     |

> **Tip:** Every sub-driver except ESPHome Navigator publishes its own
> `Connected` variable too, tracking the entity it is bound to. Use it in
> Programming to drive a custom Navigator element, send a notification, or
> trigger anything else when a device drops off. Thermostats, lights, fans and
> shades additionally report their connection state to their proxy, so Navigator
> grays them out on its own.

### Variables by Entity Type

| Entity Type   | Variable Name       | Type   | Notes                                      |
| ------------- | ------------------- | ------ | ------------------------------------------ |
| Binary Sensor | `{name} State`      | BOOL   | "1" = triggered, "0" = clear               |
| Button        | (none)              | -      | Use "Press Button" command (see below)     |
| Climate       | (none)              | -      | State via Thermostat proxy                 |
| Cover         | `{name} State`      | STRING | "open", "closed", "opening", "closing"     |
| Date          | `{name}`            | STRING | Writable, formatted as YYYY-MM-DD          |
| Datetime      | `{name}`            | STRING | Writable, formatted as YYYY-MM-DD HH:MM:SS |
| Event         | `{name} Last Event` | STRING | Last event type (e.g., "single_press")     |
| Fan           | (none)              | -      | State via Fan proxy                        |
| Light         | (none)              | -      | State via Light proxy                      |
| Lock          | (none)              | -      | State via Lock proxy                       |
| Number        | `{name}`            | NUMBER | Writable, 1 decimal precision              |
| Select        | `{name}`            | STRING | Writable, current option                   |
| Sensor        | `{name}`            | NUMBER | Read-only, 1 decimal precision             |
| Switch        | `{name} State`      | BOOL   | "1" = on, "0" = off (writable)             |
| Text          | `{name}`            | STRING | Writable                                   |
| Text Sensor   | `{name}`            | STRING | Read-only                                  |
| Time          | `{name}`            | STRING | Writable, formatted as HH:MM:SS            |
| Water Heater  | (none)              | -      | State via Thermostat proxy                 |

> **Note:** `{name}` is the entity's ESPHome name. An entity with no name uses
> its device's name. Entities of different types may share a name. When two of
> one type share a name, or two would write the same variable, the others are
> told apart by their sub-device or their type (e.g., "Kitchen Temperature" or
> "Status (Sensor)").

A writable variable shows the device's value. A value set while the device is
offline, or a date or time in another format, goes back to the device's value.

### Bindings by Entity Type

| Entity Type   | Binding Class                   | Purpose                                                             |
| ------------- | ------------------------------- | ------------------------------------------------------------------- |
| Binary Sensor | `CONTACT_SENSOR`                | Integrates with Contact Sensor proxy                                |
| Switch        | `RELAY`                         | Control via Relay proxy                                             |
| Switch        | `ESPHOME_LIGHT`                 | Bind to ESPHome Light sub-driver ([note](#switch-light-note))       |
| Cover         | `CONTACT_SENSOR`                | Open/closed state contacts                                          |
| Cover         | `RELAY`                         | Open/close/stop control relays                                      |
| Cover         | `ESPHOME_BLIND`                 | Bind to ESPHome Blind sub-driver ([note](#cover-blind-note))        |
| Button        | `BUTTON_LINK`                   | Allows other devices to trigger button                              |
| Event         | `BUTTON_LINK`                   | One connection per event type, triggers other devices               |
| Climate       | `ESPHOME_CLIMATE`               | Bind to ESPHome Climate sub-driver ([note](#climate-services-note)) |
| Fan           | `ESPHOME_FAN_N_SPEED[_REVERSE]` | Bind to ESPHome Fan sub-driver                                      |
| Light         | `ESPHOME_LIGHT`                 | Bind to ESPHome Light sub-driver                                    |
| Lock          | `ESPHOME_LOCK`                  | Bind to ESPHome Lock sub-driver                                     |
| Water Heater  | `ESPHOME_CLIMATE`               | Bind to ESPHome Climate sub-driver                                  |

> **Note:** Sensor, Number, Select, Text, Text Sensor, Date, Time and Datetime
> entities do not create bindings. They expose data only through variables and
> events.

> **Note:** The Button and Event binding classes are the same but point opposite
> ways. A Button binding lets another device press the ESPHome button; an Event
> binding lets the ESPHome device act as a keypad button and drive a load.

> **Note:** Water Heater entities share the `ESPHOME_CLIMATE` binding class and
> are controlled via the ESPHome Climate sub-driver. Device modes (such as Eco,
> Heat Pump, Gas) are exposed as presets.

<a id="cover-blind-note"></a>

> **Note:** A cover that is not a garage door, gate or door gets a
> `{name} Blind` connection for an ESPHome Blind, and one with tilt also gets a
> `{name} Tilt` connection. Its relays and contacts stay as they are.

<a id="switch-light-note"></a>

> **Note:** Each switch has a `{name} Light` connection beside its relay. An
> ESPHome Light bound to it works in Advanced Lighting Scenes and load groups
> too, and both connections can be used at once.

<a id="climate-services-note"></a>

> **Note:** The Climate sub-driver supports using an external Control4
> temperature sensor instead of the climate device's built-in sensor. This
> feature requires the ESPHome device YAML to define user-defined API services
> (e.g., `set_remote_temperature` and `use_internal_temperature`). See the
> ESPHome Climate sub-driver documentation for full details and YAML examples.

### Bluetooth Proxy Bindings

When the connected ESPHome device exposes a Bluetooth proxy, additional dynamic
bindings are created separately from the entity bindings above:

| Source                      | Binding Class         | Purpose                                                  |
| --------------------------- | --------------------- | -------------------------------------------------------- |
| Bluetooth Coordinator link  | `ESPHOME_BLUETOOTH`   | Connects the ESPHome driver to the Bluetooth Coordinator |
| Selected BTHome device      | `ESPHOME_BTHOME`      | Bind to ESPHome BTHome sub-driver                        |
| Selected Govee device       | `ESPHOME_GOVEE`       | Bind to ESPHome Govee sub-driver                         |
| Selected SereneScent device | `ESPHOME_SERENESCENT` | Bind to ESPHome SereneScent sub-driver                   |
| Selected SwitchBot device   | `ESPHOME_SWITCHBOT`   | Bind to ESPHome SwitchBot sub-driver                     |
| Selected Yale/August lock   | `ESPHOME_YALE`        | Bind to ESPHome Yale sub-driver                          |

> **Note:** Per-device Bluetooth bindings are created automatically when a
> device is chosen via the `Select Bluetooth Devices` property (standalone mode)
> or via the Bluetooth Coordinator's device selector (coordinator mode). Binding
> display names include the device MAC address suffix for easy identification.

### Events by Entity Type

| Entity Type | Event Name             | Description                                 |
| ----------- | ---------------------- | ------------------------------------------- |
| Event       | `{name}: {event_type}` | One C4 event per event type for programming |

> **Note:** Event entities are stateless triggers (button presses, gestures,
> doorbell rings). Each discovered event type creates a Control4 event that can
> be used in programming, plus a `BUTTON_LINK` connection named
> `{name} {event_type}` that can be bound straight to a load. The
> `{name} Last Event` variable tracks the most recent event type.

### Commands

| Command      | Parameters     | Description                                  |
| ------------ | -------------- | -------------------------------------------- |
| Press Button | Button         | Triggers an ESPHome button entity by name    |
| Set Select   | Select, Option | Sets a select entity to the specified option |

> **Note:** The Button parameter is a dynamic list populated with discovered
> ESPHome button entities. The Select and Option parameters are dynamic lists
> populated with discovered ESPHome select entities and their available options.

# <span style="display:none">Configuration Guides</span>

# <span style="color:#17BCF2">Garage Door Configuration Guide</span>

This guide provides instructions for configuring the ESPHome driver for garage
door control via relays in Control4 Composer Pro. It applies to any ESPHome
device that exposes a cover entity, including ratgdo and konnected's Smart
Garage Door Opener.

The driver names the relay and contact bindings after the cover entity, so the
labels in Composer Pro depend on the device. ratgdo names its cover "Door", so
you will see "Open Door" and "Door Closed". konnected defaults to "Garage Door".
Substitute your device's cover name throughout this guide. For a shade, blind or
curtain, bind an ESPHome Blind instead; see the
[Somfy RTS Configuration Guide](#somfy-rts-configuration-guide).

## Add Relay Controller Driver

Add the desired relay controller driver to your Control4 project in Composer
Pro.

<img alt="Relay Controller Drivers" src="./images/relay-controller-drivers.png" width="250"/>

## Relay Controller Properties

The device exposes a "Cover" entity in ESPHome, which maps to the relay
controller functionality in Control4.

### Number of Relays

The driver creates separate relays for opening and closing the garage door. In
Composer Pro, you should configure the relay settings as follows:

- Set to **2 Relays** (Open/Close) or **3 Relays** (Open/Close/Stop)
  - The stop relay is only created when the device reports support for it. If
    you are not sure, look at the connections in Composer Pro to see if the
    "Stop" relay is available, and configure for 3 relays if it is.

### Relay Configuration

- Set to **Pulse**
  - These devices use momentary pulses to trigger the garage door opener,
    similar to a wall button press

### Pulse Time

- Set all relay pulse times to **500** (default)
  - This is the duration the relay will be activated

### Invert Relay

- Set all invert relay properties to **No** (default)

### Contact Debounce

- Set all contact debounce times to **250** (default)
  - This helps prevent false flapping of the garage door state sensors

### Invert Contact

- Set all invert contact properties to **No** (default)

### Example Properties

For reference, here is an example of the relay controller properties in Composer
Pro:

<img alt="Relay Controller Properties" src="./images/relay-controller-properties.png" width="550"/>

## Relay Controller Connections

### Relays

Where `{cover}` is the name of the device's cover entity ("Door" on ratgdo,
"Garage Door" on konnected):

- **Open**: Connect to the "Open {cover}" relay
- **Close**: Connect to the "Close {cover}" relay
- **Stop**: Connect to the "Stop {cover}" relay, if available

### Contact Sensors

- **Closed Contact**: Connect to the "{cover} Closed" contact
- **Opened Contact**: Connect to the "{cover} Open" contact

### Example Connections

For reference, here is an example of how the connections should look in Composer
Pro:

<img alt="Relay Controller Connections" src="./images/relay-controller-connections.png" width="550"/>

## Programming

You can create programming in Control4 to:

- Open/close the garage door based on events
- Monitor the garage door state
- Set up notifications for garage door status changes
- Create custom buttons on touchscreens and remotes

### Example: Creating a "Still Open" Alert

Using the "Still Open Time" property from the relay controller driver:

1. Set the "Still Open Time" to your desired duration (e.g., 10 minutes)
1. Create a programming rule that triggers when the "Still Open" event fires
1. Add actions to send notifications or perform other tasks

## Additional Entities

Depending on your device, firmware, and its capabilities, there may be
additional entities exposed by the ESPHome driver. These can come as additional
connections or driver variables.

Please refer to your device's documentation for more information on specific
entities:

- ratgdo: https://ratgdo.github.io/esphome-ratgdo/webui_documentation.html
- konnected:
  https://support.konnected.io/esphome-on-the-konnected-garage-door-opener

# <span style="color:#17BCF2">Somfy RTS Configuration Guide</span>

This guide sets up Somfy RTS shades through an ESP32 with a 433 MHz radio,
running the open-source
[esphome-somfy](https://github.com/solidifiedco/esphome-somfy) component, and
shows them in Control4 as shades with the ESPHome Blind driver. Each shade in
the device's configuration acts as its own Somfy remote. The same Control4 steps
apply to any ESPHome cover that is not a garage door, gate or door.

## Hardware

- An ESP32 on the ESP-IDF framework. Wired Ethernet with PoE is the most
  reliable choice for a device in a wall or ceiling.
- A radio that transmits OOK at 433.42 MHz, such as a CC1101 or an SX1278
  (AI-Thinker RA-02). A receiver is optional: it lets Control4 follow the
  shade's own remote. The example below uses a CC1101 on the SPI bus, with its
  GDO0 pin as the transmitter and its GDO2 pin as the receiver; another radio
  takes its own ESPHome component in place of `cc1101`.
- An antenna made for 433 MHz. A 2.4 GHz Wi-Fi antenna will not reach the
  motors.

## Device Configuration

ESPHome 2026.10 or later. Set the pins to your board's wiring; each shade gets a
unique `remote_code` and the time it takes to open and to close:

```yaml
esp32:
  framework:
    type: esp-idf

external_components:
  - source: github://solidifiedco/esphome-somfy

web_server: # for pairing from the device's web page

spi:
  clk_pin: GPIOXX
  mosi_pin: GPIOXX
  miso_pin: GPIOXX

cc1101:
  frequency: 433.42MHz
  cs_pin: GPIOXX

remote_transmitter:
  id: rts_tx
  pin: GPIOXX # CC1101 GDO0
  carrier_duty_percent: 100%
  non_blocking: true
  on_transmit:
    then:
      - cc1101.begin_tx
  on_complete:
    then:
      - cc1101.begin_rx

remote_receiver:
  id: rts_rx
  pin: GPIOXX # CC1101 GDO2
  tolerance: 50%
  filter: 250us
  idle: 10ms
  buffer_size: 2kb

somfy:
  remote_transmitter: rts_tx
  remote_receiver: rts_rx
  detected_remote: last_remote

button:
  - platform: template
    id: living_room_pair
    name: "Living Room Shade Pair"

text_sensor:
  - platform: template
    id: last_remote
    name: "Last Detected Remote"
  - platform: template
    id: living_room_rolling_code
    name: "Living Room Shade Rolling Code"
    entity_category: diagnostic

cover:
  - platform: somfy
    name: "Living Room Shade"
    remote_code: 0x1A2B01
    open_duration: 22s
    close_duration: 20s
    prog_button: living_room_pair
    rolling_code_sensor: living_room_rolling_code
    allowed_remotes: [] # physical remotes, see below
```

Time `open_duration` and `close_duration` with a stopwatch from one end to the
other: the shade's level in Control4 is worked out from them.

> **Note:** Each shade's rolling code is kept in the ESP32's flash. Updates and
> reflashing keep it. Before erasing the flash or replacing the device, note
> each shade's `Rolling Code` sensor, then set that shade's
> `initial_rolling_code` to it in the new configuration, keeping the same
> `remote_code`: the shade answers without being paired again.

## Pairing a Shade

Do this once per shade, at the shade, with its existing Somfy remote:

1. Hold the remote's PROG button until the shade jogs up and down.
1. Press the shade's Pair button: on the device's web page, or with the ESPHome
   driver's `Press Button` command in programming.
1. The shade jogs again to confirm. It now answers to the ESP32.

## Following the Shade's Own Remote

With a receiver configured, a press on a physical remote listed in a shade's
`allowed_remotes` keeps its level in Control4 up to date:

1. Press a button on the remote and read its address from
   `Last Detected Remote`, on the device's web page or as a variable on the
   ESPHome driver: the first of its three values.
1. Add it to the shade's `allowed_remotes` and update the device.

A press on a remote that isn't listed moves the shade without Control4 knowing,
until the next full open or close.

## Composer Pro

1. Add an ESPHome Blind driver to the shade's room.
1. Bind its `ESPHome Blind` connection to the shade's `{cover} Blind` connection
   on the ESPHome driver (`Living Room Shade Blind` in the example).
1. The shade shows in Navigator with a level slider, open, close and stop.

A stop is sent only while the shade is moving. Somfy RTS has no stop command:
the component sends the remote's "My" button, which on a still shade would send
it to its favorite position. The favorite position itself is not offered in
Control4.

> **Tip:** For a favorite position, use Control4 instead: a level in
> programming, a scene or a keypad button. Clearing the favorite position from
> the motor's memory with its remote keeps the remote's My button from moving
> the shade somewhere Control4 doesn't expect.

# <span style="color:#17BCF2">Bluetooth Proxy Configuration Guide</span>

This guide explains how to use the ESPHome Bluetooth Proxy feature to integrate
BLE devices into Control4.

## Prerequisites

- ESP32 device with ESPHome firmware and `bluetooth_proxy` component enabled
- BLE devices within range of the ESP32

**Recommended Hardware:**

The following POE-powered Bluetooth proxies are excellent choices with 4 active
connection slots:

- [Seeed Studio XIAO W5500 Ethernet Adapter](https://www.seeedstudio.com/XIAO-W5500-Ethernet-Adapter-p-6472.html?sensecap_affiliate=sikqXSu&referring_service=link)
- [Olimex ESP32-POE](https://www.olimex.com/Products/IoT/ESP32/ESP32-POE/open-source-hardware)
  or
  [ESP32-POE-ISO](https://www.olimex.com/Products/IoT/ESP32/ESP32-POE-ISO/open-source-hardware)

_Some hardware links above are affiliate links. Purchases through them help
support driver development at no extra cost to you._

**Firmware Installation:**

- **Quick Start:** Use [web.esphome.io](https://web.esphome.io) for one-click
  firmware installation directly in your browser - no YAML configuration needed.
- **Advanced:** For more control over settings, create a custom YAML
  configuration. See the
  [ESPHome Bluetooth Proxy documentation](https://esphome.io/components/bluetooth_proxy.html)
  for configuration options.

## Understanding Connection Types

BLE devices use one of two connection modes:

### Passive Mode (No Slot Required)

Passive devices broadcast their data in advertisements. The proxy listens
without establishing a connection. These devices include:

- **Shelly BLU devices** - Button, Door/Window, Motion, H&T sensors (native
  BTHome support)
- **BTHome sensors** - Temperature, humidity, motion, door sensors
- **Govee sensors** - Temperature/humidity monitors, meat thermometers
- **SwitchBot sensors** - Meters, motion sensors, contact sensors, water leak

**Advantage:** Unlimited passive devices can be monitored simultaneously.

### Active Mode (Uses Connection Slot)

Active devices require a GATT connection to send commands. The ESP32 has limited
connection slots (typically 3-4). These devices include:

- **SwitchBot Bot** - Requires connection to send press/on/off commands
- **SwitchBot Switch** - Plug Mini, Relay switches (encrypted commands)
- **Yale/August Locks** - Requires connection for encrypted lock/unlock commands
- **Homedics SereneScent** - Requires connection for commands and status reads

### Oversubscription

You can select more active devices than available connection slots. This is
called **oversubscription** and works well when devices only need brief
connections to exchange data (e.g., sending a command to a SwitchBot Bot). The
device connects, sends the command, and immediately frees the slot.

Oversubscription becomes problematic when multiple devices need simultaneous
connections. If all slots are in use, commands to additional devices will queue
and retry until a slot becomes available.

> **Tip:** If you see "Allocation failed" errors in the logs, you have too many
> concurrent active connections. Consider reducing the number of active devices
> or adding another proxy.

## Step-by-Step Setup

1. **Add the ESPHome driver** and configure it to connect to your ESP32 device.

1. **Verify Bluetooth Proxy Status** shows "Scanning" with free slots.

1. **Scan for devices:**

   - Set "Bluetooth Scan Duration" (30 seconds recommended)
   - Select "Refresh List" from the "Select Bluetooth Devices" dropdown
   - Wait for the scan to complete

1. **Select a discovered device** from the dropdown. A connection will be
   automatically created.

1. **Wait for its sub-driver.** The driver adds the one for the device's type,
   named after the device, in this driver's room, and connects it. To add it by
   hand instead, search for the driver matching your device type (e.g., "ESPHome
   BTHome"), add it to your project and bind it to the device's connection.

1. **Configure the sub-driver** properties as needed.

## Supported Device Types

| Device Protocol | Sub-Driver          | Connection     |
| --------------- | ------------------- | -------------- |
| BTHome          | ESPHome BTHome      | Passive        |
| Govee           | ESPHome Govee       | Passive        |
| SwitchBot       | ESPHome SwitchBot   | Active/Passive |
| Yale/August     | ESPHome Yale        | Active         |
| SereneScent     | ESPHome SereneScent | Active         |

## Performance Considerations

### Device Limits

The ESP32 Bluetooth proxy has practical limits on device capacity:

| Connection Type    | Recommended Limit | Notes                               |
| ------------------ | ----------------- | ----------------------------------- |
| Passive devices    | 20-30             | Sensors broadcasting advertisements |
| Active connections | 3-5               | Devices requiring GATT connections  |

Exceeding these limits may cause:

- Missed advertisements from passive devices
- "Allocation failed" errors for active connections
- Delayed or failed commands to active devices

> ⚠️ If you see "Too many BLE events to process" in the logs, the proxy is
> overwhelmed. Reduce the number of tracked devices or add another proxy.

### Busy BLE Environments

In environments with many BLE devices (smart home hubs, fitness equipment,
wireless speakers, neighbors' devices), performance may degrade:

- **2.4 GHz congestion** - BLE and WiFi share spectrum; heavy WiFi traffic
  affects BLE reception
- **Advertisement flooding** - Many devices broadcasting simultaneously can
  overwhelm the scanner
- **Interference sources** - Microwaves, USB 3.0 devices, and poorly shielded
  electronics cause interference

**Mitigation strategies:**

1. Use Ethernet-connected ESP32 boards (Olimex ESP32-POE) to avoid WiFi/BLE
   contention
1. Position proxies away from WiFi routers (at least 2-3 meters)
1. Use the Bluetooth Coordinator to distribute load across multiple proxies
1. Reduce scan duration if not actively discovering new devices

### Proxy Placement Tips

For optimal BLE reception:

- **Height matters** - Place at chest height or higher, not on the floor
- **Avoid metal** - Keep away from refrigerators, filing cabinets, and metal
  shelving (metal causes reflections and unstable signals)
- **Avoid enclosed spaces** - Don't place inside cabinets or behind furniture
- **Distance from electronics** - Keep 2-3 meters from routers, switches, and
  other network equipment

**Coverage expectations:**

| Environment          | Typical Range           |
| -------------------- | ----------------------- |
| Open indoor space    | 10-15 meters (30-50 ft) |
| Through 1-2 walls    | 5-10 meters (15-30 ft)  |
| Concrete/brick walls | 3-5 meters (10-15 ft)   |

## Bluetooth Coordinator Setup

For advanced setups with **multiple ESPHome Bluetooth proxies**, use the
**ESPHome Bluetooth Coordinator** driver to aggregate them. The coordinator
provides:

- **RSSI-based routing** - Commands are routed to the proxy with the best signal
  strength for each BLE device
- **Automatic failover** - If a connection fails, the coordinator retries
  through alternate proxies
- **Room-level presence tracking** - Track which room a BLE device (like a
  phone) is in based on signal strength from each proxy

> **Note:** Apple devices (iPhone, iPad, Apple Watch) and Android devices with
> MAC randomization enabled cannot be tracked for presence. Use dedicated BLE
> beacons or devices with static MAC addresses instead.

### When to Use the Coordinator

| Setup                    | Recommendation              |
| ------------------------ | --------------------------- |
| Single ESP32 proxy       | Use ESPHome driver directly |
| Multiple proxies         | Use Bluetooth Coordinator   |
| Want presence tracking   | Use Bluetooth Coordinator   |
| Want failover/redundancy | Use Bluetooth Coordinator   |

### Coordinator Setup Steps

1. **Add the Bluetooth Coordinator driver** to your project
1. **Connect your ESPHome drivers** to the coordinator's proxy bindings
   (Connections tab)
1. **Set the "Bluetooth Proxy Room" property** on each ESPHome driver to
   indicate where that proxy is physically located
1. **Select devices** via the coordinator's "Select Bluetooth Devices" property
1. **For presence tracking**, select devices via "Select Presence Devices"

When an ESPHome driver is connected to the coordinator:

- The "Select Bluetooth Devices" property is hidden (selection is done in the
  coordinator)
- The "Bluetooth Proxy Room" property becomes visible for presence tracking
  configuration

See the **ESPHome Bluetooth Coordinator** driver documentation for full details
on presence tracking settings and events.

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
