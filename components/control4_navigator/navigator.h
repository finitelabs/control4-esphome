#pragma once

#include <map>
#include <string>
#include <vector>

#include "esphome/components/api/custom_api_device.h"
#include "esphome/components/font/font.h"
#include "esphome/components/http_request/http_request.h"
#include "esphome/components/lvgl/lvgl_esphome.h"
#include "esphome/components/time/real_time_clock.h"
#include "esphome/core/automation.h"
#include "esphome/core/component.h"
#include "esphome/core/preferences.h"
#include "esphome/core/string_ref.h"

#include "pictures.h"

namespace esphome::control4_navigator {

/// One row of a page, as the ESPHome Navigator driver sends it.
struct Row {
  std::string id, kind, icon, label, sub, text;
  /// The address of a picture to draw in place of the icon.
  std::string image;
  /// A few characters drawn in the middle of the picture.
  std::string badge;
  /// The color the icon is drawn in while on, in place of the accent; negative for the accent.
  int32_t color{-1};
  /// A color the icon is always drawn in, as a swatch of it; negative for none.
  int32_t swatch{-1};
  bool on{false}, more{false};
  int value{0}, min{0}, max{100};
  /// Where a light or shade is, between `min` and `max`, for a slider in its row; negative for one with none.
  int level{-1};
};

/// One thing in the strip under a page's title: a tab, a scope, a filter.
struct StripItem {
  std::string id, label, icon;
  bool on{false}, right{false};
};

/// The page shown: a grid of tiles, a list of rows, or the player.
/// The accent until a page gives one: the OS 3 theme's.
static const uint32_t DEFAULT_ACCENT = 0x00B4FF;

/// The colors a theme draws everything but the accent in, and the shape of its surfaces. The wallpaper blends its four
/// corners' colors; `background` is the flat color where one color is drawn. Surfaces are laid over the wallpaper as
/// opaque as `surface_opa`.
struct Palette {
  uint32_t wall_top_left, wall_top_right, wall_bottom_left, wall_bottom_right;
  uint32_t background, surface, pressed, pill, text, text_soft, text_faint, track, dot_edge, now_surface, divider,
      waiting;
  uint8_t surface_opa;
  int32_t radius;
};

/// One of the source's own buttons, beside its key pad.
struct KeyButton {
  std::string id, label;
};

/// The most of the source's own buttons the sides of the key pad hold.
static const size_t MAX_KEY_BUTTONS = 6;

/// The screen saver a page carries: when it shows, the project's clock, the weather, and what the room is playing.
struct Saver {
  /// Seconds the panel is left alone before it shows: 0 for never.
  uint32_t after{0};
  bool clock24{false};
  /// The project's time zone, as seconds ahead of UTC, where the page says.
  bool has_offset{false};
  int32_t offset{0};
  bool has_weather{false};
  int temperature{0}, high{0}, low{0};
  bool has_high{false}, has_low{false};
  std::string sky, icon;
  std::string playing_title, playing_source, playing_artist, playing_album;
  /// The address of the picture of the source that is on, and of the cover of what it plays.
  std::string playing_image, playing_art;
};

struct Page {
  std::string id, kind, title;
  std::vector<Row> rows;
  std::vector<StripItem> strip;
  bool has_now{false};
  bool menu{false};
  /// Whether the title can be touched to move the panel to another room.
  bool rooms{false};
  /// The color what is on and what is chosen are marked with.
  uint32_t accent{DEFAULT_ACCENT};
  /// The look to draw in: `os3`, Control4's OS 3 remotes', or `x4`, the X4 app's.
  std::string theme{"os3"};
  /// How far the screen is turned clockwise, in degrees: 0, 90, 180 or 270.
  int rotation{0};
  /// How long, in seconds, the panel may be left untouched before it asks to go back to its own room; 0 while not.
  uint32_t return_after{0};
  std::string now_state, now_title, now_source, now_artist;
  /// The address of the picture of the source that is on, and of the cover of what it plays.
  std::string now_image, now_art;
  std::string state, media_title, media_artist, media_album;
  /// The address of the cover of what is playing, and of the source's own picture, which stands in for it.
  std::string media_art, media_icon;
  int volume{0};
  bool muted{false};
  std::vector<std::string> can;
  /// The keys of the source's key pad: `pad` for the direction pad, `back`, `menu`, `info`, `guide`, `channels`.
  std::vector<std::string> keys;
  std::vector<KeyButton> buttons;
  Saver saver;

