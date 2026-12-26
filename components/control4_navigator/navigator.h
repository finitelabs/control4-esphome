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
#include "esphome/core/helpers.h"
#include "esphome/core/preferences.h"
#include "esphome/core/string_ref.h"

#include "pictures.h"

namespace esphome::control4_navigator {

/// One of the answers a question offers beside Cancel, or one of a bar's choices: its words, the id it selects, and
/// for a bar, whether it is the one chosen.
struct Choice {
  std::string id, label;
  bool on{false};
};

/// The most answers a question offers beside Cancel.
static const size_t MAX_CHOICES = 6;
/// The most choices a bar row offers: the days of a week.
static const size_t MAX_BAR = 7;

/// One of the values at an entry row's right: its words, and the color they are drawn in; negative for the text's.
struct Cell {
  std::string text;
  int32_t color{-1};
};

/// The most values an entry row carries.
static const size_t MAX_VALUES = 3;
/// The most colors a thermostat dial's ring is drawn in.
static const size_t MAX_RING = 6;

/// One of the open zones a security panel would not arm with: its name, and what it reports.
struct Zone {
  std::string label, text;
};

/// The most open zones a card lists.
static const size_t MAX_ZONES = 32;

/// One row of a page, as the ESPHome Navigator driver sends it.
struct Row {
  std::string id, kind, icon, label, sub, text;
  /// The address of a picture to draw in place of the icon.
  std::string image;
  /// Whether the picture is a photo, cut to fill its square: a room's wallpaper.
  bool photo{false};
  /// A few characters drawn in the middle of the picture.
  std::string badge;
  /// The color the icon is drawn in while on, in place of the accent; negative for the accent.
  int32_t color{-1};
  /// A color the icon is always drawn in, as a swatch of it; negative for none.
  int32_t swatch{-1};
  bool on{false}, more{false};
  int value{0}, min{0}, max{100};
  /// The steps a value is set in, as a thermostat's setpoint is.
  float step{1.0f};
  /// A thermostat dial's ring: the colors it runs through, top to bottom or, swept, from the bottom around the left.
  /// It is drawn faint unless `on`.
  std::vector<uint32_t> ring;
  bool sweep{false};
  /// Where a light or shade is, between `min` and `max`, for a slider in its row; negative for one with none.
  int level{-1};
  /// What a group pill's icon does, as the id it selects: turn the room or its lights off. Empty for a pill whose icon
  /// opens the group like the rest of it.
  std::string action;
  /// The question asked before the action, and the word of the button that goes ahead.
  std::string confirm, yes;
  /// The answers the question offers in place of that one button, each selecting its own id. A bar row's choices are
  /// its buttons.
  std::vector<Choice> choices;
  /// An entry row's values at its right, as a schedule's setpoints.
  std::vector<Cell> values;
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
/// corners' colors: the room's own on its home page, and the deep ones on every page under it. `background` is the
/// flat color where one color is drawn. Surfaces are laid over the wallpaper as opaque as `surface_opa`.
struct Palette {
  uint32_t wall_top_left, wall_top_right, wall_bottom_left, wall_bottom_right;
  uint32_t deep_top_left, deep_top_right, deep_bottom_left, deep_bottom_right;
  uint32_t background, surface, pressed, pill, text, text_soft, text_faint, track, dot_edge, now_surface, divider,
      waiting;
  uint8_t surface_opa;
  /// How much of the wallpaper a group pill lets through: less than a tile in X4, whose chips read nearly solid.
  uint8_t pill_opa;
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

/// Allocates in PSRAM, falling back to internal memory: a page's rows over every room's lights are more than the
/// internal heap can hold in one piece.
template<class T> struct PsramAllocator {
  using value_type = T;
  PsramAllocator() = default;
  template<class U> PsramAllocator(const PsramAllocator<U> &) {}
  T *allocate(size_t n) { return RAMAllocator<T>().allocate(n); }
  void deallocate(T *p, size_t n) { RAMAllocator<T>().deallocate(p, n); }
};
template<class T, class U> bool operator==(const PsramAllocator<T> &, const PsramAllocator<U> &) { return true; }
template<class T, class U> bool operator!=(const PsramAllocator<T> &, const PsramAllocator<U> &) { return false; }

using Rows = std::vector<Row, PsramAllocator<Row>>;

struct Page {
  std::string id, kind, title;
  Rows rows;
  std::vector<StripItem> strip;
  bool has_now{false};
  bool menu{false};
  /// Whether the title can be touched to move the panel to another room.
  bool rooms{false};
  /// The color what is on and what is chosen are marked with.
  uint32_t accent{DEFAULT_ACCENT};
  /// The look to draw in: `os3` or `x4`.
  std::string theme{"os3"};
  /// How far the screen is turned clockwise, in degrees: 0, 90, 180 or 270.
  int rotation{0};
  /// The address of the room's wallpaper, which its home page is drawn on in the X4 look; empty for the painted one.
  std::string wallpaper;
  /// Whether the home page shows the date and time.
  bool clock{true};
  /// How long, in seconds, the panel may be left untouched before it asks to go back to its own room; 0 while not.
  uint32_t return_after{0};
  /// A code the driver asks for over every view, such as the one a security panel arms with: the id the code goes
  /// back with, the words over the keys, and the word of the button that sends it. Empty while none is asked for.
  std::string code_id, code_title, code_yes;
  /// The open zones a security panel would not arm with, shown over every view until they are armed past or the arm
  /// is given up: the id the answer goes back with, the words over them, what it says once none is open, and the
  /// word of the button that arms past them. Empty while none are shown.
  std::string bypass_id, bypass_title, bypass_none, bypass_yes;
  std::vector<Zone> bypass_zones;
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
  /// The knob of a row's slider that carries its level, the level in it, and the track's fill up to it.
  lv_obj_t *knob{nullptr}, *knob_label{nullptr}, *fill{nullptr};
  /// A group pill's icon, a button of its own while the pill has an action.
  lv_obj_t *part{nullptr};
  /// The words of a bar's choices, or an entry's values.
  std::vector<lv_obj_t *> parts;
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
  /// The X4 theme's words, in its own typeface; without them it draws in the others.
  void set_x4_text_font_small(font::Font *font) { this->x4_text_small_ = font; }
  void set_x4_text_font(font::Font *font) { this->x4_text_ = font; }
  void set_x4_text_font_large(font::Font *font) { this->x4_text_large_ = font; }
  void set_clock_font(font::Font *font) { this->clock_font_ = font; }
  void set_temperature_font(font::Font *font) { this->temperature_font_ = font; }
  /// A thermostat's setpoints in its dial while they are changed: two side by side, and the one picked of them.
  void set_setpoint_font(font::Font *font) { this->setpoint_font_ = font; }
  void set_setpoint_font_large(font::Font *font) { this->setpoint_font_large_ = font; }
  void set_dial_font(font::Font *font) { this->dial_font_ = font; }
  void set_weather_font(font::Font *font) { this->weather_font_ = font; }

