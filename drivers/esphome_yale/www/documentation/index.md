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

<img alt="ESPHome Yale" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4, ESPHome, or Yale.

This driver provides native Control4 lock proxy integration for Yale and August
smart locks via BLE through an ESPHome Bluetooth proxy. It enables lock/unlock
control, status monitoring, battery reporting, and door sense.

Lock and unlock never go through the cloud. The driver uses the Yale/August
cloud only to fetch the offline key, then checks it once a day and when the lock
rejects it.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Features](#features)
- [Compatibility](#compatibility)
  - [Supported Locks](#supported-locks)
- [How It Works](#how-it-works)
  - [Connection Modes](#connection-modes)
  - [Door Sense](#door-sense)
  - [Jam Detection](#jam-detection)
- [Installer Setup](#installer-setup)
  <!-- #ifdef DRIVERCENTRAL -->
  - [DriverCentral Cloud Setup](#drivercentral-cloud-setup)
  <!-- #endif -->
  - [Adding the Driver](#adding-the-driver)
  - [Binding to ESPHome Proxy](#binding-to-esphome-proxy)
  - [Key Setup](#key-setup)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
    - [Authentication Settings](#authentication-settings)
    - [Yale Cloud Settings](#yale-cloud-settings)
    - [Device Info](#device-info)
  - [Driver Actions](#driver-actions)
  - [Programming Commands](#programming-commands)
  - [Programming Variables](#programming-variables)
  - [Connections](#connections)
- [Troubleshooting](#troubleshooting)

<!-- #ifdef DRIVERCENTRAL -->

- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+
- ESPHome driver configured with Bluetooth proxy capability
- Yale or August smart lock within BLE range of the ESPHome device
- Offline key from the Yale/August cloud account (obtained automatically via the
  driver or manually)

# <span style="color:#17BCF2">Features</span>

- Control4 Lock Proxy integration for native lock/unlock/toggle control
- Two connection modes: Persistent (always connected) or Poll
  (connect-query-disconnect)
- Battery level reporting
- Door sense (contact sensor) for models with DoorSense hardware - auto-detected
  and dynamically added
- Automatic offline key retrieval from the Yale/August cloud API, checked daily
  and whenever the lock rejects the key
- Jam detection after lock/unlock operations

# <span style="color:#17BCF2">Compatibility</span>

This driver uses the same BLE protocol as the
[yalexs-ble](https://github.com/bdraco/yalexs-ble) library and should work with
any Yale or August smart lock that supports offline key authentication over
Bluetooth.

## Supported Locks

| Brand  | Model  | Name                                           |
| ------ | ------ | ---------------------------------------------- |
| Yale   | YRD216 | Assure Lock Keypad with Physical Key           |
| Yale   | YRL216 | Assure Door Lever Lock with Push Button Keypad |
| Yale   | YRD226 | Assure Lock Touchscreen Deadbolt               |
| Yale   | YRL226 | Assure Door Lever Lock Keypad                  |
| Yale   | YRD256 | Assure Lock Keypad                             |
| Yale   | YRD420 | Assure Lock 2                                  |
| Yale   | YRD450 | Assure Lock 2 Key Free                         |
| August | ASL-05 | WiFi Smart Lock (Gen 4)                        |
| August | ASL-03 | Smart Lock Pro (Gen 3)                         |
| August | ASL-02 | Smart Lock Pro (Gen 2)                         |

> **Note:** Other Yale/August locks using the same BLE protocol may also work.
> Yale Conexis (L1/L2) and Yale Smart Cabinet Lock have limited protocol support
> (lock/unlock only, no status updates).

# <span style="color:#17BCF2">How It Works</span>

## Connection Modes

The driver supports two connection modes, configured via the **Connection Mode**
property:

### Poll (default)

The driver connects to the lock on-demand, queries the full status chain (lock
state, door state, battery), then cleanly disconnects. After disconnecting, it
schedules the next poll based on the **Polling Interval** property.

The first poll is triggered automatically when the driver receives a BLE
advertisement from the lock. Subsequent polls follow the configured interval.
Lock/unlock commands also trigger an immediate connect-query-disconnect cycle.

Poll mode is recommended for most installations. It conserves lock battery and
does not hold the BLE connection, leaving it available for other clients (e.g.,
the Yale app or HomeKit).

### Persistent

The driver keeps a continuous BLE connection to the lock. Status updates arrive
fastest this way, but the lock uses more battery and its only BLE connection
slot stays taken. If the connection drops, the driver tries to reconnect.

> **Note:** Yale/August locks only support one active BLE connection at a time.
> In Persistent mode, the Yale app and HomeKit will be unable to connect to the
> lock while the driver holds the connection.

## Door Sense

If the lock has DoorSense hardware configured (a magnetic contact sensor that
detects whether the door is open or closed), the driver automatically detects
this from status responses and creates a dynamic Contact Sensor binding. The
**Door Status** property is shown only when DoorSense is detected.

If DoorSense is not configured on the lock, no contact sensor binding is created
and the Door Status property is hidden.

## Jam Detection

The lock reports the result of each lock or unlock when its motor stops. If the
motor could not finish, as when the bolt jams, the status is updated to `fault`
on the Control4 lock proxy. Once the motor stops, the driver also re-queries
lock status to confirm the operation, and a lock that reports a jam there shows
`fault` too.

# <span style="color:#17BCF2">Installer Setup</span>

<!-- #ifdef DRIVERCENTRAL -->

## DriverCentral Cloud Setup

> If you already have the
> [DriverCentral Cloud driver](https://drivercentral.io/platforms/control4-drivers/utility/drivercentral-cloud-driver/)
> installed in your project you can continue to
> [Adding the Driver](#adding-the-driver).

This driver relies on the DriverCentral Cloud driver to manage licensing and
automatic updates. If you are new to using DriverCentral you can refer to their
[Cloud Driver](https://help.drivercentral.io/407519-Cloud-Driver) documentation
for setting it up.

<!-- #endif -->

## Adding the Driver

<!-- #ifdef DRIVERCENTRAL -->

1. Download the latest `control4-esphome.zip` from
   [DriverCentral](https://drivercentral.io/platforms/control4-drivers/utility/esphome).
1. Extract and install the `esphome_yale.c4z` driver.

<!-- #else -->

1. Download the latest `control4-esphome.zip` from
   [Github](https://github.com/finitelabs/control4-esphome/releases/latest).
1. Extract and install the `esphome_yale.c4z` driver.

<!-- #endif -->

## Binding to ESPHome Proxy

1. Ensure the main ESPHome driver is connected and Bluetooth Proxy is ready.
1. In the main ESPHome driver properties, select "Refresh List" from the "Select
   Bluetooth Devices" dropdown.
1. Select your Yale lock from the list. A connection binding will be
   automatically created.
1. The ESPHome driver adds an ESPHome Yale driver named after the device, in its
   room, and binds it to the new connection. To add one by hand instead, use the
   "Search" tab to find "ESPHome Yale", add it to your project and bind it to
   the device's connection in the "Connections" tab.

## Key Setup

The driver requires an **offline key** to authenticate with the lock. There are
two ways to obtain it:

### Automatic (recommended)

1. Enter your Yale/August email and password in the **Yale Cloud Settings**
   section
1. Run the **Request Verification Code** action - a code is sent to your email
1. Run the **Verify and Fetch Keys** action and enter the verification code
1. The driver automatically populates the **Offline Key** and **Key Slot**
   fields

The driver stays signed in afterward. It checks the Yale cloud for a new key
once a day, and at once when the lock rejects the key, so a key that changes, as
it can after the lock is re-paired or updated, is picked up without running the
actions again.

### Manual

If you already have the offline key (e.g., from another integration):

1. Enter the 32-character hex string in the **Offline Key** field
1. Set the **Key Slot** (usually `1`)

Once the key is configured, the driver will connect to the lock on the next BLE
advertisement.

> **Note:** If the Yale cloud API reports that the key is "provisioned but not
> yet loaded," you need to operate the lock once from the Yale app to load the
> key onto the lock hardware, then retry key fetching.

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

| Status                            | Meaning                                                                                                       |
| --------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `Initializing`                    | The driver is starting up.                                                                                    |
| `Waiting for data`                | Waiting for the first BLE advertisement from the lock.                                                        |
| `Disconnected`                    | Not receiving BLE advertisements. Check that the lock is in range of the Bluetooth proxy.                     |
| `Listening`                       | Receiving advertisements, not connected.                                                                      |
| `Listening (next poll in Ns)`     | Poll mode, waiting for the next poll.                                                                         |
| `Connected`                       | Connected to the lock, in Persistent mode or during a poll.                                                   |
| `Reconnecting (N/5)`              | Persistent mode is reconnecting, with the attempt count.                                                      |
| `Listening (reconnect failed)`    | Persistent mode ran out of attempts. The next advertisement at least five minutes later starts a fresh round. |
| `Bluetooth proxy needs a restart` | The proxy is stuck and can't connect to the lock. Press the ESP32's Restart button or power cycle it.         |
| `Error: <message>`                | A configuration or connection error. See [Troubleshooting](#troubleshooting).                                 |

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

#### Connection Mode \[ Persistent | **_Poll_** \]

Controls how the driver connects to the lock. See
[Connection Modes](#connection-modes) for details.

- **Poll** (default) - Connect on-demand, query status, disconnect. Best battery
  life. The lock's BLE connection remains available for other clients.
- **Persistent** - Keep a continuous BLE connection. Fastest status updates, but
  more battery drain, and the lock's BLE connection stays taken.

#### Polling Interval \[ 15 - 300, default: **_60_** \]

How often (in seconds) to connect and query lock status in Poll mode. Only
visible when Connection Mode is set to `Poll`.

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

<!-- #endif -->

### Authentication Settings

#### Offline Key

The 32-character hex string offline key for your Yale/August lock. This is
populated automatically by the **Verify and Fetch Keys** action, or can be
entered manually. Composer hides the key.

#### Key Slot

The key slot index used during the BLE handshake. Default is `1`. This is
populated automatically by the **Verify and Fetch Keys** action.

### Yale Cloud Settings

These settings enable automatic retrieval of the offline key from the
Yale/August cloud API. After **Verify and Fetch Keys**, the driver keeps the
signed-in session and uses it to read the lock's key again once a day, and when
the lock rejects the key. Lock and unlock never use the cloud; they go to the
lock over Bluetooth.

Changing **Yale Email** signs out, and the key is no longer checked until
**Verify and Fetch Keys** runs again.

#### Yale Email

Your Yale/August account email address.

#### Yale Password

Your Yale/August account password.

#### Yale Cloud Status (read-only)

Displays the status of the cloud key retrieval process. Shows progress through
session creation, verification code sending, lock enumeration, and key
extraction, then the result of the latest key check:

- **Keys checked** - the cloud has the key the driver already uses
- **Keys updated** - the cloud had a new key, which the driver now uses
- **Lock rejected the offline key - no newer key in the Yale cloud** - see
  [Troubleshooting](#troubleshooting)
- **Sign-in expired - run Request Verification Code** - the cloud no longer
  accepts the session; run the two Yale Cloud actions again

### Device Info

#### Name (read-only)

The BLE advertisement name of the lock.

#### MAC Address (read-only)

The Bluetooth MAC address of the lock.

#### RSSI (read-only)

The signal strength of the last BLE advertisement, in dBm.

#### Last Seen (read-only)

The timestamp of the last communication with the lock.

#### Battery (read-only)

The battery percentage of the lock. Updated each time the driver queries the
lock's status chain.

#### Lock Status (read-only)

The current lock status as reported by the lock (`locked`, `unlocked`, `fault`,
`unknown`). A `fault` status indicates the lock is jammed.

#### Door Status (read-only)

The current door status (`CLOSED`, `OPENED`) for models with DoorSense. This
property is only visible when DoorSense is detected on the lock.

## Driver Actions

### Request Verification Code

Initiates the Yale/August cloud authentication flow. Creates a session with the
cloud API and sends a verification code to the email address configured in
**Yale Email**. Enter your email and password before running this action.

After running this action, check your email for the verification code, then run
**Verify and Fetch Keys**.

### Verify and Fetch Keys

Validates the verification code and fetches the offline key from the Yale/August
cloud API.

**Parameters:**

- **Verification Code** - The code received via email after running **Request
  Verification Code**.

On success, the **Offline Key** and **Key Slot** properties are automatically
populated, and the driver keeps the session to check the key daily. The driver
will connect to the lock on the next BLE advertisement.

If the account has several locks, the driver picks the one whose MAC address
matches. Let the driver see the lock's advertisements first so its **MAC
Address** is known.

### Request Status

Triggers an immediate status refresh from the lock. Queries lock state, door
sensor, and battery level. Useful as a Composer Pro action for quick manual
checks.

In both connection modes, this is also available as a programming command (see
[Programming Commands](#programming-commands) below).

### Reset Driver

> ⚠️ This will remove the Door connection and delete the variables, along with
> any programming on them.

Resets the driver to its initial state, signs out of the Yale cloud, and returns
Connection Mode, Polling Interval, Log Level and Log Mode to their defaults. The
Offline Key, Key Slot and Yale login stay.

<!-- #ifdef DRIVERCENTRAL -->

It also turns Cloud Monitoring back on, as a fresh install has it.

<!-- #endif -->

**Parameters:**

- **Are You Sure?** \[ **_No_** | Yes \] - Confirmation to reset the driver.

<!-- #ifdef DRIVERCENTRAL -->

### Diagnostics Snapshot

Prints a report in the Lua output, and sends it to Finite Labs only while Cloud
Monitoring is Enabled.

<!-- #endif -->

## Programming Commands

These commands are available in Control4 programming under the device's command
list.

### Request Status

Triggers an immediate status refresh from the lock. Queries lock state, door
sensor (if equipped), and battery level in a single status chain.

- **Persistent mode:** Runs at once on the active connection.
- **Poll mode:** Connects to the lock, runs the full status chain, then
  disconnects.

**Example use case:** Create a programming event "When front door contact sensor
opens, execute Request Status on Yale lock." This gives near-instant lock state
updates when the door is opened.

### Set Connection Mode

Changes the connection mode at runtime.

**Parameters:**

- **Mode** [ Persistent | Poll ] - The connection mode to switch to.

### Set Polling Interval

Changes the polling interval at runtime.

**Parameters:**

- **Interval** [ 15 - 300 ] - The polling interval in seconds.

## Programming Variables

The driver exposes the following variables to Control4 programming. These mirror
the matching read-only Device Info properties and can be used in programming
conditions and event handlers.

| Variable    | Type   | Description                                  |
| ----------- | ------ | -------------------------------------------- |
| Connected   | BOOL   | True while the driver is talking to the lock |
| Battery     | NUMBER | Lock battery level (0 - 100)                 |
| Name        | STRING | Friendly name reported by the lock           |
| MAC Address | STRING | Lock BLE MAC address                         |

## Connections

### Lock (provider)

The Control4 Lock proxy connection. This is automatically managed by the driver
and provides lock/unlock/toggle functionality to Control4.

### ESPHome Yale (consumer)

The BLE connection to the lock via the ESPHome driver. Bind this to the lock's
connection on the main ESPHome driver (see
[Binding to ESPHome Proxy](#binding-to-esphome-proxy)).

### Door (dynamic, provider)

A `CONTACT_SENSOR` proxy binding named **Door** that the driver adds at runtime
the first time DoorSense is detected on the lock (see
[Door Sense](#door-sense)). Bind this to a Contact Sensor in Composer Pro to
expose open/closed state to Control4 programming, room occupancy, and
notifications. The binding is not created on locks that do not report a
DoorSense configuration.

# <span style="color:#17BCF2">Troubleshooting</span>

**"Error: Offline key required"** The offline key has not been configured. Use
the Yale Cloud Settings to fetch it automatically or enter it manually in
Authentication Settings.

**"Lock rejected the offline key - fetch keys again"** The lock turned the
offline key down on five connects in a row, and the driver is not signed in to
the Yale cloud. Run **Request Verification Code** and **Verify and Fetch Keys**
to fetch the current key.

**"Lock rejected the offline key - no newer key in the Yale cloud"** The lock
turned the key down on five connects in a row, and the cloud has the same key.
Check that the **Key Slot** matches, and that the lock still belongs to the
signed-in account. The status clears when the lock accepts the key again.

**"Offline key is provisioned but not yet loaded on the lock"** The key exists
in the Yale cloud but has not been loaded onto the lock hardware. Open the Yale
app and operate the lock once (lock or unlock), then retry the **Verify and
Fetch Keys** action.

**Lock shows as offline / Driver Status stuck on "Disconnected"** The ESPHome
Bluetooth proxy is not detecting the lock. Verify the lock is within BLE range
of the ESP32 device and that the ESPHome driver has Bluetooth proxy enabled.

**Persistent mode keeps reconnecting** Yale locks only support one BLE
connection. If the Yale app, HomeKit, or another client is connected, the driver
cannot connect. Switch to Poll mode or ensure no other clients are connected.

**Lock/unlock commands are slow** In Poll mode, commands require a full
connection cycle (connect, handshake, command, status, disconnect), which takes
several seconds. For faster response, switch to Persistent mode.

**Door Status not showing** The Door Status property and contact sensor binding
are only created when the lock has DoorSense hardware configured. Not all
Yale/August lock models include DoorSense. If your lock has DoorSense hardware
but Door Status is not appearing, verify that DoorSense is calibrated in the
Yale Access app first.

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
Yale/August locks, you can contact us at
[%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__) or call/text us at
[%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__).

<!-- #else -->

If you have any questions or issues integrating this driver with Control4, you
can file an issue on GitHub:

https://github.com/finitelabs/control4-esphome/issues/new

<a href="https://www.buymeacoffee.com/derek.miller" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>

<!-- #endif -->

<!-- #embed-changelog -->