  bool offers(const char *control) const;
  bool has_key(const char *key) const;
};

/// What a row is drawn with, kept to change it in place.
struct RowWidgets {
  lv_obj_t *root{nullptr}, *icon{nullptr}, *label{nullptr}, *sub{nullptr}, *text{nullptr};
  lv_obj_t *trailing{nullptr}, *slider{nullptr}, *spinner{nullptr};
  /// Where the row's picture is drawn once it is here, over the icon.
  lv_obj_t *picture{nullptr};
  /// The characters drawn in the middle of the picture, shown only with it.
  lv_obj_t *badge{nullptr};
  /// The knob of a row's slider that carries its level, and the level in it.
  lv_obj_t *knob{nullptr}, *knob_label{nullptr};
};

/// Where a cover of what is playing is drawn, and the song it is drawn for.
struct CoverPlace {
  std::string song;
  /// Nothing has been drawn for the song yet, so the last song's picture may not stay up.
  bool waiting{false};
};

/// How a touch is moved to where it was aimed: each axis scaled and shifted, as measured at one turn of the screen. At
/// any other turn touches are taken as they come.
struct TouchFit {
  int32_t rotation{-1};
  float scale_x{1.0f}, shift_x{0.0f}, scale_y{1.0f}, shift_y{0.0f};
};

/// What an item of the strip is drawn with.
struct StripWidgets {
  lv_obj_t *root{nullptr}, *label{nullptr};
};

class Navigator : public Component, public api::CustomAPIDevice {
 public:
  void set_name(const std::string &name) { this->entity_ = "navigator." + name; }
  void set_time(time::RealTimeClock *time) { this->time_ = time; }
  /// The layout's scale, from navigator_scale in common/navigator.yaml; the fonts are built at the same scale.
  void set_scale(float scale) { this->scale_ = scale; }
  /// A grid page's columns on the screen as mounted, and turned a quarter by the Rotation setting, from
  /// navigator_columns in common/navigator.yaml.
  void set_columns(int32_t columns, int32_t columns_turned) {
    this->columns_ = columns;
    this->columns_turned_ = columns_turned;
  }
  void set_http(http_request::HttpRequestComponent *http) { this->pictures_.set_http(http); }
  void set_lvgl(lvgl::LvglComponent *lvgl) { this->lvgl_ = lvgl; }
  void set_icon_font(font::Font *font) { this->icons_ = font; }
  void set_icon_font_large(font::Font *font) { this->icons_large_ = font; }
  void set_text_font_small(font::Font *font) { this->text_small_ = font; }
  void set_text_font(font::Font *font) { this->text_ = font; }
  void set_text_font_large(font::Font *font) { this->text_large_ = font; }
  void set_clock_font(font::Font *font) { this->clock_font_ = font; }
  void set_temperature_font(font::Font *font) { this->temperature_font_ = font; }
  void set_dial_font(font::Font *font) { this->dial_font_ = font; }
  void set_weather_font(font::Font *font) { this->weather_font_ = font; }

  void setup() override;
  void loop() override;
  void dump_config() override;
  float get_setup_priority() const override { return setup_priority::AFTER_CONNECTION; }

  /// Touch a control by name, as a finger would: `back`, `home`, `now`, `power`, `play`, `key:up`, `row:<id>`,
  /// `more:<id>`, `minus:<id>`, `plus:<id>`, `strip:<id>`, or `saver` to wake the panel.
  void tap(const std::string &name);
  /// Drag a slider by name (`volume`, `slider:<id>`) to a value and let go.
  void slide(const std::string &name, int value);
  /// Log what the screen shows.
  void dump();
  /// Fires when programming wakes the panel, for the board to light its screen.
  Trigger<> *get_wake_trigger() { return &this->wake_trigger_; }

 protected:
  enum class View : uint8_t { NAV, PLAYER };
  /// Calibrating touch: the targets touched one at a time, then the fit they give tried until it is kept.
  enum class Calibration : uint8_t { OFF, TARGETS, TRYING };