  void setup() override;
  void loop() override;
  void dump_config() override;
  float get_setup_priority() const override { return setup_priority::AFTER_CONNECTION; }
  /// Give the fallback hotspot a password of its own. Called before Wi-Fi is set up.
  void protect_hotspot();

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
  bool parse_(StringRef json, Page &page);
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
  /// Paint the wallpaper: the room's own, or the deep one of the pages under its home page.
  void paint_backdrop_(bool deep);
  /// Paint the wallpaper the page shown is drawn on, where it is not the one up.
  void fit_backdrop_();
  void show_wallpaper_();
  /// Whether the page shown is drawn on the deep wallpaper: in X4, every page but the room's home page.
  bool deep_() const {
    return this->x4_() && this->has_page_ && (this->page_.kind == "player" || this->page_.id != "home");
  }
  void rebuild_nav_(bool keep_scroll);
  void update_nav_();
  void rebuild_strip_();
  void update_strip_();
  void build_tile_(size_t index);
  /// One of the X4 home page's favorites: as wide as half the screen, its picture at its left.
  void build_wide_tile_(size_t index);
  /// One of the room's groups in the X4 home page's row of pills.
  void build_pill_(size_t index);
  void place_pills_();
  void build_row_(size_t index);
  /// A row of choices across the list, one of them chosen, as a week's days over a schedule.
  void build_bar_(size_t index);
  /// A row read across in columns: a time, a name, and values at its right, as one of a schedule's events.
  void build_entry_(size_t index);
  /// A thermostat's page: its rows drawn around a dial.
  void build_thermostat_();
  void update_setpoint_(size_t index);
  void place_thermo_mark_(const Row &row);
  /// Touched, a thermostat's dial shows its setpoints in place of the temperature for a while.
  void engage_thermo_(bool changed);
  void rest_thermo_();
  void show_thermo_numbers_();
  void tick_thermo_(uint32_t now);
  void pulse_thermo_(bool on);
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
  /// Whether the page's favorites are wide tiles, with an icon at the left of the words.
  bool wide_tiles_() const { return this->x4_() && this->nav_page_.kind == "grid" && this->nav_page_.id == "home"; }
  /// Whether the page is an X4 grid of smaller, centered tiles: every one but the room's own.
  bool x4_grid_() const { return this->x4_() && this->nav_page_.kind == "grid" && this->nav_page_.id != "home"; }
  /// Whether the strip under the title is shown, and the bar along the bottom: X4 puts a page's scope and filter
  /// there.
  bool strip_on_top_() const;
  bool bottom_bar_() const;
  void build_player_();
  void update_player_();
  /// Show the volume's level, and draw the X4 theme's pill up to it.
  void place_volume_(int32_t value);
  /// Show the keys the source offers, and put its own buttons in the places left at the sides.
  void layout_keys_();
  /// Fit the transport's buttons that are shown across the screen; false when none is.
  bool fit_transport_();
  void update_clock_();
  /// The width the X4 home page keeps at its right for the time over the date.
  int32_t clock_column_() const;
  /// The project's time now: the page's time zone, where it gives one, else the panel's own.
  bool local_time_(ESPTime &out) const;
  void build_saver_();
  void update_saver_();
  void draw_saver_pictures_();
  void show_saver_(bool shown);
  void pending_(lv_obj_t *spinner, uint32_t duration);
  /// Draw the picture at an address where a row's icon is, or the cover on the player, once it is held: true when it
  /// is up. Until it is, the last picture drawn stays up when `keep` is set. A photo is cut to fill its square.
  bool draw_picture_(lv_obj_t *picture, lv_obj_t *icon, const std::string &url, int32_t box, bool cover,
                     bool keep = true, bool photo = false);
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
  static void on_balloon_draw_(lv_event_t *event);
  static void on_balloon_drag_(lv_event_t *event);
  static void on_dial_margin_(lv_event_t *event);
  static void on_ring_draw_(lv_event_t *event);
  static void on_number_pulse_(void *label, int32_t opa);
  void drag_balloon_(lv_event_code_t code, lv_obj_t *balloon);

