--- The weather a panel's screensaver shows: the temperature now, a few words and an icon for the sky, and the day's
--- high and low, in the project's temperature scale. It comes from the provider chosen in Composer: a weather service
--- asked every half hour, or a Control4 Weather Station in the project.
---
--- A service is asked for the house's place: the project's location, else a ZIP code or a latitude and longitude the
--- installer gives. The place is sent rounded to about a kilometer. A reading more than three hours old is not shown.

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
local JSON = require("JSON")
local deferred = require("deferred")
local log = require("lib.logging")
local persist = require("lib.persist")
local http = require("lib.http")

--- @class WeatherReading
--- @field temperature integer The temperature now.
--- @field high? integer The day's high.
--- @field low? integer The day's low.
--- @field text string A few words for the sky.
--- @field icon string One of the panel's weather icons.

--- @class WeatherPlace
--- @field latitude number In degrees north.
--- @field longitude number In degrees east.

--- @class WeatherSettings
--- @field provider string One of the providers' names.
--- @field key string The provider's API key, where it needs one.
--- @field location string Blank, a ZIP code, or a latitude and longitude.
--- @field station integer|nil The Control4 Weather Station chosen.

--- A reading as a provider gives it, in its own scale, before it is put in the project's.
--- @class WeatherRaw
--- @field temperature number The temperature now.
--- @field high? number The day's high.
--- @field low? number The day's low.
--- @field text string A few words for the sky.
--- @field icon? string One of the panel's weather icons, where the provider names one.
--- @field celsius boolean Whether its temperatures are in Celsius.

--- A provider that refused the installer's key, which is not sent again until it changes.
--- @class WeatherRefusal
--- @field key string The key refused.
--- @field message string What the installer is told.

--- A service's answer, decoded from JSON.
--- @alias WeatherJson table<string, any>

--- @class Weather
--- @field changed fun() Called when the reading changes.
--- @field status fun(text: string) Tells the installer how the weather is coming.
--- @field settings WeatherSettings The settings in use.
--- @field raw WeatherRaw|nil The last reading, as the provider gave it.
--- @field at integer When the raw reading was taken, in seconds.
--- @field place WeatherPlace|nil The house's place, once found.
--- @field cache table<string, any> What a provider keeps between asks.
--- @field asking integer Counts the asks, so that an answer to an older one is dropped.
--- @field refused WeatherRefusal|nil The key the provider last refused.
local Weather = {}
Weather.__index = Weather

Weather.NONE = "None"
Weather.NWS = "National Weather Service (US only)"
Weather.MET = "MET Norway"
Weather.PIRATE = "Pirate Weather"
Weather.STATION = "Control4 Weather Station"

--- The Weather Station driver a project may have, by its file.
Weather.STATION_FILE = "weather_station_stat.c4z"

--- Providers that need the installer's own API key.
Weather.NEEDS_KEY = { [Weather.PIRATE] = true }

local TIMER = "NavigatorWeather"
--- A service is asked this often, with up to a minute more, so that houses don't all ask at once.
local EVERY_MS = 30 * ONE_MINUTE
local SPREAD_MS = ONE_MINUTE
--- A Weather Station's variables are read this often.
local STATION_EVERY_MS = 5 * ONE_MINUTE
--- A failed ask is tried again this soon.
local RETRY_MS = 5 * ONE_MINUTE
--- A reading older than this is not shown.
local STALE_MS = 3 * ONE_HOUR
--- A weather station's reading older than this gives way to the next station's.
local OBSERVATION_AGE_MS = 2 * ONE_HOUR
--- The places a service is told: about a kilometer.
local PLACE_DECIMALS = 2
local USER_AGENT_SITE = "+https://finitelabs.com"
local NWS = "https://api.weather.gov"
local MET = "https://api.met.no/weatherapi/locationforecast/2.0/compact"
local PIRATE = "https://api.pirateweather.net/forecast/"
local ZIP = "https://api.zippopotam.us/us/"
--- Where the last ZIP code looked up is kept, with its place, so it is looked up once.
local ZIP_PERSIST_KEY = "NavigatorWeatherZip"

local MONTHS =
  { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }

