"""Control4 Navigator: makes an LVGL touch panel a Control4 room's remote.

The ESPHome Navigator driver on the controller builds every screen as a page of
rows; this component draws the page it is given and sends back what is touched.
A page may name pictures by their addresses (an experience button's icon, the
cover of what is playing): they are fetched over HTTP, fitted and kept.
"""

from esphome import automation
import esphome.codegen as cg
from esphome.components import font, runtime_image, time as time_
from esphome.components.http_request import CONF_HTTP_REQUEST_ID, HttpRequestComponent
from esphome.components.lvgl import defines as lvgl_defines
from esphome.components.lvgl.lvcode import LvglComponent
import esphome.config_validation as cv
from esphome.const import CONF_ID, CONF_NAME, CONF_ROTATION, CONF_TIME_ID

CODEOWNERS = ["@derek-miller"]
DEPENDENCIES = ["api", "lvgl", "http_request"]
AUTO_LOAD = ["json"]

CONF_CLOCK_FONT = "clock_font"
CONF_DIAL_FONT = "dial_font"
CONF_ICON_FONT = "icon_font"
CONF_ICON_FONT_LARGE = "icon_font_large"
CONF_ON_WAKE = "on_wake"
CONF_PROTECT_HOTSPOT = "protect_hotspot"
CONF_COLUMNS = "columns"
CONF_COLUMNS_TURNED = "columns_turned"
CONF_SCALE = "scale"
CONF_TEXT_FONT = "text_font"
CONF_TEXT_FONT_LARGE = "text_font_large"
CONF_TEMPERATURE_FONT = "temperature_font"
CONF_SETPOINT_FONT = "setpoint_font"
CONF_SETPOINT_FONT_LARGE = "setpoint_font_large"
CONF_TEXT_FONT_SMALL = "text_font_small"
CONF_WEATHER_FONT = "weather_font"
CONF_X4_TEXT_FONT_SMALL = "x4_text_font_small"
CONF_X4_TEXT_FONT = "x4_text_font"
CONF_X4_TEXT_FONT_LARGE = "x4_text_font_large"

# The fonts the screens are drawn with, and the setter each is given to.
FONTS = {
    CONF_ICON_FONT: "set_icon_font",
    CONF_ICON_FONT_LARGE: "set_icon_font_large",
    CONF_TEXT_FONT_SMALL: "set_text_font_small",
    CONF_TEXT_FONT: "set_text_font",
    CONF_TEXT_FONT_LARGE: "set_text_font_large",
    CONF_CLOCK_FONT: "set_clock_font",
    CONF_TEMPERATURE_FONT: "set_temperature_font",
    CONF_SETPOINT_FONT: "set_setpoint_font",
    CONF_SETPOINT_FONT_LARGE: "set_setpoint_font_large",
    CONF_DIAL_FONT: "set_dial_font",
    CONF_WEATHER_FONT: "set_weather_font",
}

# The X4 theme's words, in its own typeface. Without them the X4 theme
# draws its words in the fonts above.
X4_FONTS = {
    CONF_X4_TEXT_FONT_SMALL: "set_x4_text_font_small",
    CONF_X4_TEXT_FONT: "set_x4_text_font",
    CONF_X4_TEXT_FONT_LARGE: "set_x4_text_font_large",
}

# What the screens are drawn with: LVGL builds only the widgets a
# configuration uses.
LVGL_USES = ("label", "bar", "slider", "arc", "spinner", "flex", "font", "image", "line")

# The kinds of picture a page may name. Their decoders are the ones ESPHome's
# own runtime images use, at the versions it pins.
PICTURE_FORMATS = ("PNG", "JPEG")

control4_navigator_ns = cg.esphome_ns.namespace("control4_navigator")
Navigator = control4_navigator_ns.class_("Navigator", cg.Component)


def _entity_name(value):
    value = cv.string_strict(value)
    if not value or any(c not in "abcdefghijklmnopqrstuvwxyz0123456789_" for c in value):
        raise cv.Invalid("Use lowercase letters, digits and underscores only")
    return value


def _uses_lvgl(config):
    lvgl_defines.add_lv_use(*LVGL_USES)
    # A picture is kept as RGB565 with a plane of alpha.
    lvgl_defines.add_define("LV_DRAW_SW_SUPPORT_RGB565A8", "1")
    # The screen can be turned from the panel's settings, which LVGL allows only
    # when told at build time.
    lvgl_defines.get_options()[CONF_ROTATION] = True
    fonts = lvgl_defines.get_esphome_fonts_used()
    for name in FONTS:
        fonts.add(config[name])
    for name in X4_FONTS:
        if name in config:
            fonts.add(config[name])
    return config


CONFIG_SCHEMA = cv.All(
    cv.Schema(
        {
            cv.GenerateID(): cv.declare_id(Navigator),
            cv.Optional(CONF_NAME, default="room"): _entity_name,
            cv.Optional(CONF_SCALE, default=1.0): cv.float_range(min=0.5, max=4.0),
            cv.Optional(CONF_COLUMNS, default=3): cv.int_range(min=1, max=12),
            cv.Optional(CONF_COLUMNS_TURNED): cv.int_range(min=1, max=12),
            cv.Optional(CONF_TIME_ID): cv.use_id(time_.RealTimeClock),
            cv.GenerateID(CONF_HTTP_REQUEST_ID): cv.use_id(HttpRequestComponent),
            cv.GenerateID(lvgl_defines.CONF_LVGL_ID): cv.use_id(LvglComponent),
            **{cv.Required(name): cv.use_id(font.Font) for name in FONTS},
            **{cv.Optional(name): cv.use_id(font.Font) for name in X4_FONTS},
            # Gives the fallback hotspot a new password at every start, which only the screen shows.
            cv.Optional(CONF_PROTECT_HOTSPOT, default=False): cv.boolean,
            cv.Optional(CONF_ON_WAKE): automation.validate_automation(single=True),
        }
    ).extend(cv.COMPONENT_SCHEMA),
    _uses_lvgl,
)


async def to_code(config):
    var = cg.new_Pvariable(config[CONF_ID])
    await cg.register_component(var, config)
    cg.add_define("USE_API_HOMEASSISTANT_STATES")
    cg.add_define("USE_API_HOMEASSISTANT_SERVICES")
    cg.add(var.set_name(config[CONF_NAME]))
    cg.add(var.set_scale(config[CONF_SCALE]))
    cg.add(var.set_columns(config[CONF_COLUMNS], config.get(CONF_COLUMNS_TURNED, config[CONF_COLUMNS])))
    if CONF_TIME_ID in config:
        cg.add(var.set_time(await cg.get_variable(config[CONF_TIME_ID])))
    cg.add(var.set_http(await cg.get_variable(config[CONF_HTTP_REQUEST_ID])))
    cg.add(var.set_lvgl(await cg.get_variable(config[lvgl_defines.CONF_LVGL_ID])))
    for name in PICTURE_FORMATS:
        runtime_image.enable_format(name)
    for name, setter in FONTS.items():
        cg.add(getattr(var, setter)(await cg.get_variable(config[name])))
    for name, setter in X4_FONTS.items():
        if name in config:
            cg.add(getattr(var, setter)(await cg.get_variable(config[name])))
    if config[CONF_PROTECT_HOTSPOT]:
        cg.add(var.protect_hotspot())
    if on_wake := config.get(CONF_ON_WAKE):
        await automation.build_automation(var.get_wake_trigger(), [], on_wake)
