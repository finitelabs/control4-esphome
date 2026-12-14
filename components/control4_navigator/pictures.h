#pragma once

#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "esphome/components/http_request/http_request.h"
#include "esphome/components/lvgl/lvgl_esphome.h"

class JPEGDEC;

namespace esphome::control4_navigator {

struct PictureJob;
struct Line;

/// A picture a page names by its address: an experience button's icon, a cover. It is fetched, fitted to the square
/// it is drawn in and kept by its address, so that a page shown again draws at once.
struct Picture {
  enum class State : uint8_t {
    WAITING,  ///< Asked for, not fetched yet.
    LOADING,  ///< Being fetched or decoded.
    READY,    ///< Held: `image` can be drawn.
    FAILED,   ///< Could not be fetched or drawn. It is asked for again after a while.
  };

  std::string url;
  /// The side of the square it is fitted into, in pixels.
  uint16_t box{0};
  /// A cover is kept apart from the small pictures: one at a time, with rounded corners.
  bool cover{false};
  /// A photo is cut to fill its square, keeping its middle, and has rounded corners: a room's wallpaper in a list.
  bool photo{false};
  /// So is a wallpaper: one at a time, as large as the screen and drawn without alpha.
  bool wall{false};
  /// A wallpaper's size, in pixels.
  uint16_t width{0}, height{0};
  State state{State::WAITING};
  /// What LVGL draws: RGB565 rows followed by a byte of alpha per pixel, in `pixels`, or for a wallpaper the rows
  /// alone.
  lv_image_dsc_t image{};
  uint8_t *pixels{nullptr};

  uint32_t wanted{0};     ///< The page that last asked for it.
  uint32_t used{0};       ///< When it was last asked for, as a count: the least lately used goes first.
  uint32_t asked{0};      ///< Its turn among those waiting.
  uint32_t failed_at{0};  ///< When it failed (ms).
  uint32_t took{0};       ///< How long its fetch took (ms).
  uint8_t tries{0};       ///< How often its server did not answer.
};

/// The pictures a panel holds, and the one fetch at a time that fills them.
class Pictures {
 public:
  /// Called before a picture's memory is freed, so that nothing goes on drawing it.
  using Release = std::function<void(const lv_image_dsc_t *)>;

  Pictures();
  ~Pictures();

  void set_http(http_request::HttpRequestComponent *http) { this->http_ = http; }
  void on_release(Release release) { this->release_ = std::move(release); }

  /// Whether an address is one a picture can be fetched from.
  static bool fetchable(const std::string &url);
  /// A new page is being drawn: what only the last one asked for may now give way.
  void turn_page() { this->page_++; }
  /// The picture at an address, fitted to a square: it is fetched when it is not held. Null when the address is not
  /// one to fetch or there is no room for one more. The answer holds until the next call here or to `loop`.
  const Picture *want(const std::string &url, int box, bool cover, bool photo = false);
  /// A wallpaper at an address, filling a screen of a size: it is fetched when it is not held. Null when the address is
  /// not one to fetch, or the panel has no PSRAM to hold one.
  const Picture *want_wall(const std::string &url, int width, int height);
  /// Fetch and decode a little. True when a picture became ready or was given up since the last call.
  bool loop(bool online);
  /// Log what is held.
  void dump() const;

 protected:
  friend struct PictureJob;

  void start_();
  std::shared_ptr<http_request::HttpContainer> get_(const std::string &url);
  void read_();
  void open_();
  void decode_();
  void decode_jpeg_();
  bool decode_wall_(::JPEGDEC *jpeg, uint32_t width, uint32_t height, bool progressive);
  void finish_();
  void fail_(const char *why, bool server);
  void close_();
  void evict_(size_t index);
  void trim_(bool wall);
  bool barred_(const std::string &url, uint32_t now) const;
  void bar_(const std::string &url, uint32_t now);
  void unbar_(const std::string &url);

  http_request::HttpRequestComponent *http_{nullptr};
  Release release_;
  std::vector<std::unique_ptr<Picture>> held_;
  std::unique_ptr<PictureJob> job_;
  std::unique_ptr<Line> line_;
  uint32_t page_{1};
  uint32_t clock_{0};
  uint32_t asked_{0};
  bool changed_{false};
  /// A server that did not answer is left alone for a while, longer each time: every try holds the screen.
  struct Bar {
    std::string host;
    uint32_t at{0};
    uint32_t span{0};
  };
  Bar bars_[3];
};

}  // namespace esphome::control4_navigator