--- Seconds since 1970 for a time of day in UTC.
--- @param year integer The year.
--- @param month integer The month, from 1.
--- @param day integer The day of the month.
--- @param hour integer The hour, from 0.
--- @param minute integer The minute.
--- @param second integer The second.
--- @return integer seconds Since 1970.
local function utcSeconds(year, month, day, hour, minute, second)
  year = month <= 2 and year - 1 or year
  local era = math.floor(year / 400)
  local yoe = year - era * 400
  local doy = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + day - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  return days * 86400 + hour * 3600 + minute * 60 + second
end

--- An ISO 8601 time, as services write them: `2026-11-30T15:00:00Z` or with an offset.
--- @param text any The time, as the service wrote it.
--- @return integer|nil seconds Nil for one that is not a time.
local function isoSeconds(text)
  local y, mo, d, h, mi, s, zone = tostring(text or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)[%.%d]*(.*)$")
  if y == nil then
    return nil
  end
  local seconds = utcSeconds(tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(s))
  local sign, oh, om = zone:match("^([+-])(%d%d):?(%d%d)$")
  if sign ~= nil then
    local offset = tonumber(oh) * 3600 + tonumber(om) * 60
    seconds = seconds - (sign == "+" and offset or -offset)
  end
  return seconds
end

--- An HTTP date: `Mon, 30 Nov 2026 15:30:00 GMT`.
--- @param text any The date, as the header gives it.
--- @return integer|nil seconds Nil for one that is not a date.
local function httpSeconds(text)
  local d, mon, y, h, mi, s = tostring(text or ""):match("(%d+) (%a+) (%d+) (%d+):(%d+):(%d+)")
  if d == nil or MONTHS[mon] == nil then
    return nil
  end
  return utcSeconds(tonumber(y), MONTHS[mon], tonumber(d), tonumber(h), tonumber(mi), tonumber(s))
end

