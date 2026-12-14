#include "pictures.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include <JPEGDEC.h>
#include <pngle.h>

// LVGL's own list of the pictures it has decoded, which lvgl.h leaves out.
#include "misc/cache/instance/lv_image_cache.h"

#include "esphome/core/application.h"
#include "esphome/core/hal.h"
#include "esphome/core/helpers.h"
#include "esphome/core/log.h"

#ifdef USE_ESP32
#include <esp_crt_bundle.h>
#include <esp_http_client.h>

#include "esphome/components/watchdog/watchdog.h"
#endif

namespace esphome::control4_navigator {

static const char *const TAG = "control4_navigator.pictures";
static const char *const DUMP = "dump";

/// How many small pictures are held. One more pushes out the one least lately asked for. With PSRAM there is room for
/// every picture a room's pages use (one 52 pixels across takes 8 KB), so that a page shown again draws them at once.
#if defined(USE_PSRAM) || defined(USE_HOST)
static const size_t SMALL_HELD = 128;
#else
static const size_t SMALL_HELD = 16;
#endif
/// How many covers that could not be drawn are remembered, so that they are not fetched over and over.
static const size_t COVERS_FAILED = 3;
/// The largest file taken for a small picture and for a cover (bytes).
static const size_t SMALL_FILE = 256 * 1024;
static const size_t COVER_FILE = 1024 * 1024;
/// The largest file taken for a wallpaper: a photo a user put up may be larger than the controller's own (bytes).
static const size_t WALL_FILE = 2 * 1024 * 1024;
/// The most pixels a picture may have on a side. A large JPEG is decoded at a fraction of its size, so it may be
/// larger than a PNG, which is decoded in full.
static const uint32_t JPEG_SIDE = 2048;
static const uint32_t PNG_SIDE = 1024;
/// How long one pass of the loop may spend on a picture (ms).
static const uint32_t SLICE = 12;
/// How many bytes are asked of the server at a time: a read waits until it has them all, so on a slow line a small
/// read is what keeps the screen moving.
static const size_t READ = 1024;
/// How much of a PNG is decoded at a time (bytes).
static const size_t FEED = 1024;
/// A fetch with no byte for this long is given up (ms).
static const uint32_t STALL = 5000;
/// A picture that could not be drawn is asked for again after this long (ms).
static const uint32_t RETRY = 600000;
/// A server that did not answer is left alone this long, twice as long each time up to the most (ms).
static const uint32_t BAR = 30000;
static const uint32_t BAR_MOST = 300000;
/// How often a picture is tried while its server does not answer.
static const uint8_t TRIES = 3;
/// A fetch over a new TLS connection holds the screen for its handshake, so it starts once the screen has been left
/// alone this long (ms).
static const uint32_t QUIET = 600;
/// A connection is held open this long after a picture, for the next one from the same server (ms).
static const uint32_t LINE_IDLE = 10000;
/// How many times a picture's address may send it on to another.
static const uint8_t REDIRECTS = 3;
/// A cover's corners are rounded by this many pixels.
static const uint32_t COVER_RADIUS = 10;
/// A photo's corners are rounded by its side over this.
static const uint32_t PHOTO_ROUNDING = 8;
/// The fractions of its size a JPEG can be decoded at, by how many halvings.
static const int JPEG_SCALES[] = {0, JPEG_SCALE_HALF, JPEG_SCALE_QUARTER, JPEG_SCALE_EIGHTH};
/// The order a 16-bit color's rounding is spread in, over each four by four pixels, so that a smooth picture does not
/// fall into bands.
static const uint8_t BAYER[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};

template<typename T> static T *take(size_t count) {
  RAMAllocator<T> allocator;
  return allocator.allocate(count);
}

template<typename T> static void give(T *&memory, size_t count) {
  if (memory == nullptr)
    return;
  RAMAllocator<T> allocator;
  allocator.deallocate(memory, count);
  memory = nullptr;
}

static bool starts_with(const std::string &text, const char *start) { return text.rfind(start, 0) == 0; }
static bool secure(const std::string &url) { return starts_with(url, "https://"); }

/// Where the server's name starts and ends in an address, port and all.
static void host_span(const std::string &url, size_t &start, size_t &length) {
  const size_t scheme = url.find("://");
  start = scheme == std::string::npos ? 0 : scheme + 3;
  const size_t end = url.find('/', start);
  length = (end == std::string::npos ? url.size() : end) - start;
}

static std::string host_of(const std::string &url) {
  size_t start, length;
  host_span(url, start, length);
  return url.substr(start, length);
}

/// An address's scheme and server: pictures with the same one can share a connection.
static std::string origin_of(const std::string &url) {
  size_t start, length;
  host_span(url, start, length);
  return url.substr(0, start + length);
}

static bool on_origin(const std::string &url, const std::string &origin) {
  return !origin.empty() && url.compare(0, origin.size(), origin) == 0 &&
         (url.size() == origin.size() || url[origin.size()] == '/');
}

/// An address as the log shows it: without a login before its server or a query after its path, which can hold
/// credentials.
static std::string loggable(const std::string &url) {
  std::string shown = url.substr(0, url.find_first_of("?#"));
  size_t start, length;
  host_span(shown, start, length);
  const size_t at = shown.find('@', start);
  if (at != std::string::npos && at < start + length)
    shown.erase(start, at + 1 - start);
  return shown;
}

/// Fits a picture into a square as a decoder hands over its pixels, in whatever order they come. A picture larger
/// than the square is shrunk as it comes: each pixel of the result is the average of what falls on it, weighed by how
/// much of it each covers, so a line one pixel wide is thinned and never dropped. A smaller one is kept as it is and
/// smoothed up to the square at the end.
class Fit {
 public:
  ~Fit() { this->clear(); }

