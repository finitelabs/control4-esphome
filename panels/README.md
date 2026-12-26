# Control4 Navigator panels

Firmware that makes an ESPHome touch panel a Control4 room's remote. The
ESPHome Navigator driver on the controller decides what each screen holds; the
panel draws it and sends back what is touched.

| File                               | What it is                                                                  |
| ---------------------------------- | --------------------------------------------------------------------------- |
| `common/navigator.yaml`            | The navigator itself. Every panel includes it.                              |
| `waveshare-touch-lcd-4b.yaml`      | Waveshare ESP32-S3-Touch-LCD-4B: display, touch and backlight               |
| `elecrow-crowpanel-advance-7.yaml` | Elecrow CrowPanel Advance 7.0" (V1.3 to V1.5): display, touch and backlight |
| `installer/`                       | The install page, and the ready-made firmware it installs over USB          |
| `../components`                    | The `control4_navigator` component the navigator is built on                |

## Installing on a supported panel

Open https://esphome.finitelabs.com in Chrome, Edge or Firefox on a computer,
connect the panel with a USB cable and follow the steps. It needs no YAML and no
ESPHome install, and the panel gets its updates from the same address.

## Flashing it with your own YAML

To add to the firmware or change it, write a file for the device that names it,
joins it to Wi-Fi and includes the panel's file, then flash it with ESPHome as
any device.

```yaml
esphome:
  name: living-room-panel

packages:
  panel: github://finitelabs/control4-esphome/panels/waveshare-touch-lcd-4b.yaml@main

wifi:
  ssid: !secret wifi_ssid
  password: !secret wifi_password

api:

ota:
  - platform: esphome
```

## In Composer

1. Add the panel with the ESPHome driver, as any ESPHome device.
1. Add the ESPHome Navigator driver to the room the panel controls, and bind
   its `ESPHome Device` connection to the `Companion Drivers` connection of the
   panel's ESPHome driver.

The Waveshare panel's two side buttons show up on its ESPHome driver as the
`Top Button` and `Bottom Button` events, each with a `press` and a
`long_press`. Program them as any device's events, or bind them to a load as
keypad buttons. Holding the top button for several seconds turns the panel
off; holding the bottom one while the panel powers up starts it for flashing
instead.

## Another panel

A panel needs an ESP32 with a display and a touchscreen that ESPHome's LVGL
supports. Its file sets up that hardware and includes `common/navigator.yaml`;
`waveshare-touch-lcd-4b.yaml` is the pattern.

The file states the screen's size, and the layout is drawn to it. A grid tile
keeps its size in inches, about 1.5 from one tile to the next, so a wider screen
gets more columns; a small screen keeps at least the columns its shape asks for
(three on a square screen, four on a wide one) at smaller tiles. Where the tile
takes more pixels than on a 7" 800x480 screen, the text, icons and spacing are
drawn larger to match, and the fonts are built at that size. In the X4 theme the
home page's favorites are wide tiles, as many to a row as the grid has columns on
a landscape screen and two on a square or portrait one. Lists take two columns
where the screen is wide enough for both. The layout has run at 480x480 and
800x480.

A panel's file gives the display's own width and height and leaves the screen
unturned. The Navigator turns it by the Rotation setting on the panel.

| Substitution           | Default           | What it sets                                            |
| ---------------------- | ----------------- | ------------------------------------------------------- |
| `navigator_name`       | `room`            | The ESPHome Navigator driver's Panel Name               |
| `timezone`             | `America/Chicago` | The clock's time zone                                   |
| `screen_width`         | `480`             | The screen's width in pixels, as it is mounted          |
| `screen_height`        | `480`             | The screen's height in pixels, as it is mounted         |
| `screen_diagonal`      | `0`               | The screen's diagonal in inches; 0 for columns by shape |
| `navigator_tile_pitch` | `1.48`            | A grid tile's pitch in inches                           |
