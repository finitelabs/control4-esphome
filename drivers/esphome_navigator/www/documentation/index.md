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

<img alt="ESPHome Navigator" src="./images/header.png" width="500"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

> DISCLAIMER: This software is neither affiliated with nor endorsed by either
> Control4 or ESPHome.

This driver makes an ESPHome touch panel a room's remote. The panel shows the
room's favorites, what it can watch and listen to, its lights and scenes, its
shades, its thermostats, and its locks and sensors, and controls them.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Features](#features)
- [Installer Setup](#installer-setup)
  - [Preparing the Panel](#preparing-the-panel)
  - [Adding the Driver](#adding-the-driver)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
    - [Navigator Settings](#navigator-settings)
    - [Weather Settings](#weather-settings)
  - [Connections](#connections)
  - [Programming](#programming)
- [What the Panel Shows](#what-the-panel-shows)
  - [The Home Page](#the-home-page)
  - [The Menu](#the-menu)
  - [Settings on the Panel](#settings-on-the-panel)
  - [Lighting and Shades](#lighting-and-shades)
  - [The Screen Saver](#the-screen-saver)
- [Limitations](#limitations)
- [Custom Firmware](#custom-firmware)
  <!-- #ifdef DRIVERCENTRAL -->
- [Developer Information](#developer-information)

<!-- #endif -->

- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+
- A touch panel running the Control4 Navigator firmware for ESPHome
- ESPHome driver configured and connected to the panel

# <span style="color:#17BCF2">Features</span>

- The room's home screen as the Control4 app shows it: the room's favorites, in
  the same order
- A menu with every group the room has: Watch, Listen, Lighting, Shades, Comfort
  and Security
- Two themes, each with its own pictures: OS 3, like the Control4 app on OS 3,
  and X4, like the Control4 X4 app
- Settings on the panel itself
- Watch and Listen sources started with a touch, and media services browsed on
  the panel with their artwork
- What is playing, with play, pause, skip, volume, mute and room off
- Direction keys for a source that is watched
- Lights and fans with on, off and level, and the room's lighting scenes, for
  the room or for every room of its building, with a filter for what is on
- Shades with open, close, stop and level, as each shade supports, for the room
  or for every room of its building, and the room's shades opened or closed all
  at once
- Thermostats with the modes and setpoints each one supports
- Locks & Sensors, with contacts shown and relays switched
- Experience buttons with their own pictures, which follow each button's state
- Sources with their own icons, and the cover of what is playing
- Everything follows the room: its order, its hidden items and its favorites are
  the ones set in Composer and the Control4 app
- A screen saver with the time, the weather and what is playing
- Programming commands to show the home page or a page, show the screen saver
  and wake the screen, and the panel's own buttons as events for programming

# <span style="color:#17BCF2">Installer Setup</span>

## Preparing the Panel

Flash the panel with the Control4 Navigator firmware and add it to the project
with the ESPHome driver, as any ESPHome device. The firmware is in the `panels`
folder of the ESPHome driver's repository:

https://github.com/finitelabs/control4-esphome/tree/main/panels

## Adding the Driver

1. In Composer Pro, add the ESPHome Navigator driver to the room the panel
   controls.
1. Bind its `ESPHome Device` connection to the `Companion Drivers` connection of
   the panel's ESPHome driver.

The panel shows the room's home page within a few seconds.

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

Displays the current status of the driver. It reads _Connected_ while the panel
is connected to its ESPHome driver, and _Disconnected_ while the panel is
offline or the **ESPHome Device** connection is removed.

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

Sets the logging mode. Default is `Off`.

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

### Navigator Settings

#### Room

The room the panel controls. Leave it empty to control the room the driver is
in.

#### Lock to Room \[ **_No_** | Yes \]

- **No:** the room's name at the top of the home page is underlined. Touching it
  lists the rooms of the room's building, and picking one moves the panel to
  that room until another is picked, Room is set, the driver restarts or
  [Return to Room](#return-to-room--never--after-1-minute--after-5-minutes--after-15-minutes--after-1-hour-)
  takes it back.
- **Yes:** the panel stays in the room it controls.

#### Return to Room \[ **_Never_** | After 1 minute | After 5 minutes | After 15 minutes | After 1 hour \]

How long a panel moved to another room is left untouched before it goes back to
its own room's home page. The panel times it as it times its screen saver, so
any touch starts the wait again. Setting Room takes the panel to that room at
once, and setting Lock to Room to Yes takes it back to its own.

- **Never:** a moved panel stays until another room is picked, Room is set, Lock
  to Room is set to Yes or the driver restarts.

#### Panel Name

The name the panel's firmware asks for. Leave it as it is unless the firmware
was built with another name.

### Weather Settings

The weather the panel's screen saver shows. The screen saver itself is set on
the panel: see [Settings on the Panel](#settings-on-the-panel).

#### Weather Provider \[ None | **_National Weather Service (US only)_** | MET Norway | Pirate Weather | Control4 Weather Station \]

Where the weather comes from:

- **None:** no weather. The panel's screen saver offers the clock only.
- **National Weather Service (US only):** the United States' weather service. It
  needs no account.
- **MET Norway:** the Norwegian Meteorological Institute, for anywhere in the
  world. It needs no account.
- **Pirate Weather:** for anywhere in the world, with a free key from
  https://pirateweather.net.
- **Control4 Weather Station:** the project's Control4 Weather Station driver.

#### Weather Station

The Control4 Weather Station driver the weather is read from. Shown while
Weather Provider is Control4 Weather Station.

#### Weather API Key

Your key from the weather provider. Shown while the provider needs one.

#### Weather Location

Leave it blank for the project's location, set in Composer's project properties.
Or enter a US ZIP code, or a latitude and longitude. Not shown for None, or for
the Control4 Weather Station, which has its own location.

#### Weather Status (read-only)

When the weather was last read, or what keeps it from being read. Off on the
panel means the panel's screen saver is set to show no weather, so none is read.
Not shown for None.

## Connections

### ESPHome Device (consumer)

Bind it to the `Companion Drivers` connection of the panel's ESPHome driver.

## Programming

### Commands

| Command           | Parameters | Description                                                             |
| ----------------- | ---------- | ----------------------------------------------------------------------- |
| Go Home           | -          | Wakes the panel on the room's home page                                 |
| Open Page         | Page       | Wakes the panel on Watch, Listen, Lighting, Shades, Comfort or Security |
| Show Screen Saver | -          | Shows the screen saver, unless it is set to Off on the panel            |
| Wake Screen       | -          | Leaves the screen saver and lights the screen                           |

A panel's own buttons show up on its ESPHome driver as events, so a press can
run any of these, change the room's volume or do anything else in programming.

Open Page shows only the pages the panel's menu shows. For a page the room has
nothing for, it shows the home page.

# <span style="color:#17BCF2">What the Panel Shows</span>

## The Home Page

The home page is the room's favorites, in the order they have in the Control4
app. Add, remove or reorder a favorite in the app and the panel follows. In the
OS 3 theme, a room with no favorites shows its groups. In the X4 theme, the
room's groups sit in a row above its favorites, and the favorites are wide
tiles.

| Favorite                           | What a touch does                                                   |
| ---------------------------------- | ------------------------------------------------------------------- |
| A group                            | Opens it.                                                           |
| A source                           | Starts it and opens the player. A media service opens on its lists. |
| A media service's tab              | Opens the service on that tab.                                      |
| A light, a fan or a lighting scene | Turns it on or off.                                                 |
| A shade or a thermostat            | Opens its page.                                                     |
| A relay                            | Switches it.                                                        |
| A contact                          | Nothing. The tile shows whether it is open.                         |
| An experience button               | Selects it.                                                         |

The room's name is at the top. Where it is underlined, touching it lists the
rooms of the room's building under their floors, and picking one moves the panel
there. Where the project has more than one building, Back from that list lists
the buildings, and picking one lists its rooms. See
[Lock to Room](#lock-to-room--no--yes-) and
[Return to Room](#return-to-room--never--after-1-minute--after-5-minutes--after-15-minutes--after-1-hour-).

While the room has something on, a bar along the bottom of the room's page,
Watch and Listen shows what is playing: the title with the artist under it, and
its cover. A new song shows the source's picture until its cover arrives. When a
source does not say what it plays, the bar shows the source's name and picture.
A touch on it opens the player, which has the room's power button. Lighting,
Shades, Comfort and Security leave the bar out to keep the screen for their
devices.

## The Menu

The menu button on the home page lists every group the room has. A group is left
out when the room has nothing for it.

| Group    | What it holds                                                           |
| -------- | ----------------------------------------------------------------------- |
| Watch    | The room's video sources and the experience buttons filed under Watch.  |
| Listen   | The room's audio sources and the experience buttons filed under Listen. |
| Lighting | The room's lights and fans, and its lighting scenes.                    |
| Shades   | The room's shades.                                                      |
| Comfort  | The room's thermostats and the experience buttons filed under Comfort.  |
| Security | Locks & Sensors, and the experience buttons filed under Security.       |

Each group shows a picture in the theme's style. Watch, Listen and Lighting
light up while the room has something on in them, and Shades while a shade is
open. Comfort, and each thermostat, shows a dial with the temperature in the
middle: its ring is in the mode's color, bright while it heats or cools and dim
while it waits.

The items of each group are the ones the room lists in Composer, in the same
order. Hide one from the room's Navigator settings and it leaves the panel too.

Watch, Listen, Comfort and Security show their sources and experience buttons as
tiles, each with the picture its driver gives it. An experience button's picture
follows its state.

The menu ends with Settings. See
[Settings on the Panel](#settings-on-the-panel).

## Settings on the Panel

Settings, at the end of the menu, holds the panel's own settings. They are set
on the panel, not in Composer, and the driver keeps them through restarts and
updates.

#### Tile Status \[ **_On_** | Off \]

- **On:** tiles show their status under their names.
- **Off:** tiles show their names only. Lists still show each row's status.

#### Theme [ OS 3 | X4 ]

- **OS 3:** the look of the Control4 app on OS 3: dark tiles, with Control4's
  pictures for the groups, devices, thermostats and sources.
- **X4:** the look of the Control4 X4 app: a colored background, line pictures
  throughout, the room's groups in a row on the home page, favorites as wide
  tiles, and a slider in the row of each light and shade with a level.

In both, the pictures a driver gives its sources and experience buttons show in
place of the theme's.

Until a theme is picked, the panel is drawn in X4 on a controller running OS 4
or later, and in OS 3 on an earlier one.

#### Accent Color \[ **_Theme_** | Blue | Green | Yellow | Orange | Red | Purple | White \]

The color the panel marks what is on and what is chosen with: a lit light, the
source playing, the volume bar. **Theme** is the theme's own: blue for OS 3,
white for X4.

#### Screen Saver \[ Off | Clock | **_Clock and Weather_** \]

What the panel shows when it is left alone:

- **Off:** nothing. The panel stays on its page.
- **Clock:** the time and the date.
- **Clock and Weather:** the time, the date and the weather. Offered while the
  driver's [Weather Provider](#weather-settings) is set. With it set to None,
  the screen saver shows the clock.

See [The Screen Saver](#the-screen-saver).

#### Screen Saver After \[ 1 minute | **_2 minutes_** | 5 minutes | 10 minutes \]

How long the panel is left alone before the screen saver shows. Not listed while
Screen Saver is Off.

#### Rotation \[ **_0°_** | 90° | 180° | 270° \]

How far the screen is turned clockwise, for a panel mounted on its side or
upside down. Touches turn with the screen. The panel starts up turned, before it
reaches the controller.

#### Calibrate Touch

Lines up the panel's touches with its screen, for a panel whose touches land
beside what was aimed at. Touch the center of each of the five targets in turn.
The panel then takes touches the new way, and Keep must be touched within 10
seconds to use it. Otherwise the panel goes back to taking touches as before.
Cancel leaves without a change. Reset, shown once a calibration is kept, goes
back to touches as the touch screen reads them.

The panel keeps its calibration itself, through restarts, for the rotation it
was made at. Calibrate again after changing Rotation.

## Lighting and Shades

Lighting has a tab for the room's lights and one for its scenes. In a room with
more than one light, All Off, at the top of the lights, turns off the room's
lights. A light that is on shows its bulb in the light's color, or white for a
light without color. In the X4 theme, each light and shade with a level has a
slider in its row. Drag the knob with the level in it to change the level; the
rest of the row scrolls the list.

In a room with more than one shade, All Open and All Closed, at the top of the
shades, open or close every shade in the room.

Lighting and Shades list the room's devices or those of every room in the room's
building:

| Control | What it does                                                    |
| ------- | --------------------------------------------------------------- |
| Room    | Lists the room's lights or shades.                              |
| All     | Lists every room's in the building, under a heading for each.   |
| Filter  | Lists only the lights that are on, or the shades that are open. |

In the OS 3 theme these sit under the title. In the X4 theme they sit along the
bottom.

A long list is shown a part at a time, with More and Previous at its ends.

## The Screen Saver

When the panel is left alone for the time set in
[Screen Saver After](#screen-saver-after--1-minute--2-minutes--5-minutes--10-minutes-),
it shows a large clock and the date, in the project's 12 or 24-hour time. With
Clock and Weather, the weather now shows under them: its picture, the
temperature, a few words for the sky, and today's high and low, in the project's
temperature scale. While the room has something on, what is playing shows too.
Music or a movie with a cover gets it under the clock, with the title, artist
and album beside it, and the weather keeps to one line under the date. Anything
else shows along the bottom, with the source's picture.

The first touch only wakes the panel. It never presses what is under the finger,
but a touch on what is playing wakes the panel on the player.

The weather is read every 30 minutes, or every 5 from a Control4 Weather
Station. Until the first reading, or when the last one is more than 3 hours old,
the screen saver shows the clock and the date only.

Weather from MET Norway is provided by the Norwegian Meteorological Institute
under the Norwegian Licence for Open Government Data (NLOD) 2.0 and Creative
Commons 4.0 BY International. A ZIP code is looked up once with Zippopotam.us,
from GeoNames data under Creative Commons 4.0 BY.

# <span style="color:#17BCF2">Limitations</span>

- Security systems, door locks, cameras and intercom are not shown.
- A favorite the panel has no page for is left off the home page.
- A title and whether it is playing show only for sources that report them to
  Control4.
- The panel shows one room.

# <span style="color:#17BCF2">Custom Firmware</span>

The Control4 Navigator firmware needs nothing from this section.

For firmware of your own, the driver also offers the room as a Home Assistant
media player named `media_player.` followed by the **Panel Name**. A device
imports its state with ESPHome's `homeassistant` sensors.

| Attribute            | Value                                                         |
| -------------------- | ------------------------------------------------------------- |
| (state)              | `off`, `on`, or `playing` and `paused` when Control4 knows it |
| `media_title`        | Title of what is playing                                      |
| `media_artist`       | Artist                                                        |
| `media_album_name`   | Album                                                         |
| `media_content_type` | `video` for a source that is watched, else `music`            |
| `entity_picture`     | Address of the cover art                                      |
| `volume_level`       | Volume, from 0 to 1                                           |
| `is_volume_muted`    | `on` while muted                                              |
| `source`             | Name of the selected source                                   |
| `source_list`        | The room's sources, one name per line                         |
| `supported_features` | Home Assistant's media player feature flags                   |

The device controls the room with `homeassistant.action`, naming the entity in
the action's `entity_id`.

| Action                              | Data              |
| ----------------------------------- | ----------------- |
| `media_player.volume_up`            |                   |
| `media_player.volume_down`          |                   |
| `media_player.volume_set`           | `volume_level`    |
| `media_player.volume_mute`          | `is_volume_muted` |
| `media_player.media_play`           |                   |
| `media_player.media_pause`          |                   |
| `media_player.media_play_pause`     |                   |
| `media_player.media_stop`           |                   |
| `media_player.media_next_track`     |                   |
| `media_player.media_previous_track` |                   |
| `media_player.select_source`        | `source`          |
| `media_player.turn_off`             |                   |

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