  /// Take the picture's size and the square it goes in. False when there is no memory for it. A picture that is to
  /// fill the square keeps only the middle of its longer side.
  bool begin(uint32_t width, uint32_t height, uint32_t box, bool fill = false) {
    this->clear();
    if (width == 0 || height == 0 || box == 0)
      return false;
    if (fill) {
      const uint32_t side = std::min(width, height);
      this->left_ = (width - side) / 2;
      this->top_ = (height - side) / 2;
      width = height = side;
    }
    this->in_width_ = width;
    this->in_height_ = height;
    // The longer side takes the square and the other keeps the picture's shape.
    if (width >= height) {
      this->out_width_ = box;
      this->out_height_ = std::max<uint32_t>(1, (height * box + width / 2) / width);
    } else {
      this->out_height_ = box;
      this->out_width_ = std::max<uint32_t>(1, (width * box + height / 2) / height);
    }
    const bool grows = std::max(width, height) < box;
    this->grid_width_ = grows ? width : this->out_width_;
    this->grid_height_ = grows ? height : this->out_height_;
    this->cells_ = (size_t) this->grid_width_ * this->grid_height_ * 4;
    this->sums_ = take<uint32_t>(this->cells_);
    this->across_ = take<uint32_t>(width + 1);
    this->down_ = take<uint32_t>(height + 1);
    if (this->sums_ == nullptr || this->across_ == nullptr || this->down_ == nullptr) {
      this->clear();
      return false;
    }
    memset(this->sums_, 0, this->cells_ * sizeof(uint32_t));
    for (uint32_t i = 0; i <= width; i++)
      this->across_[i] = (uint32_t) ((uint64_t) i * this->grid_width_ * UNIT / width);
    for (uint32_t i = 0; i <= height; i++)
      this->down_[i] = (uint32_t) ((uint64_t) i * this->grid_height_ * UNIT / height);
    return true;
  }

  /// One pixel of the picture.
  void add(uint32_t x, uint32_t y, uint32_t red, uint32_t green, uint32_t blue, uint32_t alpha) {
    if (x < this->left_ || y < this->top_)
      return;
    x -= this->left_;
    y -= this->top_;
    if (x >= this->in_width_ || y >= this->in_height_ || alpha == 0)
      return;
    const uint32_t left = this->across_[x], right = this->across_[x + 1];
    const uint32_t top = this->down_[y], bottom = this->down_[y + 1];
    for (uint32_t row = top >> SHIFT; (row << SHIFT) < bottom; row++) {
      const uint32_t tall = std::min(bottom, (row + 1) << SHIFT) - std::max(top, row << SHIFT);
      uint32_t column = left >> SHIFT;
      uint32_t *sums = this->sums_ + ((size_t) row * this->grid_width_ + column) * 4;
      for (; (column << SHIFT) < right; column++, sums += 4) {
        const uint32_t wide = std::min(right, (column + 1) << SHIFT) - std::max(left, column << SHIFT);
        // A pixel's color counts for as much as it is opaque: what is clear gives no color to its neighbors.
        const uint32_t weight = wide * tall * alpha;
        sums[0] += weight * red;
        sums[1] += weight * green;
        sums[2] += weight * blue;
        sums[3] += weight;
      }
    }
  }

  /// Write the result: RGB565 rows, then a byte of alpha per pixel.
  void write(uint8_t *pixels, bool opaque, uint32_t radius) const {
    const uint32_t width = this->out_width_, height = this->out_height_;
    uint8_t *alphas = pixels + (size_t) width * height * 2;
    if (this->grid_width_ == width && this->grid_height_ == height) {
      const uint32_t *sums = this->sums_;
      for (uint32_t i = 0; i < width * height; i++, sums += 4) {
        const uint32_t weight = sums[3];
        const uint32_t alpha = weight == 0 ? 0 : opaque ? 255 : std::min<uint32_t>(255, (weight + FULL / 2) / FULL);
        put(pixels, alphas, i, sums, weight, alpha);
      }
    } else {
      // A picture smaller than the square: each pixel of the result is mixed from the four it lies between.
      for (uint32_t y = 0; y < height; y++) {
        uint32_t rows[2], tall;
        between(y, height, this->grid_height_, rows, tall);
        for (uint32_t x = 0; x < width; x++) {
          uint32_t columns[2], wide;
          between(x, width, this->grid_width_, columns, wide);
          uint32_t mixed[4] = {0, 0, 0, 0};
          for (uint32_t corner = 0; corner < 4; corner++) {
            const uint32_t share = (corner & 1 ? wide : PART - wide) * (corner & 2 ? tall : PART - tall);
            const uint32_t *sums =
                this->sums_ + ((size_t) rows[corner >> 1] * this->grid_width_ + columns[corner & 1]) * 4;
            // A cell holds one pixel here, so its sums are that pixel's color and alpha times a fixed weight.
            const uint32_t alpha = sums[3] / FULL;
            if (alpha == 0)
              continue;
            mixed[0] += share * alpha / 16 * (sums[0] / sums[3]);
            mixed[1] += share * alpha / 16 * (sums[1] / sums[3]);
            mixed[2] += share * alpha / 16 * (sums[2] / sums[3]);
            mixed[3] += share * alpha / 16;
          }
          const uint32_t whole = PART * PART / 16;
          const uint32_t alpha =
              mixed[3] == 0 ? 0 : opaque ? 255 : std::min<uint32_t>(255, (mixed[3] + whole / 2) / whole);
          put(pixels, alphas, y * width + x, mixed, mixed[3], alpha);
        }
      }
    }
    // Rounded corners are cut into the alpha, so that drawing stays a plain copy.
    radius = std::min(radius, std::min(width, height) / 2);
    for (uint32_t y = 0; y < radius; y++) {
      for (uint32_t x = 0; x < radius; x++) {
        const float across = (float) radius - 0.5f - (float) x, down = (float) radius - 0.5f - (float) y;
        const float inside = (float) radius + 0.5f - sqrtf(across * across + down * down);
        if (inside >= 1.0f)
          continue;
        const uint32_t keep = inside <= 0.0f ? 0 : (uint32_t) (inside * 256.0f);
        uint8_t *corners[] = {
            alphas + (size_t) y * width + x,
            alphas + (size_t) y * width + (width - 1 - x),
            alphas + (size_t) (height - 1 - y) * width + x,
            alphas + (size_t) (height - 1 - y) * width + (width - 1 - x),
        };
        for (uint8_t *corner : corners)
          *corner = (uint8_t) ((*corner * keep) >> 8);
      }
    }
  }

  void clear() {
    give(this->sums_, this->cells_);
    give(this->across_, this->in_width_ + 1);
    give(this->down_, this->in_height_ + 1);
    this->in_width_ = this->in_height_ = this->out_width_ = this->out_height_ = 0;
    this->left_ = this->top_ = 0;
    this->grid_width_ = this->grid_height_ = 0;
    this->cells_ = 0;
  }

  bool ready() const { return this->sums_ != nullptr; }
  uint32_t width() const { return this->out_width_; }
  uint32_t height() const { return this->out_height_; }
  /// How much memory the fitting takes while a picture is decoded (bytes).
  size_t bytes() const { return (this->cells_ + this->in_width_ + this->in_height_ + 2) * sizeof(uint32_t); }