  void on_page_(StringRef state);
  void on_cue_(StringRef state);
  bool parse_(const std::string &json, Page &page);
  void show_(View view);
  void render_();
  /// Draw the widgets that outlive a page in the accent the page gives.
  void restyle_accent_();
  /// Build every view, in the theme's palette; and build them again for a new theme.
  void build_ui_();
  void rebuild_ui_();
  /// Turn the screen as the page says, and keep the turn for the next start. Whether the screen changed shape.
  bool rotate_(int rotation);
  /// Give a grid page the columns for the screen as it is turned now.
  void fit_columns_();
  /// Take the panel's touches through `read_touch_`, which moves each one by the fit kept.
  void hook_touch_();
  static void read_touch_(lv_indev_t *indev, lv_indev_data_t *data);
  void correct_touch_(lv_indev_data_t *data);
  /// Show the calibration over everything while its page is up, and close it when the page goes.
  void calibrate_(bool on);
  /// Show the targets from the first, with words over them.
  void start_targets_(const char *words);
  void show_target_();
  void take_reading_(lv_point_t point);
  void fit_readings_();
  /// Close the calibration and go back, keeping the fit tried or the one kept before.
  void end_calibration_(bool keep);
  void tick_calibration_(uint32_t now);
  void paint_backdrop_();
  void rebuild_nav_(bool keep_scroll);
  void update_nav_();
  void rebuild_strip_();
  void update_strip_();
  void build_tile_(size_t index);
  /// One of the X4 home page's favorites: as wide as half the screen, its picture at its left.
  void build_wide_tile_(size_t index);
  /// One of the room's groups in the X4 home page's row of pills.
  void build_pill_(size_t index);
  void build_row_(size_t index);
  /// A row's slider, with a knob that carries the level, for a light or shade in the X4 theme.
  void build_level_(size_t index, int32_t left, int32_t right);
  void place_knob_(size_t index, int32_t value);
  void update_row_(size_t index);
  /// Whether a slider keeps the value it was dragged to: under a finger, or just let go.
  bool held_(lv_obj_t *slider) const;
  /// The slider just let go shows what was reported for it while it was held.
  void settle_slider_();
  /// The square a row's picture is fitted into, as the page draws the row.
  int32_t picture_box_(const Row &row) const;
  bool x4_() const { return this->theme_ == "x4"; }
  /// Whether the page's favorites are wide tiles, as the X4 app's room page has them, on a square or upright screen.
  bool wide_tiles_() const {
    return this->x4_() && this->nav_page_.kind == "grid" && this->nav_page_.id == "home" &&
           lv_display_get_horizontal_resolution(nullptr) <= lv_display_get_vertical_resolution(nullptr);
  }
  /// Whether the strip under the title is shown, and the bar along the bottom: X4 puts a page's scope and filter
  /// there.
  bool strip_on_top_() const;
  bool bottom_bar_() const;
  void build_player_();
  void update_player_();
  /// Show the keys the source offers, and put its own buttons in the places left at the sides.
  void layout_keys_();
  /// Fit the transport's buttons that are shown across the screen; false when none is.
  bool fit_transport_();
  void update_clock_();
  /// The project's time now: the page's time zone, where it gives one, else the panel's own.
  bool local_time_(ESPTime &out) const;
  void build_saver_();
  void update_saver_();
  void draw_saver_pictures_();
  void show_saver_(bool shown);
  void pending_(lv_obj_t *spinner, uint32_t duration);
  /// Draw the picture at an address where a row's icon is, or the cover on the player, once it is held: true when it
  /// is up. Until it is, the last picture drawn stays up when `keep` is set.
  bool draw_picture_(lv_obj_t *picture, lv_obj_t *icon, const std::string &url, int32_t box, bool cover,
                     bool keep = true);
  void draw_now_cover_(const Page &page);
  void draw_song_cover_(CoverPlace &place, const std::string &song, lv_obj_t *picture, lv_obj_t *icon,
                        const std::string &art, const std::string &stand_in, int32_t box, bool cover);
  void draw_pictures_();
  void show_text_(size_t index);
  void draw_cover_();
  void frame_cover_();
  void release_picture_(const lv_image_dsc_t *image);

  void send_(const char *action, std::map<std::string, std::string> data = {});
  void handle_(lv_event_code_t code, lv_obj_t *target);
  static void on_event_(lv_event_t *event);