  lv_obj_t *box_(lv_obj_t *parent);
  lv_obj_t *button_(lv_obj_t *parent, intptr_t control, const std::string &name);
  lv_obj_t *icon_button_(lv_obj_t *parent, intptr_t control, const std::string &name, const char *icon);
  lv_obj_t *back_button_(lv_obj_t *parent, intptr_t control, const std::string &name);
  lv_obj_t *label_(lv_obj_t *parent, const lv_font_t *font, uint32_t color, const char *text);
  lv_obj_t *icon_(lv_obj_t *parent, const char *name, uint32_t color, bool large = false);
  lv_obj_t *picture_(lv_obj_t *parent, int32_t box);
  lv_obj_t *spinner_(lv_obj_t *parent, int32_t size);
  lv_obj_t *slider_(lv_obj_t *parent, intptr_t control, const std::string &name);
  lv_obj_t *header_(lv_obj_t *parent, lv_obj_t **title);
  /// Set a label's words, keeping to what its font can draw.
  void words_(lv_obj_t *label, const std::string &text);
  const lv_font_t *small_() const { return this->words_font_(this->text_small_, this->x4_text_small_); }
  const lv_font_t *medium_() const { return this->words_font_(this->text_, this->x4_text_); }
  const lv_font_t *large_() const { return this->words_font_(this->text_large_, this->x4_text_large_); }
  const lv_font_t *words_font_(font::Font *font, font::Font *x4) const {
    return (this->x4_() && x4 != nullptr ? x4 : font)->get_lv_font();
  }
  /// The temperature in a small dial: a row's, a wide tile's or a pill's.
  const lv_font_t *dial_() const { return this->dial_font_->get_lv_font(); }
  void name_(const std::string &name, lv_obj_t *obj) { this->named_[name] = obj; }
  lv_obj_t *dim_(intptr_t cancel);
  lv_obj_t *card_(lv_obj_t *dim, int32_t inner_width, const std::string &words);
  lv_obj_t *card_button_(lv_obj_t *card, intptr_t control, const std::string &name, const std::string &text,
                         int32_t button_width, bool ahead);
  void ask_(const Row &row);
  void close_question_();
  void sync_code_();
  void close_code_(bool cancelled);
  void sync_bypass_();
  void close_bypass_(bool cancelled);
  void type_code_(int digit);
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
  font::Font *x4_text_small_{nullptr};
  font::Font *x4_text_{nullptr};
  font::Font *x4_text_large_{nullptr};
  font::Font *clock_font_{nullptr};
  font::Font *temperature_font_{nullptr};
  font::Font *setpoint_font_{nullptr};
  font::Font *setpoint_font_large_{nullptr};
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
  /// The question asked before a pill's action, over every view, and the id it selects once answered yes.
  lv_obj_t *question_{nullptr};
  std::string question_action_;
  /// The ids the question's answers select, by their place on its card.
  std::vector<std::string> question_choices_;
  /// The key pad a code is typed on, over every view: the dots that stand for what is typed, the id the code goes
  /// back with, the digits typed so far, and the id last answered, which a page sent before the answer still carries.
  lv_obj_t *code_{nullptr}, *code_dots_{nullptr};
  std::string code_id_, code_typed_, code_answered_;
  /// The open zones shown over every view: the list they are drawn in, what it was drawn from, the id the answer goes
  /// back with, and the id last answered, which a page sent before the answer still carries.
  lv_obj_t *bypass_{nullptr}, *bypass_list_{nullptr};
  std::vector<Zone> bypass_shown_;
  std::string bypass_shown_none_, bypass_id_, bypass_answered_;
  std::vector<RowWidgets> rows_;
  std::vector<StripWidgets> strip_;
  lv_obj_t *pending_spinner_{nullptr};
  /// The setpoint a thermostat's steps move, by its row and by its id, which outlasts a rebuild of the page; all of
  /// them while none is picked.
  size_t thermo_pick_{SIZE_MAX};
  std::string thermo_pick_id_;
  /// Whether the dial shows the setpoints, on which page, whether one was changed, and when it was last touched.
  bool thermo_engaged_{false}, thermo_changed_{false}, thermo_pulsing_{false};
  std::string thermo_page_;
  uint32_t thermo_touched_at_{0};
  /// The mark on a thermostat's dial at its temperature, and its ends.
  lv_obj_t *thermo_mark_{nullptr};
  /// The setpoint whose balloon is being dragged, none while SIZE_MAX, the value it is at, and where the touch began.
  size_t thermo_drag_{SIZE_MAX};
  float thermo_drag_value_{0.0f};
  lv_point_t thermo_press_{};
  lv_point_precise_t thermo_mark_points_[2]{};
  uint32_t pending_until_{0};