 protected:
  /// Places in the result are counted in 64ths of a pixel while a picture is shrunk, and a pixel is mixed from its
  /// neighbors in 128ths while one is grown.
  static constexpr uint32_t SHIFT = 6;
  static constexpr uint32_t UNIT = 1 << SHIFT;
  static constexpr uint32_t FULL = UNIT * UNIT;
  static constexpr uint32_t PART = 128;

  /// One pixel of the result from its sums: colors weighed by alpha, and that weight.
  static void put(uint8_t *pixels, uint8_t *alphas, uint32_t at, const uint32_t *sums, uint32_t weight,
                  uint32_t alpha) {
    uint32_t red = 0, green = 0, blue = 0;
    if (weight != 0) {
      red = std::min<uint32_t>(255, (sums[0] + weight / 2) / weight);
      green = std::min<uint32_t>(255, (sums[1] + weight / 2) / weight);
      blue = std::min<uint32_t>(255, (sums[2] + weight / 2) / weight);
    }
    const uint32_t color =
        (((red * 249 + 1014) >> 11) << 11) | (((green * 253 + 505) >> 10) << 5) | ((blue * 249 + 1014) >> 11);
    pixels[(size_t) at * 2] = (uint8_t) (color & 0xFF);
    pixels[(size_t) at * 2 + 1] = (uint8_t) (color >> 8);
    alphas[at] = (uint8_t) alpha;
  }

  /// The two pixels of a picture `from` long that place `at` of `to` lies between, and how far it is toward the
  /// second, in 128ths.
  static void between(uint32_t at, uint32_t to, uint32_t from, uint32_t pair[2], uint32_t &toward) {
    const int32_t place = (int32_t) (((2 * at + 1) * from * PART) / (2 * to)) - (int32_t) (PART / 2);
    if (place <= 0) {
      pair[0] = pair[1] = 0;
      toward = 0;
      return;
    }
    pair[0] = std::min<uint32_t>((uint32_t) place / PART, from - 1);
    pair[1] = std::min<uint32_t>(pair[0] + 1, from - 1);
    toward = (uint32_t) place % PART;
  }

  uint32_t in_width_{0}, in_height_{0}, out_width_{0}, out_height_{0};
  /// Where the part of the picture kept starts: past what is cut from a picture that fills its square.
  uint32_t left_{0}, top_{0};
  /// What the pixels are gathered into: the result itself, or the picture's own size when it is to grow.
  uint32_t grid_width_{0}, grid_height_{0};
  size_t cells_{0};
  /// For each pixel gathered: red, green and blue weighed by alpha, and the alpha.
  uint32_t *sums_{nullptr};
  /// Where each column and each row of the picture starts in what is gathered.
  uint32_t *across_{nullptr};
  uint32_t *down_{nullptr};
};

/// Keep what was fitted as a picture's own pixels, in the form LVGL draws. False when there is no memory for them.
static bool keep(Picture *picture, const Fit &fit, bool opaque, uint32_t radius) {
  const uint32_t width = fit.width(), height = fit.height();
  const size_t bytes = (size_t) width * height * 3;
  picture->pixels = take<uint8_t>(bytes);
  if (picture->pixels == nullptr)
    return false;
  fit.write(picture->pixels, opaque, radius);
  picture->image = {};
  picture->image.header.magic = LV_IMAGE_HEADER_MAGIC;
  picture->image.header.cf = LV_COLOR_FORMAT_RGB565A8;
  picture->image.header.w = width;
  picture->image.header.h = height;
  picture->image.header.stride = width * 2;
  picture->image.data = picture->pixels;
  picture->image.data_size = bytes;
  picture->state = Picture::State::READY;
  picture->tries = 0;
  return true;
}

/// How far a picture's corners are rounded, in pixels.
static uint32_t radius_of(const Picture *picture) {
  return picture->cover ? COVER_RADIUS : picture->photo ? picture->box / PHOTO_ROUNDING : 0;
}

/// Whether two small pictures are the same one drawn at different sizes.
static bool alike(const Picture *one, const Picture *other) {
  return !one->cover && !other->cover && !one->wall && !other->wall && one->photo == other->photo &&
         one->url == other->url;
}

/// Draw a picture from the same one held for a larger square, so that it is not fetched a second time.
static bool derive(Picture *picture, const Picture *from) {
  const uint32_t width = from->image.header.w, height = from->image.header.h;
  Fit fit;
  if (!fit.begin(width, height, picture->box))
    return false;
  const uint8_t *colors = from->pixels;
  const uint8_t *alphas = from->pixels + (size_t) width * height * 2;
  for (uint32_t y = 0; y < height; y++) {
    for (uint32_t x = 0; x < width; x++, colors += 2, alphas++) {
      const uint32_t color = colors[0] | (colors[1] << 8);
      fit.add(x, y, ((color >> 11) * 527 + 23) >> 6, (((color >> 5) & 0x3F) * 259 + 33) >> 6,
              ((color & 0x1F) * 527 + 23) >> 6, *alphas);
    }
  }
  return keep(picture, fit, false, radius_of(picture));
}

/// The one picture being fetched or decoded.
struct PictureJob {
  Picture *picture{nullptr};
  std::shared_ptr<http_request::HttpContainer> response;
  /// The file as the server sends it.
  uint8_t *file{nullptr};
  size_t size{0}, capacity{0}, limit{0};
  /// Whether the server said how long the file is.
  bool sized{false};
  bool decoding{false};
  /// A PNG too large to take, or no memory to fit it.
  bool refused{false};
  /// A PNG decoded to its end.
  bool complete{false};
  /// A picture with nothing clear in it.
  bool opaque{false};
  uint32_t started{0}, heard{0}, fetched{0};
  size_t fed{0};
  pngle_t *png{nullptr};
  Fit fit;
  /// A wallpaper's pixels as decoded, red, green and blue, before they are fitted to the screen.
  uint8_t *scaled{nullptr};
  uint32_t scaled_width{0}, scaled_height{0};
};

/// The connection to the server the last picture came from, held open a while after it: the next picture from that
/// server goes over it without a new handshake, which over TLS takes a second or more of the screen's time.
struct Line {
  ~Line() { this->drop(); }

  bool open() const {
#ifdef USE_ESP32
    return this->client != nullptr;
#else
    return false;
#endif
  }