  lv_obj_t *box_(lv_obj_t *parent);
  lv_obj_t *button_(lv_obj_t *parent, intptr_t control, const std::string &name);
  lv_obj_t *icon_button_(lv_obj_t *parent, intptr_t control, const std::string &name, const char *icon);
  lv_obj_t *label_(lv_obj_t *parent, const lv_font_t *font, uint32_t color, const char *text);
  lv_obj_t *icon_(lv_obj_t *parent, const char *name, uint32_t color, bool large = false);
  lv_obj_t *picture_(lv_obj_t *parent, int32_t box);
  lv_obj_t *spinner_(lv_obj_t *parent, int32_t size);
  lv_obj_t *slider_(lv_obj_t *parent, intptr_t control, const std::string &name);
  lv_obj_t *header_(lv_obj_t *parent, lv_obj_t **title);
  /// Set a label's words, keeping to what its font can draw.
  void words_(lv_obj_t *label, const std::string &text);
  const lv_font_t *small_() const { return this->text_small_->get_lv_font(); }
  const lv_font_t *medium_() const { return this->text_->get_lv_font(); }
  const lv_font_t *large_() const { return this->text_large_->get_lv_font(); }
  /// The temperature in a small dial: a row's, a wide tile's or a pill's.
  const lv_font_t *dial_() const { return this->dial_font_->get_lv_font(); }
  void name_(const std::string &name, lv_obj_t *obj) { this->named_[name] = obj; }
  lv_obj_t *named_obj_(const std::string &name);

  std::string entity_{"navigator.room"};
  float scale_{1.0f};
  int32_t columns_{3};
  int32_t columns_turned_{3};
  /// The last cue programming gave, so that one given again on a new connection is not carried out twice.
  std::string cue_;
  Trigger<> wake_trigger_;
  time::RealTimeClock *time_{nullptr};
  lvgl::LvglComponent *lvgl_{nullptr};
  /// The screen's last turn, so that it starts turned before the controller answers.
  ESPPreferenceObject rotation_pref_;
  ESPPreferenceObject touch_pref_;
  /// The fit touches are moved by, and the one being tried while calibrating.
  TouchFit touch_fit_, touch_trial_;
  /// What the touch screen read before the panel moved it.
  lv_indev_read_cb_t touch_next_{nullptr};
  Calibration calibration_{Calibration::OFF};
  lv_obj_t *calib_{nullptr}, *calib_target_{nullptr}, *calib_words_{nullptr}, *calib_count_{nullptr};
  lv_obj_t *calib_keep_{nullptr}, *calib_again_{nullptr}, *calib_cancel_{nullptr}, *calib_reset_{nullptr};
  std::vector<lv_point_t> calib_readings_;
  /// When the calibration last moved on: it gives up when left alone, and a fit tried goes back.
  uint32_t calib_at_{0};
  /// A touch is down, where it came down, and whether a target takes it rather than what is under it.
  bool touch_down_{false}, touch_aimed_{false};
  lv_point_t touch_first_{};
  font::Font *icons_{nullptr};
  font::Font *icons_large_{nullptr};
  font::Font *text_small_{nullptr};
  font::Font *text_{nullptr};
  font::Font *text_large_{nullptr};
  font::Font *clock_font_{nullptr};
  font::Font *temperature_font_{nullptr};
  font::Font *dial_font_{nullptr};
  font::Font *weather_font_{nullptr};
  Pictures pictures_;

  /// The page shown, and the grid or list the page view was last built for: its rows are the ones drawn.
  Page page_;
  Page nav_page_;
  bool has_page_{false};
  bool nav_built_{false};
  View view_{View::NAV};
  bool was_connected_{false};
  uint32_t last_tick_{0};
  uint32_t last_repeat_{0};
  CoverPlace player_cover_place_, now_cover_place_, saver_cover_place_;
  uint32_t connection_changed_at_{0};
  uint32_t idle_home_at_{0};
  uint32_t return_at_{0};
  /// The slider last let go, and when. It keeps the value it was dragged to while the controller catches up, and then
  /// shows what was reported meanwhile.
  lv_obj_t *released_slider_{nullptr};
  uint32_t slider_released_at_{0};
  /// The accent the widgets are drawn with.
  uint32_t accent_{DEFAULT_ACCENT};
  /// The theme the widgets are drawn in, and its colors.
  std::string theme_{"os3"};
  const Palette *palette_{nullptr};

  std::map<std::string, lv_obj_t *> named_;
  std::vector<RowWidgets> rows_;
  std::vector<StripWidgets> strip_;
  lv_obj_t *pending_spinner_{nullptr};
  uint32_t pending_until_{0};