--- One of an answer's headers, whatever its case.
--- @param headers any The answer's headers.
--- @param name string The header's name.
--- @return string|nil value The last value given; nil where there is none.
local function header(headers, name)
  for key, value in pairs(type(headers) == "table" and headers or {}) do
    if type(key) == "string" and key:lower() == name:lower() then
      return tostring(type(value) == "table" and value[#value] or value)
    end
  end
  return nil
end

--- Whether the sun is up at a place, at a time: its center above the horizon, allowing for the air's bending.
--- @param place WeatherPlace The place.
--- @param time integer Seconds since 1970.
--- @return boolean up True while the sun is up.
function Weather.sunUp(place, time)
  local rad = math.pi / 180
  local d = (time - 946728000) / 86400
  local g = (357.529 + 0.98560028 * d) * rad
  local q = 280.459 + 0.98564736 * d
  local l = (q + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g)) * rad
  local e = (23.439 - 0.00000036 * d) * rad
  local declination = math.asin(math.sin(e) * math.sin(l))
  local ascension = math.atan2(math.cos(e) * math.sin(l), math.cos(l)) / rad
  local sidereal = (18.697374558 + 24.06570982441908 * d) * 15
  local angle = (sidereal + place.longitude - ascension) * rad
  local latitude = place.latitude * rad
  local elevation =
    math.asin(math.sin(latitude) * math.sin(declination) + math.cos(latitude) * math.cos(declination) * math.cos(angle))
  return elevation / rad > -0.833
end

--- The icon for a service's words for the sky. The words decide where they name weather; otherwise the sky.
--- @param text string The service's words.
--- @param day boolean Whether the sun is up.
--- @return string icon One of the panel's weather icons.
function Weather.icon(text, day)
  -- Only the first of what a forecast says is coming: "Rain then Partly Sunny" is rain.
  local first = tostring(text or ""):lower():gsub("%s+then%s.*$", "")
  local words = " " .. first:gsub("[^%a]+", " ") .. " "
  --- Whether the words name any of these.
  local function has(...)
    for _, word in ipairs({ ... }) do
      if words:find(" " .. word, 1, true) then
        return true
      end
    end
    return false
  end
  if has("thunder", "storm", "tstorm", "tornado", "hurricane", "tropical") then
    return "lightning"
  elseif
    has("sleet", "freezing", "ice ", "icy", "wintry", "mix") or (has("snow", "flurr") and has("rain", "drizzle"))
  then
    return "snowy-rainy"
  elseif has("snow", "flurr", "blizzard") then
    return "snowy"
  elseif has("heavy rain", "heavy shower", "downpour", "torrential") then
    return "pouring"
  elseif has("rain", "shower", "drizzle", "sprinkle") then
    return "rainy"
  elseif has("fog", "haze", "hazy", "mist", "smoke", "dust", "sand") then
    return "fog"
  elseif has("partly", "mostly sunny", "mostly clear", "few clouds", "scattered clouds", "fair") then
    return day and "partly-cloudy" or "night-partly-cloudy"
  elseif has("cloud", "overcast") then
    return "cloudy"
  elseif has("sun", "clear", "hot") then
    return day and "sunny" or "night"
  end
  return "cloudy"
end

--- MET Norway's weather symbols, as words: `lightrainshowersandthunder_day` is "Light Rain Showers and Thunder".
--- @param symbol string MET Norway's symbol code.
--- @return string text The symbol in words.
function Weather.metText(symbol)
  local base = tostring(symbol or ""):gsub("_.*$", "")
  local fixed = {
    clearsky = "Clear",
    fair = "Fair",
    partlycloudy = "Partly Cloudy",
    cloudy = "Cloudy",
    fog = "Fog",
  }
  if fixed[base] ~= nil then
    return fixed[base]
  end
  local strength, rest = base:match("^(light)(.*)$")
  if strength == nil then
    strength, rest = base:match("^(heavy)(.*)$")
  end
  rest = rest or base
  -- MET writes one of them "lightssnowshowersandthunder".
  rest = rest:gsub("^s(snow)", "%1")
  local kind, after = rest:match("^(%a-)(showers.*)$")
  if kind == nil then
    kind, after = rest:match("^(%a-)(and.*)$")
  end
  kind, after = kind or rest, after or ""
  local parts = {}
  if strength ~= nil then
    table.insert(parts, strength:sub(1, 1):upper() .. strength:sub(2))
  end
  table.insert(parts, kind:sub(1, 1):upper() .. kind:sub(2))
  if after:match("^showers") then
    table.insert(parts, "Showers")
  end
  if after:match("thunder$") then
    table.insert(parts, "and Thunder")
  end
  return table.concat(parts, " ")
end

--- A place as a service is told it: rounded, with no trailing zeros.
--- @param value number A latitude or longitude.
--- @return string text As the service is told it.
local function coordinate(value)
  local text = string.format("%." .. PLACE_DECIMALS .. "f", value):gsub("0+$", ""):gsub("%.$", "")
  return text == "-0" and "0" or text
end

--- A place from a latitude and longitude, as numbers or text.
--- @param latitude any The latitude.
--- @param longitude any The longitude.
--- @return WeatherPlace|nil place Nil for one that is not a place, or is 0, 0.
local function place(latitude, longitude)
  latitude, longitude = tonumber(latitude), tonumber(longitude)
  if latitude == nil or longitude == nil or math.abs(latitude) > 90 or math.abs(longitude) > 180 then
    return nil
  end
  if latitude == 0 and longitude == 0 then
    return nil
  end
  return { latitude = latitude, longitude = longitude }
end

--- An answer's body, decoded.
--- @param body any The body, as JSON or already decoded.
--- @return WeatherJson|nil json Nil for one that is not JSON.
local function decoded(body)
  if type(body) == "table" then
    return body
  end
  local ok, value = pcall(JSON.decode, JSON, tostring(body or ""))
  return ok and type(value) == "table" and value or nil
end

--- Creates a new instance of the Weather class, asking nothing until it is configured.
--- @param changed fun() Called when the reading changes.
--- @param status fun(text: string) Tells the installer how the weather is coming.
--- @return Weather weather A new instance of the Weather class.
function Weather:new(changed, status)
  local instance = setmetatable({}, self)
  instance.changed = changed
  instance.status = status
  instance.settings = { provider = Weather.NWS, key = "", location = "" }
  instance.raw = nil
  instance.at = 0
  instance.place = nil
  instance.cache = {}
  instance.asking = 0
  instance.refused = nil
  return instance
end

--- The headers a service is asked with: the services ask for a name and a way to reach whoever asks.
--- @return table<string, string> headers By name.
local function headers()
  return {
    ["User-Agent"] = "ESPHomeNavigator/" .. tostring(C4:GetDriverConfigInfo("version")) .. " " .. USER_AGENT_SITE,
  }
end

--- Use these settings, and start asking again.
--- @param settings WeatherSettings The settings.
function Weather:configure(settings)
  local before = self.settings
  self.settings = settings
  if
    before.provider ~= settings.provider
    or before.location ~= settings.location
    or before.key ~= settings.key
    or before.station ~= settings.station
  then
    self.cache, self.place = {}, nil
    self:take(nil)
  end
  self:start()
end

--- Stop asking, and forget the reading.
--- @param reason? string Why, for the status. Default: Off.
function Weather:stop(reason)
  CancelTimer(TIMER)
  self.asking = self.asking + 1
  self:take(nil)
  self.status(reason or "Off")
end

--- Ask now, and again every so often.
function Weather:start()
  CancelTimer(TIMER)
  self:ask()
end

--- Ask again after a while.
--- @param ms integer How long to wait.
function Weather:again(ms)
  SetTimer(TIMER, ms, function()
    self:ask()
  end)
end

--- The reading to show, in the project's scale, while it is fresh.
--- @return WeatherReading|nil reading Nil while there is none, or it is old.
function Weather:reading()
  local raw = self.raw
  if raw == nil or (os.time() - self.at) * ONE_SECOND > STALE_MS then
    return nil
  end
  local celsius = tostring(C4:GetProjectProperty("TemperatureScale") or ""):upper() == "CELSIUS"
  --- A temperature in the project's scale, whole.
  local function scaled(value)
    if value == nil then
      return nil
    end
    if raw.celsius ~= celsius then
      value = celsius and (value - 32) * 5 / 9 or value * 9 / 5 + 32
    end
    return math.floor(value + 0.5)
  end
  local day = self.place == nil or Weather.sunUp(self.place, os.time())
  return {
    temperature = scaled(raw.temperature),
    high = scaled(raw.high),
    low = scaled(raw.low),
    text = raw.text,
    icon = raw.icon or Weather.icon(raw.text, day),
  }
end

--- Keep a reading, and say so if what shows changes.
--- @param raw WeatherRaw|nil The reading; nil to forget it.
function Weather:take(raw)
  local before = JSON:encode(self:reading() or {})
  self.raw = raw
  self.at = raw ~= nil and os.time() or 0
  if JSON:encode(self:reading() or {}) ~= before then
    self.changed()
  end
end

--- A reading came: keep it and say when.
--- @param raw WeatherRaw The reading.
function Weather:read(raw)
  self:take(raw)
  self.status("Updated " .. os.date("%I:%M %p"):gsub("^0", ""))
end

--- An ask failed: say why, and try again soon.
--- @param reason string Why, for the installer.
--- @param again? integer How long to wait before trying again. Default: RETRY_MS.
function Weather:failed(reason, again)
  log:warn("Weather: %s", reason)
  self.status(reason)
  self:again(again or RETRY_MS)
end

--- The house's place: the Weather Location given, else the project's location, else its ZIP code.
--- @return Deferred<WeatherPlace, string> place Rejected with why there is none.
function Weather:where()
  if self.place ~= nil then
    return resolve(self.place)
  end
  local given = self.settings.location:match("^%s*(.-)%s*$")
  local latitude, longitude = given:match("^(%-?[%d%.]+)%s*[,%s]%s*(%-?[%d%.]+)$")
  local zip = given:match("^(%d%d%d%d%d)$") or given:match("^(%d%d%d%d%d)%-%d%d%d%d$")
  if given == "" then
    local found = place(C4:GetProjectProperty("Latitude"), C4:GetProjectProperty("Longitude"))
    if found ~= nil then
      self.place = found
      return resolve(found)
    end
    zip = tostring(C4:GetProjectProperty("ZipCode") or ""):match("^%s*(%d%d%d%d%d)")
    if zip == nil then
      return reject("No location: set the project's location or Weather Location")
    end
  elseif latitude ~= nil then
    local found = place(latitude, longitude)
    if found == nil then
      return reject("Weather Location is not a latitude and longitude")
    end
    self.place = found
    return resolve(found)
  elseif zip == nil then
    return reject("Weather Location is not a ZIP code or a latitude and longitude")
  end
  local known = persist:get(ZIP_PERSIST_KEY)
  if type(known) == "table" and known.zip == zip and place(known.latitude, known.longitude) ~= nil then
    self.place = place(known.latitude, known.longitude)
    return resolve(self.place)
  end
  local d, asked = deferred.new(), self.asking
  http:get(ZIP .. zip, headers()):next(function(response)
    local first = Select(decoded(response.body), "places", 1) or {}
    local found = place(first.latitude, first.longitude)
    if found == nil then
      d:reject("ZIP code " .. zip .. " was not found")
      return
    end
    persist:set(ZIP_PERSIST_KEY, { zip = zip, latitude = found.latitude, longitude = found.longitude })
    -- A newer ask may be for another place by now.
    if asked == self.asking then
      self.place = found
    else
      log:trace("Weather: ZIP code %s answered an older ask", zip)
    end
    d:resolve(found)
  end, function(response)
    d:reject(response.code == 404 and ("ZIP code " .. zip .. " was not found") or "ZIP code lookup failed")
  end)
  return d
end

--- Ask the provider for the weather now.
function Weather:ask()
  self.asking = self.asking + 1
  local asked = self.asking
  local provider = self.settings.provider
  --- Whether this is still the latest ask.
  local function current()
    return asked == self.asking
  end
  if provider == Weather.STATION then
    self:readStation()
    self:again(STATION_EVERY_MS)
    return
  end
  local key = self.settings.key
  if Weather.NEEDS_KEY[provider] and IsEmpty(key) then
    self:take(nil)
    self.status("Enter a Weather API Key")
    return
  end
  if Weather.NEEDS_KEY[provider] and self.refused ~= nil and self.refused.key == key then
    self.status(self.refused.message)
    return
  end
  self:where():next(function(found)
    if not current() then
      return
    end
    local asks = { [Weather.NWS] = self.askNws, [Weather.MET] = self.askMet, [Weather.PIRATE] = self.askPirate }
    local askProvider = asks[provider] or self.askNws
    askProvider(self, found):next(function(result)
      if not current() then
        return
      end
      local raw, wait = result[1], result[2]
      if raw ~= nil then
        self:read(raw)
      end
      self:again((wait or EVERY_MS) + math.random(0, SPREAD_MS))
    end, function(reason)
      if not current() then
        return
      end
      if type(reason) == "table" and reason.refused then
        -- A refused key is not sent again until the installer changes it.
        self.refused = { key = key, message = tostring(reason.message) }
        log:warn("Weather: %s", self.refused.message)
        self.status(self.refused.message)
        return
      end
      self:failed(tostring(reason))
    end)
  end, function(reason)
    if current() then
      self:take(nil)
      self:failed(tostring(reason), EVERY_MS)
    end
  end)
end

--- Why a service's answer was refused, for the installer.
--- @param name string The service's name.
--- @param response HTTPErrorResponse Its answer.
--- @return string reason What the installer is told.
local function refusal(name, response)
  local code = tonumber(response.code) or 0
  if code == 401 or code == 403 then
    return name .. " refused the key"
  elseif code == 404 then
    return name .. " has no forecast for this location"
  elseif code == 429 then
    return name .. " says too many requests"
  elseif code > 0 then
    return name .. " answered " .. code
  end
  return name .. " did not answer"
end

--- The National Weather Service: the latest reading of the nearest station that has one, and the forecast's next
--- day and night for the high and low. The forecast office and stations for a place are asked for once.
--- @param found WeatherPlace The house's place.
--- @return Deferred<{ [1]: WeatherRaw|nil, [2]: integer|nil }, string> result The reading, and how long to wait (ms).
function Weather:askNws(found)
  local d = deferred.new()
  -- The cache of this ask's settings: one for newer settings is not written.
  local cache = self.cache
  --- The service refused: say why.
  local function fail(response)
    d:reject(refusal("The National Weather Service", response))
  end
  --- The forecast office and stations for the place, asked for once.
  local function points()
    if cache.forecast ~= nil then
      return resolve(cache)
    end
    local url = NWS .. "/points/" .. coordinate(found.latitude) .. "," .. coordinate(found.longitude)
    local forecast
    return http
      :get(url, headers())
      :next(function(response)
        local properties = Select(decoded(response.body), "properties") or {}
        forecast = properties.forecast
        return http:get(tostring(properties.observationStations), headers())
      end)
      :next(function(response)
        local stations = {}
        for _, feature in ipairs(Select(decoded(response.body), "features") or {}) do
          local id = Select(feature, "properties", "stationIdentifier")
          if id ~= nil and #stations < 3 then
            table.insert(stations, id)
          end
        end
        -- Kept only once both have answered: a forecast with no stations would never be asked for again.
        cache.forecast, cache.stations = forecast, stations
        return cache
      end)
  end
  --- The nearest station's latest temperature that is less than two hours old.
  local function observe(index)
    local station = cache.stations[index]
    if station == nil then
      return resolve(nil)
    end
    return http:get(NWS .. "/stations/" .. station .. "/observations/latest", headers()):next(function(response)
      local properties = Select(decoded(response.body), "properties") or {}
      local temperature = tonumber(Select(properties, "temperature", "value"))
      local at = isoSeconds(properties.timestamp)
      if temperature == nil or at == nil or (os.time() - at) * ONE_SECOND > OBSERVATION_AGE_MS then
        return observe(index + 1)
      end
      return { temperature = temperature, text = tostring(properties.textDescription or "") }
    end, function()
      return observe(index + 1)
    end)
  end
  points()
    :next(function()
      return observe(1)
    end)
    :next(function(observed)
      return http:get(tostring(cache.forecast), headers()):next(function(response)
        local periods = Select(decoded(response.body), "properties", "periods") or {}
        local raw = { celsius = false }
        for _, period in ipairs(periods) do
          local temperature = tonumber(period.temperature)
          if period.temperatureUnit == "C" and temperature ~= nil then
            temperature = temperature * 9 / 5 + 32
          end
          if period.isDaytime and raw.high == nil then
            raw.high = temperature
          elseif not period.isDaytime and raw.low == nil then
            raw.low = temperature
          end
        end
        local first = periods[1] or {}
        if observed ~= nil then
          raw.temperature = observed.temperature * 9 / 5 + 32
          raw.text = observed.text ~= "" and observed.text or tostring(first.shortForecast or "")
        elseif tonumber(first.temperature) ~= nil then
          -- No station has read lately: the forecast's own figure for now stands in.
          raw.temperature = tonumber(first.temperature)
          raw.text = tostring(first.shortForecast or "")
        else
          d:reject("The National Weather Service gave no temperature")
          return
        end
        d:resolve({ raw })
      end, fail)
    end, function(response)
      if type(response) == "table" then
        fail(response)
      else
        d:reject(tostring(response))
      end
    end)
  return d
end

--- MET Norway: the hour now, and the next day's hours for the high and low. It is asked again only after the time it
--- says its forecast holds, and with the time of the forecast it gave, so an unchanged one is not sent again.
--- @param found WeatherPlace The house's place.
--- @return Deferred<{ [1]: WeatherRaw|nil, [2]: integer|nil }, string> result The reading, and how long to wait (ms).
function Weather:askMet(found)
  local d = deferred.new()
  -- The cache of this ask's settings: one for newer settings is not written.
  local cache = self.cache
  local url = MET .. "?lat=" .. coordinate(found.latitude) .. "&lon=" .. coordinate(found.longitude)
  local asking = headers()
  if cache.modified ~= nil then
    asking["If-Modified-Since"] = cache.modified
  end
  --- How long to wait before asking again: until the forecast's time, and no less than EVERY_MS.
  local function wait(response)
    local expires = httpSeconds(header(response.headers, "Expires"))
    return expires ~= nil and math.max(EVERY_MS, (expires - os.time()) * ONE_SECOND) or EVERY_MS
  end
  --- The reading for now, from the hours kept.
  local function read()
    local now = os.time()
    local series = cache.series or {}
    local raw = nil
    for index, entry in ipairs(series) do
      if entry.at + 3600 > now or index == #series then
        raw = { celsius = true, temperature = entry.temperature, text = Weather.metText(entry.symbol) }
        break
      end
    end
    if raw == nil then
      return nil
    end
    for _, entry in ipairs(series) do
      if entry.at + 3600 > now and entry.at < now + 24 * 3600 then
        raw.high = math.max(raw.high or entry.temperature, entry.temperature)
        raw.low = math.min(raw.low or entry.temperature, entry.temperature)
      end
    end
    return raw
  end
  http:get(url, asking):next(function(response)
    local series = {}
    for _, entry in ipairs(Select(decoded(response.body), "properties", "timeseries") or {}) do
      local at = isoSeconds(entry.time)
      local temperature = tonumber(Select(entry, "data", "instant", "details", "air_temperature"))
      local symbol = Select(entry, "data", "next_1_hours", "summary", "symbol_code")
        or Select(entry, "data", "next_6_hours", "summary", "symbol_code")
      if at ~= nil and temperature ~= nil and #series < 30 then
        table.insert(series, { at = at, temperature = temperature, symbol = tostring(symbol or "") })
      end
    end
    cache.series = series
    cache.modified = header(response.headers, "Last-Modified")
    local raw = read()
    if raw == nil then
      d:reject("MET Norway gave no forecast")
      return
    end
    d:resolve({ raw, wait(response) })
  end, function(response)
    if tonumber(response.code) == 304 then
      d:resolve({ read(), wait(response) })
    else
      d:reject(refusal("MET Norway", response))
    end
  end)
  return d
end

--- Pirate Weather, with the installer's key: now, and today's high and low. A refused key is rejected with a
--- `refused` mark, so that it is not sent again.
--- @param found WeatherPlace The house's place.
--- @return Deferred<{ [1]: WeatherRaw|nil, [2]: integer|nil }, string|{ refused: boolean, message: string }> result The reading.
function Weather:askPirate(found)
  local d = deferred.new()
  local key = self.settings.key:gsub("[^%w%-_]", "")
  local url = PIRATE
    .. key
    .. "/"
    .. coordinate(found.latitude)
    .. ","
    .. coordinate(found.longitude)
    .. "?exclude=minutely,hourly,alerts&units=us"
  -- The key is in the address: it is kept out of the logs.
  http:get(url, headers(), { privateUrl = true }):next(function(response)
    local body = decoded(response.body) or {}
    local now, today = Select(body, "currently") or {}, Select(body, "daily", "data", 1) or {}
    local temperature = tonumber(now.temperature)
    if temperature == nil then
      d:reject("Pirate Weather gave no temperature")
      return
    end
    local icons = {
      ["clear-day"] = "sunny",
      ["clear-night"] = "night",
      ["partly-cloudy-day"] = "partly-cloudy",
      ["partly-cloudy-night"] = "night-partly-cloudy",
      cloudy = "cloudy",
      rain = "rainy",
      snow = "snowy",
      sleet = "snowy-rainy",
      fog = "fog",
      thunderstorm = "lightning",
    }
    d:resolve({
      {
        celsius = false,
        temperature = temperature,
        high = tonumber(today.temperatureMax),
        low = tonumber(today.temperatureMin),
        text = tostring(now.summary or ""),
        icon = icons[tostring(now.icon or "")],
      },
    })
  end, function(response)
    local code = tonumber(response.code)
    if code == 401 or code == 403 then
      d:reject({ refused = true, message = refusal("Pirate Weather", response) })
    else
      d:reject(refusal("Pirate Weather", response))
    end
  end)
  return d
end

--- A Control4 Weather Station in the project: its own variables, read where it keeps them. Its temperatures are in
--- the scale its thermostat proxy shows, and the day's low and high are in its forecast for today.
function Weather:readStation()
  local station = self.settings.station
  if station == nil then
    self:take(nil)
    self.status("Choose a Weather Station")
    return
  end
  --- A device's variables, by name.
  local function variables(device)
    local found = {}
    for _, variable in pairs(C4:GetDeviceVariables(device) or {}) do
      found[tostring(Select(variable, "name") or "")] = Select(variable, "value")
    end
    return found
  end
  local own = variables(station)
  local proxy = next(C4:GetBoundConsumerDevices(station, 5001) or {})
  local scale = proxy ~= nil and tostring(variables(proxy).SCALE or "") or ""
  local temperature = tonumber(own.CURRENT_TEMPERATURE)
  if temperature == nil then
    self:take(nil)
    self.status("The Weather Station has no reading")
    return
  end
  local low, high = tostring(own.FORECAST_NOW or ""):match("low (%-?%d+)[^%d%-]+high (%-?%d+)")
  -- The station places its own location; the sky's icon follows the project's.
  self.place = self.place or place(C4:GetProjectProperty("Latitude"), C4:GetProjectProperty("Longitude"))
  self:read({
    celsius = scale:upper() == "CELSIUS",
    temperature = temperature,
    high = tonumber(high),
    low = tonumber(low),
    text = tostring(own.CONDITIONS or ""),
  })
end

return Weather