  void drop() {
#ifdef USE_ESP32
    if (this->client != nullptr) {
      esp_http_client_close(this->client);
      esp_http_client_cleanup(this->client);
      this->client = nullptr;
    }
#endif
    this->origin.clear();
  }

#ifdef USE_ESP32
  esp_http_client_handle_t client{nullptr};
#endif
  std::string origin;
  uint32_t idle_since{0};
};

#ifdef USE_ESP32
/// A picture's file as it comes over the line. Read to its end, it leaves the line open for the next picture.
class LineResponse : public http_request::HttpContainer {
 public:
  explicit LineResponse(Line *line) : line_(line) {}

  /// Send the request and read the answer's headers. False when the server did not answer.
  bool ask() {
    esp_http_client_handle_t client = this->line_->client;
    if (esp_http_client_open(client, 0) != ESP_OK)
      return false;
    App.feed_wdt();
    const int64_t length = esp_http_client_fetch_headers(client);
    App.feed_wdt();
    if (length < 0)
      return false;
    this->content_length = (size_t) length;
    this->set_chunked(esp_http_client_is_chunked_response(client));
    this->status_code = esp_http_client_get_status_code(client);
    return true;
  }

  int read(uint8_t *buf, size_t max_len) override {
    if (HttpContainer::is_read_complete())
      return 0;
    watchdog::WatchdogManager wdm(this->parent_->get_watchdog_timeout());
    const int got = esp_http_client_read(this->line_->client, (char *) buf, max_len);
    if (got > 0)
      this->bytes_read_ += got;
    return got;
  }

  bool is_read_complete() const override {
    return HttpContainer::is_read_complete() ||
           (this->is_chunked_ && esp_http_client_is_complete_data_received(this->line_->client));
  }

  void end() override {
    if (this->ended_)
      return;
    this->ended_ = true;
    // What is left unread of a file would be taken for the next answer, so the line is kept only after a whole one.
    if (this->keep && this->is_read_complete()) {
      this->line_->idle_since = millis();
    } else {
      this->line_->drop();
    }
  }

  /// False once the address sent the request on, maybe to another server.
  bool keep{true};