  lv_obj_t *nav_{nullptr}, *nav_back_{nullptr}, *nav_home_{nullptr}, *nav_title_{nullptr}, *nav_clock_{nullptr};
  /// The line under a title that moves the panel to another room, and the X4 theme's chevron after it.
  lv_obj_t *nav_title_line_{nullptr}, *nav_title_more_{nullptr};
  /// The X4 home page's row of pills, and the bar along the bottom of a page with a scope.
  lv_obj_t *pill_bar_{nullptr}, *nav_bottom_{nullptr};
  lv_obj_t *nav_menu_{nullptr};
  lv_obj_t *nav_body_{nullptr}, *nav_now_{nullptr}, *nav_now_icon_{nullptr}, *nav_now_title_{nullptr};
  lv_obj_t *nav_now_picture_{nullptr}, *nav_now_under_{nullptr};
  lv_obj_t *nav_now_strip_{nullptr};
  lv_obj_t *nav_strip_{nullptr};

  lv_obj_t *player_{nullptr}, *player_title_{nullptr}, *player_media_{nullptr}, *player_keys_{nullptr};
  lv_obj_t *player_song_{nullptr}, *player_artist_{nullptr}, *player_album_{nullptr}, *player_status_{nullptr};
  lv_obj_t *player_play_{nullptr}, *player_pause_{nullptr}, *player_toggle_{nullptr}, *player_toggle_icon_{nullptr};
  lv_obj_t *player_previous_{nullptr}, *player_next_{nullptr}, *player_rewind_{nullptr}, *player_forward_{nullptr};
  /// The direction pad; the standard keys at the sides, by where they sit; the source's own buttons and their words.
  lv_obj_t *player_pad_[5]{};
  lv_obj_t *player_side_[6]{};
  lv_obj_t *player_own_[MAX_KEY_BUTTONS]{}, *player_own_label_[MAX_KEY_BUTTONS]{};
  /// The keys and buttons the key pad was last laid out for.
  std::string player_keys_shape_;
  lv_obj_t *player_mute_icon_{nullptr}, *player_volume_{nullptr}, *player_volume_label_{nullptr};
  lv_obj_t *player_lines_{nullptr}, *player_cover_{nullptr}, *player_cover_icon_{nullptr};
  lv_obj_t *player_cover_picture_{nullptr};
  /// The side of the cover's square, and which way the player's words were last laid out: beside a cover or alone.
  int32_t cover_{0};
  int8_t player_layout_{-1};
  /// The background, as drawn for the screen: RGB565 rows in `backdrop_pixels_`.
  lv_image_dsc_t backdrop_{};
  uint8_t *backdrop_pixels_{nullptr};
  lv_obj_t *backdrop_view_{nullptr};

  /// Over every view while there is no page: the connection being waited for, or the driver that sends pages.
  lv_obj_t *offline_{nullptr}, *offline_label_{nullptr};

  /// The screen saver, over every view, and the words it last drew.
  lv_obj_t *saver_{nullptr}, *saver_clock_{nullptr}, *saver_ampm_{nullptr}, *saver_date_{nullptr};
  lv_obj_t *saver_weather_{nullptr}, *saver_weather_icon_{nullptr}, *saver_temperature_{nullptr};
  lv_obj_t *saver_sky_{nullptr}, *saver_range_{nullptr};
  lv_obj_t *saver_column_{nullptr};
  lv_obj_t *saver_playing_{nullptr}, *saver_playing_icon_{nullptr}, *saver_playing_picture_{nullptr},
      *saver_playing_title_{nullptr}, *saver_playing_under_{nullptr};
  /// What has a cover of its own, under the clock, and the weather on one line above it.
  lv_obj_t *saver_cover_{nullptr}, *saver_cover_icon_{nullptr}, *saver_cover_picture_{nullptr},
      *saver_cover_title_{nullptr}, *saver_cover_artist_{nullptr}, *saver_cover_album_{nullptr};
  lv_obj_t *saver_weather_line_{nullptr};
  std::string saver_sky_text_, saver_playing_text_, saver_weather_text_;
  /// Whether a touch on what is playing asked for the player, which the saver stays up for, and since when.
  bool saver_waits_{false};
  uint32_t saver_waits_at_{0};
  /// Whether the saver's column was last placed over a cover, or -1 before it is placed.
  int8_t saver_column_covered_{-1};
};

}  // namespace esphome::control4_navigator
