# Control4 Navigator panels

Firmware that makes an ESPHome touch panel a Control4 room's remote. The
ESPHome Navigator driver on the controller decides what each screen holds; the
panel draws it and sends back what is touched.

| File                           | What it is                                                    |
| ------------------------------ | ------------------------------------------------------------- |
| `common/navigator.yaml`        | The navigator itself. Every panel includes it.                |
| `waveshare-touch-lcd-4b.yaml`  | Waveshare ESP32-S3-Touch-LCD-4B: display, touch and backlight |
| `../components`                | The `control4_navigator` component the navigator is built on  |

## Flashing a supported panel

Write a file for the device that names it, joins it to Wi-Fi and includes the
panel's file, then flash it with ESPHome as any device.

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
`waveshare-touch-lcd-4b.yaml` is the pattern. The screens are laid out for
480x480 and have been run at that size only.

| Substitution     | Default           | What it sets                                         |
| ---------------- | ----------------- | ---------------------------------------------------- |
| `navigator_name` | `room`            | The ESPHome Navigator driver's Panel Name            |
| `timezone`       | `America/Chicago` | The clock's time zone                                |
