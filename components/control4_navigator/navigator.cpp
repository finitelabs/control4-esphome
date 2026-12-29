#include "navigator.h"

#include <algorithm>
#include <cmath>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <utility>

// LVGL's own list of the pictures it has decoded, which lvgl.h leaves out.
#include "misc/cache/instance/lv_image_cache.h"

#include "esphome/components/api/api_server.h"
#include "esphome/components/json/json_util.h"
#include "esphome/core/hal.h"
#include "esphome/core/helpers.h"
#include "esphome/core/log.h"

#ifdef USE_WIFI
#include "esphome/components/wifi/wifi_component.h"
#endif

#ifdef USE_ESP32
#include <esp_heap_caps.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#endif

namespace esphome::control4_navigator {

static const char *const TAG = "control4_navigator";
static const char *const DUMP = "dump";

// A panel draws in 16-bit color, where a gray off its steps turns green, so every flat color here is one a panel shows
// exactly. The wallpaper blends its corners' colors, dithered (see `paint_backdrop_`).
// OS 3: a background of 1D1D1D down to black on every page, with opaque buttons light enough to stand off its top.
// X4: two wallpapers. A room's home page has the room's, navy at the left, violet at the top right and light
// blue at the bottom right; the pages under it have the theme's own, near black at the left, plum at the top right and
// teal at the bottom right. Its cards are black at 60% and its group pills near solid black, its words white and gray.
// In both the sign that a touch was taken is close to the surface it turns on, so that it is seen without calling for
// the eye.
static constexpr Palette OS3 = {
    .wall_top_left = 0x1D1D1D,
    .wall_top_right = 0x1D1D1D,
    .wall_bottom_left = 0x000000,
    .wall_bottom_right = 0x000000,
    .deep_top_left = 0x1D1D1D,
    .deep_top_right = 0x1D1D1D,
    .deep_bottom_left = 0x000000,
    .deep_bottom_right = 0x000000,
    .background = 0x000000,
    .surface = 0x303030,
    .pressed = 0x404040,
    .pill = 0x303030,
    .text = 0xFFFFFF,
    .text_soft = 0xB0B0B0,
    .text_faint = 0x787878,
    .track = 0x484848,
    .dot_edge = 0x585858,
    .now_surface = 0x303030,
    .divider = 0x282828,
    .waiting = 0x404040,
    .surface_opa = LV_OPA_COVER,
    .pill_opa = LV_OPA_COVER,
    .radius = 16,
};
static constexpr Palette X4 = {
    .wall_top_left = 0x1A1A3D,
    .wall_top_right = 0x8E57D1,
    .wall_bottom_left = 0x0C3165,
    .wall_bottom_right = 0x1BCAF5,
    .deep_top_left = 0x070D1B,
    .deep_top_right = 0x45345D,
    .deep_bottom_left = 0x071E39,
    .deep_bottom_right = 0x0B5363,
    .background = 0x182840,
    .surface = 0x000000,
    .pressed = 0x383C40,
    .pill = 0x000000,
    .text = 0xFFFFFF,
    .text_soft = 0xE0E4E8,
    .text_faint = 0xA0A4A8,
    .track = 0x505458,
    .dot_edge = 0x586080,
    .now_surface = 0x000000,
    .divider = 0x303438,
    .waiting = 0x8088A8,
    .surface_opa = 153,
    .pill_opa = 214,
    .radius = 16,
};

/// Whether every flat color is on the 16-bit steps (five bits of red, six of green and five of blue), or white, the top
/// one.
static constexpr bool exact(const Palette &palette) {
  for (uint32_t color : {palette.background, palette.surface, palette.pressed, palette.pill, palette.text,
                         palette.text_soft, palette.text_faint, palette.track, palette.dot_edge, palette.now_surface,
                         palette.divider, palette.waiting}) {
    if ((color & 0x070307) != 0 && color != 0xFFFFFF)
      return false;
  }
  return true;
}
static_assert(exact(OS3) && exact(X4), "A palette color is off the 16-bit steps");

static const uint32_t DANGER = 0xE06C5A;
/// An X4 slider's knob: dark and outlined in silver at its lowest level, silver above it.
static const uint32_t KNOB_DARK = 0x202428;
static const uint32_t KNOB_LIT = 0xD8DCE0;

static const Palette *palette_for(const std::string &theme) { return theme == "x4" ? &X4 : &OS3; }

/// The factor every size below is multiplied by; those sizes are at scale 1.
static float SCALE = 1.0f;
/// A size given at scale 1, in pixels at this panel's scale.
static int32_t px(int32_t size) { return (int32_t) std::lround(size * SCALE); }
/// A grid page's columns, which common/navigator.yaml works out for the screen as mounted and turned a quarter.
static int32_t GRID_COLUMNS = 3;
static int32_t HEADER = 60;
/// The line under a title that can be touched, and how far below the words it sits.
static int32_t TITLE_LINE = 2;
static int32_t TITLE_LINE_GAP = 6;
static int32_t GAP = 12;
static int32_t NOW_BAR = 64;
/// The square of what is playing's cover, or its source's picture: on the bottom bar, along the bottom of the screen
/// saver, and under its clock.
static int32_t NOW_PICTURE = 44;
static int32_t SAVER_PICTURE = 56;
static int32_t SAVER_COVER = 120;
/// The strip the now-playing bar sits on: the bar, a margin either side of it and the line above.
static int32_t NOW_STRIP = NOW_BAR + 2 * GAP + 2;
static int32_t TRANSPORT = 76;
static int32_t VOLUME_BAR = 64;
/// The transport's buttons at their widest, and its play and pause button.
static int32_t TRANSPORT_BUTTON = 84;
static int32_t TOGGLE_WIDTH = 110;
/// The key pad's keys: the direction pad's width, the sides' width, and the space between keys.
static int32_t KEY_PAD = 76;
static int32_t KEY_SIDE = 92;
static int32_t KEY_GAP = 8;
/// The strip under a page's title, where the page has one.
static int32_t STRIP = 36;
/// The square a row's picture is fitted into: on a tile, and in a list.
static int32_t TILE_PICTURE = 52;
/// The picture on an X4 grid tile.
static int32_t X4_TILE_PICTURE = 40;
static int32_t ROW_PICTURE = 36;
/// A list row's photo, a room's wallpaper, is larger than its other pictures.
static int32_t ROW_PHOTO = 44;
/// The X4 home page's wide tiles and their pictures, and its pills and theirs.
static int32_t WIDE_TILE = 64;
static int32_t WIDE_PICTURE = 40;
static int32_t PILL = 48;
static int32_t PILL_PICTURE = 28;
/// The X4 theme's bar along the bottom of a page, for its scope and filter, and its buttons: with room above and below
/// them, off the screen's edge, and a touch anywhere in the bar's height reaching them.
static int32_t BOTTOM_BAR = 56;
static int32_t BOTTOM_BUTTON = 40;
/// A row's slider in the X4 theme: its row's height, and the knob that carries its level.
static int32_t LEVEL_ROW = 80;
static int32_t LEVEL_TRACK = 3;
/// How far down its row the track's middle runs.
static int32_t LEVEL_TRACK_AT = 56;
static int32_t KNOB_WIDTH = 46;
static int32_t KNOB_HEIGHT = 26;
/// The X4 theme's volume on the player: a broad pill, and the round knob in it that carries the level.
static int32_t VOLUME_TRACK = 44;
static int32_t VOLUME_KNOB = 38;
/// The most a cover's square measures, what it keeps from the screen's edge and what the words keep from it.
static int32_t COVER = 150;
static int32_t COVER_MARGIN = 24;
static int32_t COVER_GAP = 20;

/// How long a touched row or tile shows that it was taken while its device answers (ms).
static const uint32_t PENDING = 4000;
/// The same for a row with no state to wait for: long enough to see that the touch was taken (ms).
static const uint32_t PENDING_ACTION = 1200;
/// A slider keeps the value it was dragged to this long while the room catches up (ms).
static const uint32_t SLIDER_HOLD = 1500;
/// The quickest a held key repeats (ms).
static const uint32_t REPEAT = 200;
/// How long the connection may be gone before the screen says so (ms).
static const uint32_t OFFLINE_AFTER = 3000;
/// How long a controller that just connected gets to send the first page before the screen says the room has no
/// ESPHome Navigator (ms). The first page takes about 3 s, while the controller sets up its connection.
static const uint32_t NAVIGATOR_WAIT = 10000;
/// How long the screen saver waits for the player a touch on it asked for (ms).
static const uint32_t PLAYER_WAIT = 1500;
/// A list left untouched this long gives way to the home page (ms). The player stays.
static const uint32_t IDLE_HOME = 90000;
/// Calibrating touch: how many targets are touched, how far in from the edges the corners' sit, and how wide each is.
static const size_t CALIB_TARGETS = 5;
static int32_t CALIB_INSET = 40;
static int32_t CALIB_CROSS = 41;
static int32_t CALIB_BUTTON = 130;
/// How long the targets wait for a touch before the calibration gives up, and how long a new fit is tried before it
/// is undone unless kept (ms).
static const uint32_t CALIB_IDLE = 30000;
static const uint32_t CALIB_TRY = 10000;
/// A fit is taken only while it stretches each axis this little, and the touches sit this close to it (pixels): a
/// touch far off its target was not aimed at it.
static const float CALIB_SCALE_MIN = 0.8f;
static const float CALIB_SCALE_MAX = 1.25f;
static const float CALIB_SCATTER = 20.0f;

/// The icons the pages name, as glyphs of Material Design Icons. The panel's icon fonts hold these glyphs.
struct Icon {
  const char *name;
  const char *glyph;
};
static const Icon ICONS[] = {
    {"tv", "\U000F0502"},        {"music", "\U000F075A"},      {"bulb", "\U000F0335"},
    {"scene", "\U000F03D8"},     {"thermostat", "\U000F0393"}, {"power", "\U000F0425"},
    {"play", "\U000F040A"},      {"pause", "\U000F03E4"},      {"play_pause", "\U000F040E"},
    {"next", "\U000F04AD"},      {"previous", "\U000F04AE"},   {"volume", "\U000F057E"},
    {"mute", "\U000F0581"},      {"volume_down", "\U000F075E"}, {"volume_up", "\U000F075D"},
    {"left", "\U000F0141"},      {"right", "\U000F0142"},      {"up", "\U000F0143"},
    {"down", "\U000F0140"},      {"home", "\U000F02DC"},       {"menu", "\U000F035C"},
    {"info", "\U000F02FD"},      {"return", "\U000F054D"},     {"guide", "\U000F0503"},
    {"tune", "\U000F062E"},      {"plus", "\U000F0415"},       {"minus", "\U000F0374"},
    {"check", "\U000F012C"},     {"buttons", "\U000F12A8"},    {"heat", "\U000F0238"},
    {"cool", "\U000F0717"},      {"fan", "\U000F0210"},        {"shade", "\U000F00AC"},
    {"lock", "\U000F033E"},      {"water", "\U000F058E"},      {"back", "\U000F004D"},       {"dot", "\U000F09DE"},
    {"more", "\U000F01D8"},      {"stop", "\U000F04DB"},      {"shield", "\U000F068A"},
    {"more_vertical", "\U000F01D9"},
    {"door", "\U000F081A"},      {"switch", "\U000F0521"},    {"filter", "\U000F0236"},
    {"rewind", "\U000F045F"},    {"forward", "\U000F0211"},    {"accent", "\U000F0266"},
    {"clock", "\U000F0150"},     {"timer", "\U000F051B"},     {"swatch", "\U000F0765"},
    {"rotate", "\U000F0475"},   {"touch", "\U000F0741"},     {"backspace", "\U000F0B5C"},
    {"copy", "\U000F018F"},
    // The weather's, in the screen saver's own icon font.
    {"sunny", "\U000F0599"},     {"night", "\U000F0594"},     {"partly-cloudy", "\U000F0595"},
    {"night-partly-cloudy", "\U000F0F31"}, {"cloudy", "\U000F0590"}, {"fog", "\U000F0591"},
    {"rainy", "\U000F0597"},     {"pouring", "\U000F0596"},   {"lightning", "\U000F0593"},
    {"snowy", "\U000F0598"},     {"snowy-rainy", "\U000F067F"},
};

/// The glyph an icon's name stands for, or none.
static const char *find_glyph(const char *name) {
  for (const auto &icon : ICONS) {
    if (strcmp(icon.name, name) == 0)
      return icon.glyph;
  }
  return nullptr;
}

static const char *glyph(const char *name) {
  const char *found = find_glyph(name);
  return found != nullptr ? found : "\U000F09DE";
}

static const char *const DAYS[] = {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
static const char *const MONTHS[] = {"January", "February", "March",     "April",   "May",      "June",
                                     "July",    "August",   "September", "October", "November", "December"};

/// What a touched object stands for, kept in its user data.
enum Control : intptr_t {
  CTL_NONE = 0,
  CTL_BACK,
  CTL_HOME,
  CTL_MENU,
  CTL_ROOMS,
  CTL_NOW,
  CTL_POWER,
  CTL_PLAY,
  CTL_PAUSE,
  CTL_TOGGLE,
  CTL_PREVIOUS,
  CTL_NEXT,
  CTL_MUTE,
  CTL_VOLUME_DOWN,
  CTL_VOLUME_UP,
  CTL_VOLUME,
  CTL_KEY_UP,
  CTL_KEY_DOWN,
  CTL_KEY_LEFT,
  CTL_KEY_RIGHT,
  CTL_KEY_OK,
  CTL_KEY_BACK,
  CTL_KEY_MENU,
  CTL_KEY_INFO,
  CTL_KEY_GUIDE,
  CTL_KEY_CHANNEL_UP,
  CTL_KEY_CHANNEL_DOWN,
  CTL_KEY_REWIND,
  CTL_KEY_FORWARD,
  CTL_SAVER,
  CTL_SAVER_MEDIA,
  CTL_CALIB_KEEP,
  CTL_CALIB_AGAIN,
  CTL_CALIB_CANCEL,
  CTL_CALIB_RESET,
  CTL_QUESTION_YES,
  CTL_QUESTION_NO,
  CTL_CODE_CLEAR,
  CTL_CODE_BACK,
  CTL_CODE_YES,
  CTL_CODE_NO,
  CTL_BYPASS_YES,
  CTL_BYPASS_NO,
  /// One of the source's own buttons, by its place in the page's list.
  CTL_KEY_BUTTON = 0x0800,
  /// A digit of the code's key pad, by its value.
  CTL_CODE_DIGIT = 0x0900,
  /// One of a question's answers, by its place on the card.
  CTL_QUESTION_CHOICE = 0x0A00,
  CTL_ROW = 0x1000,
  CTL_MORE = 0x2000,
  CTL_MINUS = 0x3000,
  CTL_PLUS = 0x4000,
  CTL_SLIDER = 0x5000,
  CTL_ACTION = 0x6000,
  CTL_STRIP = 0x7000,
  /// One of a bar row's choices: the row's place in the page times eight, and the choice's in the row.
  CTL_CHOICE = 0x8000,
  CTL_END = 0x9000,
};

/// The control of a bar row's choice, and back.
static intptr_t choice_control(size_t row, size_t choice) { return CTL_CHOICE + (intptr_t) ((row << 3) | choice); }

/// What the code's key pad types besides a digit: Clear, which takes every digit typed, and the key that takes the last.
static const int CODE_CLEAR = -1;
static const int CODE_BACK = -2;

static const char *media_command(intptr_t control) {
  switch (control) {
    case CTL_PLAY:
      return "media_play";
    case CTL_PAUSE:
      return "media_pause";
    case CTL_TOGGLE:
      return "media_play_pause";
    case CTL_PREVIOUS:
      return "media_previous_track";
    case CTL_NEXT:
      return "media_next_track";
    case CTL_MUTE:
      return "volume_mute";
    case CTL_VOLUME_DOWN:
      return "volume_down";
    case CTL_VOLUME_UP:
      return "volume_up";
    default:
      return nullptr;
  }
}

static const char *key_name(intptr_t control) {
  switch (control) {
    case CTL_KEY_UP:
      return "up";
    case CTL_KEY_DOWN:
      return "down";
    case CTL_KEY_LEFT:
      return "left";
    case CTL_KEY_RIGHT:
      return "right";
    case CTL_KEY_OK:
      return "ok";
    case CTL_KEY_BACK:
      return "back";
    case CTL_KEY_MENU:
      return "menu";
    case CTL_KEY_INFO:
      return "info";
    case CTL_KEY_GUIDE:
      return "guide";
    case CTL_KEY_CHANNEL_UP:
      return "channel_up";
    case CTL_KEY_CHANNEL_DOWN:
      return "channel_down";
    case CTL_KEY_REWIND:
      return "rewind";
    case CTL_KEY_FORWARD:
      return "forward";
    default:
      return nullptr;
  }
}

/// Whether holding a control repeats it.
static bool repeats(intptr_t control) {
  return control == CTL_VOLUME_DOWN || control == CTL_VOLUME_UP || (control >= CTL_KEY_UP && control <= CTL_KEY_RIGHT) ||
         control == CTL_KEY_CHANNEL_UP || control == CTL_KEY_CHANNEL_DOWN || (control >= CTL_MINUS && control < CTL_SLIDER);
}

/// A reading split into its number and what follows it, as `72` and the degree sign.
static std::pair<std::string, std::string> number_and_unit(const std::string &text) {
  size_t end = 0;
  while (end < text.size() && (isdigit((unsigned char) text[end]) || text[end] == '.' || text[end] == '-'))
    end++;
  return {text.substr(0, end), text.substr(end)};
}

/// A setpoint's value as a balloon shows it: whole where its steps are, and to a tenth where they are finer.
static std::string setpoint_text(float value, float step) {
  char text[12];
  snprintf(text, sizeof(text), step < 1.0f ? "%.1f" : "%.0f", value);
  return text;
}

/// Show or hide an object. LVGL redraws an object shown again even when it was never hidden, so one already as asked
/// is left alone: what is set again on every tick would otherwise be redrawn on every tick.
static void set_hidden(lv_obj_t *obj, bool hidden) {
  if (obj == nullptr || lv_obj_has_flag(obj, LV_OBJ_FLAG_HIDDEN) == hidden)
    return;
  if (hidden) {
    lv_obj_add_flag(obj, LV_OBJ_FLAG_HIDDEN);
  } else {
    lv_obj_remove_flag(obj, LV_OBJ_FLAG_HIDDEN);
  }
}

/// Keep a label to one line of a given width, ending in dots when its words do not fit. A label cuts its words
/// only when its height is fixed too.
static void one_line(lv_obj_t *label, int32_t label_width) {
  lv_obj_set_size(label, label_width, lv_font_get_line_height(lv_obj_get_style_text_font(label, LV_PART_MAIN)));
  lv_label_set_long_mode(label, LV_LABEL_LONG_MODE_DOTS);
}

/// How wide words are, on one line in a font.
static int32_t text_width(const char *text, const lv_font_t *font) {
  lv_point_t size;
  lv_text_get_size(&size, text, font, 0, 0, LV_COORD_MAX, LV_TEXT_FLAG_NONE);
  return size.x;
}

/// The line under what is playing: its artist, or else its source where its title is not already the source's name.
static std::string playing_under(const std::string &title, const std::string &source, const std::string &artist) {
  if (!artist.empty())
    return artist;
  return source != title ? source : "";
}

/// A tile's name takes one line when it fits and two when it does not, cut with dots after that.
static void tile_name(lv_obj_t *label, int32_t label_width) {
  const int32_t line = lv_font_get_line_height(lv_obj_get_style_text_font(label, LV_PART_MAIN));
  lv_label_set_long_mode(label, LV_LABEL_LONG_MODE_WRAP);
  lv_obj_set_size(label, label_width, LV_SIZE_CONTENT);
  lv_obj_update_layout(label);
  const bool wraps = lv_obj_get_height(label) > line + line / 2;
  lv_label_set_long_mode(label, LV_LABEL_LONG_MODE_DOTS);
  lv_obj_set_size(label, label_width, wraps ? 2 * line : line);
}

/// Whether an object and everything it sits in is shown.
static bool shown(lv_obj_t *obj) {
  for (; obj != nullptr; obj = lv_obj_get_parent(obj)) {
    if (lv_obj_has_flag(obj, LV_OBJ_FLAG_HIDDEN))
      return false;
  }
  return true;
}

/// Whether a point is on an object that is shown.
static bool on_obj(lv_obj_t *obj, const lv_point_t &point) {
  if (obj == nullptr || !shown(obj))
    return false;
  lv_area_t area;
  lv_obj_get_coords(obj, &area);
  return point.x >= area.x1 && point.x <= area.x2 && point.y >= area.y1 && point.y <= area.y2;
}

static int32_t width() { return lv_display_get_horizontal_resolution(nullptr); }
static int32_t height() { return lv_display_get_vertical_resolution(nullptr); }

static int32_t grid_tile_width() { return (width() - GAP * (GRID_COLUMNS + 1)) / GRID_COLUMNS; }
/// A tile is 3:2, but never shorter than its picture and two lines of name need.
static int32_t TILE_MIN_HEIGHT = 124;
static int32_t grid_tile_height() { return std::max<int32_t>(TILE_MIN_HEIGHT, grid_tile_width() * 2 / 3); }
/// X4 grid pages keep 8% of a wide screen clear either side, and only the edge's gap on a square or upright
/// one, with narrower gaps between their tiles.
static int32_t X4_TILE_GAP = 8;
static int32_t x4_tile_width() {
  const int32_t side = width() > height() ? width() * 8 / 100 : GAP;
  return (width() - 2 * side - X4_TILE_GAP * (GRID_COLUMNS - 1)) / GRID_COLUMNS;
}
/// Their tiles are 3:2 too, but never shorter than a picture and three lines of small words need.
static int32_t X4_TILE_MIN_HEIGHT = 104;
static int32_t x4_tile_height() { return std::max<int32_t>(X4_TILE_MIN_HEIGHT, x4_tile_width() * 2 / 3); }
/// The X4 home page's wide tiles: as many across a wide screen as a grid's tiles, and two across a square or upright
/// one.
static int32_t wide_tile_width() { return width() > height() ? grid_tile_width() : (width() - 3 * GAP) / 2; }
/// The least width a list's row is laid out for: a screen wide enough for two of them has its rows two across.
static int32_t LIST_ROW_MIN = 340;
static int32_t list_columns() { return width() - 3 * GAP >= 2 * LIST_ROW_MIN ? 2 : 1; }
static int32_t list_row_width() { return (width() - GAP * (list_columns() + 1)) / list_columns(); }
/// A thermostat's page: its dial at its largest and the ring around it, its round buttons, and the steps either side
/// of a setpoint.
static int32_t THERMO_DIAL = 280;
static int32_t THERMO_RING = 4;
static int32_t THERMO_BUTTON = 64;
static int32_t THERMO_STEP = 48;
/// A setpoint's balloon on the ring, and its number's dark gray.
static int32_t THERMO_BALLOON = 32;
static const uint32_t BALLOON_TEXT = 0x2D2D2D;
/// In X4 a thermostat's round buttons are the wallpaper lightened, and lighter still under a finger.
static const lv_opa_t ROUND_OPA = 26;
static const lv_opa_t ROUND_PRESSED_OPA = 64;
/// The ring's start and length in degrees, clockwise from the right: open a sixth of the way round at the bottom.
static const int32_t THERMO_FROM = 120;
/// The inner circle's width and the temperature mark's length, in hundredths of the ring's width.
static const int32_t THERMO_INNER = 74;
static const int32_t THERMO_MARK = 5;
static const int32_t THERMO_SWEEP = 300;
/// The ring is drawn in pieces of this many degrees, each in its own color.
static const int32_t THERMO_PIECE = 5;
/// A dial touched rests this long after the last touch, at once after the first while nothing was changed. Its
/// numbers fade and come back in this long while a change is sent.
static const uint32_t THERMO_SETTLE = 3000;
static const uint32_t THERMO_REST = 12500;
static const uint32_t THERMO_PULSE = 500;

/// Set the layout's scale, and multiply every size above by it.
static void scale_layout(float scale) {
  SCALE = scale;
  for (int32_t *size : {&HEADER,        &TITLE_LINE,   &TITLE_LINE_GAP, &GAP,          &NOW_BAR,         &NOW_PICTURE,
                        &SAVER_PICTURE, &SAVER_COVER,  &TRANSPORT,      &VOLUME_BAR,   &TRANSPORT_BUTTON, &TOGGLE_WIDTH,
                        &KEY_PAD,       &KEY_SIDE,     &KEY_GAP,        &STRIP,        &TILE_PICTURE,    &ROW_PICTURE,
                        &ROW_PHOTO,     &X4_TILE_PICTURE, &X4_TILE_GAP,  &X4_TILE_MIN_HEIGHT,
                        &THERMO_DIAL, &THERMO_RING, &THERMO_BUTTON, &THERMO_STEP, &THERMO_BALLOON,
                        &WIDE_TILE,     &WIDE_PICTURE, &PILL,           &PILL_PICTURE, &BOTTOM_BAR,      &BOTTOM_BUTTON,
                        &LEVEL_ROW,     &LEVEL_TRACK,  &LEVEL_TRACK_AT, &KNOB_WIDTH,   &KNOB_HEIGHT,     &COVER,
                        &COVER_MARGIN,  &COVER_GAP,    &CALIB_INSET,    &CALIB_CROSS,  &CALIB_BUTTON,    &TILE_MIN_HEIGHT, &LIST_ROW_MIN,
                        &VOLUME_TRACK,  &VOLUME_KNOB})
    *size = px(*size);
  NOW_STRIP = NOW_BAR + 2 * GAP + px(2);
}

/// Where a calibration target sits: the four corners, then the middle.
static lv_point_t calibration_target(size_t index) {
  const int32_t right = width() - 1 - CALIB_INSET, bottom = height() - 1 - CALIB_INSET;
  switch (index) {
    case 0:
      return {CALIB_INSET, CALIB_INSET};
    case 1:
      return {right, CALIB_INSET};
    case 2:
      return {right, bottom};
    case 3:
      return {CALIB_INSET, bottom};
    default:
      return {width() / 2, height() / 2};
  }
}

/// Fit where touches were aimed against where they were read, on one axis: aimed = read * scale + shift. False when
/// the fit stretches too far or the touches sit too far from it to be trusted.
static bool fit_axis(const float *read, const float *aimed, size_t count, float &scale, float &shift, float &scatter) {
  float sum_read = 0, sum_aimed = 0, sum_squares = 0, sum_products = 0;
  for (size_t i = 0; i < count; i++) {
    sum_read += read[i];
    sum_aimed += aimed[i];
    sum_squares += read[i] * read[i];
    sum_products += read[i] * aimed[i];
  }
  const float n = (float) count, spread = n * sum_squares - sum_read * sum_read;
  if (spread <= 0)
    return false;
  scale = (n * sum_products - sum_read * sum_aimed) / spread;
  shift = (sum_aimed - scale * sum_read) / n;
  float off = 0;
  for (size_t i = 0; i < count; i++) {
    const float miss = aimed[i] - (read[i] * scale + shift);
    off += miss * miss;
  }
  scatter = std::sqrt(off / n);
  return scale >= CALIB_SCALE_MIN && scale <= CALIB_SCALE_MAX && scatter <= CALIB_SCATTER;
}

/// The navigator whose fit the panel's touches are moved by.
static Navigator *touch_owner = nullptr;
/// The player's room between its title and its transport, where the key pad's three lines of keys sit.
static int32_t player_area() { return height() - HEADER - TRANSPORT - VOLUME_BAR - 3 * GAP; }
static int32_t key_line() { return (player_area() - 2 * KEY_GAP) / 3; }

/// Whether a page can take the place of another without its rows being built again.
static bool same_shape(const Page &a, const Page &b) {
  if (a.id != b.id || a.kind != b.kind || a.rows.size() != b.rows.size())
    return false;
  for (size_t i = 0; i < a.rows.size(); i++) {
    const Row &x = a.rows[i], &y = b.rows[i];
    if (x.id != y.id || x.kind != y.kind || x.icon != y.icon || x.more != y.more || x.min != y.min || x.max != y.max ||
        x.sub.empty() != y.sub.empty() || x.image.empty() != y.image.empty() || x.photo != y.photo ||
        (x.level < 0) != (y.level < 0) ||
        x.choices.size() != y.choices.size() || x.values.size() != y.values.size())
      return false;
  }
  return true;
}

/// Whether two pages have the same strip, but for what is on in it.
static bool same_strip(const Page &a, const Page &b) {
  if (a.strip.size() != b.strip.size())
    return false;
  for (size_t i = 0; i < a.strip.size(); i++) {
    const StripItem &x = a.strip[i], &y = b.strip[i];
    if (x.id != y.id || x.label != y.label || x.icon != y.icon || x.right != y.right)
      return false;
  }
  return true;
}

bool Page::offers(const char *control) const {
  for (const auto &offered : this->can) {
    if (offered == control)
      return true;
  }
  return false;
}

bool Page::has_key(const char *key) const {
  for (const auto &offered : this->keys) {
    if (offered == key)
      return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Building blocks
// ---------------------------------------------------------------------------

lv_obj_t *Navigator::box_(lv_obj_t *parent) {
  lv_obj_t *obj = lv_obj_create(parent);
  lv_obj_remove_style_all(obj);
  lv_obj_remove_flag(obj, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_remove_flag(obj, LV_OBJ_FLAG_CLICKABLE);
  return obj;
}

lv_obj_t *Navigator::button_(lv_obj_t *parent, intptr_t control, const std::string &name) {
  lv_obj_t *obj = this->box_(parent);
  lv_obj_add_flag(obj, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_style_radius(obj, px(this->palette_->radius), 0);
  lv_obj_set_style_bg_opa(obj, this->palette_->surface_opa, 0);
  lv_obj_set_style_bg_color(obj, lv_color_hex(this->palette_->surface), 0);
  lv_obj_set_style_bg_color(obj, lv_color_hex(this->palette_->pressed), LV_STATE_PRESSED);
  lv_obj_set_user_data(obj, (void *) control);
  lv_obj_add_event_cb(obj, Navigator::on_event_, LV_EVENT_CLICKED, this);
  if (repeats(control))
    lv_obj_add_event_cb(obj, Navigator::on_event_, LV_EVENT_LONG_PRESSED_REPEAT, this);
  if (!name.empty())
    this->name_(name, obj);
  return obj;
}

lv_obj_t *Navigator::label_(lv_obj_t *parent, const lv_font_t *font, uint32_t color, const char *text) {
  lv_obj_t *obj = lv_label_create(parent);
  lv_obj_set_style_text_font(obj, font, 0);
  lv_obj_set_style_text_color(obj, lv_color_hex(color), 0);
  lv_label_set_text(obj, text);
  return obj;
}

lv_obj_t *Navigator::icon_(lv_obj_t *parent, const char *name, uint32_t color, bool large) {
  const lv_font_t *font = (large ? this->icons_large_ : this->icons_)->get_lv_font();
  return this->label_(parent, font, color, glyph(name));
}

lv_obj_t *Navigator::icon_button_(lv_obj_t *parent, intptr_t control, const std::string &name, const char *icon) {
  lv_obj_t *obj = this->button_(parent, control, name);
  lv_obj_center(this->icon_(obj, icon, this->palette_->text));
  return obj;
}

/// The X4 way back: a narrow chevron as tall as the title's capitals, drawn as two strokes where the icon font's
/// is wide and heavy.
lv_obj_t *Navigator::back_button_(lv_obj_t *parent, intptr_t control, const std::string &name) {
  lv_obj_t *obj = this->button_(parent, control, name);
  const int32_t stroke = std::max<int32_t>(2, px(2)), across = px(7), tall = px(20);
  static lv_point_precise_t points[3];
  points[0] = {(lv_value_precise_t) (across + stroke / 2), (lv_value_precise_t) (stroke / 2)};
  points[1] = {(lv_value_precise_t) (stroke / 2), (lv_value_precise_t) (tall / 2 + stroke / 2)};
  points[2] = {(lv_value_precise_t) (across + stroke / 2), (lv_value_precise_t) (tall + stroke / 2)};
  lv_obj_t *line = lv_line_create(obj);
  lv_obj_remove_style_all(line);
  lv_line_set_points(line, points, 3);
  lv_obj_set_size(line, across + stroke, tall + stroke);
  lv_obj_set_style_line_width(line, stroke, 0);
  lv_obj_set_style_line_rounded(line, true, 0);
  lv_obj_set_style_line_color(line, lv_color_hex(this->palette_->text), 0);
  lv_obj_remove_flag(line, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_center(line);
  return obj;
}

/// Where a picture is drawn once it is held: a square it sits in the middle of, hidden until then.
lv_obj_t *Navigator::picture_(lv_obj_t *parent, int32_t box) {
  lv_obj_t *obj = lv_image_create(parent);
  lv_obj_remove_style_all(obj);
  lv_obj_remove_flag(obj, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_remove_flag(obj, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_set_size(obj, box, box);
  lv_image_set_inner_align(obj, LV_IMAGE_ALIGN_CENTER);
  lv_obj_add_flag(obj, LV_OBJ_FLAG_HIDDEN);
  return obj;
}

lv_obj_t *Navigator::spinner_(lv_obj_t *parent, int32_t size) {
  lv_obj_t *obj = lv_spinner_create(parent);
  lv_obj_remove_style_all(obj);
  lv_obj_remove_flag(obj, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_size(obj, size, size);
  lv_spinner_set_anim_params(obj, 1000, 100);
  lv_obj_set_style_arc_width(obj, px(2), LV_PART_INDICATOR);
  lv_obj_set_style_arc_color(obj, lv_color_hex(this->palette_->waiting), LV_PART_INDICATOR);
  lv_obj_set_style_arc_opa(obj, LV_OPA_COVER, LV_PART_INDICATOR);
  lv_obj_add_flag(obj, LV_OBJ_FLAG_HIDDEN);
  return obj;
}

lv_obj_t *Navigator::slider_(lv_obj_t *parent, intptr_t control, const std::string &name) {
  lv_obj_t *obj = lv_slider_create(parent);
  lv_obj_remove_style_all(obj);
  lv_obj_set_height(obj, px(16));
  lv_obj_set_ext_click_area(obj, px(16));
  lv_obj_set_style_radius(obj, LV_RADIUS_CIRCLE, LV_PART_MAIN);
  lv_obj_set_style_bg_opa(obj, LV_OPA_COVER, LV_PART_MAIN);
  lv_obj_set_style_bg_color(obj, lv_color_hex(this->palette_->track), LV_PART_MAIN);
  lv_obj_set_style_radius(obj, LV_RADIUS_CIRCLE, LV_PART_INDICATOR);
  lv_obj_set_style_bg_opa(obj, LV_OPA_COVER, LV_PART_INDICATOR);
  lv_obj_set_style_bg_color(obj, lv_color_hex(this->accent_), LV_PART_INDICATOR);
  lv_obj_set_style_radius(obj, LV_RADIUS_CIRCLE, LV_PART_KNOB);
  lv_obj_set_style_bg_opa(obj, LV_OPA_COVER, LV_PART_KNOB);
  lv_obj_set_style_bg_color(obj, lv_color_hex(this->palette_->text), LV_PART_KNOB);
  lv_obj_set_style_pad_all(obj, px(7), LV_PART_KNOB);
  lv_obj_set_user_data(obj, (void *) control);
  lv_obj_add_event_cb(obj, Navigator::on_event_, LV_EVENT_RELEASED, this);
  lv_obj_add_event_cb(obj, Navigator::on_event_, LV_EVENT_VALUE_CHANGED, this);
  this->name_(name, obj);
  return obj;
}

lv_obj_t *Navigator::header_(lv_obj_t *parent, lv_obj_t **title) {
  lv_obj_t *header = this->box_(parent);
  lv_obj_set_size(header, lv_pct(100), HEADER);
  lv_obj_align(header, LV_ALIGN_TOP_MID, 0, 0);
  *title = this->label_(header, this->medium_(), this->palette_->text_soft, "");
  one_line(*title, width() - 2 * (px(64) + 2 * GAP));
  lv_obj_set_style_text_align(*title, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_align(*title, LV_ALIGN_CENTER, 0, px(2));
  return header;
}

/// What a font has no glyph for, and the plain words that stand in for it.
struct Stand {
  uint32_t letter;
  const char *plain;
};
static const Stand STANDS[] = {
    {0x2018, "'"}, {0x2019, "'"},    {0x201C, "\""},   {0x201D, "\""},     {0x2013, "-"},
    {0x2014, "-"}, {0x2026, "..."},  {0x00A0, " "},    {0x1F174, "[E]"},   {0x1F172, "[C]"},
};

/// The letter at `at` of UTF-8 text, moving `at` past it. A byte that starts no letter is taken alone.
static uint32_t next_letter(const char *text, uint32_t &at) {
  const uint8_t lead = (uint8_t) text[at++];
  int more = lead >= 0xF0 ? 3 : lead >= 0xE0 ? 2 : lead >= 0xC0 ? 1 : 0;
  uint32_t letter = more == 3 ? lead & 0x07 : more == 2 ? lead & 0x0F : more == 1 ? lead & 0x1F : lead;
  while (more-- > 0 && ((uint8_t) text[at] & 0xC0) == 0x80)
    letter = (letter << 6) | ((uint8_t) text[at++] & 0x3F);
  return letter;
}

/// Whether a font can draw a letter.
static bool draws(const lv_font_t *font, uint32_t letter) {
  lv_font_glyph_dsc_t glyph;
  return lv_font_get_glyph_dsc(font, &glyph, letter, 0);
}

void Navigator::words_(lv_obj_t *label, const std::string &text) {
  const lv_font_t *font = lv_obj_get_style_text_font(label, LV_PART_MAIN);
  std::string shown;
  shown.reserve(text.size());
  const char *raw = text.c_str();
  uint32_t at = 0;
  while (raw[at] != 0) {
    const uint32_t start = at;
    const uint32_t letter = next_letter(raw, at);
    if (letter < 0x80 || draws(font, letter)) {
      shown.append(raw + start, at - start);
      continue;
    }
    // A letter the font lacks is swapped for plain words that say the same, or left out: never drawn as a box.
    for (const auto &stand : STANDS) {
      if (stand.letter == letter)
        shown.append(stand.plain);
    }
  }
  lv_label_set_text(label, shown.c_str());
}

lv_obj_t *Navigator::named_obj_(const std::string &name) {
  auto found = this->named_.find(name);
  return found == this->named_.end() ? nullptr : found->second;
}

// ---------------------------------------------------------------------------
// Setup
// ---------------------------------------------------------------------------

void Navigator::setup() {
  scale_layout(this->scale_);
  this->rotation_pref_ = global_preferences->make_preference<int32_t>(fnv1_hash("control4_navigator.rotation"));
  this->touch_pref_ = global_preferences->make_preference<TouchFit>(fnv1_hash("control4_navigator.touch"));
  if (!this->touch_pref_.load(&this->touch_fit_))
    this->touch_fit_ = TouchFit{};
  this->hook_touch_();
  int32_t rotation = 0;
  if (this->lvgl_ != nullptr && this->rotation_pref_.load(&rotation) && rotation != 0)
    this->lvgl_->set_rotation((int) rotation);
  this->fit_columns_();
  this->palette_ = palette_for(this->theme_);
  this->build_ui_();
  this->pictures_.on_release([this](const lv_image_dsc_t *image) { this->release_picture_(image); });

  api::global_api_server->subscribe_home_assistant_state(this->entity_, optional<std::string>("page"),
                                                        [this](StringRef state) { this->on_page_(state); });
  api::global_api_server->subscribe_home_assistant_state(this->entity_, optional<std::string>("cue"),
                                                        [this](StringRef state) { this->on_cue_(state); });
  this->render_();
}

void Navigator::build_ui_() {
  lv_obj_t *screen = lv_screen_active();
  lv_obj_set_style_bg_color(screen, lv_color_hex(this->palette_->background), 0);
  lv_obj_set_style_bg_opa(screen, LV_OPA_COVER, 0);
  lv_obj_remove_flag(screen, LV_OBJ_FLAG_SCROLLABLE);
  this->paint_backdrop_(this->deep_());

  // The page view: a header, the page's tiles or rows, and what is playing along the bottom of the home page.
  this->nav_ = this->box_(screen);
  lv_obj_set_size(this->nav_, lv_pct(100), lv_pct(100));
  const bool x4 = this->x4_();
  lv_obj_t *header = this->header_(this->nav_, &this->nav_title_);
  this->nav_header_ = header;
  this->nav_back_ =
      x4 ? this->back_button_(header, CTL_BACK, "back") : this->icon_button_(header, CTL_BACK, "back", "back");
  lv_obj_set_size(this->nav_back_, px(64), px(44));
  lv_obj_align(this->nav_back_, LV_ALIGN_LEFT_MID, GAP, 0);
  this->nav_home_ = this->icon_button_(header, CTL_HOME, "home", "home");
  lv_obj_set_size(this->nav_home_, px(64), px(44));
  lv_obj_align(this->nav_home_, LV_ALIGN_RIGHT_MID, -GAP, 0);
  // The home page has the room's menu where the other pages have the way home.
  this->nav_menu_ = this->icon_button_(header, CTL_MENU, "menu", x4 ? "more_vertical" : "menu");
  lv_obj_set_size(this->nav_menu_, px(64), px(44));
  lv_obj_align(this->nav_menu_, LV_ALIGN_RIGHT_MID, -GAP, 0);
  if (x4) {
    // X4 header buttons are glyphs on the wallpaper, with a surface only under a finger.
    for (lv_obj_t *button : {this->nav_back_, this->nav_home_, this->nav_menu_}) {
      lv_obj_set_style_bg_opa(button, LV_OPA_TRANSP, 0);
      lv_obj_set_style_bg_opa(button, this->palette_->surface_opa, LV_STATE_PRESSED);
    }
    // The bar of the pages the app still draws in its older style: black at 90% at the top, fading to nothing.
    lv_obj_set_style_bg_color(header, lv_color_black(), 0);
    lv_obj_set_style_bg_grad_color(header, lv_color_black(), 0);
    lv_obj_set_style_bg_grad_dir(header, LV_GRAD_DIR_VER, 0);
    lv_obj_set_style_bg_main_opa(header, 230, 0);
    lv_obj_set_style_bg_grad_opa(header, LV_OPA_TRANSP, 0);
  }
  // The title takes a touch only where the page lets the panel move to another room.
  lv_obj_set_user_data(this->nav_title_, (void *) CTL_ROOMS);
  lv_obj_add_event_cb(this->nav_title_, Navigator::on_event_, LV_EVENT_CLICKED, this);
  lv_obj_set_ext_click_area(this->nav_title_, px(12));
  lv_obj_set_style_text_color(this->nav_title_, lv_color_hex(this->palette_->text), LV_STATE_PRESSED);
  this->name_("title", this->nav_title_);
  this->nav_title_line_ = this->box_(header);
  lv_obj_set_height(this->nav_title_line_, TITLE_LINE);
  lv_obj_set_style_radius(this->nav_title_line_, TITLE_LINE / 2, 0);
  lv_obj_set_style_bg_opa(this->nav_title_line_, LV_OPA_COVER, 0);
  lv_obj_set_style_bg_color(this->nav_title_line_, lv_color_hex(this->palette_->text_soft), 0);
  lv_obj_add_flag(this->nav_title_line_, LV_OBJ_FLAG_HIDDEN);
  // OS 3 has the time at the left of the home page's header. X4 has it at the right, over the date, with the menu
  // before them.
  this->nav_clock_ = this->label_(header, x4 ? this->small_() : this->medium_(), this->palette_->text_soft, "");
  this->nav_date_ = this->label_(header, this->small_(), this->palette_->text_soft, "");
  if (x4) {
    const int32_t line = lv_font_get_line_height(this->small_());
    lv_obj_align(this->nav_clock_, LV_ALIGN_RIGHT_MID, -(GAP + px(4)), -line / 2);
    lv_obj_align(this->nav_date_, LV_ALIGN_RIGHT_MID, -(GAP + px(4)), line / 2);
    lv_obj_align(this->nav_menu_, LV_ALIGN_RIGHT_MID, -(GAP + this->clock_column_()), 0);
  } else {
    lv_obj_align(this->nav_clock_, LV_ALIGN_LEFT_MID, GAP + px(6), px(2));
  }
  // X4 puts a room's name at the left of its page, with a chevron after it where the room can be changed.
  this->nav_title_more_ = this->icon_(header, "right", this->palette_->text);
  lv_obj_set_user_data(this->nav_title_more_, (void *) CTL_ROOMS);
  lv_obj_add_flag(this->nav_title_more_, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_event_cb(this->nav_title_more_, Navigator::on_event_, LV_EVENT_CLICKED, this);
  lv_obj_set_ext_click_area(this->nav_title_more_, px(12));
  lv_obj_add_flag(this->nav_title_more_, LV_OBJ_FLAG_HIDDEN);

  this->nav_strip_ = this->box_(this->nav_);
  lv_obj_set_size(this->nav_strip_, lv_pct(100), STRIP);
  lv_obj_align(this->nav_strip_, LV_ALIGN_TOP_MID, 0, HEADER);
  lv_obj_add_flag(this->nav_strip_, LV_OBJ_FLAG_HIDDEN);
  if (x4) {
    // X4 tabs sit on a faint band of their own, from edge to edge of the page.
    lv_obj_set_style_bg_opa(this->nav_strip_, LV_OPA_10 / 2, 0);
    lv_obj_set_style_bg_color(this->nav_strip_, lv_color_hex(this->palette_->text), 0);
  }
  this->nav_bottom_ = this->box_(this->nav_);
  lv_obj_set_size(this->nav_bottom_, lv_pct(100), BOTTOM_BAR);
  lv_obj_add_flag(this->nav_bottom_, LV_OBJ_FLAG_HIDDEN);

  this->nav_body_ = this->box_(this->nav_);
  lv_obj_set_width(this->nav_body_, lv_pct(100));
  lv_obj_align(this->nav_body_, LV_ALIGN_TOP_MID, 0, HEADER);
  // LVGL scrolls only what a press lands on or one of its parents. The body takes the presses its rows let through,
  // or a drag on rows that take no touch would land on the screen behind and scroll nothing.
  lv_obj_add_flag(this->nav_body_, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_flag(this->nav_body_, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_set_scroll_dir(this->nav_body_, LV_DIR_VER);
  lv_obj_set_style_bg_opa(this->nav_body_, LV_OPA_50, LV_PART_SCROLLBAR);
  lv_obj_set_style_bg_color(this->nav_body_, lv_color_hex(this->palette_->text_faint), LV_PART_SCROLLBAR);
  lv_obj_set_style_width(this->nav_body_, px(4), LV_PART_SCROLLBAR);
  lv_obj_set_style_radius(this->nav_body_, px(2), LV_PART_SCROLLBAR);
  lv_obj_set_style_pad_right(this->nav_body_, px(3), LV_PART_SCROLLBAR);

  // What is playing sits on its own strip: under a line in OS 3, so that it never reads as a row, and on the
  // wallpaper in X4, whose rows stop short of it.
  this->nav_now_strip_ = this->box_(this->nav_);
  lv_obj_set_size(this->nav_now_strip_, lv_pct(100), NOW_STRIP);
  lv_obj_align(this->nav_now_strip_, LV_ALIGN_BOTTOM_MID, 0, 0);
  if (!x4) {
    lv_obj_set_style_bg_opa(this->nav_now_strip_, LV_OPA_COVER, 0);
    lv_obj_set_style_bg_color(this->nav_now_strip_, lv_color_hex(this->palette_->background), 0);
    lv_obj_set_style_border_side(this->nav_now_strip_, LV_BORDER_SIDE_TOP, 0);
    lv_obj_set_style_border_width(this->nav_now_strip_, px(2), 0);
    lv_obj_set_style_border_color(this->nav_now_strip_, lv_color_hex(this->palette_->divider), 0);
  }
  this->nav_now_ = this->button_(this->nav_now_strip_, CTL_NOW, "now");
  lv_obj_set_size(this->nav_now_, width() - 2 * GAP, NOW_BAR);
  lv_obj_align(this->nav_now_, LV_ALIGN_BOTTOM_MID, 0, -GAP);
  lv_obj_set_style_bg_color(this->nav_now_, lv_color_hex(this->palette_->now_surface), 0);
  this->nav_now_icon_ = this->icon_(this->nav_now_, "play", this->accent_);
  lv_obj_align(this->nav_now_icon_, LV_ALIGN_LEFT_MID, px(18), 0);
  // The cover, or else the source's picture, takes the symbol's place once it is here.
  this->nav_now_picture_ = this->picture_(this->nav_now_, NOW_PICTURE);
  lv_obj_align(this->nav_now_picture_, LV_ALIGN_LEFT_MID, px(10), 0);
  // The title, and its artist under it.
  const int32_t now_left = px(10) + NOW_PICTURE + GAP, now_width = width() - 2 * GAP - now_left - px(44);
  lv_obj_t *now_words = this->box_(this->nav_now_);
  lv_obj_set_size(now_words, now_width, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(now_words, LV_FLEX_FLOW_COLUMN);
  lv_obj_align(now_words, LV_ALIGN_LEFT_MID, now_left, 0);
  this->nav_now_title_ = this->label_(now_words, this->medium_(), this->palette_->text, "");
  one_line(this->nav_now_title_, now_width);
  this->nav_now_under_ = this->label_(now_words, this->small_(), this->palette_->text_soft, "");
  one_line(this->nav_now_under_, now_width);
  lv_obj_set_style_pad_top(this->nav_now_under_, px(2), 0);
  lv_obj_set_height(this->nav_now_under_, lv_font_get_line_height(this->small_()) + px(2));
  lv_obj_align(this->icon_(this->nav_now_, "right", this->palette_->text_faint), LV_ALIGN_RIGHT_MID, -px(10), 0);

  this->build_player_();
  this->build_saver_();

  // Shown over everything while there is no page: no controller to ask, or no Navigator driver to send one. It takes
  // no touch.
  this->offline_ = this->box_(lv_layer_top());
  lv_obj_set_size(this->offline_, lv_pct(100), lv_pct(100));
  lv_obj_add_flag(this->offline_, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_style_bg_color(this->offline_, lv_color_hex(this->palette_->background), 0);
  lv_obj_set_style_bg_opa(this->offline_, LV_OPA_COVER, 0);
  this->offline_label_ =
      this->label_(this->offline_, this->medium_(), this->palette_->text_soft, "Connecting to Control4");
  lv_obj_set_style_text_align(this->offline_label_, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_set_width(this->offline_label_, lv_pct(90));
  lv_obj_center(this->offline_label_);
}

/// The wallpaper, blending the palette's corner colors across and down. A panel's 16-bit color has too few steps for a
/// dark gradient, which LVGL draws in bands, so it is drawn here with ordered dithering and shown as a picture behind
/// every view. Without the memory for it, the screen's own flat color stands.
void Navigator::paint_backdrop_(bool deep) {
  this->backdrop_deep_ = deep;
  static const uint8_t BAYER[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};
  const int32_t w = width(), h = height();
  if (this->backdrop_view_ == nullptr) {
    RAMAllocator<uint8_t> allocator;
    this->backdrop_pixels_ = allocator.allocate((size_t) w * h * 2);
    if (this->backdrop_pixels_ == nullptr)
      return;
    this->backdrop_.header.magic = LV_IMAGE_HEADER_MAGIC;
    this->backdrop_.header.cf = LV_COLOR_FORMAT_RGB565;
    this->backdrop_.header.w = w;
    this->backdrop_.header.h = h;
    this->backdrop_.header.stride = w * 2;
    this->backdrop_.data_size = (uint32_t) w * h * 2;
    this->backdrop_.data = this->backdrop_pixels_;
    this->backdrop_view_ = lv_image_create(lv_screen_active());
    lv_obj_remove_flag(this->backdrop_view_, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_move_background(this->backdrop_view_);
    lv_image_set_src(this->backdrop_view_, &this->backdrop_);
  }
  // A quarter turn swaps the screen's sides: the picture keeps its pixels and takes the new shape.
  if (this->backdrop_.header.w != (uint32_t) w) {
    this->backdrop_.header.w = w;
    this->backdrop_.header.h = h;
    this->backdrop_.header.stride = w * 2;
    lv_image_set_src(this->backdrop_view_, &this->backdrop_);
  }
  const Palette &palette = *this->palette_;
  const uint32_t top_left = deep ? palette.deep_top_left : palette.wall_top_left,
                 top_right = deep ? palette.deep_top_right : palette.wall_top_right,
                 bottom_left = deep ? palette.deep_bottom_left : palette.wall_bottom_left,
                 bottom_right = deep ? palette.deep_bottom_right : palette.wall_bottom_right;
  // A channel's level at a point, in 256ths of one of its steps: across the top and the bottom, then down between them.
  // A flat color is cut to its steps the same way.
  auto level = [=](int shift, int32_t steps, int32_t across, int32_t down) {
    auto at = [shift](uint32_t color) { return (int32_t) (color >> shift) & 0xFF; };
    const int32_t top = at(top_left) * 256 + (at(top_right) - at(top_left)) * across;
    const int32_t bottom = at(bottom_left) * 256 + (at(bottom_right) - at(bottom_left)) * across;
    return (top * 256 + (bottom - top) * down) / 256 * steps / 256;
  };
  auto *pixels = reinterpret_cast<uint16_t *>(this->backdrop_pixels_);
  for (int32_t y = 0; y < h; y++) {
    const int32_t down = h > 1 ? y * 256 / (h - 1) : 0;
    for (int32_t x = 0; x < w; x++) {
      const int32_t across = w > 1 ? x * 256 / (w - 1) : 0;
      const int32_t r = level(16, 32, across, down), g = level(8, 64, across, down), b = level(0, 32, across, down);
      const int32_t t = BAYER[y & 3][x & 3] * 16 + 8;
      const int32_t red = std::min<int32_t>((r + t) >> 8, 31), green = std::min<int32_t>((g + t) >> 8, 63),
                    blue = std::min<int32_t>((b + t) >> 8, 31);
      pixels[y * w + x] = (uint16_t) (red << 11 | green << 5 | blue);
    }
  }
  lv_image_cache_drop(&this->backdrop_);
  lv_obj_invalidate(this->backdrop_view_);
}

void Navigator::fit_backdrop_() {
  if (this->backdrop_deep_ != (int8_t) this->deep_())
    this->paint_backdrop_(this->deep_());
  this->show_wallpaper_();
}

/// A room's home page in the X4 look is drawn on the room's wallpaper once it is here, and on the painted one until
/// then. The pages under it keep the painted one.
void Navigator::show_wallpaper_() {
  if (this->backdrop_view_ == nullptr)
    return;
  const lv_image_dsc_t *image = &this->backdrop_;
  if (this->x4_() && !this->deep_() && this->has_page_ && !this->page_.wallpaper.empty()) {
    const Picture *wall = this->pictures_.want_wall(this->page_.wallpaper, width(), height());
    if (wall != nullptr && wall->state == Picture::State::READY)
      image = &wall->image;
  }
  if (lv_image_get_src(this->backdrop_view_) != image)
    lv_image_set_src(this->backdrop_view_, image);
}

/// Every view is built again in the new theme's palette. What pointed into the old ones is let go first; the page
/// draws itself again once it is shown.
void Navigator::rebuild_ui_() {
  this->calibrate_(false);
  this->close_question_();
  this->close_code_(false);
  this->close_bypass_(false);
  const bool offline = this->offline_ != nullptr && shown(this->offline_);
  const bool saving = this->saver_ != nullptr && shown(this->saver_);
  this->named_.clear();
  this->rows_.clear();
  this->strip_.clear();
  this->pending_spinner_ = nullptr;
  this->pill_bar_ = nullptr;
  this->player_volume_pill_ = this->player_volume_fill_ = this->player_volume_knob_ = nullptr;
  this->player_volume_knob_label_ = nullptr;
  lv_obj_delete(this->nav_);
  lv_obj_delete(this->player_);
  lv_obj_delete(this->saver_);
  lv_obj_delete(this->offline_);
  this->saver_sky_text_.clear();
  this->saver_playing_text_.clear();
  this->saver_weather_text_.clear();
  this->cover_ = 0;
  this->player_layout_ = -1;
  this->player_keys_shape_.clear();
  this->nav_built_ = false;
  this->build_ui_();
  set_hidden(this->offline_, !offline);
  this->restyle_accent_();
  this->show_saver_(saving);
}

void Navigator::protect_hotspot() {
#if defined(USE_WIFI) && defined(USE_WIFI_AP)
  // Without l, o, 0 and 1, which are easily misread. 32 of them, so each random byte picks evenly.
  static const char LETTERS[] = "abcdefghijkmnpqrstuvwxyz23456789";
  uint8_t random[10];
  if (!random_bytes(random, sizeof(random)))
    return;
  std::string password;
  for (const uint8_t byte : random)
    password += LETTERS[byte % 32];
  wifi::WiFiAP hotspot = wifi::global_wifi_component->get_ap();
  hotspot.set_password(password);
  wifi::global_wifi_component->set_ap(hotspot);
  this->hotspot_protected_ = true;
#endif
}

std::string Navigator::offline_text_() const {
#ifdef USE_WIFI
  auto *wifi = wifi::global_wifi_component;
  if (wifi->is_connected()) {
    for (const auto &address : wifi->get_ip_addresses()) {
      char ip[network::IP_ADDRESS_BUFFER_SIZE];
      if (address.is_set())
        return std::string("Connecting to Control4\n") + address.str_to(ip);
    }
    return "Connecting to Control4";
  }
#ifdef USE_WIFI_AP
  if (wifi->is_ap_active()) {
    const wifi::WiFiAP hotspot = wifi->get_ap();
    const StringRef name = hotspot.get_ssid();
    std::string text = wifi->has_sta() ? "No Wi-Fi connection.\nTo change the Wi-Fi, connect a phone to\n"
                                       : "Finish the setup in the browser,\nor connect a phone to this Wi-Fi network\n";
    text.append(name.c_str(), name.size());
    // A password set in the YAML is not shown, because it stays valid after this outage.
    if (this->hotspot_protected_) {
      const StringRef password = hotspot.get_password();
      text.append("\nPassword: ").append(password.c_str(), password.size());
    }
    return text;
  }
#endif
  return "Connecting to Wi-Fi";
#else
  return "Connecting to Control4";
#endif
}

void Navigator::dump_config() {
  ESP_LOGCONFIG(TAG, "Control4 Navigator:");
  ESP_LOGCONFIG(TAG, "  Entity: %s", this->entity_.c_str());
  if (this->lvgl_ != nullptr)
    ESP_LOGCONFIG(TAG, "  Rotation: %d", (int) this->lvgl_->get_rotation());
  const TouchFit &fit = this->touch_fit_;
  if (fit.rotation >= 0)
    ESP_LOGCONFIG(TAG, "  Touch fit at %d: x * %.3f %+.1f, y * %.3f %+.1f", (int) fit.rotation, fit.scale_x,
                  fit.shift_x, fit.scale_y, fit.shift_y);
}

void Navigator::loop() {
  // Pictures are fetched and decoded a little on every pass.
  if (this->pictures_.loop(this->is_connected()))
    this->draw_pictures_();
  const uint32_t now = millis();
  if (now - this->last_tick_ < 250)
    return;
  this->last_tick_ = now;
  this->tick_thermo_(now);

  const bool connected = this->is_connected();
  const bool covered = !lv_obj_has_flag(this->offline_, LV_OBJ_FLAG_HIDDEN);
  if (connected != this->was_connected_) {
    this->was_connected_ = connected;
    this->connection_changed_at_ = now;
  }
  std::string cover;
  if (!connected && now - this->connection_changed_at_ > OFFLINE_AFTER) {
    cover = this->offline_text_();
  } else if (connected && !this->has_page_ && now - this->connection_changed_at_ > NAVIGATOR_WAIT) {
    cover = "Add the ESPHome Navigator driver\nto this room.";
  }
  if (!cover.empty()) {
    if (this->has_page_) {
      // Whatever was shown is stale now, and the controller sends it again when it is back.
      this->has_page_ = false;
      this->render_();
    }
    if (cover != lv_label_get_text(this->offline_label_))
      lv_label_set_text(this->offline_label_, cover.c_str());
    set_hidden(this->offline_, false);
  } else if (connected && covered && this->has_page_) {
    this->render_();
    set_hidden(this->offline_, true);
  }

  // A wall panel is walked up to: left on a list, it goes back to where the next person expects it.
  if (connected && this->has_page_ && lv_display_get_inactive_time(nullptr) > IDLE_HOME &&
      now - this->idle_home_at_ > IDLE_HOME) {
    if (this->page_.kind != "player" && this->page_.id != "home") {
      this->idle_home_at_ = now;
      this->send_("home");
    }
  }

  // Left alone that long in another room, the panel asks the driver to take it back to its own.
  const uint32_t return_after = this->page_.return_after * 1000;
  if (connected && this->has_page_ && return_after > 0 && lv_display_get_inactive_time(nullptr) > return_after &&
      now - this->return_at_ > return_after) {
    this->return_at_ = now;
    this->send_("return");
  }

  // Left alone long enough, the panel shows the screen saver until it is touched.
  const uint32_t after = this->page_.saver.after;
  this->tick_calibration_(now);
  // A player that does not come in time is not waited for.
  if (this->saver_waits_ && now - this->saver_waits_at_ > PLAYER_WAIT) {
    this->saver_waits_ = false;
    this->show_saver_(false);
  }
  if (!connected || !this->has_page_ || after == 0 || this->calib_ != nullptr) {
    this->show_saver_(false);
  } else if (shown(this->saver_)) {
    this->update_saver_();
  } else if (lv_display_get_inactive_time(nullptr) > after * 1000) {
    this->show_saver_(true);
  }

  if (this->released_slider_ != nullptr && now - this->slider_released_at_ >= SLIDER_HOLD)
    this->settle_slider_();

  if (this->pending_spinner_ != nullptr && (int32_t) (now - this->pending_until_) >= 0) {
    set_hidden(this->pending_spinner_, true);
    this->pending_spinner_ = nullptr;
  }
  this->update_clock_();
}

bool Navigator::local_time_(ESPTime &out) const {
  if (this->time_ == nullptr)
    return false;
  const Saver &saver = this->page_.saver;
  if (saver.has_offset) {
    const ESPTime utc = this->time_->utcnow();
    if (!utc.is_valid())
      return false;
    out = ESPTime::from_epoch_utc(utc.timestamp + saver.offset);
  } else {
    out = this->time_->now();
  }
  return out.is_valid();
}

void Navigator::update_clock_() {
  ESPTime now;
  if (!this->local_time_(now))
    return;
  char text[16];
  const int hour = now.hour % 12 == 0 ? 12 : now.hour % 12;
  if (this->page_.saver.clock24) {
    snprintf(text, sizeof(text), "%02d:%02d", now.hour, now.minute);
  } else if (this->x4_()) {
    snprintf(text, sizeof(text), "%d:%02d %s", hour, now.minute, now.hour < 12 ? "AM" : "PM");
  } else {
    snprintf(text, sizeof(text), "%d:%02d", hour, now.minute);
  }
  if (strcmp(lv_label_get_text(this->nav_clock_), text) != 0)
    lv_label_set_text(this->nav_clock_, text);
  if (!this->x4_())
    return;
  snprintf(text, sizeof(text), "%.3s %d, %d", MONTHS[(now.month + 11) % 12], now.day_of_month, now.year);
  if (strcmp(lv_label_get_text(this->nav_date_), text) != 0)
    lv_label_set_text(this->nav_date_, text);
}

int32_t Navigator::clock_column_() const {
  return px(8) + std::max(text_width("12:59 PM", this->small_()), text_width("Sep 30, 2026", this->small_()));
}

// ---------------------------------------------------------------------------
// The screen saver
// ---------------------------------------------------------------------------

/// The screen saver, over every view and under the word that the controller is gone: the project's clock and date,
/// the weather and what the room is playing, on the backdrop. Its first touch only wakes the panel, but for one on
/// what is playing, which wakes it on the player.
void Navigator::build_saver_() {
  this->saver_ = this->box_(lv_layer_top());
  lv_obj_set_size(this->saver_, lv_pct(100), lv_pct(100));
  lv_obj_add_flag(this->saver_, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_style_bg_color(this->saver_, lv_color_hex(this->palette_->background), 0);
  lv_obj_set_style_bg_opa(this->saver_, LV_OPA_COVER, 0);
  lv_obj_set_user_data(this->saver_, (void *) CTL_SAVER);
  // A press wakes the panel at once; the click a tap sends does the same.
  lv_obj_add_event_cb(this->saver_, Navigator::on_event_, LV_EVENT_PRESSED, this);
  lv_obj_add_event_cb(this->saver_, Navigator::on_event_, LV_EVENT_CLICKED, this);
  this->name_("saver", this->saver_);
  lv_obj_add_flag(this->saver_, LV_OBJ_FLAG_HIDDEN);
  if (this->backdrop_view_ != nullptr) {
    lv_obj_t *backdrop = lv_image_create(this->saver_);
    lv_obj_remove_flag(backdrop, LV_OBJ_FLAG_CLICKABLE);
    lv_image_set_src(backdrop, &this->backdrop_);
  }

  // A label that keeps to one line no wider than its words or a width, with room above it.
  auto line = [this](lv_obj_t *parent, const lv_font_t *font, uint32_t color, int32_t most, int32_t above = 0) {
    lv_obj_t *label = this->label_(parent, font, color, "");
    lv_obj_set_style_pad_top(label, above, 0);
    lv_obj_set_height(label, lv_font_get_line_height(font) + above);
    lv_obj_set_style_max_width(label, most, 0);
    lv_label_set_long_mode(label, LV_LABEL_LONG_MODE_DOTS);
    return label;
  };

  // What has no cover of its own sits along the bottom, with the source's picture, and the rest in the middle of
  // what is left.
  this->saver_playing_ = this->box_(this->saver_);
  lv_obj_set_size(this->saver_playing_, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(this->saver_playing_, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(this->saver_playing_, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_set_style_pad_column(this->saver_playing_, px(10), 0);
  lv_obj_align(this->saver_playing_, LV_ALIGN_BOTTOM_MID, 0, -2 * GAP);
  this->saver_playing_icon_ = this->icon_(this->saver_playing_, "music", this->accent_);
  this->saver_playing_picture_ = this->picture_(this->saver_playing_, SAVER_PICTURE);
  lv_obj_t *playing_words = this->box_(this->saver_playing_);
  lv_obj_set_size(playing_words, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(playing_words, LV_FLEX_FLOW_COLUMN);
  const int32_t playing_most = width() - 4 * GAP - SAVER_PICTURE - px(10);
  this->saver_playing_title_ = line(playing_words, this->medium_(), this->palette_->text, playing_most);
  this->saver_playing_under_ = line(playing_words, this->small_(), this->palette_->text_soft, playing_most, px(2));
  lv_obj_add_flag(this->saver_playing_, LV_OBJ_FLAG_HIDDEN);

  // What has a cover shows it under the clock, beside its title, artist and album.
  this->saver_cover_ = this->box_(this->saver_);
  lv_obj_set_size(this->saver_cover_, width() - 4 * GAP, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(this->saver_cover_, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(this->saver_cover_, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_set_style_pad_column(this->saver_cover_, 2 * GAP, 0);
  lv_obj_align(this->saver_cover_, LV_ALIGN_BOTTOM_MID, 0, -4 * GAP);
  lv_obj_t *frame = this->box_(this->saver_cover_);
  lv_obj_set_size(frame, SAVER_COVER, SAVER_COVER);
  this->saver_cover_icon_ = this->icon_(frame, "music", this->accent_, true);
  lv_obj_center(this->saver_cover_icon_);
  this->saver_cover_picture_ = this->picture_(frame, SAVER_COVER);
  lv_obj_center(this->saver_cover_picture_);
  lv_obj_t *cover_words = this->box_(this->saver_cover_);
  lv_obj_set_size(cover_words, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(cover_words, LV_FLEX_FLOW_COLUMN);
  const int32_t cover_most = width() - 6 * GAP - SAVER_COVER;
  this->saver_cover_title_ = line(cover_words, this->large_(), this->palette_->text, cover_most);
  this->saver_cover_artist_ = line(cover_words, this->medium_(), this->palette_->text_soft, cover_most, px(4));
  this->saver_cover_album_ = line(cover_words, this->small_(), this->palette_->text_faint, cover_most, px(4));
  lv_obj_add_flag(this->saver_cover_, LV_OBJ_FLAG_HIDDEN);
  for (lv_obj_t *media : {this->saver_playing_, this->saver_cover_}) {
    lv_obj_add_flag(media, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_set_user_data(media, (void *) CTL_SAVER_MEDIA);
    lv_obj_add_event_cb(media, Navigator::on_event_, LV_EVENT_PRESSED, this);
    lv_obj_add_event_cb(media, Navigator::on_event_, LV_EVENT_CLICKED, this);
  }
  this->name_("saver_media", this->saver_cover_);

  lv_obj_t *column = this->box_(this->saver_);
  this->saver_column_ = column;
  lv_obj_set_size(column, lv_pct(100), LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(column, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_flex_align(column, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_align(column, LV_ALIGN_CENTER, 0, -NOW_BAR / 2);

  const lv_font_t *clock_font = this->clock_font_->get_lv_font();
  lv_obj_t *clock = this->box_(column);
  lv_obj_set_size(clock, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(clock, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(clock, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_END, LV_FLEX_ALIGN_END);
  this->saver_clock_ = this->label_(clock, clock_font, this->palette_->text, "");
  // AM or PM sits on the clock's baseline, beside it.
  this->saver_ampm_ = this->label_(clock, this->large_(), this->palette_->text_soft, "");
  lv_obj_set_style_pad_left(this->saver_ampm_, px(10), 0);
  lv_obj_set_style_pad_bottom(this->saver_ampm_, clock_font->base_line - this->large_()->base_line, 0);
  this->saver_date_ = this->label_(column, this->large_(), this->palette_->text_soft, "");
  this->saver_weather_line_ = line(column, this->large_(), this->palette_->text_soft, width() - 4 * GAP, GAP);
  lv_obj_add_flag(this->saver_weather_line_, LV_OBJ_FLAG_HIDDEN);

  this->saver_weather_ = this->box_(column);
  lv_obj_set_size(this->saver_weather_, lv_pct(100), LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(this->saver_weather_, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_flex_align(this->saver_weather_, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_set_style_pad_top(this->saver_weather_, 3 * GAP, 0);
  lv_obj_t *now = this->box_(this->saver_weather_);
  lv_obj_set_size(now, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(now, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(now, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_set_style_pad_column(now, 2 * GAP, 0);
  this->saver_weather_icon_ = this->label_(now, this->weather_font_->get_lv_font(), this->palette_->text, "");
  this->saver_temperature_ =
      this->label_(now, this->temperature_font_->get_lv_font(), this->palette_->text, "");
  this->saver_sky_ = this->label_(this->saver_weather_, this->large_(), this->palette_->text_soft, "");
  one_line(this->saver_sky_, width() - 4 * GAP);
  lv_obj_set_style_text_align(this->saver_sky_, LV_TEXT_ALIGN_CENTER, 0);
  this->saver_range_ = this->label_(this->saver_weather_, this->medium_(), this->palette_->text_faint, "");
  lv_obj_set_style_pad_top(this->saver_range_, px(4), 0);
  lv_obj_add_flag(this->saver_weather_, LV_OBJ_FLAG_HIDDEN);
}

/// The screen saver's words, from the page and the clock. Each is set only when it changes.
void Navigator::update_saver_() {
  const Saver &saver = this->page_.saver;
  auto set = [](lv_obj_t *label, const char *text) {
    if (strcmp(lv_label_get_text(label), text) != 0)
      lv_label_set_text(label, text);
  };
  ESPTime now;
  if (this->local_time_(now)) {
    char text[40];
    if (saver.clock24) {
      snprintf(text, sizeof(text), "%02d:%02d", now.hour, now.minute);
    } else {
      snprintf(text, sizeof(text), "%d:%02d", now.hour % 12 == 0 ? 12 : now.hour % 12, now.minute);
    }
    set(this->saver_clock_, text);
    set(this->saver_ampm_, saver.clock24 ? "" : now.hour < 12 ? "AM" : "PM");
    snprintf(text, sizeof(text), "%s, %s %d", DAYS[(now.day_of_week + 6) % 7], MONTHS[(now.month + 11) % 12],
             now.day_of_month);
    set(this->saver_date_, text);
  } else {
    set(this->saver_clock_, "");
    set(this->saver_ampm_, "");
    set(this->saver_date_, "");
  }
  set_hidden(this->saver_ampm_, saver.clock24);

  // A cover takes the bottom of the screen, and the weather then keeps to one line under the date.
  const bool cover = !saver.playing_title.empty() && !saver.playing_art.empty();
  set_hidden(this->saver_weather_, !saver.has_weather || cover);
  set_hidden(this->saver_weather_line_, !saver.has_weather || !cover);
  // Placing it again redraws it, so it is placed only when the cover comes or goes.
  if (this->saver_column_covered_ != (int8_t) cover) {
    this->saver_column_covered_ = (int8_t) cover;
    lv_obj_align(this->saver_column_, cover ? LV_ALIGN_TOP_MID : LV_ALIGN_CENTER, 0, cover ? 3 * GAP : -NOW_BAR / 2);
  }
  if (saver.has_weather) {
    const char *icon = find_glyph(saver.icon.c_str());
    set(this->saver_weather_icon_, icon != nullptr ? icon : "");
    set_hidden(this->saver_weather_icon_, icon == nullptr);
    char text[48];
    snprintf(text, sizeof(text), "%d\u00B0", saver.temperature);
    set(this->saver_temperature_, text);
    if (this->saver_sky_text_ != saver.sky) {
      this->saver_sky_text_ = saver.sky;
      this->words_(this->saver_sky_, saver.sky);
    }
    set_hidden(this->saver_sky_, saver.sky.empty());
    if (saver.has_high && saver.has_low) {
      snprintf(text, sizeof(text), "High %d\u00B0   Low %d\u00B0", saver.high, saver.low);
    } else if (saver.has_high) {
      snprintf(text, sizeof(text), "High %d\u00B0", saver.high);
    } else if (saver.has_low) {
      snprintf(text, sizeof(text), "Low %d\u00B0", saver.low);
    } else {
      text[0] = 0;
    }
    set(this->saver_range_, text);
    set_hidden(this->saver_range_, text[0] == 0);
  }

  if (saver.has_weather && cover) {
    std::string weather = str_sprintf("%d\u00B0", saver.temperature);
    if (!saver.sky.empty())
      weather += "  " + saver.sky;
    if (weather != this->saver_weather_text_) {
      this->saver_weather_text_ = weather;
      this->words_(this->saver_weather_line_, weather);
    }
  }

  const std::string under = playing_under(saver.playing_title, saver.playing_source, saver.playing_artist);
  const std::string playing = saver.playing_title + "\n" + under + "\n" + saver.playing_album;
  if (playing != this->saver_playing_text_) {
    this->saver_playing_text_ = playing;
    auto say = [this](lv_obj_t *label, const std::string &text) {
      this->words_(label, text);
      set_hidden(label, text.empty());
    };
    say(this->saver_playing_title_, saver.playing_title);
    say(this->saver_playing_under_, under);
    say(this->saver_cover_title_, saver.playing_title);
    say(this->saver_cover_artist_, under);
    say(this->saver_cover_album_, saver.playing_album);
  }
  set_hidden(this->saver_playing_, saver.playing_title.empty() || cover);
  set_hidden(this->saver_cover_, !cover);
  this->draw_saver_pictures_();
}

/// The screen saver's cover, or the source's picture along its bottom.
void Navigator::draw_saver_pictures_() {
  const Saver &saver = this->page_.saver;
  if (shown(this->saver_playing_))
    this->draw_picture_(this->saver_playing_picture_, this->saver_playing_icon_, saver.playing_image, SAVER_PICTURE,
                        false);
  if (shown(this->saver_cover_))
    this->draw_song_cover_(this->saver_cover_place_,
                           saver.playing_title + "\n" + saver.playing_artist + "\n" + saver.playing_album,
                           this->saver_cover_picture_, this->saver_cover_icon_, saver.playing_art, saver.playing_image,
                           SAVER_COVER, false);
}

void Navigator::show_saver_(bool shown_now) {
  if (this->saver_ == nullptr || shown_now == shown(this->saver_))
    return;
  if (shown_now) {
    this->close_question_();
    this->close_code_(true);
    this->close_bypass_(true);
    this->update_saver_();
  }
  set_hidden(this->saver_, !shown_now);
}

// ---------------------------------------------------------------------------
// The page from the controller
// ---------------------------------------------------------------------------

/// What programming tells the panel beside the page: a cue's name and a count, so that the same cue given twice
/// still changes it. The driver counts afresh when it loads and sends an empty cue when the panel takes its cues, so
/// an empty one forgets the last.
void Navigator::on_cue_(StringRef state) {
  const std::string cue = state.str();
  if (cue.empty()) {
    this->cue_.clear();
    return;
  }
  if (cue == this->cue_)
    return;
  this->cue_ = cue;
  const std::string name = cue.substr(0, cue.find(' '));
  ESP_LOGD(TAG, "Cue '%s'", name.c_str());
  if (name == "saver") {
    // A screen saver that is off stays off.
    if (this->has_page_ && this->page_.saver.after != 0)
      this->show_saver_(true);
  } else if (name == "wake") {
    lv_display_trigger_activity(nullptr);
    this->show_saver_(false);
    this->wake_trigger_.trigger();
  } else {
    ESP_LOGW(TAG, "Unknown cue '%s'", name.c_str());
  }
}

bool Navigator::parse_(StringRef json, Page &page) {
  return json::parse_json(reinterpret_cast<const uint8_t *>(json.c_str()), json.size(), [&page](JsonObject root) -> bool {
    page.id = root["id"] | "";
    page.kind = root["kind"] | "list";
    page.title = root["title"] | "";
    // Each list is named before it is walked: walked straight from `root`, the compiler takes it for a dangling
    // reference.
    const JsonArray rows = root["rows"], strip = root["strip"], can = root["can"], keys = root["keys"];
    const JsonArray buttons = root["buttons"];
    page.rows.reserve(rows.size());
    for (JsonObject item : rows) {
      Row row;
      row.id = item["id"] | "";
      row.kind = item["kind"] | "value";
      row.icon = item["icon"] | "";
      row.label = item["label"] | "";
      row.sub = item["sub"] | "";
      row.text = item["text"] | "";
      row.image = item["image"] | "";
      if (!Pictures::fetchable(row.image))
        row.image.clear();
      row.photo = item["photo"] | false;
      row.badge = item["badge"] | "";
      row.on = item["on"] | false;
      const char *color = item["color"] | "";
      if (color[0] == '#' && strlen(color) == 7)
        row.color = strtol(color + 1, nullptr, 16);
      const char *swatch = item["swatch"] | "";
      if (swatch[0] == '#' && strlen(swatch) == 7)
        row.swatch = strtol(swatch + 1, nullptr, 16);
      row.more = item["more"] | false;
      row.value = item["value"] | 0;
      row.min = item["min"] | 0;
      row.max = item["max"] | 100;
      row.step = item["step"] | 1.0f;
      if (row.step <= 0.0f)
        row.step = 1.0f;
      for (JsonVariant shade : item["ring"].as<JsonArray>()) {
        const char *hex = shade | "";
        if (hex[0] == '#' && strlen(hex) == 7 && row.ring.size() < MAX_RING)
          row.ring.push_back(strtol(hex + 1, nullptr, 16));
      }
      row.sweep = item["sweep"] | false;
      row.level = item["level"].is<int>() ? (item["level"] | 0) : -1;
      row.action = item["action"] | "";
      row.confirm = item["confirm"] | "";
      row.yes = item["yes"] | "";
      const size_t most = row.kind == "bar" ? MAX_BAR : MAX_CHOICES;
      for (JsonObject answer : item["choices"].as<JsonArray>()) {
        Choice choice{answer["id"] | "", answer["label"] | "", answer["on"] | false};
        if (!choice.id.empty() && row.choices.size() < most)
          row.choices.push_back(choice);
      }
      for (JsonObject value : item["values"].as<JsonArray>()) {
        Cell cell{value["text"] | ""};
        const char *tint = value["color"] | "";
        if (tint[0] == '#' && strlen(tint) == 7)
          cell.color = strtol(tint + 1, nullptr, 16);
        if (row.values.size() < MAX_VALUES)
          row.values.push_back(cell);
      }
      page.rows.push_back(std::move(row));
    }
    for (JsonObject item : strip) {
      StripItem entry;
      entry.id = item["id"] | "";
      entry.label = item["label"] | "";
      entry.icon = item["icon"] | "";
      entry.on = item["on"] | false;
      entry.right = strcmp(item["side"] | "left", "right") == 0;
      if (!entry.id.empty())
        page.strip.push_back(entry);
    }
    page.menu = root["menu"] | false;
    page.rooms = root["rooms"] | false;
    const char *accent = root["accent"] | "";
    if (accent[0] == '#' && strlen(accent) == 7)
      page.accent = strtoul(accent + 1, nullptr, 16);
    page.theme = root["theme"] | "os3";
    page.rotation = root["rotation"] | 0;
    page.wallpaper = root["wallpaper"] | "";
    page.clock = root["clock"] | true;
    page.return_after = root["return_after"] | 0;
    JsonObject code = root["code"];
    page.code_id = code["id"] | "";
    page.code_title = code["title"] | "";
    page.code_yes = code["yes"] | "";
    JsonObject bypass = root["bypass"];
    page.bypass_id = bypass["id"] | "";
    page.bypass_title = bypass["title"] | "";
    page.bypass_none = bypass["none"] | "";
    page.bypass_yes = bypass["yes"] | "";
    for (JsonObject zone : bypass["zones"].as<JsonArray>()) {
      if (page.bypass_zones.size() >= MAX_ZONES)
        break;
      page.bypass_zones.push_back({zone["label"] | "", zone["text"] | ""});
    }
    JsonObject now = root["now"];
    page.has_now = !now.isNull();
    page.now_state = now["state"] | "";
    page.now_title = now["title"] | "";
    page.now_image = now["image"] | "";
    page.now_source = now["source"] | "";
    page.now_artist = now["artist"] | "";
    page.now_art = now["art"] | "";
    if (!Pictures::fetchable(page.now_art))
      page.now_art.clear();
    JsonObject media = root["media"];
    page.state = root["state"] | "";
    page.media_title = media["title"] | "";
    page.media_artist = media["artist"] | "";
    page.media_album = media["album"] | "";
    page.media_art = media["art"] | "";
    if (!Pictures::fetchable(page.media_art))
      page.media_art.clear();
    page.media_icon = media["icon"] | "";
    if (!Pictures::fetchable(page.media_icon))
      page.media_icon.clear();
    page.volume = root["volume"] | 0;
    page.muted = root["muted"] | false;
    for (JsonVariant control : can)
      page.can.emplace_back(control | "");
    for (JsonVariant key : keys)
      page.keys.emplace_back(key | "");
    JsonObject saver = root["saver"];
    page.saver.after = saver["after"] | 0;
    page.saver.clock24 = saver["clock24"] | false;
    page.saver.has_offset = saver["offset"].is<int32_t>();
    page.saver.offset = saver["offset"] | 0;
    JsonObject weather = saver["weather"];
    page.saver.has_weather = weather["temperature"].is<int>();
    page.saver.temperature = weather["temperature"] | 0;
    page.saver.has_high = weather["high"].is<int>();
    page.saver.high = weather["high"] | 0;
    page.saver.has_low = weather["low"].is<int>();
    page.saver.low = weather["low"] | 0;
    page.saver.sky = weather["text"] | "";
    page.saver.icon = weather["icon"] | "";
    JsonObject playing = saver["playing"];
    page.saver.playing_title = playing["title"] | "";
    page.saver.playing_source = playing["source"] | "";
    page.saver.playing_image = playing["image"] | "";
    page.saver.playing_artist = playing["artist"] | "";
    page.saver.playing_album = playing["album"] | "";
    page.saver.playing_art = playing["art"] | "";
    if (!Pictures::fetchable(page.saver.playing_art))
      page.saver.playing_art.clear();
    for (JsonObject item : buttons) {
      KeyButton button;
      button.id = item["id"] | "";
      button.label = item["label"] | "";
      if (!button.id.empty() && page.buttons.size() < MAX_KEY_BUTTONS)
        page.buttons.push_back(button);
    }
    return !page.id.empty();
  });
}

void Navigator::on_page_(StringRef state) {
  Page page;
  if (!this->parse_(state, page)) {
    ESP_LOGW(TAG, "Could not read a page of %u bytes", (unsigned) state.size());
    return;
  }
  ESP_LOGD(TAG, "Page '%s' (%s), %u rows", page.id.c_str(), page.kind.c_str(), (unsigned) page.rows.size());
  if (this->pending_spinner_ != nullptr) {
    set_hidden(this->pending_spinner_, true);
    this->pending_spinner_ = nullptr;
  }
  this->page_ = std::move(page);
  this->has_page_ = true;
  this->pictures_.turn_page();
  // A new theme, or a turn that changes the screen's shape, builds every view again; a new accent draws every page
  // again in it.
  const bool reshaped = this->rotate_(this->page_.rotation);
  const bool rethemed = this->page_.theme != this->theme_;
  const bool rebuilt = rethemed || reshaped;
  const bool recolored = rebuilt || this->page_.accent != this->accent_;
  this->accent_ = this->page_.accent;
  if (rethemed) {
    this->theme_ = this->page_.theme;
    this->palette_ = palette_for(this->theme_);
  }
  if (rebuilt) {
    this->rebuild_ui_();
  } else if (recolored) {
    this->restyle_accent_();
  }
  if (this->page_.kind == "player") {
    this->update_player_();
    if (recolored)
      this->nav_built_ = false;
  } else {
    const bool in_place = !recolored && this->nav_built_ && same_shape(this->nav_page_, this->page_);
    const bool same_page = this->nav_built_ && this->nav_page_.id == this->page_.id;
    const bool strip_kept = !recolored && this->nav_built_ && same_strip(this->nav_page_, this->page_);
    this->nav_page_ = this->page_;
    this->nav_built_ = true;
    if (!strip_kept)
      this->rebuild_strip_();
    if (in_place) {
      this->update_nav_();
    } else {
      this->rebuild_nav_(same_page);
    }
  }
  this->render_();
  this->sync_code_();
  this->sync_bypass_();
}

bool Navigator::rotate_(int rotation) {
  if (this->lvgl_ == nullptr || rotation == (int) this->lvgl_->get_rotation())
    return false;
  if (rotation != 0 && rotation != 90 && rotation != 180 && rotation != 270) {
    ESP_LOGW(TAG, "No rotation of %d degrees", rotation);
    return false;
  }
  const int32_t was_width = width();
  this->lvgl_->set_rotation(rotation);
  this->fit_columns_();
  int32_t kept = rotation;
  this->rotation_pref_.save(&kept);
  ESP_LOGD(TAG, "Turned to %d degrees", rotation);
  return width() != was_width;
}

void Navigator::fit_columns_() {
  const int rotation = this->lvgl_ == nullptr ? 0 : (int) this->lvgl_->get_rotation();
  GRID_COLUMNS = rotation % 180 == 0 ? this->columns_ : this->columns_turned_;
}

// ---------------------------------------------------------------------------
// Touch calibration
// ---------------------------------------------------------------------------

void Navigator::hook_touch_() {
  for (lv_indev_t *indev = lv_indev_get_next(nullptr); indev != nullptr; indev = lv_indev_get_next(indev)) {
    if (lv_indev_get_type(indev) != LV_INDEV_TYPE_POINTER || lv_indev_get_read_cb(indev) == Navigator::read_touch_)
      continue;
    this->touch_next_ = lv_indev_get_read_cb(indev);
    touch_owner = this;
    lv_indev_set_read_cb(indev, Navigator::read_touch_);
    return;
  }
}

void Navigator::read_touch_(lv_indev_t *indev, lv_indev_data_t *data) {
  touch_owner->touch_next_(indev, data);
  touch_owner->correct_touch_(data);
}

/// A touch as the screen read it, turned as the screen is. It is moved by the fit for the screen's turn: a point the
/// fit moves past an edge stops at it. While the targets are up, a touch whose moved point is not on the calibration's
/// own buttons is a reading of where a target was aimed at, taken unmoved, and nothing under it takes it. A released
/// touch is left where LVGL last put it, which is already moved.
void Navigator::correct_touch_(lv_indev_data_t *data) {
  const bool pressed = data->state == LV_INDEV_STATE_PRESSED;
  const TouchFit &fit = this->calibration_ == Calibration::TRYING ? this->touch_trial_ : this->touch_fit_;
  const int32_t rotation = this->lvgl_ == nullptr ? 0 : (int32_t) this->lvgl_->get_rotation();
  lv_point_t moved = data->point;
  if (fit.rotation == rotation) {
    const int32_t x = (int32_t) std::lround(data->point.x * fit.scale_x + fit.shift_x);
    const int32_t y = (int32_t) std::lround(data->point.y * fit.scale_y + fit.shift_y);
    moved.x = std::clamp(x, (int32_t) 0, width() - 1);
    moved.y = std::clamp(y, (int32_t) 0, height() - 1);
  }
  if (pressed && !this->touch_down_) {
    this->touch_down_ = true;
    this->touch_first_ = data->point;
    this->touch_aimed_ = this->calibration_ == Calibration::TARGETS && !on_obj(this->calib_cancel_, moved) &&
                         !on_obj(this->calib_reset_, moved);
  } else if (!pressed && this->touch_down_) {
    this->touch_down_ = false;
    if (this->touch_aimed_) {
      this->touch_aimed_ = false;
      if (this->calibration_ == Calibration::TARGETS)
        this->take_reading_(this->touch_first_);
      return;
    }
  }
  if (this->touch_aimed_) {
    data->state = LV_INDEV_STATE_RELEASED;
    return;
  }
  if (pressed)
    data->point = moved;
}

/// A dimmed cover over every view, for a card that asks something: a touch on it, beside the card, is a Cancel.
lv_obj_t *Navigator::dim_(intptr_t cancel) {
  lv_obj_t *dim = this->button_(lv_layer_top(), cancel, "");
  lv_obj_set_size(dim, lv_pct(100), lv_pct(100));
  lv_obj_set_style_radius(dim, 0, 0);
  lv_obj_set_style_bg_color(dim, lv_color_hex(0x000000), 0);
  lv_obj_set_style_bg_color(dim, lv_color_hex(0x000000), LV_STATE_PRESSED);
  lv_obj_set_style_bg_opa(dim, LV_OPA_60, 0);
  return dim;
}

/// The card in the middle of a cover, which a touch on does not reach the cover, and its words on top.
lv_obj_t *Navigator::card_(lv_obj_t *dim, int32_t inner_width, const std::string &words) {
  lv_obj_t *card = this->box_(dim);
  lv_obj_add_flag(card, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_size(card, std::min<int32_t>(width() - 2 * GAP, inner_width + 2 * GAP), LV_SIZE_CONTENT);
  lv_obj_set_style_radius(card, px(this->palette_->radius), 0);
  lv_obj_set_style_bg_color(card, lv_color_hex(this->palette_->surface), 0);
  lv_obj_set_style_bg_opa(card, LV_OPA_COVER, 0);
  lv_obj_set_style_pad_all(card, GAP, 0);
  lv_obj_set_style_pad_row(card, GAP, 0);
  lv_obj_set_style_pad_column(card, GAP, 0);
  lv_obj_set_flex_flow(card, LV_FLEX_FLOW_ROW_WRAP);
  lv_obj_set_flex_align(card, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_center(card);
  lv_obj_t *label = this->label_(card, this->medium_(), this->palette_->text, words.c_str());
  lv_obj_set_width(label, lv_pct(100));
  lv_label_set_long_mode(label, LV_LABEL_LONG_MODE_WRAP);
  lv_obj_set_style_text_align(label, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_set_style_pad_ver(label, px(8), 0);
  return card;
}

/// A round button on a card: Cancel and the like in the card's own gray, or one that goes ahead in the accent.
lv_obj_t *Navigator::card_button_(lv_obj_t *card, intptr_t control, const std::string &name, const std::string &text,
                                  int32_t button_width, bool ahead) {
  lv_obj_t *button = this->button_(card, control, name);
  lv_obj_set_size(button, button_width, px(52));
  lv_obj_set_style_radius(button, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_bg_color(button, lv_color_hex(ahead ? this->accent_ : this->palette_->pressed), 0);
  lv_obj_set_style_bg_opa(button, LV_OPA_COVER, 0);
  lv_obj_set_style_bg_color(button, lv_color_hex(ahead ? this->palette_->text : this->palette_->text_faint),
                            LV_STATE_PRESSED);
  lv_obj_t *label = this->label_(button, this->medium_(), ahead ? this->palette_->background : this->palette_->text,
                                 text.c_str());
  lv_obj_set_width(label, button_width - 2 * px(10));
  lv_label_set_long_mode(label, LV_LABEL_LONG_MODE_WRAP);
  lv_obj_set_style_text_align(label, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_center(label);
  return button;
}

/// A pill's action, or a row that asks before it is carried out, is asked about first, on a card over every view: its
/// question, Cancel, and the button that goes ahead, or one button for each of the answers the question offers, such
/// as the ways a security panel arms.
void Navigator::ask_(const Row &row) {
  const std::string &action = row.action.empty() ? row.id : row.action;
  if (row.confirm.empty() && row.choices.empty()) {
    this->send_("select", {{"id", action}});
    return;
  }
  this->close_question_();
  this->question_action_ = action;
  this->question_ = this->dim_(CTL_QUESTION_NO);
  const int32_t button_width = px(150);
  lv_obj_t *card = this->card_(this->question_, 2 * button_width + GAP, row.confirm);
  if (row.choices.empty()) {
    this->card_button_(card, CTL_QUESTION_NO, "question_no", "Cancel", button_width, false);
    this->card_button_(card, CTL_QUESTION_YES, "question_yes", row.yes.empty() ? "OK" : row.yes, button_width, true);
    return;
  }
  for (size_t index = 0; index < row.choices.size(); index++) {
    this->question_choices_.push_back(row.choices[index].id);
    this->card_button_(card, CTL_QUESTION_CHOICE + (intptr_t) index, "question_choice_" + std::to_string(index),
                       row.choices[index].label, button_width, true);
  }
  this->card_button_(card, CTL_QUESTION_NO, "question_no", "Cancel", button_width, false);
}

void Navigator::close_question_() {
  if (this->question_ == nullptr)
    return;
  // Its own button may be what closes it, so it goes once that button's touch is over.
  lv_obj_delete_async(this->question_);
  this->question_ = nullptr;
  this->question_action_.clear();
  this->named_.erase("question_no");
  this->named_.erase("question_yes");
  for (size_t index = 0; index < this->question_choices_.size(); index++)
    this->named_.erase("question_choice_" + std::to_string(index));
  this->question_choices_.clear();
}

/// A code the driver asks for, such as the one a security panel arms with, is typed on a key pad over every view: the
/// words that say what it is for, a dot for each digit typed, the digits, Clear, Cancel and the button that sends it.
/// A touch beside the pad is a Cancel. The pad goes once the page no longer asks for it.
void Navigator::sync_code_() {
  const std::string &id = this->page_.code_id;
  if (id.empty() || id == this->code_answered_) {
    this->close_code_(false);
    return;
  }
  if (this->code_ != nullptr && this->code_id_ == id)
    return;
  this->close_code_(false);
  this->close_question_();
  this->code_id_ = id;
  this->code_ = this->dim_(CTL_CODE_NO);
  const int32_t key = px(88), key_gap = px(KEY_GAP);
  const int32_t inner = 3 * key + 2 * key_gap;
  lv_obj_t *card = this->card_(this->code_, inner, this->page_.code_title.empty() ? "Code" : this->page_.code_title);
  lv_obj_set_style_pad_row(card, key_gap, 0);
  lv_obj_set_style_pad_column(card, key_gap, 0);
  lv_obj_set_flex_align(card, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  this->code_dots_ = this->label_(card, this->large_(), this->palette_->text, "");
  lv_obj_set_width(this->code_dots_, lv_pct(100));
  lv_obj_set_height(this->code_dots_, lv_font_get_line_height(this->large_()));
  lv_obj_set_style_text_align(this->code_dots_, LV_TEXT_ALIGN_CENTER, 0);
  this->name_("code_dots", this->code_dots_);
  auto key_button = [&](intptr_t control, const std::string &name, const char *text, const lv_font_t *font) {
    lv_obj_t *button = this->button_(card, control, name);
    lv_obj_set_size(button, key, px(52));
    lv_obj_set_style_radius(button, px(this->palette_->radius), 0);
    lv_obj_set_style_bg_color(button, lv_color_hex(this->palette_->pressed), 0);
    lv_obj_set_style_bg_opa(button, LV_OPA_COVER, 0);
    lv_obj_set_style_bg_color(button, lv_color_hex(this->palette_->text_faint), LV_STATE_PRESSED);
    lv_obj_center(this->label_(button, font, this->palette_->text, text));
  };
  for (int digit = 1; digit <= 9; digit++)
    key_button(CTL_CODE_DIGIT + digit, "code_" + std::to_string(digit), std::to_string(digit).c_str(), this->large_());
  key_button(CTL_CODE_CLEAR, "code_clear", "Clear", this->medium_());
  key_button(CTL_CODE_DIGIT, "code_0", "0", this->large_());
  key_button(CTL_CODE_BACK, "code_back", glyph("backspace"), this->icons_->get_lv_font());
  const int32_t half = (inner - key_gap) / 2;
  this->card_button_(card, CTL_CODE_NO, "code_no", "Cancel", half, false);
  this->card_button_(card, CTL_CODE_YES, "code_yes", this->page_.code_yes.empty() ? "OK" : this->page_.code_yes, half,
                     true);
}

/// The pad goes. Where the person put it away or the screen saver came over it, the driver is told the code will not
/// come; either way the page it asked on no longer opens it again.
void Navigator::close_code_(bool cancelled) {
  if (this->code_ == nullptr)
    return;
  if (cancelled) {
    this->send_("code", {{"id", this->code_id_}});
    this->code_answered_ = this->code_id_;
  }
  // Its own button may be what closes it, so it goes once that button's touch is over.
  lv_obj_delete_async(this->code_);
  this->code_ = this->code_dots_ = nullptr;
  this->code_id_.clear();
  this->code_typed_.clear();
  for (const char *name : {"code_dots", "code_clear", "code_back", "code_no", "code_yes"})
    this->named_.erase(name);
  for (int digit = 0; digit <= 9; digit++)
    this->named_.erase("code_" + std::to_string(digit));
}

/// A digit typed on the pad, CODE_CLEAR or CODE_BACK. A code is at most 12 digits; what is typed shows only as dots.
void Navigator::type_code_(int digit) {
  if (this->code_ == nullptr)
    return;
  if (digit == CODE_CLEAR) {
    this->code_typed_.clear();
  } else if (digit == CODE_BACK) {
    if (!this->code_typed_.empty())
      this->code_typed_.pop_back();
  } else if (this->code_typed_.size() < 12) {
    this->code_typed_.push_back((char) ('0' + digit));
  }
  std::string dots;
  for (size_t index = 0; index < this->code_typed_.size(); index++)
    dots += index == 0 ? "\u2022" : " \u2022";
  lv_label_set_text(this->code_dots_, dots.c_str());
}

/// The open zones a security panel would not arm with are listed on a card over every view, as they open and close:
/// the words over them, each zone's name and what it reports, Cancel, which gives the arm up, and the button that arms
/// past them. A touch beside the card is a Cancel. The card goes once the page no longer shows them.
void Navigator::sync_bypass_() {
  const Page &page = this->page_;
  if (page.bypass_id.empty() || page.bypass_id == this->bypass_answered_) {
    this->close_bypass_(false);
    return;
  }
  if (this->bypass_ == nullptr || this->bypass_id_ != page.bypass_id) {
    this->close_bypass_(false);
    this->close_question_();
    this->bypass_id_ = page.bypass_id;
    this->bypass_ = this->dim_(CTL_BYPASS_NO);
    const int32_t button_width = px(150);
    const std::string title = page.bypass_title.empty() ? "Unable to Arm" : page.bypass_title;
    lv_obj_t *card = this->card_(this->bypass_, 2 * button_width + GAP, title);
    // A long list scrolls, so the buttons under it stay on the screen.
    this->bypass_list_ = this->box_(card);
    lv_obj_add_flag(this->bypass_list_, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_scroll_dir(this->bypass_list_, LV_DIR_VER);
    lv_obj_set_size(this->bypass_list_, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_set_style_max_height(this->bypass_list_, height() / 2, 0);
    lv_obj_set_style_pad_row(this->bypass_list_, px(10), 0);
    lv_obj_set_flex_flow(this->bypass_list_, LV_FLEX_FLOW_COLUMN);
    this->card_button_(card, CTL_BYPASS_NO, "bypass_no", "Cancel", button_width, false);
    this->card_button_(card, CTL_BYPASS_YES, "bypass_yes", page.bypass_yes.empty() ? "OK" : page.bypass_yes,
                       button_width, true);
    this->bypass_shown_.clear();
    this->bypass_shown_none_.clear();
  } else {
    bool same = page.bypass_zones.size() == this->bypass_shown_.size() && page.bypass_none == this->bypass_shown_none_;
    for (size_t index = 0; same && index < page.bypass_zones.size(); index++)
      same = page.bypass_zones[index].label == this->bypass_shown_[index].label &&
             page.bypass_zones[index].text == this->bypass_shown_[index].text;
    if (same)
      return;
  }
  lv_obj_clean(this->bypass_list_);
  for (const Zone &zone : page.bypass_zones) {
    lv_obj_t *line = this->box_(this->bypass_list_);
    lv_obj_set_size(line, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_set_flex_flow(line, LV_FLEX_FLOW_COLUMN);
    lv_obj_t *name = this->label_(line, this->medium_(), this->palette_->text, zone.label.c_str());
    lv_obj_set_width(name, lv_pct(100));
    lv_label_set_long_mode(name, LV_LABEL_LONG_MODE_WRAP);
    lv_obj_t *text = this->label_(line, this->small_(), this->palette_->text_soft, zone.text.c_str());
    lv_obj_set_width(text, lv_pct(100));
  }
  if (page.bypass_zones.empty()) {
    lv_obj_t *none =
        this->label_(this->bypass_list_, this->medium_(), this->palette_->text_soft, page.bypass_none.c_str());
    lv_obj_set_width(none, lv_pct(100));
    lv_obj_set_style_text_align(none, LV_TEXT_ALIGN_CENTER, 0);
  }
  this->bypass_shown_ = page.bypass_zones;
  this->bypass_shown_none_ = page.bypass_none;
}

/// The card goes. Where the person gave the arm up, or the screen saver came over it, the driver is told; either way
/// the page it was shown on no longer opens it again.
void Navigator::close_bypass_(bool cancelled) {
  if (this->bypass_ == nullptr)
    return;
  if (cancelled) {
    this->send_("bypass", {{"id", this->bypass_id_}});
    this->bypass_answered_ = this->bypass_id_;
  }
  // Its own button may be what closes it, so it goes once that button's touch is over.
  lv_obj_delete_async(this->bypass_);
  this->bypass_ = this->bypass_list_ = nullptr;
  this->bypass_id_.clear();
  this->bypass_shown_.clear();
  this->bypass_shown_none_.clear();
  this->named_.erase("bypass_no");
  this->named_.erase("bypass_yes");
}

/// The calibration covers every view: a target at a time, the words that say what to do, and its buttons.
void Navigator::calibrate_(bool on) {
  if (on == (this->calib_ != nullptr))
    return;
  if (!on) {
    // A button of its own may be what closes it, so it goes once that button's touch is over.
    lv_obj_delete_async(this->calib_);
    this->calib_ = nullptr;
    this->calibration_ = Calibration::OFF;
    this->touch_aimed_ = false;
    return;
  }
  this->calib_ = this->box_(lv_layer_top());
  lv_obj_set_size(this->calib_, lv_pct(100), lv_pct(100));
  lv_obj_add_flag(this->calib_, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_style_bg_color(this->calib_, lv_color_hex(this->palette_->background), 0);
  lv_obj_set_style_bg_opa(this->calib_, LV_OPA_COVER, 0);

  // The target: a cross, with a dot where it is aimed at.
  this->calib_target_ = this->box_(this->calib_);
  lv_obj_set_size(this->calib_target_, CALIB_CROSS, CALIB_CROSS);
  auto mark = [this](int32_t w, int32_t h, uint32_t color, int32_t radius) {
    lv_obj_t *obj = this->box_(this->calib_target_);
    lv_obj_set_size(obj, w, h);
    lv_obj_set_style_bg_opa(obj, LV_OPA_COVER, 0);
    lv_obj_set_style_bg_color(obj, lv_color_hex(color), 0);
    lv_obj_set_style_radius(obj, radius, 0);
    lv_obj_center(obj);
  };
  mark(CALIB_CROSS, px(3), this->palette_->text, 0);
  mark(px(3), CALIB_CROSS, this->palette_->text, 0);
  mark(px(11), px(11), this->accent_, LV_RADIUS_CIRCLE);

  this->calib_words_ = this->label_(this->calib_, this->medium_(), this->palette_->text, "");
  lv_obj_set_width(this->calib_words_, width() - 2 * CALIB_INSET - CALIB_CROSS);
  lv_label_set_long_mode(this->calib_words_, LV_LABEL_LONG_MODE_WRAP);
  lv_obj_set_style_text_align(this->calib_words_, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_align(this->calib_words_, LV_ALIGN_CENTER, 0, -px(90));
  this->calib_count_ = this->label_(this->calib_, this->small_(), this->palette_->text_soft, "");
  lv_obj_align(this->calib_count_, LV_ALIGN_CENTER, 0, px(70));

  auto choice = [this](intptr_t control, const char *name, const char *words) {
    lv_obj_t *button = this->button_(this->calib_, control, name);
    lv_obj_set_size(button, CALIB_BUTTON, px(52));
    lv_obj_t *label = this->label_(button, this->medium_(), this->palette_->text, words);
    lv_obj_center(label);
    return button;
  };
  this->calib_keep_ = choice(CTL_CALIB_KEEP, "calibrate_keep", "Keep");
  lv_obj_set_style_bg_color(this->calib_keep_, lv_color_hex(this->accent_), 0);
  lv_obj_set_style_bg_opa(this->calib_keep_, LV_OPA_COVER, 0);
  lv_obj_set_style_bg_color(this->calib_keep_, lv_color_hex(this->palette_->text), LV_STATE_PRESSED);
  lv_obj_set_style_text_color(lv_obj_get_child(this->calib_keep_, 0), lv_color_hex(this->palette_->background), 0);
  lv_obj_align(this->calib_keep_, LV_ALIGN_CENTER, -(CALIB_BUTTON + GAP) / 2, 0);
  this->calib_again_ = choice(CTL_CALIB_AGAIN, "calibrate_again", "Try Again");
  lv_obj_align(this->calib_again_, LV_ALIGN_CENTER, (CALIB_BUTTON + GAP) / 2, 0);
  this->calib_cancel_ = choice(CTL_CALIB_CANCEL, "calibrate_cancel", "Cancel");
  this->calib_reset_ = choice(CTL_CALIB_RESET, "calibrate_reset", "Reset");
  this->start_targets_("Touch the center of each target.");
}

/// The targets from the first. Cancel sits along the bottom between the lower corners' targets, with Reset beside it
/// while touches are moved by a fit kept for this turn of the screen.
void Navigator::start_targets_(const char *words) {
  this->calibration_ = Calibration::TARGETS;
  this->calib_readings_.clear();
  this->calib_at_ = millis();
  lv_label_set_text(this->calib_words_, words);
  const int32_t rotation = this->lvgl_ == nullptr ? 0 : (int32_t) this->lvgl_->get_rotation();
  const bool fitted = this->touch_fit_.rotation == rotation;
  set_hidden(this->calib_target_, false);
  set_hidden(this->calib_keep_, true);
  set_hidden(this->calib_again_, true);
  set_hidden(this->calib_cancel_, false);
  set_hidden(this->calib_reset_, !fitted);
  const int32_t apart = fitted ? (CALIB_BUTTON + GAP) / 2 : 0;
  lv_obj_align(this->calib_cancel_, LV_ALIGN_BOTTOM_MID, -apart, -GAP);
  lv_obj_align(this->calib_reset_, LV_ALIGN_BOTTOM_MID, apart, -GAP);
  this->show_target_();
}

void Navigator::show_target_() {
  const size_t index = this->calib_readings_.size();
  const lv_point_t aim = calibration_target(index);
  lv_obj_set_pos(this->calib_target_, aim.x - CALIB_CROSS / 2, aim.y - CALIB_CROSS / 2);
  lv_label_set_text_fmt(this->calib_count_, "%u of %u", (unsigned) index + 1, (unsigned) CALIB_TARGETS);
}

/// Where a touch came down, taken as where the target shown was aimed at.
void Navigator::take_reading_(lv_point_t point) {
  this->calib_readings_.push_back(point);
  this->calib_at_ = millis();
  lv_display_trigger_activity(nullptr);
  if (this->calib_readings_.size() < CALIB_TARGETS) {
    this->show_target_();
  } else {
    this->fit_readings_();
  }
}

/// The fit the readings give is tried at once, and must be kept with a touch on Keep, which it moves, before it is
/// undone. One that does not hold together asks for the targets again.
void Navigator::fit_readings_() {
  float read_x[CALIB_TARGETS], read_y[CALIB_TARGETS], aimed_x[CALIB_TARGETS], aimed_y[CALIB_TARGETS];
  for (size_t i = 0; i < CALIB_TARGETS; i++) {
    const lv_point_t aim = calibration_target(i);
    read_x[i] = (float) this->calib_readings_[i].x;
    read_y[i] = (float) this->calib_readings_[i].y;
    aimed_x[i] = (float) aim.x;
    aimed_y[i] = (float) aim.y;
  }
  TouchFit fit;
  fit.rotation = this->lvgl_ == nullptr ? 0 : (int32_t) this->lvgl_->get_rotation();
  float scatter_x = 0, scatter_y = 0;
  const bool fits_x = fit_axis(read_x, aimed_x, CALIB_TARGETS, fit.scale_x, fit.shift_x, scatter_x);
  const bool fits_y = fit_axis(read_y, aimed_y, CALIB_TARGETS, fit.scale_y, fit.shift_y, scatter_y);
  ESP_LOGI(TAG, "Touch fit: x * %.3f %+.1f (%.1f px off), y * %.3f %+.1f (%.1f px off)", fit.scale_x, fit.shift_x,
           scatter_x, fit.scale_y, fit.shift_y, scatter_y);
  if (!fits_x || !fits_y) {
    this->start_targets_("Those touches were too far apart. Touch each target again.");
    return;
  }
  this->touch_trial_ = fit;
  this->calibration_ = Calibration::TRYING;
  this->calib_at_ = millis();
  lv_label_set_text(this->calib_words_, "Touch Keep to use the new calibration.");
  set_hidden(this->calib_target_, true);
  set_hidden(this->calib_cancel_, true);
  set_hidden(this->calib_reset_, true);
  set_hidden(this->calib_keep_, false);
  set_hidden(this->calib_again_, false);
  this->tick_calibration_(this->calib_at_);
}

/// A fit kept is saved at once, so that a panel turned off right after keeps it.
void Navigator::end_calibration_(bool keep) {
  if (keep) {
    this->touch_fit_ = this->touch_trial_;
    this->touch_pref_.save(&this->touch_fit_);
    global_preferences->sync();
    ESP_LOGI(TAG, "Touch fit %s", this->touch_fit_.rotation >= 0 ? "kept" : "reset");
  }
  this->calibrate_(false);
  this->send_("back");
}

/// Targets left alone give up, and a fit tried but not kept is undone, with the time left to keep it counted down.
void Navigator::tick_calibration_(uint32_t now) {
  if (this->calibration_ == Calibration::TARGETS && now - this->calib_at_ > CALIB_IDLE) {
    this->end_calibration_(false);
  } else if (this->calibration_ == Calibration::TRYING) {
    const uint32_t gone = now - this->calib_at_;
    if (gone >= CALIB_TRY) {
      this->end_calibration_(false);
      return;
    }
    char left[32];
    snprintf(left, sizeof(left), "Undone in %u s", (unsigned) ((CALIB_TRY - gone + 999) / 1000));
    if (strcmp(lv_label_get_text(this->calib_count_), left) != 0)
      lv_label_set_text(this->calib_count_, left);
  }
}

void Navigator::restyle_accent_() {
  lv_obj_set_style_text_color(this->nav_now_icon_, lv_color_hex(this->accent_), 0);
  lv_obj_set_style_bg_color(this->player_toggle_, lv_color_hex(this->accent_), 0);
  lv_obj_set_style_bg_color(this->player_volume_, lv_color_hex(this->accent_), LV_PART_INDICATOR);
  lv_obj_set_style_text_color(this->saver_playing_icon_, lv_color_hex(this->accent_), 0);
}

void Navigator::show_(View view) {
  this->view_ = view;
  set_hidden(this->nav_, view != View::NAV);
  set_hidden(this->player_, view != View::PLAYER);
}

/// Show the page: the player, or its grid or list.
void Navigator::render_() {
  const bool player = this->has_page_ && this->page_.kind == "player";
  this->show_(player ? View::PLAYER : View::NAV);
  this->fit_backdrop_();
  this->calibrate_(this->has_page_ && this->page_.kind == "calibrate");
  if (player && this->saver_waits_) {
    this->saver_waits_ = false;
    this->show_saver_(false);
  }
}

void Navigator::rebuild_nav_(bool keep_scroll) {
  const Page &page = this->nav_page_;
  const bool grid = page.kind == "grid";
  const int32_t scroll = keep_scroll ? lv_obj_get_scroll_y(this->nav_body_) : 0;
  for (auto it = this->named_.begin(); it != this->named_.end();) {
    const std::string &name = it->first;
    const bool row = name.rfind("row:", 0) == 0 || name.rfind("more:", 0) == 0 || name.rfind("minus:", 0) == 0 ||
                     name.rfind("plus:", 0) == 0 || name.rfind("slider:", 0) == 0 || name.rfind("action:", 0) == 0 ||
                     name.rfind("choice:", 0) == 0;
    it = row ? this->named_.erase(it) : std::next(it);
  }
  this->pending_spinner_ = nullptr;
  this->pill_bar_ = nullptr;
  if (this->released_slider_ != this->player_volume_)
    this->released_slider_ = nullptr;
  lv_obj_clean(this->nav_body_);
  this->rows_.assign(page.rows.size(), RowWidgets());

  lv_obj_set_style_pad_all(this->nav_body_, GAP, 0);
  lv_obj_set_style_pad_row(this->nav_body_, grid ? GAP : px(8), 0);
  lv_obj_set_style_pad_column(this->nav_body_, GAP, 0);
  if (this->x4_grid_()) {
    // What the tiles' widths leave over is shared either side, so that they sit in the middle.
    const int32_t side = (width() - GRID_COLUMNS * x4_tile_width() - X4_TILE_GAP * (GRID_COLUMNS - 1)) / 2;
    lv_obj_set_style_pad_left(this->nav_body_, side, 0);
    lv_obj_set_style_pad_right(this->nav_body_, side, 0);
    lv_obj_set_style_pad_row(this->nav_body_, X4_TILE_GAP, 0);
    lv_obj_set_style_pad_column(this->nav_body_, X4_TILE_GAP, 0);
  }
  // A list on a screen wide enough for two of its rows has them two across, its headings across both.
  lv_obj_set_flex_flow(this->nav_body_, grid || list_columns() > 1 ? LV_FLEX_FLOW_ROW_WRAP : LV_FLEX_FLOW_COLUMN);
  lv_obj_set_flex_align(this->nav_body_, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_START);
  if (page.kind == "thermostat") {
    this->build_thermostat_();
  } else {
    for (size_t i = 0; i < page.rows.size(); i++) {
      if (page.rows[i].kind == "pill") {
        this->build_pill_(i);
      } else if (this->wide_tiles_()) {
        this->build_wide_tile_(i);
      } else if (grid) {
        this->build_tile_(i);
      } else {
        this->build_row_(i);
      }
    }
  }
  this->update_nav_();
  lv_obj_update_layout(this->nav_body_);
  lv_obj_scroll_to_y(this->nav_body_, scroll, LV_ANIM_OFF);
}

/// The X4 pages drawn in an older style: a thermostat's own, any of its tabs.
static bool classic_page(const std::string &id) {
  return id.rfind("thermostat:", 0) == 0 || id.rfind("humidity:", 0) == 0 || id.rfind("schedule:", 0) == 0 ||
         id.rfind("extras:", 0) == 0;
}

void Navigator::update_nav_() {
  const Page &page = this->nav_page_;
  const bool home = page.id == "home";
  const bool now = page.has_now;
  const bool x4 = this->x4_();
  this->words_(this->nav_title_, page.title);
  // X4 puts a page's title at its left, large: the room's name on its home page, with a chevron after it where
  // the room can be changed, and the page's name after the way back on the pages under it. Every page of OS 3 has
  // its title in the middle.
  const bool named = x4 && home;
  // X4 draws some pages in an older style, with their title centered in a softer white on a bar.
  const bool classic = x4 && classic_page(page.id);
  lv_obj_set_style_text_font(this->nav_title_, x4 ? this->large_() : this->medium_(), 0);
  lv_obj_set_style_text_color(this->nav_title_,
                              lv_color_hex(x4 && !classic ? this->palette_->text : this->palette_->text_soft), 0);
  lv_obj_set_style_bg_opa(this->nav_header_, classic ? LV_OPA_COVER : LV_OPA_TRANSP, 0);
  if (x4) {
    // The way back sits further in on a page of the older style.
    lv_obj_align(this->nav_back_, LV_ALIGN_LEFT_MID, (classic ? px(48) : px(34)) - px(32), 0);
  }
  if (x4 && !classic) {
    // The menu takes the clock's place where the panel hides the date and time.
    const int32_t clock = page.clock ? this->clock_column_() : px(4);
    lv_obj_align(this->nav_menu_, LV_ALIGN_RIGHT_MID, -(GAP + clock), 0);
    const int32_t left = home ? GAP + px(6) : px(66);
    const int32_t right = home ? GAP + clock + px(64) + (page.rooms ? px(36) : 0) : GAP + px(64);
    const int32_t title_width = std::min<int32_t>(text_width(lv_label_get_text(this->nav_title_), this->large_()) + px(2),
                                                  width() - left - right);
    one_line(this->nav_title_, title_width);
    lv_obj_set_style_text_align(this->nav_title_, LV_TEXT_ALIGN_LEFT, 0);
    lv_obj_align(this->nav_title_, LV_ALIGN_LEFT_MID, left, 0);
    lv_obj_align(this->nav_title_more_, LV_ALIGN_LEFT_MID, left + title_width + px(2), px(1));
  } else {
    one_line(this->nav_title_, width() - 2 * (px(64) + 2 * GAP));
    lv_obj_set_style_text_align(this->nav_title_, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_align(this->nav_title_, LV_ALIGN_CENTER, 0, px(2));
  }
  set_hidden(this->nav_title_more_, !(named && page.rooms));
  // A title that moves the panel to another room has a line under it in OS 3, well clear of the words, as a
  // navigator's has: as wide as the words, or the title where they are cut short.
  if (page.rooms) {
    lv_obj_add_flag(this->nav_title_, LV_OBJ_FLAG_CLICKABLE);
    const lv_font_t *font = lv_obj_get_style_text_font(this->nav_title_, LV_PART_MAIN);
    lv_point_t size;
    lv_text_get_size(&size, lv_label_get_text(this->nav_title_), font, 0, 0, LV_COORD_MAX, LV_TEXT_FLAG_NONE);
    lv_obj_set_width(this->nav_title_line_, std::min(size.x, lv_obj_get_width(this->nav_title_)));
    lv_obj_align(this->nav_title_line_, LV_ALIGN_CENTER, 0, px(2) + lv_font_get_line_height(font) / 2 + TITLE_LINE_GAP);
  } else {
    lv_obj_remove_flag(this->nav_title_, LV_OBJ_FLAG_CLICKABLE);
  }
  set_hidden(this->nav_title_line_, !page.rooms || x4);
  set_hidden(this->nav_back_, home);
  set_hidden(this->nav_home_, home);
  set_hidden(this->nav_menu_, !(home && page.menu));
  set_hidden(this->nav_clock_, !home || !page.clock);
  set_hidden(this->nav_date_, !home || !x4 || !page.clock);
  set_hidden(this->nav_now_strip_, !now);
  // The page's tiles or rows start under the strip, where there is one, and stop above the bottom bar and what is
  // playing.
  const bool on_top = this->strip_on_top_(), bottom = this->bottom_bar_();
  set_hidden(this->nav_strip_, !on_top);
  set_hidden(this->nav_bottom_, !bottom);
  lv_obj_align(this->nav_bottom_, LV_ALIGN_BOTTOM_MID, 0, now ? -NOW_STRIP : 0);
  const int32_t top = HEADER + (on_top ? STRIP : 0);
  lv_obj_align(this->nav_body_, LV_ALIGN_TOP_MID, 0, top);
  lv_obj_set_height(this->nav_body_, height() - top - (now ? NOW_STRIP : 0) - (bottom ? BOTTOM_BAR : 0));
  this->update_strip_();
  if (now) {
    this->words_(this->nav_now_title_, page.now_title);
    const std::string under = playing_under(page.now_title, page.now_source, page.now_artist);
    this->words_(this->nav_now_under_, under);
    set_hidden(this->nav_now_under_, under.empty());
    lv_label_set_text(this->nav_now_icon_, glyph(page.now_state == "paused" ? "pause" : "play"));
    this->draw_now_cover_(page);
  }
  for (size_t i = 0; i < page.rows.size() && i < this->rows_.size(); i++)
    this->update_row_(i);
  this->place_pills_();
}

/// X4 centers its pills where they all fit across the page, and starts them at its left where they scroll.
/// Their words change their widths, so this is settled again whenever they are.
void Navigator::place_pills_() {
  if (this->pill_bar_ == nullptr)
    return;
  lv_obj_update_layout(this->pill_bar_);
  const uint32_t count = lv_obj_get_child_count(this->pill_bar_);
  const int32_t gap = lv_obj_get_style_pad_column(this->pill_bar_, LV_PART_MAIN);
  int32_t used = count > 1 ? (int32_t) (count - 1) * gap : 0;
  for (uint32_t i = 0; i < count; i++)
    used += lv_obj_get_width(lv_obj_get_child(this->pill_bar_, i));
  const bool fits = used <= lv_obj_get_content_width(this->pill_bar_);
  lv_obj_set_style_flex_main_place(this->pill_bar_, fits ? LV_FLEX_ALIGN_CENTER : LV_FLEX_ALIGN_START, 0);
}

/// The strip under the title: what sits at its left is packed from the left, the rest from the right.
void Navigator::rebuild_strip_() {
  for (auto it = this->named_.begin(); it != this->named_.end();)
    it = it->first.rfind("strip:", 0) == 0 ? this->named_.erase(it) : std::next(it);
  lv_obj_clean(this->nav_strip_);
  lv_obj_clean(this->nav_bottom_);
  const std::vector<StripItem> &items = this->nav_page_.strip;
  this->strip_.assign(items.size(), StripWidgets());
  if (items.empty())
    return;
  // OS 3 has the tabs at the strip's left and the rest at its right. X4 has its tabs in the middle of their band, and
  // the scope and filter in the middle of the bar along the bottom, the filter between the scopes.
  const bool x4 = this->x4_();
  lv_obj_t *sides[2];
  for (int side = 0; side < 2; side++) {
    sides[side] = this->box_(x4 && side == 1 ? this->nav_bottom_ : this->nav_strip_);
    lv_obj_set_size(sides[side], LV_SIZE_CONTENT, x4 && side == 1 ? BOTTOM_BAR : STRIP);
    lv_obj_set_flex_flow(sides[side], LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(sides[side], LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
    lv_obj_set_style_pad_column(sides[side], x4 ? px(12) : px(2), 0);
    if (x4) {
      lv_obj_center(sides[side]);
    } else {
      lv_obj_align(sides[side], side == 0 ? LV_ALIGN_LEFT_MID : LV_ALIGN_RIGHT_MID, side == 0 ? GAP : -GAP, 0);
    }
  }
  for (size_t i = 0; i < items.size(); i++) {
    const StripItem &item = items[i];
    StripWidgets &widgets = this->strip_[i];
    widgets.root = this->button_(sides[item.right ? 1 : 0], CTL_STRIP + (intptr_t) i, "strip:" + item.id);
    // An item is words on the page, not a button: it has a surface only under a finger.
    lv_obj_set_style_bg_opa(widgets.root, LV_OPA_TRANSP, 0);
    lv_obj_set_style_bg_opa(widgets.root, LV_OPA_COVER, LV_STATE_PRESSED);
    const bool bottom = x4 && item.right;
    // An X4 tab is square, for the straight line under it.
    lv_obj_set_style_radius(widgets.root, x4 && !bottom ? 0 : px(12), 0);
    lv_obj_set_size(widgets.root, LV_SIZE_CONTENT, bottom ? BOTTOM_BUTTON : STRIP - px(6));
    lv_obj_set_ext_click_area(widgets.root, bottom ? (BOTTOM_BAR - BOTTOM_BUTTON) / 2 : px(3));
    lv_obj_set_style_pad_hor(widgets.root, px(10), 0);
    lv_obj_set_flex_flow(widgets.root, LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(widgets.root, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
    if (item.label.empty() && !item.icon.empty()) {
      widgets.label = this->icon_(widgets.root, item.icon.c_str(), this->palette_->text_faint);
      if (x4 && item.right)
        lv_obj_move_to_index(widgets.root, 1);
    } else {
      widgets.label = this->label_(widgets.root, this->medium_(), this->palette_->text_faint, "");
      this->words_(widgets.label, item.label);
    }
    if (x4)
      lv_obj_set_style_bg_opa(widgets.root, this->palette_->surface_opa, LV_STATE_PRESSED);
  }
  // What does not fit across the screen, as a thermostat's four tabs with its schedule's buttons beside them on a
  // square screen, is drawn closer together, and then in smaller words.
  auto used = [&]() {
    lv_obj_update_layout(sides[0]);
    lv_obj_update_layout(sides[1]);
    int32_t across = lv_obj_get_width(sides[0]);
    if (!x4 && lv_obj_get_child_count(sides[1]) > 0)
      across += lv_obj_get_width(sides[1]) + GAP;
    return across;
  };
  const int32_t room = width() - 2 * GAP;
  if (used() <= room)
    return;
  for (int side = 0; side < (x4 ? 1 : 2); side++) {
    lv_obj_set_style_pad_column(sides[side], px(2), 0);
    for (uint32_t i = 0; i < lv_obj_get_child_count(sides[side]); i++)
      lv_obj_set_style_pad_hor(lv_obj_get_child(sides[side], (int32_t) i), px(5), 0);
  }
  if (used() <= room)
    return;
  for (size_t i = 0; i < items.size(); i++) {
    if (!items[i].label.empty() && !(x4 && items[i].right)) {
      lv_obj_set_style_text_font(this->strip_[i].label, this->small_(), 0);
      this->words_(this->strip_[i].label, items[i].label);
    }
  }
}

bool Navigator::strip_on_top_() const {
  for (const StripItem &item : this->nav_page_.strip) {
    if (!this->x4_() || !item.right)
      return true;
  }
  return false;
}

bool Navigator::bottom_bar_() const {
  if (!this->x4_())
    return false;
  for (const StripItem &item : this->nav_page_.strip) {
    if (item.right)
      return true;
  }
  return false;
}

/// What is on in the strip is bright and the rest dim. The fonts have one weight, so brightness is what tells them
/// apart: words go white, and an icon lights as a row's does.
void Navigator::update_strip_() {
  const std::vector<StripItem> &items = this->nav_page_.strip;
  for (size_t i = 0; i < items.size() && i < this->strip_.size(); i++) {
    const bool icon = items[i].label.empty() && !items[i].icon.empty();
    const uint32_t color = !items[i].on ? this->palette_->text_faint : icon ? this->accent_ : this->palette_->text;
    lv_obj_set_style_text_color(this->strip_[i].label, lv_color_hex(color), 0);
    // The X4 tab that is shown has a line under its words.
    if (this->x4_() && !items[i].right) {
      lv_obj_set_style_border_side(this->strip_[i].root, LV_BORDER_SIDE_BOTTOM, 0);
      lv_obj_set_style_border_width(this->strip_[i].root, px(2), 0);
      lv_obj_set_style_border_color(this->strip_[i].root, lv_color_hex(this->palette_->text), 0);
      lv_obj_set_style_border_opa(this->strip_[i].root, items[i].on ? LV_OPA_COVER : LV_OPA_TRANSP, 0);
    }
  }
}

/// One tile of a grid page.
void Navigator::build_tile_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  const bool x4 = this->x4_grid_();
  const int32_t tile_width = x4 ? x4_tile_width() : grid_tile_width();
  const int32_t picture = x4 ? X4_TILE_PICTURE : TILE_PICTURE;
  widgets.root = this->button_(this->nav_body_, CTL_ROW + (intptr_t) index, "row:" + row.id);
  lv_obj_set_size(widgets.root, tile_width, x4 ? x4_tile_height() : grid_tile_height());
  // The icon, the name and what the tile says of its state sit together in the middle of the tile, however many
  // lines there are of them.
  lv_obj_set_flex_flow(widgets.root, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_flex_align(widgets.root, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  lv_obj_set_style_pad_row(widgets.root, 0, 0);
  if (row.image.empty()) {
    widgets.icon = this->icon_(widgets.root, row.icon.c_str(), this->palette_->text_soft, true);
  } else {
    // A picture takes the icon's place once it is here. They share a frame, so that nothing moves when it comes.
    lv_obj_t *frame = this->box_(widgets.root);
    lv_obj_set_size(frame, picture, picture);
    widgets.icon = this->icon_(frame, row.icon.c_str(), this->palette_->text_soft, true);
    lv_obj_center(widgets.icon);
    widgets.picture = this->picture_(frame, picture);
    lv_obj_center(widgets.picture);
    widgets.badge = this->label_(widgets.picture, this->small_(), this->palette_->text, "");
    lv_obj_center(widgets.badge);
  }
  // X4 tiles are smaller against the screen, and their names with them.
  widgets.label = this->label_(widgets.root, x4 ? this->small_() : this->medium_(), this->palette_->text, "");
  lv_obj_set_style_text_align(widgets.label, LV_TEXT_ALIGN_CENTER, 0);
  tile_name(widgets.label, tile_width - px(8));
  widgets.text = this->label_(widgets.root, this->small_(), this->palette_->text_faint, "");
}

void Navigator::build_wide_tile_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  const int32_t tile_width = wide_tile_width();
  widgets.root = this->button_(this->nav_body_, CTL_ROW + (intptr_t) index, "row:" + row.id);
  lv_obj_set_size(widgets.root, tile_width, WIDE_TILE);
  lv_obj_t *frame = this->box_(widgets.root);
  lv_obj_set_size(frame, WIDE_PICTURE, WIDE_PICTURE);
  lv_obj_align(frame, LV_ALIGN_LEFT_MID, px(10), 0);
  widgets.icon = this->icon_(frame, row.icon.c_str(), this->palette_->text_soft);
  lv_obj_center(widgets.icon);
  if (!row.image.empty()) {
    widgets.picture = this->picture_(frame, WIDE_PICTURE);
    lv_obj_center(widgets.picture);
    widgets.badge = this->label_(widgets.picture, this->dial_(), this->palette_->text, "");
    lv_obj_center(widgets.badge);
  }
  // The name, and what the tile says of its state under it, sit together off the middle of the tile.
  lv_obj_t *words = this->box_(widgets.root);
  lv_obj_set_size(words, tile_width - px(62) - px(8), LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(words, LV_FLEX_FLOW_COLUMN);
  lv_obj_align(words, LV_ALIGN_LEFT_MID, px(62), 0);
  widgets.label = this->label_(words, this->medium_(), this->palette_->text, "");
  widgets.text = this->label_(words, this->small_(), this->palette_->text_faint, "");
  one_line(widgets.text, tile_width - px(62) - px(8));
}

void Navigator::build_pill_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  if (this->pill_bar_ == nullptr) {
    // The pills run across the top of the page, and scroll across where there are more than fit.
    this->pill_bar_ = this->box_(this->nav_body_);
    lv_obj_set_size(this->pill_bar_, width() - 2 * GAP, PILL);
    lv_obj_add_flag(this->pill_bar_, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_flag(this->pill_bar_, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_scroll_dir(this->pill_bar_, LV_DIR_HOR);
    lv_obj_set_scrollbar_mode(this->pill_bar_, LV_SCROLLBAR_MODE_OFF);
    lv_obj_set_flex_flow(this->pill_bar_, LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(this->pill_bar_, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
    lv_obj_set_style_pad_column(this->pill_bar_, px(8), 0);
  }
  widgets.root = this->button_(this->pill_bar_, CTL_ROW + (intptr_t) index, "row:" + row.id);
  lv_obj_set_style_radius(widgets.root, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_bg_color(widgets.root, lv_color_hex(this->palette_->pill), 0);
  lv_obj_set_style_bg_opa(widgets.root, this->palette_->pill_opa, 0);
  lv_obj_set_size(widgets.root, LV_SIZE_CONTENT, PILL);
  lv_obj_set_style_pad_left(widgets.root, px(12), 0);
  lv_obj_set_style_pad_right(widgets.root, px(20), 0);
  lv_obj_set_style_pad_column(widgets.root, px(10), 0);
  lv_obj_set_flex_flow(widgets.root, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(widgets.root, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  // The icon is a button of its own while the pill has an action; until then a touch on it is the pill's.
  lv_obj_t *frame = widgets.part = this->button_(widgets.root, CTL_ACTION + (intptr_t) index, "action:" + row.id);
  lv_obj_set_size(frame, PILL_PICTURE, PILL_PICTURE);
  lv_obj_set_style_radius(frame, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_bg_opa(frame, LV_OPA_TRANSP, 0);
  lv_obj_set_style_bg_opa(frame, LV_OPA_COVER, LV_STATE_PRESSED);
  widgets.icon = this->icon_(frame, row.icon.c_str(), this->palette_->text_soft);
  lv_obj_center(widgets.icon);
  if (!row.image.empty()) {
    widgets.picture = this->picture_(frame, PILL_PICTURE);
    lv_obj_center(widgets.picture);
    widgets.badge = this->label_(widgets.picture, this->dial_(), this->palette_->text, "");
    lv_obj_center(widgets.badge);
  }
  // A pill that says what its group has on keeps its icon in a part of its own, behind a faint line.
  widgets.trailing = this->box_(widgets.root);
  lv_obj_set_size(widgets.trailing, std::max<int32_t>(1, px(1)), PILL);
  lv_obj_set_style_bg_opa(widgets.trailing, LV_OPA_20, 0);
  lv_obj_set_style_bg_color(widgets.trailing, lv_color_hex(this->palette_->text), 0);
  // The group's name, with what it has on under it where it says.
  lv_obj_t *words = this->box_(widgets.root);
  lv_obj_set_size(words, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
  lv_obj_set_flex_flow(words, LV_FLEX_FLOW_COLUMN);
  widgets.label = this->label_(words, this->medium_(), this->palette_->text, "");
  widgets.text = this->label_(words, this->medium_(), this->palette_->text, "");
}

void Navigator::build_level_(size_t index, int32_t left, int32_t right) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  widgets.slider = this->slider_(widgets.root, CTL_SLIDER + (intptr_t) index, "slider:" + row.id);
  // A thin track whose knob is a pill with the level in it. LVGL's own knob and fill are left
  // undrawn: LVGL draws a fill no thinner than 4 px, thicker than the track, so the fill is the row's own, from the
  // track's left end to the pill's middle. The pill is the row's too, laid over the track: as the slider's own it would
  // be cut to the slider's height wherever the screen is drawn in bands.
  lv_obj_set_size(widgets.slider, lv_obj_get_style_width(widgets.root, LV_PART_MAIN) - left - right, LEVEL_TRACK);
  lv_obj_set_style_pad_hor(widgets.slider, KNOB_WIDTH / 2, LV_PART_MAIN);
  lv_obj_set_style_bg_opa(widgets.slider, LV_OPA_TRANSP, LV_PART_KNOB);
  lv_obj_set_style_bg_opa(widgets.slider, LV_OPA_TRANSP, LV_PART_INDICATOR);
  lv_obj_set_style_pad_all(widgets.slider, 0, LV_PART_KNOB);
  lv_obj_align(widgets.slider, LV_ALIGN_TOP_LEFT, left, LEVEL_TRACK_AT - LEVEL_TRACK / 2);
  lv_slider_set_range(widgets.slider, row.min, row.max);
  // Only the pill is taken, so that a finger on the track scrolls the list. LVGL's knob is a square of the track's
  // height at the pill's middle; reaching out to the pill's ends from it covers the pill.
  lv_obj_add_flag(widgets.slider, LV_OBJ_FLAG_ADV_HITTEST);
  lv_obj_set_ext_click_area(widgets.slider, (KNOB_WIDTH - LEVEL_TRACK) / 2);
  widgets.fill = this->box_(widgets.root);
  lv_obj_set_size(widgets.fill, KNOB_WIDTH / 2, LEVEL_TRACK);
  lv_obj_set_style_radius(widgets.fill, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_bg_opa(widgets.fill, LV_OPA_COVER, 0);
  lv_obj_set_style_bg_color(widgets.fill, lv_color_hex(this->accent_), 0);
  lv_obj_align(widgets.fill, LV_ALIGN_TOP_LEFT, left, LEVEL_TRACK_AT - LEVEL_TRACK / 2);
  widgets.knob = this->box_(widgets.root);
  lv_obj_set_size(widgets.knob, KNOB_WIDTH, KNOB_HEIGHT);
  lv_obj_set_style_radius(widgets.knob, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_bg_opa(widgets.knob, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(widgets.knob, std::max<int32_t>(1, px(1)), 0);
  lv_obj_set_style_border_color(widgets.knob, lv_color_hex(KNOB_LIT), 0);
  widgets.knob_label = this->label_(widgets.knob, this->small_(), this->palette_->text, "");
  lv_obj_center(widgets.knob_label);
}

void Navigator::place_knob_(size_t index, int32_t value) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  if (widgets.knob == nullptr)
    return;
  const int32_t span = lv_obj_get_style_width(widgets.slider, LV_PART_MAIN) - KNOB_WIDTH;
  const int32_t at = std::max<int32_t>(row.min, std::min<int32_t>(row.max, value)) - row.min;
  const int32_t along = at * span / std::max(1, row.max - row.min);
  lv_obj_align(widgets.knob, LV_ALIGN_TOP_LEFT, lv_obj_get_style_x(widgets.slider, LV_PART_MAIN) + along,
               LEVEL_TRACK_AT - KNOB_HEIGHT / 2);
  lv_obj_set_width(widgets.fill, along + KNOB_WIDTH / 2);
  lv_label_set_text_fmt(widgets.knob_label, "%d", (int) value);
  // Off its lowest level the knob is filled, and at it outlined.
  const bool filled = at > 0;
  lv_obj_set_style_bg_color(widgets.knob, lv_color_hex(filled ? KNOB_LIT : KNOB_DARK), 0);
  lv_obj_set_style_text_color(widgets.knob_label, lv_color_hex(filled ? KNOB_DARK : KNOB_LIT), 0);
}

int32_t Navigator::picture_box_(const Row &row) const {
  if (this->nav_page_.kind == "thermostat")
    return THERMO_BUTTON;
  if (row.kind == "pill")
    return PILL_PICTURE;
  if (this->wide_tiles_())
    return WIDE_PICTURE;
  if (this->x4_grid_())
    return X4_TILE_PICTURE;
  if (this->nav_page_.kind == "grid")
    return TILE_PICTURE;
  return row.photo ? ROW_PHOTO : ROW_PICTURE;
}

/// One row of a list page.
void Navigator::build_row_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  if (row.kind == "bar") {
    this->build_bar_(index);
    return;
  }
  if (row.kind == "entry") {
    this->build_entry_(index);
    return;
  }
  RowWidgets &widgets = this->rows_[index];
  const intptr_t code = (intptr_t) index;
  const bool touchable = row.kind == "nav" || row.kind == "action" || row.kind == "toggle";
  const int32_t row_width = row.kind == "header" ? width() - 2 * GAP : list_row_width();
  const bool pictured = !row.image.empty();
  const bool iconed = !row.icon.empty() || pictured;
  const int32_t left = iconed ? px(60) : px(18);

  if (row.kind == "header") {
    // A heading between rows: words only.
    widgets.root = this->box_(this->nav_body_);
    lv_obj_set_size(widgets.root, row_width, px(20));
    widgets.label = this->label_(widgets.root, this->small_(), this->palette_->text_faint, "");
    one_line(widgets.label, row_width - px(16));
    lv_obj_align(widgets.label, LV_ALIGN_BOTTOM_LEFT, px(8), 0);
    widgets.text = this->label_(widgets.root, this->small_(), this->palette_->text_faint, "");
    lv_obj_add_flag(widgets.text, LV_OBJ_FLAG_HIDDEN);
    return;
  }
  if (touchable) {
    widgets.root = this->button_(this->nav_body_, CTL_ROW + code, "row:" + row.id);
  } else {
    widgets.root = this->box_(this->nav_body_);
    lv_obj_set_style_radius(widgets.root, px(this->palette_->radius), 0);
    lv_obj_set_style_bg_opa(widgets.root, this->palette_->surface_opa, 0);
    lv_obj_set_style_bg_color(widgets.root, lv_color_hex(this->palette_->surface), 0);
  }
  // In X4 a light or shade with a level slides in its own row, as in the app; a shade's row still opens it.
  const bool level = this->x4_() && row.level >= 0 && (row.kind == "toggle" || row.kind == "nav");
  // In X4 a page's own slider is drawn as a list's is, with the level in its pill.
  const bool level_slider = this->x4_() && row.kind == "slider";
  const bool slider_top = row.kind == "slider" && !level_slider;
  lv_obj_set_size(widgets.root, row_width,
                  level || level_slider ? LEVEL_ROW
                  : row.kind == "slider"        ? px(104)
                  : row.kind == "stepper"   ? px(76)
                                            : px(64));
  if (!row.icon.empty()) {
    widgets.icon = this->icon_(widgets.root, row.icon.c_str(), this->palette_->text_soft);
    lv_obj_align(widgets.icon, slider_top ? LV_ALIGN_TOP_LEFT : LV_ALIGN_LEFT_MID, px(16), slider_top ? px(14) : 0);
  }
  if (pictured) {
    // A picture is drawn where the icon is, around the same middle.
    widgets.picture = this->picture_(widgets.root, row.photo ? ROW_PHOTO : ROW_PICTURE);
    lv_obj_align(widgets.picture, slider_top ? LV_ALIGN_TOP_LEFT : LV_ALIGN_LEFT_MID, row.photo ? px(9) : px(13),
                 slider_top ? px(11) : 0);
    widgets.badge = this->label_(widgets.picture, this->dial_(), this->palette_->text, "");
    lv_obj_center(widgets.badge);
  }
  widgets.label = this->label_(widgets.root, this->medium_(), this->palette_->text, "");
  widgets.text = this->label_(widgets.root, this->medium_(), this->palette_->text_soft, "");

  if (level_slider) {
    one_line(widgets.label, row_width - left - px(18));
    lv_obj_align(widgets.label, LV_ALIGN_TOP_LEFT, left, px(12));
    this->build_level_(index, left, px(18));
    return;
  }
  if (row.kind == "slider") {
    one_line(widgets.label, row_width - left - px(90));
    lv_obj_align(widgets.label, LV_ALIGN_TOP_LEFT, left, px(16));
    lv_obj_align(widgets.text, LV_ALIGN_TOP_RIGHT, -px(18), px(16));
    widgets.slider = this->slider_(widgets.root, CTL_SLIDER + code, "slider:" + row.id);
    lv_obj_set_width(widgets.slider, row_width - px(56));
    lv_obj_align(widgets.slider, LV_ALIGN_BOTTOM_MID, 0, -px(22));
    lv_slider_set_range(widgets.slider, row.min, row.max);
    // Only the knob is taken, so that a finger on the track scrolls the list.
    lv_obj_add_flag(widgets.slider, LV_OBJ_FLAG_ADV_HITTEST);
    return;
  }
  if (row.kind == "stepper") {
    one_line(widgets.label, row_width - left - px(220));
    lv_obj_align(widgets.label, LV_ALIGN_LEFT_MID, left, 0);
    lv_obj_t *plus = this->icon_button_(widgets.root, CTL_PLUS + code, "plus:" + row.id, "plus");
    lv_obj_set_size(plus, px(60), px(52));
    lv_obj_set_style_bg_color(plus, lv_color_hex(this->palette_->track), 0);
    lv_obj_align(plus, LV_ALIGN_RIGHT_MID, -px(12), 0);
    lv_obj_t *minus = this->icon_button_(widgets.root, CTL_MINUS + code, "minus:" + row.id, "minus");
    lv_obj_set_size(minus, px(60), px(52));
    lv_obj_set_style_bg_color(minus, lv_color_hex(this->palette_->track), 0);
    lv_obj_align(minus, LV_ALIGN_RIGHT_MID, -px(148), 0);
    lv_obj_set_width(widgets.text, px(72));
    lv_obj_set_style_text_align(widgets.text, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_set_style_text_color(widgets.text, lv_color_hex(this->palette_->text), 0);
    lv_obj_align(widgets.text, LV_ALIGN_RIGHT_MID, -px(74), 0);
    return;
  }
  if (level) {
    const int32_t right = row.kind == "nav" ? px(46) : px(18);
    if (row.kind == "nav") {
      widgets.trailing = this->icon_(widgets.root, "right", this->palette_->text_faint);
      lv_obj_align(widgets.trailing, LV_ALIGN_RIGHT_MID, -px(10), 0);
    }
    one_line(widgets.label, row_width - left - right);
    lv_obj_align(widgets.label, LV_ALIGN_TOP_LEFT, left, px(12));
    this->build_level_(index, left, right);
    if (row.kind == "toggle") {
      widgets.spinner = this->spinner_(widgets.root, pictured ? px(44) : px(30));
      lv_obj_align(widgets.spinner, LV_ALIGN_LEFT_MID, pictured ? px(9) : px(15), 0);
    }
    return;
  }

  int32_t right = px(16);
  if (touchable && row.more) {
    // A second button: a light's level page, or an item's menu.
    widgets.trailing = this->icon_button_(widgets.root, CTL_MORE + code, "more:" + row.id,
                                          row.kind == "toggle" ? "tune" : "more");
    lv_obj_set_size(widgets.trailing, px(64), px(52));
    lv_obj_set_style_bg_color(widgets.trailing, lv_color_hex(this->palette_->track), 0);
    lv_obj_align(widgets.trailing, LV_ALIGN_RIGHT_MID, -px(6), 0);
    right = px(78);
  } else if (row.kind == "nav") {
    widgets.trailing = this->icon_(widgets.root, "right", this->palette_->text_faint);
    lv_obj_align(widgets.trailing, LV_ALIGN_RIGHT_MID, -px(10), 0);
    right = px(46);
  } else if (row.kind == "action" || (row.kind == "toggle" && !iconed)) {
    // A toggle with no icon to light shows that it is on as an action does.
    widgets.trailing = this->icon_(widgets.root, "check", this->accent_);
    lv_obj_align(widgets.trailing, LV_ALIGN_RIGHT_MID, -px(14), 0);
    right = px(50);
  }
  lv_obj_align(widgets.text, LV_ALIGN_RIGHT_MID, -right, 0);
  // A row with words at its right keeps room for them.
  const int32_t label_width = row_width - left - right - (row.text.empty() ? px(4) : px(84));
  // A second line sits under the label, both a little off the middle.
  one_line(widgets.label, label_width);
  lv_obj_align(widgets.label, LV_ALIGN_LEFT_MID, left, row.sub.empty() ? 0 : -px(11));
  if (!row.sub.empty()) {
    widgets.sub = this->label_(widgets.root, this->small_(), this->palette_->text_faint, "");
    one_line(widgets.sub, label_width);
    lv_obj_align(widgets.sub, LV_ALIGN_LEFT_MID, left, px(13));
  }
  if (touchable && row.kind != "nav") {
    // The sign that a touch was taken turns around the icon, or at the row's right when it has none.
    widgets.spinner = this->spinner_(widgets.root, pictured ? px(44) : px(30));
    if (row.icon.empty() && !pictured) {
      lv_obj_align(widgets.spinner, LV_ALIGN_RIGHT_MID, -(right + px(4)), 0);
    } else {
      lv_obj_align(widgets.spinner, LV_ALIGN_LEFT_MID, pictured ? px(9) : px(15), 0);
    }
  }
}

/// A bar runs across the list on no surface of its own. Its choices share its width, as far as a choice's own, and sit
/// in its middle as words: the one chosen bright and the rest dim, as the strip's tabs are, each with a surface only
/// under a finger.
void Navigator::build_bar_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  const int32_t row_width = width() - 2 * GAP;
  widgets.root = this->box_(this->nav_body_);
  lv_obj_set_size(widgets.root, row_width, px(52));
  lv_obj_set_flex_flow(widgets.root, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(widgets.root, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  // The dump reads the bar by the choice that is on.
  widgets.label = this->label_(widgets.root, this->medium_(), this->palette_->text, "");
  lv_obj_add_flag(widgets.label, LV_OBJ_FLAG_HIDDEN);
  lv_obj_add_flag(widgets.label, LV_OBJ_FLAG_IGNORE_LAYOUT);
  const size_t count = row.choices.size();
  const int32_t each = count == 0 ? 0 : std::min<int32_t>(px(96), row_width / (int32_t) count);
  for (size_t i = 0; i < count; i++) {
    const Choice &choice = row.choices[i];
    lv_obj_t *button = this->button_(widgets.root, choice_control(index, i), "choice:" + choice.id);
    lv_obj_set_size(button, each, px(44));
    lv_obj_set_style_radius(button, px(12), 0);
    lv_obj_set_style_bg_opa(button, LV_OPA_TRANSP, 0);
    lv_obj_set_style_bg_opa(button, this->x4_() ? this->palette_->surface_opa : LV_OPA_COVER, LV_STATE_PRESSED);
    lv_obj_set_style_pad_all(button, 0, 0);
    lv_obj_t *label = this->label_(button, this->medium_(), this->palette_->text_faint, "");
    one_line(label, each - px(4));
    lv_obj_set_style_text_align(label, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_center(label);
    widgets.parts.push_back(label);
  }
}

/// An entry is read across: a time in a column of its own, the name after it, and
/// each value in a column of its own at the right, in its color. It runs across the list, and a touch opens it.
void Navigator::build_entry_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  const int32_t row_width = width() - 2 * GAP;
  const int32_t left = px(18), time = px(110), column = px(72), right = px(16);
  widgets.root = this->button_(this->nav_body_, CTL_ROW + (intptr_t) index, "row:" + row.id);
  lv_obj_set_size(widgets.root, row_width, px(64));
  widgets.text = this->label_(widgets.root, this->medium_(), this->palette_->text, "");
  one_line(widgets.text, time - px(8));
  lv_obj_align(widgets.text, LV_ALIGN_LEFT_MID, left, 0);
  widgets.label = this->label_(widgets.root, this->medium_(), this->palette_->text, "");
  const int32_t values = (int32_t) row.values.size() * column;
  one_line(widgets.label, row_width - left - time - values - right - px(8));
  lv_obj_align(widgets.label, LV_ALIGN_LEFT_MID, left + time, 0);
  for (size_t i = 0; i < row.values.size(); i++) {
    lv_obj_t *label = this->label_(widgets.root, this->medium_(), this->palette_->text, "");
    one_line(label, column);
    lv_obj_set_style_text_align(label, LV_TEXT_ALIGN_RIGHT, 0);
    lv_obj_align(label, LV_ALIGN_RIGHT_MID, -right - (int32_t) (row.values.size() - 1 - i) * column, 0);
    widgets.parts.push_back(label);
  }
}

/// A thermostat's page, in both themes: the temperature large in the middle of a ring open at the
/// bottom, the ring in the color of what the thermostat is doing, each setpoint a balloon on the ring where its value
/// falls between the dial's limits, and a step down and up in the ring's opening for the setpoint chosen. Under the dial
/// each setpoint is written in its balloon's color, and a touch on one chooses it. The mode and fan stand at the dial's
/// left and the hold and preset at its right as round buttons with what is chosen under them, what it is doing and the
/// humidity are over it, and its message is along the bottom. It is fitted to the screen, so that nothing scrolls off.
void Navigator::build_thermostat_() {
  const Page &page = this->nav_page_;
  lv_obj_set_layout(this->nav_body_, LV_LAYOUT_NONE);
  lv_obj_set_style_pad_all(this->nav_body_, 0, 0);
  // A round surface: the wallpaper lightened in X4, and the theme's own in OS 3.
  auto round = [this](lv_obj_t *obj) {
    lv_obj_set_style_radius(obj, LV_RADIUS_CIRCLE, 0);
    if (this->x4_()) {
      lv_obj_set_style_bg_color(obj, lv_color_white(), 0);
      lv_obj_set_style_bg_opa(obj, ROUND_OPA, 0);
      lv_obj_set_style_bg_color(obj, lv_color_white(), LV_STATE_PRESSED);
      lv_obj_set_style_bg_opa(obj, ROUND_PRESSED_OPA, LV_STATE_PRESSED);
    } else {
      lv_obj_set_style_bg_color(obj, lv_color_hex(this->palette_->surface), 0);
      lv_obj_set_style_bg_opa(obj, this->palette_->surface_opa, 0);
    }
  };
  std::vector<size_t> left, right, setpoints, notes;
  size_t temperature = page.rows.size(), message = page.rows.size();
  for (size_t i = 0; i < page.rows.size(); i++) {
    const Row &row = page.rows[i];
    if (row.kind == "stepper") {
      setpoints.push_back(i);
    } else if (row.id == "dial") {
      temperature = i;
    } else if (row.id == "message") {
      message = i;
    } else if (row.kind == "nav" || row.id == "mode") {
      const bool held = row.id.rfind("holds:", 0) == 0 || row.id.rfind("presets:", 0) == 0;
      (held ? right : left).push_back(i);
    } else {
      notes.push_back(i);
    }
  }
  // A dial rebuilt on its own page stays as it was touched, with the setpoint picked; another page's starts at rest.
  if (this->thermo_page_ != page.id || setpoints.empty()) {
    this->thermo_engaged_ = false;
    this->thermo_changed_ = false;
    this->thermo_pick_id_.clear();
    this->thermo_page_ = page.id;
  }
  this->thermo_pulsing_ = false;
  this->thermo_pick_ = SIZE_MAX;
  this->thermo_mark_ = nullptr;
  this->thermo_drag_ = SIZE_MAX;
  for (size_t i : setpoints) {
    if (page.rows[i].id == this->thermo_pick_id_)
      this->thermo_pick_ = i;
  }

  const int32_t body = height() - HEADER - (this->strip_on_top_() ? STRIP : 0) - (page.has_now ? NOW_STRIP : 0) -
                       (this->bottom_bar_() ? BOTTOM_BAR : 0);
  const int32_t line = lv_font_get_line_height(this->small_());
  const int32_t notes_height = notes.empty() ? 0 : line + px(12);
  const int32_t message_height = message < page.rows.size() ? line + px(12) : 0;
  const int32_t spare = body - notes_height - message_height - px(8);
  const int32_t dial = std::max<int32_t>(px(140), std::min<int32_t>({spare, width() / 2, THERMO_DIAL}));
  // What is drawn sits in the middle of the page, top to bottom.
  int32_t y = std::max<int32_t>(0, (body - notes_height - dial - px(8) - message_height) / 2);

  if (!notes.empty()) {
    lv_obj_t *band = this->box_(this->nav_body_);
    lv_obj_set_size(band, width(), notes_height);
    lv_obj_set_pos(band, 0, y);
    lv_obj_set_flex_flow(band, LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(band, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
    lv_obj_set_style_pad_column(band, px(24), 0);
    for (size_t i : notes) {
      RowWidgets &widgets = this->rows_[i];
      widgets.root = this->box_(band);
      lv_obj_set_size(widgets.root, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
      lv_obj_set_flex_flow(widgets.root, LV_FLEX_FLOW_ROW);
      lv_obj_set_style_pad_column(widgets.root, px(6), 0);
      widgets.label = this->label_(widgets.root, this->small_(), this->palette_->text_soft, "");
      widgets.text = this->label_(widgets.root, this->small_(), this->palette_->text, "");
    }
    y += notes_height;
  }

  // The ring runs through the balloons' middles, so that they stay inside the dial.
  const int32_t ring = dial - THERMO_BALLOON;
  const int32_t middle = y + dial / 2;
  if (temperature < page.rows.size()) {
    RowWidgets &widgets = this->rows_[temperature];
    widgets.root = this->box_(this->nav_body_);
    lv_obj_set_size(widgets.root, dial, dial);
    lv_obj_set_pos(widgets.root, (width() - dial) / 2, y);
    widgets.trailing = this->box_(widgets.root);
    lv_obj_set_size(widgets.trailing, ring, ring);
    lv_obj_center(widgets.trailing);
    lv_obj_set_user_data(widgets.trailing, (void *) (intptr_t) temperature);
    lv_obj_add_event_cb(widgets.trailing, Navigator::on_ring_draw_, LV_EVENT_DRAW_MAIN, this);
    // The chosen balloon is drawn larger, past the dial's edge. LVGL redraws a child only within its parent and the
    // parent's own margin, so the dial keeps a balloon's width of margin for a balloon that moves to be drawn whole.
    lv_obj_add_flag(widgets.root, LV_OBJ_FLAG_OVERFLOW_VISIBLE);
    lv_obj_add_event_cb(widgets.root, Navigator::on_dial_margin_, LV_EVENT_REFR_EXT_DRAW_SIZE, nullptr);
    lv_obj_refresh_ext_draw_size(widgets.root);
    // A touch on the inner circle shows the setpoints in it, for the arrows to move together.
    lv_obj_t *inside = this->button_(widgets.root, CTL_ROW + (intptr_t) temperature, "dial");
    const int32_t inner = ring * THERMO_INNER / 100;
    lv_obj_set_size(inside, inner, inner);
    lv_obj_center(inside);
    round(inside);
    widgets.text = this->label_(inside, this->temperature_font_->get_lv_font(), this->palette_->text, "");
    lv_obj_center(widgets.text);
    // The dial says only the temperature.
    widgets.label = this->label_(inside, this->small_(), this->palette_->text_faint, "");
    set_hidden(widgets.label, true);
    if (!setpoints.empty()) {
      // A short white stroke across the inner circle's edge marks the temperature against the setpoints.
      this->thermo_mark_ = lv_line_create(widgets.root);
      lv_obj_remove_style_all(this->thermo_mark_);
      lv_obj_set_size(this->thermo_mark_, dial, dial);
      lv_obj_set_pos(this->thermo_mark_, 0, 0);
      lv_obj_set_style_line_width(this->thermo_mark_, std::max<int32_t>(2, px(3)), 0);
      lv_obj_set_style_line_rounded(this->thermo_mark_, true, 0);
      lv_obj_set_style_line_color(this->thermo_mark_, lv_color_hex(this->palette_->text), 0);
      lv_obj_set_style_line_opa(this->thermo_mark_, LV_OPA_COVER, 0);
      lv_obj_remove_flag(this->thermo_mark_, LV_OBJ_FLAG_CLICKABLE);
      set_hidden(this->thermo_mark_, true);
      // A step down and up in the ring's opening.
      const int32_t below = ring / 2 * 86 / 100;
      for (int up = 0; up < 2; up++) {
        lv_obj_t *step = this->icon_button_(widgets.root, (up ? CTL_PLUS : CTL_MINUS) + (intptr_t) temperature,
                                            std::string(up ? "plus:" : "minus:") + "dial", up ? "up" : "down");
        lv_obj_set_size(step, THERMO_STEP, THERMO_STEP);
        lv_obj_set_style_bg_opa(step, LV_OPA_TRANSP, 0);
        lv_obj_set_style_bg_color(step, lv_color_white(), LV_STATE_PRESSED);
        lv_obj_set_style_bg_opa(step, ROUND_PRESSED_OPA, LV_STATE_PRESSED);
        lv_obj_set_style_radius(step, LV_RADIUS_CIRCLE, 0);
        lv_obj_align(step, LV_ALIGN_CENTER, (up ? 1 : -1) * THERMO_STEP / 2, below);
      }
      // While the dial is touched its setpoints are written in its middle, side by side where there are two.
      lv_obj_t *numbers = this->box_(inside);
      lv_obj_set_size(numbers, LV_SIZE_CONTENT, LV_SIZE_CONTENT);
      lv_obj_set_flex_flow(numbers, LV_FLEX_FLOW_ROW);
      lv_obj_set_flex_align(numbers, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
      lv_obj_set_style_pad_column(numbers, px(12), 0);
      lv_obj_align(numbers, LV_ALIGN_CENTER, 0, inner * 9 / 100);
      for (size_t i : setpoints)
        this->rows_[i].text = this->label_(numbers, this->setpoint_font_->get_lv_font(), this->palette_->text, "");
    }
    for (size_t i : setpoints) {
      RowWidgets &point = this->rows_[i];
      point.knob = this->button_(widgets.root, CTL_ROW + (intptr_t) i, "balloon:" + page.rows[i].id);
      point.root = point.knob;
      lv_obj_set_size(point.knob, THERMO_BALLOON, THERMO_BALLOON);
      lv_obj_set_style_radius(point.knob, LV_RADIUS_CIRCLE, 0);
      lv_obj_set_style_bg_opa(point.knob, LV_OPA_COVER, 0);
      lv_obj_add_event_cb(point.knob, Navigator::on_balloon_draw_, LV_EVENT_DRAW_MAIN_END, nullptr);
      lv_obj_add_event_cb(point.knob, Navigator::on_balloon_draw_, LV_EVENT_REFR_EXT_DRAW_SIZE, nullptr);
      lv_obj_refresh_ext_draw_size(point.knob);
      // A balloon is dragged around the ring to its value, and is easier to catch than it is large.
      lv_obj_set_ext_click_area(point.knob, px(10));
      lv_obj_remove_flag(point.knob, LV_OBJ_FLAG_SCROLL_CHAIN);
      lv_obj_remove_flag(point.knob, LV_OBJ_FLAG_GESTURE_BUBBLE);
      for (lv_event_code_t code : {LV_EVENT_PRESSED, LV_EVENT_PRESSING, LV_EVENT_RELEASED, LV_EVENT_PRESS_LOST})
        lv_obj_add_event_cb(point.knob, Navigator::on_balloon_drag_, code, this);
      point.knob_label = this->label_(point.knob, this->small_(), BALLOON_TEXT, "");
      lv_obj_center(point.knob_label);
      // What the setpoint is for is not written on the dial.
      point.label = this->label_(point.knob, this->small_(), BALLOON_TEXT, "");
      set_hidden(point.label, true);
    }
  }

  // The round buttons stand in a column either side of the dial, around its middle.
  const int32_t side = (width() - dial) / 2;
  auto column = [&](const std::vector<size_t> &items, int32_t center) {
    const int32_t step = THERMO_BUTTON + px(4) + line + px(12);
    int32_t top = middle - ((int32_t) items.size() * step - px(12)) / 2;
    for (size_t i : items) {
      const Row &row = page.rows[i];
      RowWidgets &widgets = this->rows_[i];
      widgets.root = row.kind == "nav" ? this->button_(this->nav_body_, CTL_ROW + (intptr_t) i, "row:" + row.id)
                                       : this->box_(this->nav_body_);
      lv_obj_set_size(widgets.root, THERMO_BUTTON, THERMO_BUTTON);
      lv_obj_set_pos(widgets.root, center - THERMO_BUTTON / 2, top);
      round(widgets.root);
      widgets.icon =
          this->icon_(widgets.root, row.icon.empty() ? "thermostat" : row.icon.c_str(), this->palette_->text_soft);
      lv_obj_center(widgets.icon);
      // The X4 theme's picture where the driver gives one, drawn over the round in place of the icon.
      widgets.picture = this->picture_(widgets.root, THERMO_BUTTON);
      lv_obj_center(widgets.picture);
      // Under it, what is chosen.
      widgets.text = this->label_(this->nav_body_, this->small_(), this->palette_->text_soft, "");
      one_line(widgets.text, side - px(8));
      lv_obj_set_style_text_align(widgets.text, LV_TEXT_ALIGN_CENTER, 0);
      lv_obj_set_pos(widgets.text, center - (side - px(8)) / 2, top + THERMO_BUTTON + px(4));
      widgets.label = this->label_(widgets.root, this->small_(), this->palette_->text_faint, "");
      set_hidden(widgets.label, true);
      top += step;
    }
  };
  column(left, side / 2);
  column(right, width() - side / 2);
  y += dial + px(8);

  if (message < page.rows.size()) {
    RowWidgets &widgets = this->rows_[message];
    widgets.root = this->box_(this->nav_body_);
    lv_obj_set_size(widgets.root, width(), message_height);
    lv_obj_set_pos(widgets.root, 0, y);
    widgets.label = this->label_(widgets.root, this->small_(), this->palette_->text_soft, "");
    one_line(widgets.label, width() - 2 * GAP);
    lv_obj_set_style_text_align(widgets.label, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_center(widgets.label);
    widgets.text = this->label_(widgets.root, this->small_(), this->palette_->text_soft, "");
    set_hidden(widgets.text, true);
  }
}

/// A setpoint's balloon where its value falls on the thermostat's ring, and its number in the dial's middle, both in
/// its color.
void Navigator::update_setpoint_(size_t index) {
  const Page &page = this->nav_page_;
  const Row &row = page.rows[index];
  RowWidgets &widgets = this->rows_[index];
  size_t temperature = page.rows.size();
  for (size_t i = 0; i < page.rows.size(); i++) {
    if (page.rows[i].id == "dial")
      temperature = i;
  }
  if (widgets.knob == nullptr || temperature >= page.rows.size())
    return;
  const Row &dial = page.rows[temperature];
  const uint32_t color = row.color >= 0 ? (uint32_t) row.color : this->palette_->text;
  lv_obj_set_style_bg_color(widgets.knob, lv_color_hex(color), 0);
  lv_obj_set_style_bg_color(widgets.knob, lv_color_hex(color), LV_STATE_PRESSED);
  // The one picked is larger and in front.
  const bool picked = this->thermo_engaged_ && index == this->thermo_pick_;
  const int32_t size = picked ? THERMO_BALLOON * 8 / 7 : THERMO_BALLOON;
  lv_obj_set_size(widgets.knob, size, size);
  lv_obj_refresh_ext_draw_size(widgets.knob);
  if (picked)
    lv_obj_move_foreground(widgets.knob);
  // A balloon being dragged shows where it is; the rest show the thermostat's own, as the driver writes it.
  const bool dragged = index == this->thermo_drag_;
  const float value = dragged ? this->thermo_drag_value_ : strtof(row.text.c_str(), nullptr);
  const std::string number = dragged ? setpoint_text(value, row.step) : number_and_unit(row.text).first;
  lv_label_set_text(widgets.knob_label, number.c_str());
  if (widgets.text != nullptr) {
    lv_label_set_text(widgets.text, number.c_str());
    lv_obj_set_style_text_color(widgets.text, lv_color_hex(color), 0);
  }
  const float span = std::max(1, dial.max - dial.min);
  const float along = std::max(0.0f, std::min(1.0f, (value - (float) dial.min) / span));
  const float angle = (float) (THERMO_FROM + along * THERMO_SWEEP) * (float) M_PI / 180.0f;
  const int32_t radius = (lv_obj_get_style_width(this->rows_[temperature].root, LV_PART_MAIN) - THERMO_BALLOON) / 2;
  lv_obj_align(widgets.knob, LV_ALIGN_CENTER, (int32_t) lroundf(radius * cosf(angle)),
               (int32_t) lroundf(radius * sinf(angle)));
  this->show_thermo_numbers_();
}

/// The dial's middle: the temperature alone at rest, and while it is touched the temperature small at the top over
/// the setpoints, one large or two side by side, the one picked of two larger.
void Navigator::show_thermo_numbers_() {
  const Page &page = this->nav_page_;
  size_t temperature = page.rows.size(), count = 0;
  lv_obj_t *numbers = nullptr;
  for (size_t i = 0; i < page.rows.size() && i < this->rows_.size(); i++) {
    if (page.rows[i].id == "dial")
      temperature = i;
    if (page.rows[i].kind == "stepper" && this->rows_[i].text != nullptr) {
      count++;
      numbers = lv_obj_get_parent(this->rows_[i].text);
    }
  }
  if (temperature >= page.rows.size() || temperature >= this->rows_.size() || this->rows_[temperature].text == nullptr)
    return;
  lv_obj_t *now = this->rows_[temperature].text;
  const bool engaged = this->thermo_engaged_ && numbers != nullptr;
  lv_obj_set_style_text_font(now, engaged ? this->large_() : this->temperature_font_->get_lv_font(), 0);
  const int32_t inner = lv_obj_get_style_width(lv_obj_get_parent(now), LV_PART_MAIN);
  lv_obj_align(now, LV_ALIGN_CENTER, 0, engaged ? -inner / 4 : 0);
  if (numbers == nullptr)
    return;
  set_hidden(numbers, !engaged);
  for (size_t i = 0; i < page.rows.size() && i < this->rows_.size(); i++) {
    lv_obj_t *label = this->rows_[i].text;
    if (page.rows[i].kind != "stepper" || label == nullptr)
      continue;
    set_hidden(label, false);
    font::Font *font = count == 1                ? this->temperature_font_
                             : i == this->thermo_pick_ ? this->setpoint_font_large_
                                                       : this->setpoint_font_;
    lv_obj_set_style_text_font(label, font->get_lv_font(), 0);
  }
}

/// A touch on the dial shows its setpoints in the middle and starts the wait for the dial to rest again. A change of
/// a setpoint stops the numbers' pulse, which starts again once the touches stop.
void Navigator::engage_thermo_(bool changed) {
  const Page &page = this->nav_page_;
  bool any = false;
  for (const Row &row : page.rows)
    any = any || row.kind == "stepper";
  if (!any)
    return;
  this->thermo_engaged_ = true;
  this->thermo_page_ = page.id;
  this->thermo_touched_at_ = millis();
  if (changed) {
    this->thermo_changed_ = true;
    this->pulse_thermo_(false);
  }
  for (size_t i = 0; i < page.rows.size() && i < this->rows_.size(); i++) {
    if (page.rows[i].kind == "stepper")
      this->update_setpoint_(i);
  }
}

/// The dial back at rest: the temperature alone, no setpoint picked.
void Navigator::rest_thermo_() {
  this->thermo_engaged_ = false;
  this->thermo_changed_ = false;
  this->pulse_thermo_(false);
  this->thermo_pick_ = SIZE_MAX;
  this->thermo_pick_id_.clear();
  const Page &page = this->nav_page_;
  for (size_t i = 0; i < page.rows.size() && i < this->rows_.size(); i++) {
    if (page.rows[i].kind == "stepper")
      this->update_setpoint_(i);
  }
  this->show_thermo_numbers_();
}

/// A dial left alone rests at once if nothing was changed. One that was changed pulses its numbers until it rests.
void Navigator::tick_thermo_(uint32_t now) {
  if (!this->thermo_engaged_)
    return;
  if (!this->nav_built_ || this->nav_page_.kind != "thermostat" || this->nav_page_.id != this->thermo_page_ ||
      this->rows_.size() != this->nav_page_.rows.size()) {
    this->thermo_engaged_ = false;
    this->thermo_changed_ = false;
    this->thermo_pulsing_ = false;
    return;
  }
  if (this->thermo_drag_ != SIZE_MAX) {
    this->thermo_touched_at_ = now;
    return;
  }
  const uint32_t since = now - this->thermo_touched_at_;
  if (since >= THERMO_REST || (since >= THERMO_SETTLE && !this->thermo_changed_)) {
    this->rest_thermo_();
  } else if (since >= THERMO_SETTLE && !this->thermo_pulsing_) {
    this->pulse_thermo_(true);
  }
}

void Navigator::pulse_thermo_(bool on) {
  this->thermo_pulsing_ = on;
  const Page &page = this->nav_page_;
  for (size_t i = 0; i < page.rows.size() && i < this->rows_.size(); i++) {
    lv_obj_t *label = this->rows_[i].text;
    if (page.rows[i].kind != "stepper" || label == nullptr)
      continue;
    lv_anim_delete(label, Navigator::on_number_pulse_);
    lv_obj_set_style_opa(label, LV_OPA_COVER, 0);
    if (!on)
      continue;
    lv_anim_t anim;
    lv_anim_init(&anim);
    lv_anim_set_var(&anim, label);
    lv_anim_set_exec_cb(&anim, Navigator::on_number_pulse_);
    lv_anim_set_values(&anim, LV_OPA_COVER, LV_OPA_40);
    lv_anim_set_duration(&anim, THERMO_PULSE);
    lv_anim_set_reverse_duration(&anim, THERMO_PULSE);
    lv_anim_set_repeat_count(&anim, LV_ANIM_REPEAT_INFINITE);
    lv_anim_start(&anim);
  }
}

void Navigator::on_number_pulse_(void *label, int32_t opa) {
  lv_obj_set_style_opa((lv_obj_t *) label, (lv_opa_t) opa, 0);
}

/// The color a ring's colors blend to a part of the way along them, spread evenly.
static lv_color_t ring_color(const std::vector<uint32_t> &colors, float along) {
  if (colors.size() == 1)
    return lv_color_hex(colors[0]);
  const float at = std::max(0.0f, std::min(1.0f, along)) * (float) (colors.size() - 1);
  const size_t from = std::min((size_t) at, colors.size() - 2);
  const uint8_t mix = (uint8_t) lroundf((at - (float) from) * 255.0f);
  return lv_color_mix(lv_color_hex(colors[from + 1]), lv_color_hex(colors[from]), mix);
}

/// A thermostat's ring in the colors of its mode, a few degrees at a time: top to bottom, or swept clockwise from the
/// bottom. It is faint while the thermostat waits, and a faint white with no colors.
void Navigator::on_ring_draw_(lv_event_t *event) {
  auto *self = static_cast<Navigator *>(lv_event_get_user_data(event));
  lv_obj_t *obj = (lv_obj_t *) lv_event_get_current_target(event);
  const size_t index = (size_t) (intptr_t) lv_obj_get_user_data(obj);
  if (index >= self->nav_page_.rows.size())
    return;
  const Row &row = self->nav_page_.rows[index];
  lv_area_t box;
  lv_obj_get_coords(obj, &box);
  lv_draw_arc_dsc_t arc;
  lv_draw_arc_dsc_init(&arc);
  arc.center = {(box.x1 + box.x2 + 1) / 2, (box.y1 + box.y2 + 1) / 2};
  arc.radius = (uint16_t) (lv_area_get_width(&box) / 2);
  arc.width = THERMO_RING;
  arc.rounded = true;
  lv_layer_t *layer = lv_event_get_layer(event);
  if (row.ring.empty()) {
    arc.color = lv_color_white();
    arc.opa = LV_OPA_10;
    arc.start_angle = THERMO_FROM;
    arc.end_angle = (THERMO_FROM + THERMO_SWEEP) % 360;
    lv_draw_arc(layer, &arc);
    return;
  }
  arc.opa = row.on ? LV_OPA_COVER : LV_OPA_20;
  // The pieces of a full ring overlap by a degree so that no seam shows. A faint one's would show brighter where they
  // did, so its pieces only meet, and its ends stop short by their round caps.
  const int32_t overlap = row.on ? 1 : 0;
  const int32_t cap = row.on ? 0
                             : std::max<int32_t>(1, lroundf(THERMO_RING / 2.0f / (arc.radius - THERMO_RING / 2.0f) *
                                                            180.0f / (float) M_PI));
  const int32_t pieces = THERMO_SWEEP / THERMO_PIECE;
  for (int32_t k = 0; k < pieces; k++) {
    const int32_t from = THERMO_FROM + k * THERMO_PIECE;
    const float middle = (float) from + THERMO_PIECE / 2.0f;
    const float along = row.sweep ? fmodf(middle + 270.0f, 360.0f) / 360.0f
                                  : (sinf(middle * (float) M_PI / 180.0f) + 1.0f) / 2.0f;
    arc.color = ring_color(row.ring, along);
    const bool first = k == 0, last = k + 1 == pieces;
    arc.start_angle = (from + (last && !first ? cap : 0)) % 360;
    arc.end_angle = (from + THERMO_PIECE + (last ? 0 : overlap) - (first && !last ? cap : 0)) % 360;
    arc.rounded = first || last;
    lv_draw_arc(layer, &arc);
  }
}

void Navigator::on_dial_margin_(lv_event_t *event) { lv_event_set_ext_draw_size(event, THERMO_BALLOON); }

void Navigator::on_balloon_drag_(lv_event_t *event) {
  auto *self = static_cast<Navigator *>(lv_event_get_user_data(event));
  self->drag_balloon_(lv_event_get_code(event), (lv_obj_t *) lv_event_get_current_target(event));
}

/// A balloon dragged around the dial follows the finger along the ring, in its setpoint's steps and within its limits,
/// and the value it is let go at is sent. A touch that stays put only picks it.
void Navigator::drag_balloon_(lv_event_code_t code, lv_obj_t *balloon) {
  const size_t index = (size_t) ((intptr_t) lv_obj_get_user_data(balloon) & 0xFFF);
  Page &page = this->nav_page_;
  if (index >= page.rows.size() || index >= this->rows_.size())
    return;
  lv_point_t at{};
  if (lv_indev_active() != nullptr)
    lv_indev_get_point(lv_indev_active(), &at);
  if (code == LV_EVENT_PRESSED) {
    this->thermo_press_ = at;
    return;
  }
  Row &row = page.rows[index];
  if (code == LV_EVENT_PRESSING) {
    const int32_t moved = std::abs(at.x - this->thermo_press_.x) + std::abs(at.y - this->thermo_press_.y);
    if (this->thermo_drag_ != index && moved < px(8))
      return;
    size_t temperature = page.rows.size();
    for (size_t i = 0; i < page.rows.size(); i++) {
      if (page.rows[i].id == "dial")
        temperature = i;
    }
    if (temperature >= page.rows.size())
      return;
    const Row &dial = page.rows[temperature];
    lv_area_t box;
    lv_obj_get_coords(lv_obj_get_parent(balloon), &box);
    const float dx = at.x - (box.x1 + box.x2 + 1) / 2.0f, dy = at.y - (box.y1 + box.y2 + 1) / 2.0f;
    float around = atan2f(dy, dx) * 180.0f / (float) M_PI - (float) THERMO_FROM;
    while (around < 0.0f)
      around += 360.0f;
    while (around >= 360.0f)
      around -= 360.0f;
    // In the ring's opening the balloon stays at the nearer end.
    if (around > THERMO_SWEEP)
      around = around - THERMO_SWEEP < (360.0f - THERMO_SWEEP) / 2.0f ? (float) THERMO_SWEEP : 0.0f;
    float value = (float) dial.min + around / THERMO_SWEEP * (float) (dial.max - dial.min);
    value = roundf(value / row.step) * row.step;
    if (row.max > row.min)
      value = std::max((float) row.min, std::min((float) row.max, value));
    // The balloon dragged is the one the arrows move after.
    this->thermo_drag_ = index;
    this->thermo_drag_value_ = value;
    this->thermo_pick_ = index;
    this->thermo_pick_id_ = row.id;
    this->engage_thermo_(false);
    return;
  }
  if (this->thermo_drag_ != index)
    return;
  this->thermo_drag_ = SIZE_MAX;
  const std::string value = setpoint_text(this->thermo_drag_value_, row.step);
  // It stays where it was let go until the thermostat's own setpoint comes back.
  row.text = value + number_and_unit(row.text).second;
  this->send_("set", {{"id", row.id}, {"value", value}});
  this->engage_thermo_(true);
}

/// The temperature's mark on the dial, where it falls between the dial's limits as the setpoints' balloons do.
void Navigator::place_thermo_mark_(const Row &row) {
  if (this->thermo_mark_ == nullptr)
    return;
  char *end = nullptr;
  const float now = strtof(row.text.c_str(), &end);
  const bool known = end != row.text.c_str() && row.max > row.min;
  set_hidden(this->thermo_mark_, !known);
  if (!known)
    return;
  const float along = std::max(0.0f, std::min(1.0f, (now - (float) row.min) / (float) (row.max - row.min)));
  const float angle = (float) (THERMO_FROM + along * THERMO_SWEEP) * (float) M_PI / 180.0f;
  const int32_t dial = lv_obj_get_style_width(this->thermo_mark_, LV_PART_MAIN);
  const int32_t ring = dial - THERMO_BALLOON;
  const float inner = ring * THERMO_INNER / 200.0f, half = ring * THERMO_MARK / 200.0f;
  for (int i = 0; i < 2; i++) {
    const float at = inner + (i ? half : -half);
    this->thermo_mark_points_[i] = {(lv_value_precise_t) lroundf(dial / 2.0f + at * cosf(angle)),
                                    (lv_value_precise_t) lroundf(dial / 2.0f + at * sinf(angle))};
  }
  lv_line_set_points(this->thermo_mark_, this->thermo_mark_points_, 2);
}

/// A balloon is a circle drawn out to a point at the dial's middle: the point is drawn here, past
/// the circle LVGL draws, out to where the two lines from it touch the circle.
void Navigator::on_balloon_draw_(lv_event_t *event) {
  lv_obj_t *obj = (lv_obj_t *) lv_event_get_current_target(event);
  const float radius = lv_obj_get_width(obj) / 2.0f;
  if (lv_event_get_code(event) == LV_EVENT_REFR_EXT_DRAW_SIZE) {
    lv_event_set_ext_draw_size(event, (int32_t) (radius / 2) + 1);
    return;
  }
  lv_area_t own, dial;
  lv_obj_get_coords(obj, &own);
  lv_obj_get_coords(lv_obj_get_parent(obj), &dial);
  const float x = (own.x1 + own.x2 + 1) / 2.0f, y = (own.y1 + own.y2 + 1) / 2.0f;
  const float dx = (dial.x1 + dial.x2 + 1) / 2.0f - x, dy = (dial.y1 + dial.y2 + 1) / 2.0f - y;
  const float length = sqrtf(dx * dx + dy * dy);
  if (length < 1.0f)
    return;
  // Toward the middle, and the circle's points a quarter turn either side of it seen from the point.
  const float ux = dx / length, uy = dy / length, side = radius * (float) M_SQRT1_2;
  lv_draw_triangle_dsc_t triangle;
  lv_draw_triangle_dsc_init(&triangle);
  triangle.color = lv_obj_get_style_bg_color(obj, LV_PART_MAIN);
  triangle.opa = LV_OPA_COVER;
  triangle.p[0] = {(lv_value_precise_t) (x + ux * radius * (float) M_SQRT2),
                   (lv_value_precise_t) (y + uy * radius * (float) M_SQRT2)};
  triangle.p[1] = {(lv_value_precise_t) (x + side * (ux - uy)), (lv_value_precise_t) (y + side * (ux + uy))};
  triangle.p[2] = {(lv_value_precise_t) (x + side * (ux + uy)), (lv_value_precise_t) (y + side * (uy - ux))};
  lv_draw_triangle(lv_event_get_layer(event), &triangle);
}

void Navigator::update_row_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  RowWidgets &widgets = this->rows_[index];
  if (widgets.root == nullptr)
    return;
  if (row.kind == "bar") {
    this->words_(widgets.label, "");
    for (size_t i = 0; i < widgets.parts.size() && i < row.choices.size(); i++) {
      const Choice &choice = row.choices[i];
      this->words_(widgets.parts[i], choice.label);
      lv_obj_set_style_text_color(widgets.parts[i],
                                  lv_color_hex(choice.on ? this->palette_->text : this->palette_->text_faint), 0);
      if (choice.on)
        this->words_(widgets.label, choice.label);
    }
    return;
  }
  this->words_(widgets.label, row.label);
  this->words_(widgets.text, row.text);
  if (row.kind == "entry") {
    for (size_t i = 0; i < widgets.parts.size() && i < row.values.size(); i++) {
      const Cell &cell = row.values[i];
      this->words_(widgets.parts[i], cell.text);
      lv_obj_set_style_text_color(
          widgets.parts[i], lv_color_hex(cell.color >= 0 ? (uint32_t) cell.color : this->palette_->text), 0);
    }
    return;
  }
  if (row.kind == "pill") {
    // A pill's words are as wide as they are. Where it says what its group has on, the group's name over it is
    // smaller.
    lv_obj_set_style_text_font(widgets.label, row.text.empty() ? this->medium_() : this->small_(), 0);
    set_hidden(widgets.trailing, row.text.empty());
    if (row.action.empty()) {
      lv_obj_remove_flag(widgets.part, LV_OBJ_FLAG_CLICKABLE);
    } else {
      lv_obj_add_flag(widgets.part, LV_OBJ_FLAG_CLICKABLE);
    }
  } else if (this->wide_tiles_()) {
    // A wide tile's name takes two lines where it says nothing of its state, and one over what it says.
    const int32_t words = lv_obj_get_style_width(widgets.root, LV_PART_MAIN) - px(62) - px(8);
    if (row.text.empty()) {
      tile_name(widgets.label, words);
    } else {
      one_line(widgets.label, words);
    }
  } else if (this->nav_page_.kind == "grid") {
    tile_name(widgets.label, lv_obj_get_width(widgets.root) - px(8));
    // A tile with no name has its picture in the middle.
    set_hidden(widgets.label, row.label.empty());
  }
  if (widgets.sub != nullptr)
    this->words_(widgets.sub, row.sub);
  if (widgets.picture != nullptr) {
    this->draw_picture_(widgets.picture, widgets.icon, row.image, this->picture_box_(row), false, true, row.photo);
    // The badge is the picture's own, so it shows and hides with it.
    if (widgets.badge != nullptr)
      this->words_(widgets.badge, row.badge);
    set_hidden(widgets.badge, row.badge.empty());
    // A lit picture takes on the color its row is drawn in, as a bulb takes on its light's.
    const bool tinted = row.on && row.color >= 0 && row.color != 0xFFFFFF;
    lv_obj_set_style_image_recolor(widgets.picture, lv_color_hex(tinted ? (uint32_t) row.color : 0), 0);
    lv_obj_set_style_image_recolor_opa(widgets.picture, tinted ? LV_OPA_60 : LV_OPA_TRANSP, 0);
  }
  this->show_text_(index);
  if (this->nav_page_.kind == "thermostat") {
    // The dial's ring is redrawn in the colors of the thermostat's mode. The rest keep the colors they were built in.
    if (row.id == "dial") {
      lv_obj_invalidate(widgets.trailing);
      this->place_thermo_mark_(row);
      // The dial gives the number alone.
      lv_label_set_text(widgets.text, number_and_unit(row.text).first.c_str());
      this->show_thermo_numbers_();
    } else if (row.kind == "stepper") {
      this->update_setpoint_(index);
    } else if (row.text.empty() && lv_obj_get_parent(widgets.text) == this->nav_body_) {
      // A round button with nothing chosen says what it is for.
      this->words_(widgets.text, row.label);
    }
    return;
  }
  if (row.kind == "header") {
    // X4 headings between rows are in capitals.
    if (this->x4_()) {
      std::string upper = row.label;
      for (char &letter : upper)
        letter = (char) toupper((unsigned char) letter);
      this->words_(widgets.label, upper);
    }
    return;
  }
  const bool checked = row.kind == "action" || (row.kind == "toggle" && row.icon.empty() && row.image.empty());
  const bool marked = row.on && checked;
  if (widgets.icon != nullptr)
    lv_obj_set_style_text_color(widgets.icon,
                                lv_color_hex(row.swatch >= 0  ? (uint32_t) row.swatch
                                             : !row.on        ? this->palette_->text_soft
                                             : row.color >= 0 ? (uint32_t) row.color
                                                              : this->accent_),
                                0);
  // A pill that says what its group has on has the group's name over it, fainter.
  const bool captioned = row.kind == "pill" && !row.text.empty();
  lv_obj_set_style_text_color(
      widgets.label,
      lv_color_hex(marked ? this->accent_ : captioned ? this->palette_->text_faint : this->palette_->text), 0);
  if (checked && !row.more && row.level < 0)
    set_hidden(widgets.trailing, !row.on);
  if (widgets.slider != nullptr) {
    if (!this->held_(widgets.slider))
      lv_slider_set_value(widgets.slider, widgets.knob != nullptr && row.kind != "slider" ? row.level : row.value,
                          LV_ANIM_OFF);
    this->place_knob_(index, lv_slider_get_value(widgets.slider));
  }
}

bool Navigator::held_(lv_obj_t *slider) const {
  return lv_obj_has_state(slider, LV_STATE_PRESSED) ||
         (slider == this->released_slider_ && millis() - this->slider_released_at_ < SLIDER_HOLD);
}

void Navigator::settle_slider_() {
  lv_obj_t *slider = this->released_slider_;
  this->released_slider_ = nullptr;
  if (slider == nullptr)
    return;
  if (slider == this->player_volume_) {
    if (this->has_page_ && this->page_.kind == "player")
      this->update_player_();
    return;
  }
  for (size_t i = 0; i < this->nav_page_.rows.size() && i < this->rows_.size(); i++) {
    if (this->rows_[i].slider == slider)
      this->update_row_(i);
  }
}

bool Navigator::draw_picture_(lv_obj_t *picture, lv_obj_t *icon, const std::string &url, int32_t box, bool cover,
                              bool keep, bool photo) {
  const Picture *held = this->pictures_.want(url, box, cover, photo);
  const void *drawn = lv_image_get_src(picture);
  if (held != nullptr && held->state == Picture::State::READY) {
    if (drawn != &held->image)
      lv_image_set_src(picture, &held->image);
    set_hidden(picture, false);
    set_hidden(icon, true);
    return true;
  }
  if (!keep || drawn == nullptr || held == nullptr || held->state == Picture::State::FAILED) {
    // There is nothing to draw, so the icon stands. A picture on its way leaves the last one up until it is here.
    if (drawn != nullptr)
      lv_image_set_src(picture, nullptr);
    set_hidden(picture, true);
    set_hidden(icon, false);
  }
  return false;
}

/// A cover of what is playing. A new song's cover takes a moment to come, and the last song's is not left up meanwhile:
/// the source's own picture stands in for it until it is here, and when there is none. A new address for the same
/// song, as a source that names its cover afresh on each change gives, leaves the cover up until the new one is here.
void Navigator::draw_song_cover_(CoverPlace &place, const std::string &song, lv_obj_t *picture, lv_obj_t *icon,
                                 const std::string &art, const std::string &stand_in, int32_t box, bool cover) {
  if (song != place.song) {
    place.song = song;
    place.waiting = true;
  }
  const Picture *held = this->pictures_.want(art, box, cover);
  const bool lacking = held == nullptr || held->state == Picture::State::FAILED;
  const bool ready = !lacking && held->state == Picture::State::READY;
  // The source's picture is a small one even where it stands in for a cover: only one cover is held at a time.
  const bool stand = lacking || (place.waiting && !ready && art != stand_in);
  if (this->draw_picture_(picture, icon, stand ? stand_in : art, box, stand ? false : cover, !place.waiting))
    place.waiting = false;
}

/// The cover in the bar for what is playing, or the source's picture where it has none.
void Navigator::draw_now_cover_(const Page &page) {
  this->draw_song_cover_(this->now_cover_place_, page.now_title + "\n" + page.now_artist + "\n" + page.now_source,
                         this->nav_now_picture_, this->nav_now_icon_, page.now_art, page.now_image, NOW_PICTURE,
                         false);
}

/// A row's text, unless its picture is up with a badge that says it already.
void Navigator::show_text_(size_t index) {
  const Row &row = this->nav_page_.rows[index];
  const RowWidgets &widgets = this->rows_[index];
  if (row.kind == "header" || row.kind == "bar")
    return;
  // A pill keeps its words beside a badge, as the Comfort pill gives the temperatures beside its icon.
  const bool badged = widgets.badge != nullptr && shown(widgets.badge) && row.kind != "pill";
  // A slider whose knob carries the level says it there.
  set_hidden(widgets.text,
             widgets.knob != nullptr || badged ||
                 (this->nav_page_.kind == "grid" && row.text.empty()));
}

/// A picture came or was given up: draw what the page shown has of it.
void Navigator::draw_pictures_() {
  if (!this->has_page_)
    return;
  this->show_wallpaper_();
  if (shown(this->saver_))
    this->draw_saver_pictures_();
  if (this->page_.kind == "player") {
    this->draw_cover_();
    return;
  }
  if (this->nav_page_.has_now)
    this->draw_now_cover_(this->nav_page_);
  for (size_t i = 0; i < this->rows_.size() && i < this->nav_page_.rows.size(); i++) {
    const RowWidgets &widgets = this->rows_[i];
    if (widgets.picture == nullptr)
      continue;
    const Row &row = this->nav_page_.rows[i];
    this->draw_picture_(widgets.picture, widgets.icon, row.image, this->picture_box_(row), false, true, row.photo);
    this->show_text_(i);
  }
}

void Navigator::draw_cover_() {
  if (this->player_layout_ < 1)
    return;
  const Page &page = this->page_;
  const std::string song = page.media_title + "\n" + page.media_artist + "\n" + page.media_album;
  this->draw_song_cover_(this->player_cover_place_, song, this->player_cover_picture_, this->player_cover_icon_,
                         page.media_art, page.media_icon, this->cover_, true);
  this->frame_cover_();
}

/// The cover's square has a surface of its own only while it waits for a cover: a cover that is not square is not
/// boxed in.
void Navigator::frame_cover_() {
  const bool covered = !lv_obj_has_flag(this->player_cover_picture_, LV_OBJ_FLAG_HIDDEN);
  lv_obj_set_style_bg_opa(this->player_cover_, covered ? LV_OPA_TRANSP : LV_OPA_COVER, 0);
}

/// A picture's memory is about to be freed: nothing may go on drawing it.
void Navigator::release_picture_(const lv_image_dsc_t *image) {
  auto let_go = [image](lv_obj_t *picture, lv_obj_t *icon) {
    if (picture == nullptr || lv_image_get_src(picture) != image)
      return;
    lv_image_set_src(picture, nullptr);
    set_hidden(picture, true);
    set_hidden(icon, false);
  };
  for (size_t i = 0; i < this->rows_.size(); i++) {
    let_go(this->rows_[i].picture, this->rows_[i].icon);
    if (i < this->nav_page_.rows.size() && this->rows_[i].root != nullptr)
      this->show_text_(i);
  }
  let_go(this->player_cover_picture_, this->player_cover_icon_);
  let_go(this->nav_now_picture_, this->nav_now_icon_);
  let_go(this->saver_playing_picture_, this->saver_playing_icon_);
  let_go(this->saver_cover_picture_, this->saver_cover_icon_);
  if (this->backdrop_view_ != nullptr && lv_image_get_src(this->backdrop_view_) == image)
    lv_image_set_src(this->backdrop_view_, &this->backdrop_);
  this->frame_cover_();
}

void Navigator::pending_(lv_obj_t *spinner, uint32_t duration) {
  if (this->pending_spinner_ != nullptr)
    set_hidden(this->pending_spinner_, true);
  this->pending_spinner_ = spinner;
  if (spinner != nullptr) {
    set_hidden(spinner, false);
    this->pending_until_ = millis() + duration;
  }
}

// ---------------------------------------------------------------------------
// The player
// ---------------------------------------------------------------------------

void Navigator::build_player_() {
  const int32_t w = width(), h = height();
  this->player_ = this->box_(lv_screen_active());
  lv_obj_set_size(this->player_, lv_pct(100), lv_pct(100));
  lv_obj_t *header = this->header_(this->player_, &this->player_title_);
  const bool x4 = this->x4_();
  lv_obj_t *back = x4 ? this->back_button_(header, CTL_BACK, "player_back")
                      : this->icon_button_(header, CTL_BACK, "player_back", "back");
  lv_obj_set_size(back, px(64), px(44));
  lv_obj_align(back, LV_ALIGN_LEFT_MID, GAP, 0);
  lv_obj_t *power = this->button_(header, CTL_POWER, "power");
  lv_obj_set_size(power, px(64), px(44));
  lv_obj_align(power, LV_ALIGN_RIGHT_MID, -GAP, 0);
  // X4 draws everything in white and gray, its header's buttons as glyphs on the wallpaper.
  lv_obj_center(this->icon_(power, "power", x4 ? this->palette_->text : DANGER));
  if (x4) {
    for (lv_obj_t *button : {back, power}) {
      lv_obj_set_style_bg_opa(button, LV_OPA_TRANSP, 0);
      lv_obj_set_style_bg_opa(button, this->palette_->surface_opa, LV_STATE_PRESSED);
    }
  }

  const int32_t area = player_area();

  // What is playing, for a source that is listened to: its words, beside its cover when it has one. The cover's
  // square holds a note until the cover is here. How the words lie is set when the page says whether there is one.
  this->player_media_ = this->box_(this->player_);
  lv_obj_set_size(this->player_media_, w, area);
  lv_obj_align(this->player_media_, LV_ALIGN_TOP_MID, 0, HEADER);
  this->cover_ = std::max<int32_t>(0, std::min({COVER, area - 2 * GAP, (w - 3 * COVER_MARGIN) * 2 / 5}));
  this->player_cover_ = this->box_(this->player_media_);
  lv_obj_set_size(this->player_cover_, this->cover_, this->cover_);
  lv_obj_align(this->player_cover_, LV_ALIGN_LEFT_MID, COVER_MARGIN, 0);
  lv_obj_set_style_radius(this->player_cover_, px(10), 0);
  lv_obj_set_style_bg_opa(this->player_cover_, LV_OPA_COVER, 0);
  lv_obj_set_style_bg_color(this->player_cover_, lv_color_hex(this->palette_->surface), 0);
  this->player_cover_icon_ = this->icon_(this->player_cover_, "music", this->palette_->text_faint, true);
  lv_obj_center(this->player_cover_icon_);
  this->player_cover_picture_ = this->picture_(this->player_cover_, this->cover_);
  lv_obj_center(this->player_cover_picture_);
  this->player_lines_ = this->box_(this->player_media_);
  lv_obj_set_flex_flow(this->player_lines_, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_style_pad_row(this->player_lines_, px(10), 0);
  lv_obj_t **lines[] = {&this->player_song_, &this->player_artist_, &this->player_album_, &this->player_status_};
  const lv_font_t *fonts[] = {this->large_(), this->medium_(), this->small_(),
                              this->medium_()};
  const Palette &palette = *this->palette_;
  const uint32_t colors[] = {palette.text, palette.text_soft, palette.text_faint, palette.text_faint};
  for (int i = 0; i < 4; i++)
    *lines[i] = this->label_(this->player_lines_, fonts[i], colors[i], "");

  // The remote's keys, for a source that is watched: the direction pad in the middle, and at its sides the standard
  // keys in their places and the source's own buttons in the places left. Which are shown is set by the page.
  this->player_keys_ = this->box_(this->player_);
  lv_obj_set_size(this->player_keys_, w, area);
  lv_obj_align(this->player_keys_, LV_ALIGN_TOP_MID, 0, HEADER);
  struct Key {
    intptr_t control;
    const char *name, *icon, *text;
  };
  const Key pad[] = {
      {CTL_KEY_UP, "key:up", "up", nullptr},       {CTL_KEY_LEFT, "key:left", "left", nullptr},
      {CTL_KEY_OK, "key:ok", nullptr, "OK"},       {CTL_KEY_RIGHT, "key:right", "right", nullptr},
      {CTL_KEY_DOWN, "key:down", "down", nullptr},
  };
  const int8_t pad_places[][2] = {{1, 0}, {0, 1}, {1, 1}, {2, 1}, {1, 2}};
  const int32_t pad_left = (w - (3 * KEY_PAD + 2 * KEY_GAP)) / 2;
  const int32_t key_height = key_line();
  auto draw = [this](lv_obj_t *obj, const Key &key) {
    if (key.icon != nullptr) {
      lv_obj_center(this->icon_(obj, key.icon, this->palette_->text));
    } else {
      lv_obj_center(this->label_(obj, this->medium_(), this->palette_->text, key.text));
    }
  };
  for (size_t i = 0; i < 5; i++) {
    lv_obj_t *obj = this->button_(this->player_keys_, pad[i].control, pad[i].name);
    draw(obj, pad[i]);
    lv_obj_set_size(obj, KEY_PAD, key_height);
    lv_obj_set_pos(obj, pad_left + pad_places[i][0] * (KEY_PAD + KEY_GAP), pad_places[i][1] * (key_height + KEY_GAP));
    this->player_pad_[i] = obj;
  }
  // The sides, left then right, top to bottom: each standard key's place.
  const Key sides[] = {
      {CTL_KEY_MENU, "key:menu", "menu", nullptr},
      {CTL_KEY_INFO, "key:info", "info", nullptr},
      {CTL_KEY_BACK, "key:back", "return", nullptr},
      {CTL_KEY_CHANNEL_UP, "key:channel_up", nullptr, "CH +"},
      {CTL_KEY_GUIDE, "key:guide", "guide", nullptr},
      {CTL_KEY_CHANNEL_DOWN, "key:channel_down", nullptr, "CH -"},
  };
  for (size_t i = 0; i < 6; i++) {
    lv_obj_t *obj = this->button_(this->player_keys_, sides[i].control, sides[i].name);
    draw(obj, sides[i]);
    lv_obj_set_size(obj, KEY_SIDE, key_height);
    lv_obj_set_pos(obj, i < 3 ? GAP : w - GAP - KEY_SIDE, (i % 3) * (key_height + KEY_GAP));
    this->player_side_[i] = obj;
  }
  for (size_t i = 0; i < MAX_KEY_BUTTONS; i++) {
    lv_obj_t *obj = this->button_(this->player_keys_, CTL_KEY_BUTTON + (intptr_t) i, "key:own" + std::to_string(i + 1));
    lv_obj_set_size(obj, KEY_SIDE, key_height);
    this->player_own_label_[i] = this->label_(obj, this->medium_(), this->palette_->text, "");
    lv_obj_set_style_text_align(this->player_own_label_[i], LV_TEXT_ALIGN_CENTER, 0);
    this->player_own_[i] = obj;
  }

  // The transport: play and pause apart for a source that does not say which it is, one button for one that does.
  lv_obj_t *transport = this->box_(this->player_);
  lv_obj_set_size(transport, w, TRANSPORT);
  lv_obj_align(transport, LV_ALIGN_BOTTOM_MID, 0, -(VOLUME_BAR + 2 * GAP));
  lv_obj_set_flex_flow(transport, LV_FLEX_FLOW_ROW);
  lv_obj_set_flex_align(transport, LV_FLEX_ALIGN_SPACE_EVENLY, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
  this->player_previous_ = this->icon_button_(transport, CTL_PREVIOUS, "previous", "previous");
  this->player_rewind_ = this->icon_button_(transport, CTL_KEY_REWIND, "rewind", "rewind");
  this->player_play_ = this->icon_button_(transport, CTL_PLAY, "play", "play");
  this->player_toggle_ = this->button_(transport, CTL_TOGGLE, "toggle");
  this->player_toggle_icon_ = this->icon_(this->player_toggle_, "play", this->palette_->background);
  lv_obj_center(this->player_toggle_icon_);
  lv_obj_set_style_bg_color(this->player_toggle_, lv_color_hex(this->accent_), 0);
  lv_obj_set_style_bg_color(this->player_toggle_, lv_color_hex(this->palette_->text), LV_STATE_PRESSED);
  this->player_pause_ = this->icon_button_(transport, CTL_PAUSE, "pause", "pause");
  this->player_forward_ = this->icon_button_(transport, CTL_KEY_FORWARD, "forward", "forward");
  this->player_next_ = this->icon_button_(transport, CTL_NEXT, "next", "next");
  lv_obj_set_size(this->player_toggle_, TOGGLE_WIDTH, TRANSPORT);

  // The volume: steps always, and a slider where the room can be set to a level.
  lv_obj_t *volume = this->box_(this->player_);
  lv_obj_set_size(volume, w, VOLUME_BAR);
  lv_obj_align(volume, LV_ALIGN_BOTTOM_MID, 0, -GAP);
  lv_obj_t *mute = this->button_(volume, CTL_MUTE, "mute");
  lv_obj_set_size(mute, px(60), px(52));
  lv_obj_align(mute, LV_ALIGN_LEFT_MID, GAP, 0);
  this->player_mute_icon_ = this->icon_(mute, "volume", this->palette_->text);
  lv_obj_center(this->player_mute_icon_);
  lv_obj_t *down = this->icon_button_(volume, CTL_VOLUME_DOWN, "volume_down", "minus");
  lv_obj_set_size(down, px(56), px(52));
  lv_obj_align(down, LV_ALIGN_LEFT_MID, GAP + px(68), 0);
  lv_obj_t *up = this->icon_button_(volume, CTL_VOLUME_UP, "volume_up", "plus");
  lv_obj_set_size(up, px(56), px(52));
  lv_obj_align(up, LV_ALIGN_RIGHT_MID, -(GAP + px(50)), 0);
  this->player_volume_ = this->slider_(volume, CTL_VOLUME, "volume");
  lv_obj_set_width(this->player_volume_, w - (GAP + px(68) + px(56) + px(22)) - (GAP + px(50) + px(56) + px(22)));
  lv_obj_align(this->player_volume_, LV_ALIGN_LEFT_MID, GAP + px(68) + px(56) + px(22), 0);
  lv_slider_set_range(this->player_volume_, 0, 100);
  this->player_volume_label_ = this->label_(volume, this->medium_(), this->palette_->text_soft, "");
  // The level sits in the middle of the space right of the plus.
  lv_obj_set_width(this->player_volume_label_, GAP + px(50));
  lv_obj_set_style_text_align(this->player_volume_label_, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_align(this->player_volume_label_, LV_ALIGN_RIGHT_MID, 0, 0);
  if (x4) {
    // The X4 volume: a broad pill, filled up to a round knob that carries the level. The slider takes the touch
    // and draws nothing; the pill, its fill and the knob are drawn in its place, as a light's level is. The slider
    // keeps half a knob in from either end, so that its value is where the knob's middle is. The level is on the knob,
    // so the plus takes the place kept for it.
    lv_obj_align(up, LV_ALIGN_RIGHT_MID, -GAP, 0);
    lv_obj_set_width(this->player_volume_, lv_obj_get_style_width(this->player_volume_, LV_PART_MAIN) + px(50));
    const int32_t left = lv_obj_get_style_x(this->player_volume_, LV_PART_MAIN);
    const int32_t track_width = lv_obj_get_style_width(this->player_volume_, LV_PART_MAIN);
    lv_obj_set_height(this->player_volume_, VOLUME_TRACK);
    lv_obj_set_style_pad_hor(this->player_volume_, VOLUME_TRACK / 2, LV_PART_MAIN);
    for (lv_part_t part : {LV_PART_MAIN, LV_PART_INDICATOR, LV_PART_KNOB})
      lv_obj_set_style_bg_opa(this->player_volume_, LV_OPA_TRANSP, part);
    this->player_volume_pill_ = this->box_(volume);
    lv_obj_set_size(this->player_volume_pill_, track_width, VOLUME_TRACK);
    lv_obj_align(this->player_volume_pill_, LV_ALIGN_LEFT_MID, left, 0);
    this->player_volume_fill_ = this->box_(this->player_volume_pill_);
    this->player_volume_knob_ = this->box_(this->player_volume_pill_);
    for (lv_obj_t *obj : {this->player_volume_pill_, this->player_volume_fill_, this->player_volume_knob_}) {
      lv_obj_set_style_radius(obj, LV_RADIUS_CIRCLE, 0);
      lv_obj_set_style_bg_opa(obj, LV_OPA_COVER, 0);
    }
    lv_obj_set_style_bg_color(this->player_volume_pill_, lv_color_hex(this->palette_->divider), 0);
    lv_obj_set_style_bg_color(this->player_volume_fill_, lv_color_hex(this->palette_->track), 0);
    lv_obj_set_style_bg_color(this->player_volume_knob_, lv_color_hex(this->palette_->track), 0);
    lv_obj_set_size(this->player_volume_knob_, VOLUME_KNOB, VOLUME_KNOB);
    lv_obj_set_style_border_width(this->player_volume_knob_, std::max<int32_t>(1, px(1)), 0);
    lv_obj_set_style_border_color(this->player_volume_knob_, lv_color_hex(this->palette_->text), 0);
    this->player_volume_knob_label_ = this->label_(this->player_volume_knob_, this->small_(), this->palette_->text, "");
    lv_obj_center(this->player_volume_knob_label_);
    lv_obj_add_flag(this->player_volume_label_, LV_OBJ_FLAG_HIDDEN);
    for (lv_obj_t *button : {mute, down, up, this->player_previous_, this->player_rewind_, this->player_play_,
                             this->player_pause_, this->player_forward_, this->player_next_}) {
      lv_obj_set_style_bg_opa(button, LV_OPA_TRANSP, 0);
      lv_obj_set_style_bg_opa(button, this->palette_->surface_opa, LV_STATE_PRESSED);
    }
  }
  lv_obj_add_flag(this->player_, LV_OBJ_FLAG_HIDDEN);
}

void Navigator::place_volume_(int32_t value) {
  lv_label_set_text_fmt(this->player_volume_label_, "%d", (int) value);
  if (this->player_volume_knob_ == nullptr)
    return;
  const int32_t span = lv_obj_get_style_width(this->player_volume_pill_, LV_PART_MAIN) - VOLUME_TRACK;
  const int32_t middle = VOLUME_TRACK / 2 + std::max<int32_t>(0, std::min<int32_t>(100, value)) * span / 100;
  lv_obj_set_size(this->player_volume_fill_, middle + VOLUME_TRACK / 2, VOLUME_TRACK);
  lv_obj_align(this->player_volume_knob_, LV_ALIGN_LEFT_MID, middle - VOLUME_KNOB / 2, 0);
  lv_label_set_text_fmt(this->player_volume_knob_label_, "%d", (int) value);
}

void Navigator::update_player_() {
  const Page &page = this->page_;
  const bool starting = page.state == "starting";
  const bool keys = page.offers("keys");
  // With a cover the words lie at its right, from the left, and a cover with no words sits in the middle. With no
  // cover the words sit in the middle of the screen.
  const bool art = !page.media_art.empty() && this->cover_ >= px(64);
  const bool words = starting || !page.media_title.empty() || !page.media_artist.empty() || !page.media_album.empty();
  const int8_t layout = !art ? 0 : words ? 1 : 2;
  const int32_t lines_left = art ? COVER_MARGIN + this->cover_ + COVER_GAP : 0;
  const int32_t line_width = art ? width() - lines_left - COVER_MARGIN : width() - 4 * GAP;
  if (this->player_layout_ != layout) {
    this->player_layout_ = layout;
    set_hidden(this->player_cover_, !art);
    if (art)
      lv_obj_align(this->player_cover_, words ? LV_ALIGN_LEFT_MID : LV_ALIGN_CENTER, words ? COVER_MARGIN : 0, 0);
    lv_obj_set_size(this->player_lines_, art ? line_width : width(), player_area());
    lv_obj_set_pos(this->player_lines_, lines_left, 0);
    lv_obj_set_flex_align(this->player_lines_, LV_FLEX_ALIGN_CENTER, art ? LV_FLEX_ALIGN_START : LV_FLEX_ALIGN_CENTER,
                          LV_FLEX_ALIGN_CENTER);
    for (lv_obj_t *line : {this->player_song_, this->player_artist_, this->player_album_, this->player_status_}) {
      one_line(line, line_width);
      lv_obj_set_style_text_align(line, art ? LV_TEXT_ALIGN_LEFT : LV_TEXT_ALIGN_CENTER, 0);
    }
  }
  this->words_(this->player_title_, page.title);
  this->words_(this->player_song_, page.media_title);
  // Beside a cover the title has less room, and takes a second line when it needs one.
  if (art)
    tile_name(this->player_song_, line_width);
  this->words_(this->player_artist_, page.media_artist);
  this->words_(this->player_album_, page.media_album);
  lv_label_set_text(this->player_status_, starting ? "Starting..." : "");
  set_hidden(this->player_song_, page.media_title.empty());
  set_hidden(this->player_artist_, page.media_artist.empty());
  set_hidden(this->player_album_, page.media_album.empty());
  set_hidden(this->player_status_, !starting);
  set_hidden(this->player_media_, keys);
  set_hidden(this->player_keys_, !keys);
  if (keys) {
    this->layout_keys_();
  } else {
    this->draw_cover_();
  }

  set_hidden(this->player_previous_, !page.offers("previous"));
  set_hidden(this->player_rewind_, !page.offers("rewind"));
  set_hidden(this->player_play_, !page.offers("play"));
  set_hidden(this->player_toggle_, !page.offers("toggle"));
  set_hidden(this->player_pause_, !page.offers("pause"));
  set_hidden(this->player_forward_, !page.offers("forward"));
  set_hidden(this->player_next_, !page.offers("next"));
  // With no transport, what is playing or the keys sit in the middle of the room it leaves.
  const int32_t lower = this->fit_transport_() ? 0 : (TRANSPORT + GAP) / 2;
  lv_obj_align(this->player_media_, LV_ALIGN_TOP_MID, 0, HEADER + lower);
  lv_obj_align(this->player_keys_, LV_ALIGN_TOP_MID, 0, HEADER + lower);
  lv_label_set_text(this->player_toggle_icon_, glyph(page.state == "playing" ? "pause" : "play"));

  lv_label_set_text(this->player_mute_icon_, glyph(page.muted ? "mute" : "volume"));
  lv_obj_set_style_text_color(this->player_mute_icon_,
                              lv_color_hex(page.muted ? this->accent_ : this->palette_->text), 0);
  set_hidden(this->player_volume_, !page.offers("volume"));
  set_hidden(this->player_volume_pill_, !page.offers("volume"));
  if (!this->held_(this->player_volume_)) {
    lv_slider_set_value(this->player_volume_, page.volume, LV_ANIM_OFF);
    this->place_volume_(page.volume);
  }
}

void Navigator::layout_keys_() {
  const Page &page = this->page_;
  std::string shape;
  for (const auto &key : page.keys)
    shape += key + ",";
  for (const auto &button : page.buttons)
    shape += "|" + button.label;
  if (shape == this->player_keys_shape_)
    return;
  this->player_keys_shape_ = shape;

  const bool pad = page.has_key("pad");
  for (lv_obj_t *obj : this->player_pad_)
    set_hidden(obj, !pad);
  // The key each place at the sides is for, left then right, top to bottom.
  const char *standard[] = {"menu", "info", "back", "channels", "guide", "channels"};
  bool taken[6] = {};
  for (size_t i = 0; i < 6; i++) {
    taken[i] = page.has_key(standard[i]);
    set_hidden(this->player_side_[i], !taken[i]);
  }
  // The source's own buttons take the places left: the middle of each side first, then the corners.
  const size_t order[] = {4, 1, 3, 5, 0, 2};
  const int32_t key_height = key_line();
  size_t next = 0;
  for (size_t i = 0; i < MAX_KEY_BUTTONS; i++) {
    while (next < 6 && taken[order[next]])
      next++;
    lv_obj_t *obj = this->player_own_[i];
    if (i >= page.buttons.size() || next >= 6) {
      set_hidden(obj, true);
      continue;
    }
    const size_t place = order[next++];
    lv_obj_set_pos(obj, place < 3 ? GAP : width() - GAP - KEY_SIDE, (place % 3) * (key_height + KEY_GAP));
    lv_obj_t *label = this->player_own_label_[i];
    this->words_(label, page.buttons[i].label);
    tile_name(label, KEY_SIDE - px(12));
    lv_obj_center(label);
    set_hidden(obj, false);
  }
}

bool Navigator::fit_transport_() {
  lv_obj_t *const buttons[] = {this->player_previous_, this->player_rewind_, this->player_play_,
                               this->player_pause_,    this->player_forward_, this->player_next_};
  int32_t count = 0;
  for (lv_obj_t *obj : buttons)
    count += lv_obj_has_flag(obj, LV_OBJ_FLAG_HIDDEN) ? 0 : 1;
  const bool toggle = !lv_obj_has_flag(this->player_toggle_, LV_OBJ_FLAG_HIDDEN);
  if (count == 0)
    return toggle;
  const int32_t room = width() - 2 * GAP - (toggle ? TOGGLE_WIDTH : 0) - count * KEY_GAP;
  const int32_t each = std::min<int32_t>(TRANSPORT_BUTTON, room / count);
  for (lv_obj_t *obj : buttons)
    lv_obj_set_size(obj, each, TRANSPORT - px(8));
  return true;
}

// ---------------------------------------------------------------------------
// Touches
// ---------------------------------------------------------------------------

void Navigator::send_(const char *action, std::map<std::string, std::string> data) {
  if (!this->is_connected())
    return;
  data["entity_id"] = this->entity_;
  ESP_LOGD(TAG, "navigator.%s %s %s", action, data.count("id") ? data["id"].c_str() : "",
           data.count("value") ? data["value"].c_str() : "");
  this->call_homeassistant_service(std::string("navigator.") + action, data);
}

void Navigator::on_event_(lv_event_t *event) {
  auto *self = static_cast<Navigator *>(lv_event_get_user_data(event));
  self->handle_(lv_event_get_code(event), lv_event_get_target_obj(event));
}

void Navigator::handle_(lv_event_code_t code, lv_obj_t *target) {
  const intptr_t control = (intptr_t) lv_obj_get_user_data(target);
  const uint32_t now = millis();

  if (code == LV_EVENT_LONG_PRESSED_REPEAT) {
    if (now - this->last_repeat_ < REPEAT)
      return;
    this->last_repeat_ = now;
  } else if (code == LV_EVENT_CLICKED && repeats(control) && now - this->last_repeat_ < 2 * REPEAT) {
    // The release that ends a held key is not one more press of it.
    return;
  }

  if (control >= CTL_CHOICE && control < CTL_END) {
    const size_t index = (size_t) (control - CTL_CHOICE) >> 3, choice = (size_t) (control - CTL_CHOICE) & 7;
    if (index < this->nav_page_.rows.size() && choice < this->nav_page_.rows[index].choices.size())
      this->send_("select", {{"id", this->nav_page_.rows[index].choices[choice].id}});
    return;
  }
  if (control >= CTL_STRIP) {
    const size_t index = (size_t) (control - CTL_STRIP);
    if (index < this->nav_page_.strip.size())
      this->send_("select", {{"id", this->nav_page_.strip[index].id}});
    return;
  }
  if (control >= CTL_KEY_BUTTON && control < CTL_KEY_BUTTON + (intptr_t) MAX_KEY_BUTTONS) {
    const size_t index = (size_t) (control - CTL_KEY_BUTTON);
    if (index < this->page_.buttons.size())
      this->send_("button", {{"id", this->page_.buttons[index].id}});
    return;
  }
  if (control >= CTL_CODE_DIGIT && control <= CTL_CODE_DIGIT + 9) {
    this->type_code_((int) (control - CTL_CODE_DIGIT));
    return;
  }
  if (control >= CTL_QUESTION_CHOICE && control < CTL_QUESTION_CHOICE + (intptr_t) MAX_CHOICES) {
    const size_t index = (size_t) (control - CTL_QUESTION_CHOICE);
    if (this->question_ != nullptr && index < this->question_choices_.size())
      this->send_("select", {{"id", this->question_choices_[index]}});
    this->close_question_();
    return;
  }
  if (control >= CTL_ROW) {
    const size_t index = (size_t) control & 0xFFF;
    if (index >= this->nav_page_.rows.size() || index >= this->rows_.size())
      return;
    const Row &row = this->nav_page_.rows[index];
    const intptr_t part = control & ~((intptr_t) 0xFFF);
    const bool thermostat = this->nav_page_.kind == "thermostat";
    if (part == CTL_ROW && thermostat && row.kind == "stepper") {
      // A balloon touched is the setpoint the arrows move.
      this->thermo_pick_ = index;
      this->thermo_pick_id_ = row.id;
      this->engage_thermo_(false);
    } else if (part == CTL_ROW && thermostat && row.id == "dial") {
      this->engage_thermo_(false);
    } else if (part == CTL_ROW && row.kind == "action" && row.action.empty() && !row.confirm.empty()) {
      // A row that asks before it is carried out, as a removal does.
      this->ask_(row);
    } else if (part == CTL_ROW) {
      // A touch on a row is past the drag: what the light reports next is shown at once.
      this->settle_slider_();
      if (row.kind != "nav" && row.kind != "pill")
        this->pending_(this->rows_[index].spinner, row.kind == "toggle" ? PENDING : PENDING_ACTION);
      this->send_("select", {{"id", row.id}});
    } else if (part == CTL_ACTION) {
      if (!row.action.empty())
        this->ask_(row);
    } else if (part == CTL_MORE) {
      this->send_("open", {{"id", row.id}});
    } else if (part == CTL_MINUS || part == CTL_PLUS) {
      const char *value = part == CTL_PLUS ? "+" : "-";
      if (!thermostat || row.id != "dial") {
        this->send_("set", {{"id", row.id}, {"value", value}});
        return;
      }
      // A thermostat's arrows step the setpoint picked, and all of them while none is.
      this->engage_thermo_(true);
      const Rows &rows = this->nav_page_.rows;
      for (size_t i = 0; i < rows.size(); i++) {
        if (rows[i].kind == "stepper" && (this->thermo_pick_ >= rows.size() || i == this->thermo_pick_))
          this->send_("set", {{"id", rows[i].id}, {"value", value}});
      }
    } else if (part == CTL_SLIDER) {
      const int value = lv_slider_get_value(target);
      if (code == LV_EVENT_VALUE_CHANGED) {
        if (this->rows_[index].knob != nullptr) {
          this->place_knob_(index, value);
        } else if (row.text.find('%') != std::string::npos) {
          lv_label_set_text_fmt(this->rows_[index].text, "%d%%", value);
        }
      } else {
        this->released_slider_ = target;
        this->slider_released_at_ = now;
        this->send_("set", {{"id", row.id}, {"value", std::to_string(value)}});
      }
    }
    return;
  }

  switch (control) {
    case CTL_BACK:
      this->send_("back");
      break;
    case CTL_HOME:
      this->send_("home");
      break;
    case CTL_ROOMS:
      if (this->nav_page_.rooms)
        this->send_("select", {{"id", "rooms"}});
      break;
    case CTL_MENU:
      this->send_("select", {{"id", "menu"}});
      break;
    case CTL_NOW:
      this->send_("select", {{"id", "player"}});
      break;
    case CTL_POWER:
      this->send_("select", {{"id", "off"}});
      break;
    case CTL_SAVER:
      this->show_saver_(false);
      break;
    case CTL_QUESTION_YES:
      if (this->question_ != nullptr)
        this->send_("select", {{"id", this->question_action_}});
      this->close_question_();
      break;
    case CTL_QUESTION_NO:
      this->close_question_();
      break;
    case CTL_CODE_CLEAR:
      this->type_code_(CODE_CLEAR);
      break;
    case CTL_CODE_BACK:
      this->type_code_(CODE_BACK);
      break;
    case CTL_CODE_YES:
      if (this->code_ != nullptr && !this->code_typed_.empty()) {
        this->send_("code", {{"id", this->code_id_}, {"user_code", this->code_typed_}});
        this->code_answered_ = this->code_id_;
        this->close_code_(false);
      }
      break;
    case CTL_CODE_NO:
      this->close_code_(true);
      break;
    case CTL_BYPASS_YES:
      if (this->bypass_ != nullptr) {
        this->send_("bypass", {{"id", this->bypass_id_}, {"yes", "1"}});
        this->bypass_answered_ = this->bypass_id_;
        this->close_bypass_(false);
      }
      break;
    case CTL_BYPASS_NO:
      this->close_bypass_(true);
      break;
    case CTL_SAVER_MEDIA:
      // The saver stays up until the player comes, so the page under it never shows in between.
      if (shown(this->saver_) && this->page_.kind == "player") {
        this->show_saver_(false);
      } else if (shown(this->saver_) && !this->saver_waits_) {
        this->saver_waits_ = true;
        this->saver_waits_at_ = millis();
        this->send_("select", {{"id", "player"}});
      }
      break;
    case CTL_CALIB_KEEP:
      this->end_calibration_(true);
      break;
    case CTL_CALIB_AGAIN:
      this->start_targets_("Touch the center of each target.");
      break;
    case CTL_CALIB_CANCEL:
      this->end_calibration_(false);
      break;
    case CTL_CALIB_RESET:
      this->touch_trial_ = TouchFit{};
      this->end_calibration_(true);
      break;
    case CTL_VOLUME: {
      const int value = lv_slider_get_value(target);
      this->place_volume_(value);
      if (code != LV_EVENT_VALUE_CHANGED) {
        this->released_slider_ = target;
        this->slider_released_at_ = now;
        this->send_("set", {{"id", "volume"}, {"value", std::to_string(value)}});
      }
      break;
    }
    default:
      if (const char *command = media_command(control)) {
        this->send_("media", {{"command", command}});
      } else if (const char *key = key_name(control)) {
        this->send_("key", {{"key", key}});
      }
  }
}

// ---------------------------------------------------------------------------
// Test hooks
// ---------------------------------------------------------------------------

void Navigator::tap(const std::string &name) {
  lv_obj_t *obj = this->named_obj_(name == "back" && this->view_ == View::PLAYER ? "player_back" : name);
  if (obj == nullptr || !shown(obj)) {
    ESP_LOGW(TAG, "Nothing to tap named '%s'", name.c_str());
    return;
  }
  lv_display_trigger_activity(nullptr);
  lv_obj_send_event(obj, LV_EVENT_CLICKED, nullptr);
}

void Navigator::slide(const std::string &name, int value) {
  lv_obj_t *obj = this->named_obj_(name);
  if (obj == nullptr || !shown(obj)) {
    ESP_LOGW(TAG, "Nothing to slide named '%s'", name.c_str());
    return;
  }
  lv_display_trigger_activity(nullptr);
  lv_slider_set_value(obj, value, LV_ANIM_OFF);
  lv_obj_send_event(obj, LV_EVENT_VALUE_CHANGED, nullptr);
  lv_obj_send_event(obj, LV_EVENT_RELEASED, nullptr);
}

void Navigator::dump() {
  const char *view = this->view_ == View::PLAYER ? "player" : "nav";
  ESP_LOGI(DUMP, "view=%s page=%s kind=%s offline=%d theme=%s accent=%06X", view,
           this->has_page_ ? this->page_.id.c_str() : "-", this->has_page_ ? this->page_.kind.c_str() : "-",
           !lv_obj_has_flag(this->offline_, LV_OBJ_FLAG_HIDDEN), this->theme_.c_str(), (unsigned) this->accent_);
  if (shown(this->offline_))
    ESP_LOGI(DUMP, "cover='%s'", lv_label_get_text(this->offline_label_));
  if (this->question_ != nullptr) {
    ESP_LOGI(DUMP, "question action=%s choices=%u", this->question_action_.c_str(),
             (unsigned) this->question_choices_.size());
    for (const std::string &choice : this->question_choices_)
      ESP_LOGI(DUMP, "choice %s", choice.c_str());
  }
  // Only how many digits are typed: never the code.
  if (this->code_ != nullptr)
    ESP_LOGI(DUMP, "code id=%s digits=%u", this->code_id_.c_str(), (unsigned) this->code_typed_.size());
  if (this->bypass_ != nullptr) {
    ESP_LOGI(DUMP, "bypass id=%s zones=%u", this->bypass_id_.c_str(), (unsigned) this->bypass_shown_.size());
    for (const Zone &zone : this->bypass_shown_)
      ESP_LOGI(DUMP, "zone %s: %s", zone.label.c_str(), zone.text.c_str());
  }
#ifdef USE_ESP32
  // The least of the loop's stack left free since it started (bytes), and the internal memory free now.
  ESP_LOGI(DUMP, "stack_free=%u internal_free=%u", (unsigned) uxTaskGetStackHighWaterMark(nullptr),
           (unsigned) heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
#endif
  if (this->view_ == View::NAV) {
    ESP_LOGI(DUMP, "title='%s' rooms=%d back=%d home=%d menu=%d clock='%s' now=%d '%s' strip=%d bottom=%d",
             lv_label_get_text(this->nav_title_), this->nav_page_.rooms, shown(this->nav_back_), shown(this->nav_home_),
             shown(this->nav_menu_), shown(this->nav_clock_) ? lv_label_get_text(this->nav_clock_) : "",
             shown(this->nav_now_), lv_label_get_text(this->nav_now_title_), shown(this->nav_strip_),
             shown(this->nav_bottom_));
    for (size_t i = 0; i < this->strip_.size() && i < this->nav_page_.strip.size(); i++) {
      const StripItem &item = this->nav_page_.strip[i];
      const uint32_t tint =
          lv_color_to_u32(lv_obj_get_style_text_color(this->strip_[i].label, LV_PART_MAIN)) & 0xFFFFFF;
      ESP_LOGI(DUMP, "strip %u id=%s label='%s' icon=%s side=%s on=%d", (unsigned) i, item.id.c_str(),
               item.label.c_str(), item.icon.empty() ? "-" : item.icon.c_str(), item.right ? "right" : "left",
               tint != this->palette_->text_faint);
    }
    for (size_t i = 0; i < this->rows_.size() && i < this->nav_page_.rows.size(); i++) {
      const RowWidgets &widgets = this->rows_[i];
      const Row &row = this->nav_page_.rows[i];
      lv_obj_t *tinted = widgets.icon != nullptr ? widgets.icon : widgets.label;
      const uint32_t tint = lv_color_to_u32(lv_obj_get_style_text_color(tinted, LV_PART_MAIN)) & 0xFFFFFF;
      ESP_LOGI(DUMP,
               "row %u %s id=%s label='%s' text='%s' lit=%d more=%d slider=%d knob='%s' waiting=%d picture=%d "
               "badge='%s'",
               (unsigned) i, row.kind.c_str(), row.id.c_str(), lv_label_get_text(widgets.label),
               widgets.text != nullptr && shown(widgets.text) ? lv_label_get_text(widgets.text) : "",
               tint == this->accent_, row.more,
               widgets.slider != nullptr ? (int) lv_slider_get_value(widgets.slider) : -1,
               widgets.knob != nullptr ? lv_label_get_text(widgets.knob_label) : "",
               widgets.spinner != nullptr && shown(widgets.spinner),
               widgets.picture != nullptr && shown(widgets.picture),
               widgets.badge != nullptr && shown(widgets.badge) ? lv_label_get_text(widgets.badge) : "");
      for (size_t part = 0; part < widgets.parts.size(); part++) {
        ESP_LOGI(DUMP, "  part %u '%s' color=%06X", (unsigned) part, lv_label_get_text(widgets.parts[part]),
                 (unsigned) (lv_color_to_u32(lv_obj_get_style_text_color(widgets.parts[part], LV_PART_MAIN)) &
                             0xFFFFFF));
      }
    }
  } else if (this->view_ == View::PLAYER) {
    ESP_LOGI(DUMP, "title='%s' song='%s' artist='%s' album='%s' status='%s' keys=%d cover=%d",
             lv_label_get_text(this->player_title_), lv_label_get_text(this->player_song_),
             lv_label_get_text(this->player_artist_), lv_label_get_text(this->player_album_),
             lv_label_get_text(this->player_status_), shown(this->player_keys_),
             shown(this->player_cover_picture_));
    ESP_LOGI(DUMP, "previous=%d rewind=%d play=%d toggle=%d(%s) pause=%d forward=%d next=%d",
             shown(this->player_previous_), shown(this->player_rewind_), shown(this->player_play_),
             shown(this->player_toggle_),
             strcmp(lv_label_get_text(this->player_toggle_icon_), glyph("pause")) == 0 ? "pause" : "play",
             shown(this->player_pause_), shown(this->player_forward_), shown(this->player_next_));
    if (shown(this->player_keys_)) {
      const char *sides[] = {"menu", "info", "back", "channel_up", "guide", "channel_down"};
      std::string keys = shown(this->player_pad_[0]) ? "pad" : "";
      for (size_t i = 0; i < 6; i++) {
        if (shown(this->player_side_[i]))
          keys += std::string(keys.empty() ? "" : " ") + sides[i];
      }
      for (size_t i = 0; i < MAX_KEY_BUTTONS; i++) {
        if (shown(this->player_own_[i]))
          keys += std::string(keys.empty() ? "" : " ") + "'" + lv_label_get_text(this->player_own_label_[i]) + "'";
      }
      ESP_LOGI(DUMP, "keys: %s", keys.c_str());
    }
    ESP_LOGI(DUMP, "volume=%d label='%s' slider=%d muted=%d", (int) lv_slider_get_value(this->player_volume_),
             lv_label_get_text(this->player_volume_label_), shown(this->player_volume_),
             strcmp(lv_label_get_text(this->player_mute_icon_), glyph("mute")) == 0);
  }
  if (shown(this->saver_)) {
    const Saver &saver = this->page_.saver;
    ESP_LOGI(DUMP, "saver after=%u clock='%s%s%s' date='%s' weather=%d icon=%s temperature='%s' sky='%s' range='%s' "
                   "playing='%s' cover=%d",
             (unsigned) saver.after, lv_label_get_text(this->saver_clock_), saver.clock24 ? "" : " ",
             lv_label_get_text(this->saver_ampm_), lv_label_get_text(this->saver_date_), shown(this->saver_weather_),
             shown(this->saver_weather_icon_) ? saver.icon.c_str() : "-", lv_label_get_text(this->saver_temperature_),
             lv_label_get_text(this->saver_sky_), lv_label_get_text(this->saver_range_),
             shown(this->saver_cover_) || shown(this->saver_playing_) ? saver.playing_title.c_str() : "",
             shown(this->saver_cover_));
  }
  this->pictures_.dump();
}

}  // namespace esphome::control4_navigator