 protected:
  Line *line_;
  bool ended_{false};
};
#endif

static void png_size(pngle_t *png, uint32_t width, uint32_t height) {
  auto *job = static_cast<PictureJob *>(pngle_get_user_data(png));
  if (width > PNG_SIDE || height > PNG_SIDE || !job->fit.begin(width, height, job->picture->box, job->picture->photo))
    job->refused = true;
}

/// One pixel of a PNG. An interlaced one comes in passes, each pixel with the block it stands for until later passes
/// fill that in: the block is left aside, as every pixel comes once in its own place.
static void png_pixel(pngle_t *png, uint32_t x, uint32_t y, uint32_t w, uint32_t h, const uint8_t rgba[4]) {
  auto *job = static_cast<PictureJob *>(pngle_get_user_data(png));
  if (!job->refused && job->fit.ready())
    job->fit.add(x, y, rgba[0], rgba[1], rgba[2], rgba[3]);
}

static void png_done(pngle_t *png) { static_cast<PictureJob *>(pngle_get_user_data(png))->complete = true; }

static int jpeg_block(JPEGDRAW *block) {
  auto *job = static_cast<PictureJob *>(block->pUser);
  const int used = block->iWidthUsed > 0 ? block->iWidthUsed : block->iWidth;
  if (job->scaled != nullptr && block->iBpp == 32) {
    // A wallpaper's pixels are kept as they come, and fitted to the screen once all are here.
    const auto *pixels = reinterpret_cast<const uint8_t *>(block->pPixels);
    for (int y = 0; y < block->iHeight; y++) {
      const uint32_t row = (uint32_t) (block->y + y);
      if (row >= job->scaled_height)
        break;
      const uint8_t *pixel = pixels + (size_t) y * block->iWidth * 4;
      for (int x = 0; x < used; x++, pixel += 4) {
        const uint32_t column = (uint32_t) (block->x + x);
        if (column >= job->scaled_width)
          break;
        uint8_t *kept = job->scaled + ((size_t) row * job->scaled_width + column) * 3;
        kept[0] = pixel[0];
        kept[1] = pixel[1];
        kept[2] = pixel[2];
      }
    }
    return 1;
  }
  if (block->iBpp == 32) {
    const auto *pixels = reinterpret_cast<const uint8_t *>(block->pPixels);
    for (int y = 0; y < block->iHeight; y++) {
      const uint8_t *pixel = pixels + (size_t) y * block->iWidth * 4;
      for (int x = 0; x < used; x++, pixel += 4)
        job->fit.add(block->x + x, block->y + y, pixel[0], pixel[1], pixel[2], 255);
    }
  } else {
    for (int y = 0; y < block->iHeight; y++) {
      const uint16_t *pixel = block->pPixels + (size_t) y * block->iWidth;
      for (int x = 0; x < used; x++, pixel++) {
        const uint32_t color = *pixel;
        job->fit.add(block->x + x, block->y + y, ((color >> 11) * 527 + 23) >> 6,
                     (((color >> 5) & 0x3F) * 259 + 33) >> 6, ((color & 0x1F) * 527 + 23) >> 6, 255);
      }
    }
  }
  return 1;
}

/// Fill a screen with a picture: scaled to cover it, cut about its middle, each pixel mixed from the four of the picture
/// it lies between and its color rounded to 16 bits in the order `BAYER` spreads it.
static void fill_wall(const uint8_t *from, uint32_t from_width, uint32_t from_height, uint16_t *to, uint32_t width,
                      uint32_t height) {
  // How much of the picture a pixel of the screen spans, in 65536ths of its pixels: the smaller of the two ratios, so
  // that the picture covers the screen both ways.
  const int64_t step = std::min((int64_t) from_width * 65536 / width, (int64_t) from_height * 65536 / height);
  const int64_t left = ((int64_t) from_width * 65536 - step * width) / 2;
  const int64_t top = ((int64_t) from_height * 65536 - step * height) / 2;
  // Where a pixel of the screen falls in the picture: the two pixels it lies between, and how far toward the second.
  auto place = [step](int64_t start, uint32_t at, uint32_t most, uint32_t &first, uint32_t &second, uint32_t &toward) {
    const int64_t middle = std::max<int64_t>(0, start + step * at + step / 2 - 32768);
    first = std::min<uint32_t>((uint32_t) (middle >> 16), most - 1);
    second = std::min<uint32_t>(first + 1, most - 1);
    toward = (uint32_t) (middle & 0xFFFF) >> 8;
  };
  for (uint32_t y = 0; y < height; y++) {
    uint32_t above, below, down;
    place(top, y, from_height, above, below, down);
    const uint8_t *upper = from + (size_t) above * from_width * 3, *lower = from + (size_t) below * from_width * 3;
    for (uint32_t x = 0; x < width; x++) {
      uint32_t before, after, across;
      place(left, x, from_width, before, after, across);
      uint32_t channels[3];
      for (uint32_t c = 0; c < 3; c++) {
        const uint32_t top_row = upper[before * 3 + c] * (256 - across) + upper[after * 3 + c] * across;
        const uint32_t bottom_row = lower[before * 3 + c] * (256 - across) + lower[after * 3 + c] * across;
        channels[c] = (top_row * (256 - down) + bottom_row * down) >> 16;
      }
      const uint32_t t = BAYER[y & 3][x & 3] * 16 + 8;
      const uint32_t red = std::min<uint32_t>((channels[0] * 32 + t) >> 8, 31);
      const uint32_t green = std::min<uint32_t>((channels[1] * 64 + t) >> 8, 63);
      const uint32_t blue = std::min<uint32_t>((channels[2] * 32 + t) >> 8, 31);
      to[(size_t) y * width + x] = (uint16_t) (red << 11 | green << 5 | blue);
    }
  }
}

/// Ask for a picture that failed again, once it has waited long enough.
static void ask_again(Picture *picture, uint32_t &asked) {
  if (picture->state == Picture::State::FAILED && millis() - picture->failed_at >= RETRY) {
    picture->state = Picture::State::WAITING;
    picture->tries = 0;
    picture->asked = ++asked;
  }
}

/// What is lost when a picture is let go: nothing when it was never fetched, a try when it could not be drawn, a
/// fetch when it is held.
static int worth_of(const Picture *picture) {
  return picture->state == Picture::State::WAITING ? 0 : picture->state == Picture::State::FAILED ? 1 : 2;
}

Pictures::Pictures() : job_(std::make_unique<PictureJob>()), line_(std::make_unique<Line>()) {}
Pictures::~Pictures() = default;

bool Pictures::fetchable(const std::string &url) { return starts_with(url, "http://") || secure(url); }

const Picture *Pictures::want(const std::string &url, int box, bool cover, bool photo) {
  if (this->http_ == nullptr || box <= 0 || !fetchable(url))
    return nullptr;
  photo = photo && !cover;
  for (auto &held : this->held_) {
    Picture *picture = held.get();
    if (picture->box != box || picture->cover != cover || picture->photo != photo || picture->url != url)
      continue;
    picture->wanted = this->page_;
    picture->used = ++this->clock_;
    ask_again(picture, this->asked_);
    return picture;
  }

  if (!cover) {
    // One more than can be held pushes one out, of those this page has no use for: one that was never fetched
    // before one that could not be drawn, and that before one that is held, the least lately asked for first.
    while (true) {
      size_t small = 0, goes = SIZE_MAX;
      for (size_t i = 0; i < this->held_.size(); i++) {
        const Picture *picture = this->held_[i].get();
        if (picture->cover || picture->wall)
          continue;
        small++;
        if (picture->wanted == this->page_ || picture->state == Picture::State::LOADING)
          continue;
        if (goes == SIZE_MAX) {
          goes = i;
          continue;
        }
        const Picture *other = this->held_[goes].get();
        const int worth = worth_of(picture), least = worth_of(other);
        if (worth < least || (worth == least && (int32_t) (picture->used - other->used) < 0))
          goes = i;
      }
      if (small < SMALL_HELD)
        break;
      if (goes == SIZE_MAX)
        return nullptr;
      this->evict_(goes);
    }
  }

  auto added = std::make_unique<Picture>();
  Picture *picture = added.get();
  picture->url = url;
  picture->box = (uint16_t) box;
  picture->cover = cover;
  picture->photo = photo;
  picture->wanted = this->page_;
  picture->used = ++this->clock_;
  picture->asked = ++this->asked_;
  this->held_.push_back(std::move(added));
  if (cover) {
    this->trim_(false);
    return picture;
  }
  // Held already for a larger square, it is drawn from that at once.
  for (const auto &held : this->held_) {
    const Picture *other = held.get();
    if (alike(other, picture) && other->state == Picture::State::READY && other->box > picture->box) {
      derive(picture, other);
      break;
    }
  }
  return picture;
}

const Picture *Pictures::want_wall(const std::string &url, int width, int height) {
#if defined(USE_PSRAM) || defined(USE_HOST)
  if (this->http_ == nullptr || width <= 0 || height <= 0 || !fetchable(url))
    return nullptr;
  for (auto &held : this->held_) {
    Picture *picture = held.get();
    if (!picture->wall || picture->width != width || picture->height != height || picture->url != url)
      continue;
    picture->wanted = this->page_;
    picture->used = ++this->clock_;
    ask_again(picture, this->asked_);
    return picture;
  }
  auto added = std::make_unique<Picture>();
  Picture *picture = added.get();
  picture->url = url;
  picture->wall = true;
  picture->width = (uint16_t) width;
  picture->height = (uint16_t) height;
  picture->wanted = this->page_;
  picture->used = ++this->clock_;
  picture->asked = ++this->asked_;
  this->held_.push_back(std::move(added));
  this->trim_(true);
  return picture;
#else
  return nullptr;
#endif
}

/// One cover is kept, and one wallpaper: the one the page asks for once it is here, and until then the last one drawn.
void Pictures::trim_(bool wall) {
  auto kind = [wall](const Picture *picture) { return wall ? picture->wall : picture->cover; };
  const Picture *keep = nullptr;
  bool settled = false;
  for (auto &held : this->held_) {
    const Picture *picture = held.get();
    if (!kind(picture) || picture->wanted != this->page_)
      continue;
    if (picture->state == Picture::State::READY) {
      keep = picture;
      settled = true;
    } else if (picture->state == Picture::State::FAILED) {
      settled = true;
    }
  }
  if (!settled) {
    for (auto &held : this->held_) {
      const Picture *picture = held.get();
      if (kind(picture) && picture->state == Picture::State::READY &&
          (keep == nullptr || (int32_t) (picture->used - keep->used) > 0))
        keep = picture;
    }
  }
  size_t failed = 0;
  for (auto &held : this->held_)
    failed += kind(held.get()) && held->state == Picture::State::FAILED ? 1 : 0;
  for (size_t i = 0; i < this->held_.size();) {
    const Picture *picture = this->held_[i].get();
    const bool passed = picture->wanted != this->page_;
    // Of those that could not be drawn the oldest sit first, and go first.
    const bool forgotten = picture->state == Picture::State::FAILED && passed && failed > COVERS_FAILED;
    const bool goes = kind(picture) && picture != keep &&
                      (picture->state == Picture::State::READY ||
                       (picture->state == Picture::State::WAITING && passed) || forgotten);
    if (!goes) {
      i++;
      continue;
    }
    failed -= forgotten ? 1 : 0;
    this->evict_(i);
  }
}

void Pictures::evict_(size_t index) {
  Picture *picture = this->held_[index].get();
  if (picture->pixels != nullptr) {
    if (this->release_)
      this->release_(&picture->image);
    lv_image_cache_drop(&picture->image);
    give(picture->pixels, picture->image.data_size);
  }
  this->held_.erase(this->held_.begin() + index);
}

/// Whether an address is on a given server.
static bool on_host(const std::string &url, const std::string &host) {
  size_t start, length;
  host_span(url, start, length);
  return length == host.size() && url.compare(start, length, host) == 0;
}

bool Pictures::barred_(const std::string &url, uint32_t now) const {
  for (const Bar &bar : this->bars_) {
    if (!bar.host.empty() && now - bar.at < bar.span && on_host(url, bar.host))
      return true;
  }
  return false;
}

/// Leave a server alone: for half a minute at first, twice as long each time it fails again.
void Pictures::bar_(const std::string &url, uint32_t now) {
  Bar *taken = nullptr;
  for (Bar &bar : this->bars_) {
    if (!bar.host.empty() && on_host(url, bar.host)) {
      taken = &bar;
      break;
    }
    // A new server takes a free place, or else the place of the one barred longest ago.
    if (taken == nullptr || (!taken->host.empty() && (bar.host.empty() || (int32_t) (bar.at - taken->at) < 0)))
      taken = &bar;
  }
  if (taken->host.empty() || !on_host(url, taken->host)) {
    taken->host = host_of(url);
    taken->span = 0;
  }
  taken->span = taken->span == 0 ? BAR : std::min(taken->span * 2, BAR_MOST);
  taken->at = now;
}

void Pictures::unbar_(const std::string &url) {
  for (Bar &bar : this->bars_) {
    if (!bar.host.empty() && on_host(url, bar.host)) {
      bar.host.clear();
      bar.span = 0;
    }
  }
}

bool Pictures::loop(bool online) {
  if (this->job_->picture != nullptr) {
    if (this->job_->decoding) {
      this->decode_();
    } else {
      this->read_();
    }
  } else {
    Line &line = *this->line_;
    if (line.open() && (!online || millis() - line.idle_since >= LINE_IDLE))
      line.drop();
    if (online && this->http_ != nullptr && !this->held_.empty())
      this->start_();
  }
  const bool changed = this->changed_;
  this->changed_ = false;
  return changed;
}

void Pictures::start_() {
  const uint32_t now = millis();
  const std::string &line = this->line_->origin;
  Picture *next = nullptr;
  bool next_lined = false;
  for (auto &held : this->held_) {
    Picture *picture = held.get();
    if (picture->state != Picture::State::WAITING || picture->wanted != this->page_)
      continue;
    // One from the server the line is open to goes first: it needs no new connection.
    const bool lined = on_origin(picture->url, line);
    if (next != nullptr &&
        (next_lined > lined || (next_lined == lined && (int32_t) (picture->asked - next->asked) >= 0)))
      continue;
    if (this->barred_(picture->url, now))
      continue;
    if (secure(picture->url) && !lined && lv_display_get_inactive_time(nullptr) < QUIET)
      continue;
    next = picture;
    next_lined = lined;
  }
  if (next == nullptr)
    return;
  // Asked for at two sizes, a picture is fetched for the larger and the smaller drawn from that.
  for (auto &held : this->held_) {
    Picture *other = held.get();
    if (other->state == Picture::State::WAITING && alike(other, next) && other->box > next->box)
      next = other;
  }

  PictureJob &job = *this->job_;
  job.picture = next;
  job.started = job.heard = now;
  // A photo is a room's wallpaper, as large a file as one.
  job.limit = next->wall || next->photo ? WALL_FILE : next->cover ? COVER_FILE : SMALL_FILE;
  next->state = Picture::State::LOADING;
  ESP_LOGD(TAG, "Fetching %s%s", loggable(next->url).c_str(), next_lined ? " over the open connection" : "");
  // This waits for the server to answer: a moment on the local network or an open connection, the length of a
  // handshake over a new TLS one.
  job.response = this->get_(next->url);
  if (job.response == nullptr) {
    this->fail_("its server did not answer", true);
    return;
  }
  if (!http_request::is_success(job.response->status_code)) {
    ESP_LOGW(TAG, "Status %d for %s", job.response->status_code, loggable(next->url).c_str());
    this->fail_("its server refused it", false);
    return;
  }
  const size_t length = job.response->content_length;
  if (length > job.limit) {
    this->fail_("too large a file", false);
    return;
  }
  job.sized = length > 0;
  job.capacity = job.sized ? length : std::min<size_t>(job.limit, 16384);
  job.file = take<uint8_t>(job.capacity);
  if (job.file == nullptr)
    this->fail_("no memory for its file", false);
}

std::shared_ptr<http_request::HttpContainer> Pictures::get_(const std::string &url) {
#ifdef USE_ESP32
  Line &line = *this->line_;
  if (line.open() && !on_origin(url, line.origin))
    line.drop();
  watchdog::WatchdogManager wdm(this->http_->get_watchdog_timeout());
  const bool reused = line.open();
  if (reused) {
    if (esp_http_client_set_url(line.client, url.c_str()) != ESP_OK) {
      line.drop();
      return nullptr;
    }
  } else {
    esp_http_client_config_t config = {};
    config.url = url.c_str();
    config.method = HTTP_METHOD_GET;
    config.timeout_ms = (int) this->http_->get_timeout();
    config.disable_auto_redirect = true;
#if CONFIG_MBEDTLS_CERTIFICATE_BUNDLE
    if (secure(url))
      config.crt_bundle_attach = esp_crt_bundle_attach;
#endif
    line.client = esp_http_client_init(&config);
    if (line.client == nullptr)
      return nullptr;
    line.origin = origin_of(url);
  }
  auto response = std::make_shared<LineResponse>(&line);
  response->set_parent(this->http_);
  response->set_secure(secure(url));
  bool answered = response->ask();
  if (!answered && reused) {
    ESP_LOGD(TAG, "The connection to %s was closed; opening a new one", line.origin.c_str());
    esp_http_client_close(line.client);
    answered = response->ask();
  }
  for (uint8_t hop = 0; answered && http_request::is_redirect(response->status_code) && hop < REDIRECTS; hop++) {
    // Followed over a new connection, as the address sent on to may be on another server.
    response->keep = false;
    esp_http_client_close(line.client);
    answered = esp_http_client_set_redirection(line.client) == ESP_OK && response->ask();
  }
  if (!answered) {
    line.drop();
    return nullptr;
  }
  return response;
#else
  return this->http_->get(url.c_str());
#endif
}

void Pictures::read_() {
  PictureJob &job = *this->job_;
  const uint32_t began = millis();
  while (true) {
    if (job.size == job.capacity) {
      if (job.sized)
        break;
      if (job.capacity >= job.limit) {
        this->fail_("too large a file", false);
        return;
      }
      const size_t larger = std::min(job.limit, job.capacity * 2);
      RAMAllocator<uint8_t> allocator;
      uint8_t *grown = allocator.reallocate(job.file, larger);
      if (grown == nullptr) {
        this->fail_("no memory for its file", false);
        return;
      }
      job.file = grown;
      job.capacity = larger;
    }
    const int got = job.response->read(job.file + job.size, std::min(job.capacity - job.size, READ));
    const uint32_t now = millis();
    if (got < 0) {
      this->fail_("the fetch broke off", true);
      return;
    }
    if (got == 0) {
      if (job.response->is_read_complete())
        break;
      if (now - job.heard > STALL)
        this->fail_("the fetch stalled", true);
      return;
    }
    job.size += (size_t) got;
    job.heard = now;
    if (now - began >= SLICE && !(job.sized && job.size == job.capacity))
      return;
  }
  job.response->end();
  job.response.reset();
  job.fetched = millis() - job.started;
  this->open_();
}

/// Tell what kind of picture the file is by how it starts, and begin to decode it.
void Pictures::open_() {
  PictureJob &job = *this->job_;
  static const uint8_t PNG_START[] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A};
  if (job.size >= sizeof(PNG_START) && memcmp(job.file, PNG_START, sizeof(PNG_START)) == 0) {
    if (job.picture->wall) {
      this->fail_("a wallpaper that is not a JPEG", false);
      return;
    }
    uint8_t *engine = take<uint8_t>(PNGLE_T_SIZE);
    if (engine == nullptr) {
      this->fail_("no memory to decode it", false);
      return;
    }
    memset(engine, 0, PNGLE_T_SIZE);
    job.png = reinterpret_cast<pngle_t *>(engine);
    pngle_reset(job.png);
    pngle_set_user_data(job.png, &job);
    pngle_set_init_callback(job.png, png_size);
    pngle_set_draw_callback(job.png, png_pixel);
    pngle_set_done_callback(job.png, png_done);
    job.decoding = true;
    this->decode_();
  } else if (job.size >= 3 && job.file[0] == 0xFF && job.file[1] == 0xD8 && job.file[2] == 0xFF) {
    this->decode_jpeg_();
  } else {
    this->fail_("neither a PNG nor a JPEG", false);
  }
}