  lv_obj_t *nav_{nullptr}, *nav_back_{nullptr}, *nav_home_{nullptr}, *nav_title_{nullptr}, *nav_clock_{nullptr};
  /// The line under a title that moves the panel to another room, and the X4 theme's chevron after it.
  lv_obj_t *nav_title_line_{nullptr}, *nav_title_more_{nullptr};
  /// The X4 home page's row of pills, and the bar along the bottom of a page with a scope.
  lv_obj_t *pill_bar_{nullptr}, *nav_bottom_{nullptr}, *nav_header_{nullptr};
  lv_obj_t *nav_menu_{nullptr};
  /// The date under the X4 home page's time.
  lv_obj_t *nav_date_{nullptr};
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
  /// The X4 theme's volume: the pill, its fill, and the knob that carries the level.
  lv_obj_t *player_volume_pill_{nullptr}, *player_volume_fill_{nullptr}, *player_volume_knob_{nullptr};
  lv_obj_t *player_volume_knob_label_{nullptr};
  lv_obj_t *player_lines_{nullptr}, *player_cover_{nullptr}, *player_cover_icon_{nullptr};
  lv_obj_t *player_cover_picture_{nullptr};
  /// The side of the cover's square, and which way the player's words were last laid out: beside a cover or alone.
  int32_t cover_{0};
  int8_t player_layout_{-1};
  /// The background, as drawn for the screen: RGB565 rows in `backdrop_pixels_`.
  lv_image_dsc_t backdrop_{};
  uint8_t *backdrop_pixels_{nullptr};
  lv_obj_t *backdrop_view_{nullptr};
  /// Whether the wallpaper painted is the deep one, or -1 before one is.
  int8_t backdrop_deep_{-1};

  /// Over every view while there is no page: the connection being waited for, or the driver that sends pages.
  lv_obj_t *offline_{nullptr}, *offline_label_{nullptr};
  /// What the cover says while the controller isn't connected.
  std::string offline_text_() const;
  bool hotspot_protected_{false};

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