/// A PNG is decoded a part at a time, so that a large one does not hold the screen.
void Pictures::decode_() {
  PictureJob &job = *this->job_;
  const uint32_t began = millis();
  while (job.fed < job.size && !job.complete) {
    const size_t rest = job.size - job.fed;
    int eaten = pngle_feed(job.png, job.file + job.fed, std::min(rest, FEED));
    // A part of the file that has to be read whole may be longer than what is fed at a time.
    if (eaten == 0 && rest > FEED)
      eaten = pngle_feed(job.png, job.file + job.fed, rest);
    if (eaten < 0) {
      this->fail_(pngle_error(job.png), false);
      return;
    }
    if (job.refused) {
      this->fail_("too large a picture, or no memory to fit it", false);
      return;
    }
    if (eaten == 0)
      break;
    job.fed += (size_t) eaten;
    if (millis() - began >= SLICE)
      return;
  }
  if (!job.complete || !job.fit.ready()) {
    this->fail_("the file is cut short", false);
    return;
  }
  this->finish_();
}

/// A JPEG is decoded in one go, at a half, a quarter or an eighth of its size where that still fills the square.
void Pictures::decode_jpeg_() {
  PictureJob &job = *this->job_;
  RAMAllocator<JPEGDEC> allocator;
  auto jpeg = allocator.make_unique();
  if (!jpeg) {
    this->fail_("no memory to decode it", false);
    return;
  }
  if (!jpeg->openRAM(job.file, (int) job.size, jpeg_block)) {
    this->fail_("a JPEG that cannot be read", false);
    return;
  }
  const uint32_t width = (uint32_t) jpeg->getWidth(), height = (uint32_t) jpeg->getHeight();
  const bool progressive = jpeg->getJPEGType() == JPEG_MODE_PROGRESSIVE;
  if (width == 0 || height == 0 || width > JPEG_SIDE || height > JPEG_SIDE) {
    jpeg->close();
    this->fail_("too large a picture", false);
    return;
  }
  if (job.picture->wall) {
    const bool decoded = this->decode_wall_(jpeg.get(), width, height, progressive);
    jpeg->close();
    if (decoded)
      this->finish_();
    return;
  }
  const uint32_t box = job.picture->box;
  // A photo fills its square with its shorter side, any other picture with its longer.
  const uint32_t side = job.picture->photo ? std::min(width, height) : std::max(width, height);
  uint32_t shift = 0;
  while (shift < 3 && (side >> (shift + 1)) >= box)
    shift++;
  // Of a progressive JPEG only the first pass is decoded, which is an eighth of its size.
  if (progressive)
    shift = 3;
  const uint32_t rounding = (1u << shift) - 1;
  if (!job.fit.begin((width + rounding) >> shift, (height + rounding) >> shift, box, job.picture->photo)) {
    jpeg->close();
    this->fail_("no memory to fit it", false);
    return;
  }
  jpeg->setUserPointer(&job);
  jpeg->setPixelType(RGB8888);
  App.feed_wdt();
  const bool decoded = jpeg->decode(0, 0, JPEG_SCALES[shift]) != 0;
  jpeg->close();
  App.feed_wdt();
  if (!decoded) {
    this->fail_("a JPEG that cannot be decoded", false);
    return;
  }
  job.opaque = true;
  this->finish_();
}

/// A wallpaper is decoded at the smallest fraction of its size that still covers the screen, then fitted to the
/// screen. False when it could not be, and it has been given up.
bool Pictures::decode_wall_(::JPEGDEC *jpeg, uint32_t width, uint32_t height, bool progressive) {
  PictureJob &job = *this->job_;
  Picture *picture = job.picture;
  const uint32_t screen_width = picture->width, screen_height = picture->height;
  uint32_t shift = 0;
  while (shift < 3 && (width >> (shift + 1)) >= screen_width && (height >> (shift + 1)) >= screen_height)
    shift++;
  if (progressive)
    shift = 3;
  const uint32_t rounding = (1u << shift) - 1;
  job.scaled_width = (width + rounding) >> shift;
  job.scaled_height = (height + rounding) >> shift;
  job.scaled = take<uint8_t>((size_t) job.scaled_width * job.scaled_height * 3);
  const size_t bytes = (size_t) screen_width * screen_height * 2;
  picture->pixels = take<uint8_t>(bytes);
  if (job.scaled == nullptr || picture->pixels == nullptr) {
    give(picture->pixels, bytes);
    this->fail_("no memory to fit it", false);
    return false;
  }
  memset(job.scaled, 0, (size_t) job.scaled_width * job.scaled_height * 3);
  jpeg->setUserPointer(&job);
  jpeg->setPixelType(RGB8888);
  App.feed_wdt();
  const bool decoded = jpeg->decode(0, 0, JPEG_SCALES[shift]) != 0;
  App.feed_wdt();
  if (!decoded) {
    give(picture->pixels, bytes);
    this->fail_("a JPEG that cannot be decoded", false);
    return false;
  }
  fill_wall(job.scaled, job.scaled_width, job.scaled_height, reinterpret_cast<uint16_t *>(picture->pixels),
            screen_width, screen_height);
  App.feed_wdt();
  picture->image = {};
  picture->image.header.magic = LV_IMAGE_HEADER_MAGIC;
  picture->image.header.cf = LV_COLOR_FORMAT_RGB565;
  picture->image.header.w = screen_width;
  picture->image.header.h = screen_height;
  picture->image.header.stride = screen_width * 2;
  picture->image.data = picture->pixels;
  picture->image.data_size = bytes;
  picture->state = Picture::State::READY;
  picture->tries = 0;
  return true;
}

void Pictures::finish_() {
  PictureJob &job = *this->job_;
  Picture *picture = job.picture;
  const uint32_t width = picture->wall ? picture->width : job.fit.width();
  const uint32_t height = picture->wall ? picture->height : job.fit.height();
  if (!picture->wall && !keep(picture, job.fit, job.opaque, radius_of(picture))) {
    this->fail_("no memory to keep it", false);
    return;
  }
  for (auto &held : this->held_) {
    Picture *other = held.get();
    if (alike(other, picture) && other->state == Picture::State::WAITING && other->box < picture->box)
      derive(other, picture);
  }
  const uint32_t total = millis() - job.started;
  picture->took = job.fetched;
  ESP_LOGD(TAG, "%s: %ux%u from %u bytes, fetched in %u ms, decoded in %u ms with %u bytes at work",
           loggable(picture->url).c_str(), (unsigned) width, (unsigned) height, (unsigned) job.size,
           (unsigned) job.fetched, (unsigned) (total - job.fetched),
           (unsigned) (job.fit.bytes() + job.capacity + (size_t) job.scaled_width * job.scaled_height * 3));
  this->unbar_(picture->url);
  this->changed_ = true;
  this->close_();
  if (picture->cover || picture->wall)
    this->trim_(picture->wall);
}

/// Give a picture up. When its server is at fault the server is left alone for a while and the picture tried again.
void Pictures::fail_(const char *why, bool server) {
  PictureJob &job = *this->job_;
  Picture *picture = job.picture;
  const uint32_t now = millis();
  ESP_LOGW(TAG, "No picture from %s: %s", loggable(picture->url).c_str(), why);
  if (server) {
    this->bar_(picture->url, now);
    picture->tries++;
  }
  if (server && picture->tries < TRIES) {
    picture->state = Picture::State::WAITING;
  } else {
    picture->state = Picture::State::FAILED;
    picture->failed_at = now;
    this->changed_ = true;
  }
  this->close_();
  if (picture->cover || picture->wall)
    this->trim_(picture->wall);
}

/// Let go of everything a fetch took.
void Pictures::close_() {
  PictureJob &job = *this->job_;
  if (job.response != nullptr) {
    job.response->end();
    job.response.reset();
  }
  give(job.file, job.capacity);
  if (job.png != nullptr) {
    pngle_reset(job.png);
    auto *engine = reinterpret_cast<uint8_t *>(job.png);
    give(engine, PNGLE_T_SIZE);
    job.png = nullptr;
  }
  job.fit.clear();
  give(job.scaled, (size_t) job.scaled_width * job.scaled_height * 3);
  job.scaled_width = job.scaled_height = 0;
  job.picture = nullptr;
  job.size = job.capacity = job.limit = job.fed = 0;
  job.sized = job.decoding = job.refused = job.complete = job.opaque = false;
}

void Pictures::dump() const {
  size_t bytes = 0;
  for (const auto &held : this->held_)
    bytes += held->pixels != nullptr ? held->image.data_size : 0;
  ESP_LOGI(DUMP, "pictures held=%u bytes=%u", (unsigned) this->held_.size(), (unsigned) bytes);
  static const char *const STATES[] = {"waiting", "loading", "ready", "failed"};
  for (const auto &held : this->held_) {
    ESP_LOGI(DUMP, "picture %s %s box=%u size=%ux%u fetched=%ums %s",
             held->wall    ? "wall"
             : held->cover ? "cover"
             : held->photo ? "photo"
                           : "small",
             STATES[(size_t) held->state], (unsigned) held->box, (unsigned) held->image.header.w,
             (unsigned) held->image.header.h, (unsigned) held->took, loggable(held->url).c_str());
  }
}

}  // namespace esphome::control4_navigator
