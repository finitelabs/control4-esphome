-- Tests the screen saver's weather: the place a provider is asked for, what each provider's saved answer becomes
-- in the project's scale, its icon, and a Control4 Weather Station read from its variables.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_navigator_weather.lua

require("drivers-common-public.global.lib")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")
require("c4_shim")

local T = require("testlib")
local deferred = require("deferred")

--- The time the tests run at: 2026-11-30 15:00 UTC, mid-morning in Tennessee.
local NOW = 1796050800
local realTime = os.time
os.time = function(t)
  if t ~= nil then
    return realTime(t)
  end
  return NOW
end

--- What each address answers, and the asks made.
local answers, asked = {}, {}
package.loaded["lib.http"] = {
  get = function(_, url, headers, options)
    table.insert(asked, { url = url, headers = headers or {}, options = options or {} })
    local d = deferred.new()
    for prefix, answer in pairs(answers) do
      if url:sub(1, #prefix) == prefix then
        if answer.code >= 200 and answer.code < 300 then
          return d:resolve(answer)
        end
        return d:reject(answer)
      end
    end
    return d:reject({ code = 0, error = "no answer", headers = {} })
  end,
}

local Weather = require("esphome.navigator.weather")

local project = { Latitude = "35.927506", Longitude = "-86.9040407", TemperatureScale = "FAHRENHEIT", ZipCode = "" }
function C4:GetProjectProperty(name)
  return project[name] or ""
end
function C4:GetDriverConfigInfo(section)
  return section == "version" and "20261130" or ""
end

local deviceVariables, proxies = {}, {}
function C4:GetDeviceVariables(device)
  return deviceVariables[device]
end
function C4:GetBoundConsumerDevices(device)
  return proxies[device]
end

local changes, statuses = 0, {}
local function weather(settings)
  changes, statuses, asked = 0, {}, {}
  local w = Weather:new(function()
    changes = changes + 1
  end, function(text)
    table.insert(statuses, text)
  end)
  w:configure(settings)
  return w
end

local function lastStatus()
  return statuses[#statuses]
end

local function json(value)
  return require("JSON"):encode(value)
end

---------------------------------------------------------------------------
T.section("The sky's words as an icon")
---------------------------------------------------------------------------

local icons = {
  { "Cloudy", true, "cloudy" },
  { "Mostly Sunny", true, "partly-cloudy" },
  { "Partly Cloudy", false, "night-partly-cloudy" },
  { "Mostly Cloudy", true, "cloudy" },
  { "Clear", false, "night" },
  { "Sunny", true, "sunny" },
  { "Fair", true, "partly-cloudy" },
  { "Light Rain", true, "rainy" },
  { "Chance Rain Showers then Mostly Sunny", true, "rainy" },
  { "Heavy Rain", true, "pouring" },
  { "Thunderstorms and Rain", true, "lightning" },
  { "Scattered T-Storms", true, "lightning" },
  { "Snow Showers", true, "snowy" },
  { "Rain and Snow", true, "snowy-rainy" },
  { "Freezing Drizzle", true, "snowy-rainy" },
  { "Wintry Mix", true, "snowy-rainy" },
  { "Fog/Mist", true, "fog" },
  { "Haze", true, "fog" },
  { "Breezy", true, "cloudy" },
  { "", true, "cloudy" },
}
for _, case in ipairs(icons) do
  T.eq(string.format("%q by %s", case[1], case[2] and "day" or "night"), Weather.icon(case[1], case[2]), case[3])
end

T.section("MET Norway's symbols as words")
T.eq("clear sky", Weather.metText("clearsky_day"), "Clear")
T.eq("partly cloudy", Weather.metText("partlycloudy_night"), "Partly Cloudy")
T.eq("light rain", Weather.metText("lightrain"), "Light Rain")
T.eq("heavy rain showers", Weather.metText("heavyrainshowers_day"), "Heavy Rain Showers")
T.eq("sleet and thunder", Weather.metText("sleetandthunder"), "Sleet and Thunder")
T.eq("MET's misspelt light snow", Weather.metText("lightssnowshowersandthunder_day"), "Light Snow Showers and Thunder")
T.eq("heavy rain is pouring", Weather.icon(Weather.metText("heavyrain"), true), "pouring")

T.section("Day and night")
local home = { latitude = 35.93, longitude = -86.9 }
T.truthy("the sun is up mid-morning", Weather.sunUp(home, NOW))
T.falsy("and down at 3 in the morning", Weather.sunUp(home, NOW - 12 * 3600))
-- 2026-06-21 05:00 UTC: midnight in Tennessee, 7 in the morning in Svalbard.
T.falsy("and in June at midnight", Weather.sunUp(home, 1782018000))
T.truthy(
  "but never down in Svalbard in June",
  Weather.sunUp({ latitude = 78.2, longitude = 15.6 }, 1782018000 - 7 * 3600)
)

---------------------------------------------------------------------------
T.section("The National Weather Service")
---------------------------------------------------------------------------

local NWS = "https://api.weather.gov"
local function nws(observations)
  answers = {
    [NWS .. "/points/35.93,-86.9"] = {
      code = 200,
      headers = { ["Content-Type"] = "application/geo+json" },
      body = json({
        properties = {
          forecast = NWS .. "/gridpoints/OHX/45,49/forecast",
          observationStations = NWS .. "/gridpoints/OHX/45,49/stations",
        },
      }),
    },
    [NWS .. "/gridpoints/OHX/45,49/stations"] = {
      code = 200,
      headers = {},
      body = json({
        features = {
          { properties = { stationIdentifier = "KAAA" } },
          { properties = { stationIdentifier = "KBBB" } },
          { properties = { stationIdentifier = "KCCC" } },
          { properties = { stationIdentifier = "KDDD" } },
        },
      }),
    },
    [NWS .. "/gridpoints/OHX/45,49/forecast"] = {
      code = 200,
      headers = {},
      body = json({
        properties = {
          periods = {
            { isDaytime = true, temperature = 59, temperatureUnit = "F", shortForecast = "Mostly Sunny" },
            { isDaytime = false, temperature = 42, temperatureUnit = "F", shortForecast = "Partly Cloudy" },
            { isDaytime = true, temperature = 61, temperatureUnit = "F", shortForecast = "Sunny" },
          },
        },
      }),
    },
  }
  for station, observation in pairs(observations) do
    answers[NWS .. "/stations/" .. station .. "/observations/latest"] = observation
  end
end
local function observation(celsius, minutesAgo, text)
  return {
    code = 200,
    headers = {},
    body = json({
      properties = {
        temperature = { value = celsius, unitCode = "wmoUnit:degC" },
        textDescription = text,
        timestamp = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - minutesAgo * 60),
      },
    }),
  }
end

nws({ KAAA = observation(6.1, 20, "Cloudy") })
local w = weather({ provider = Weather.NWS, key = "", location = "" })
T.eq("the place is the project's, rounded to about a kilometer", asked[1].url, NWS .. "/points/35.93,-86.9")
T.contains("its requests name the driver and a way to reach us", asked[1].headers["User-Agent"], "finitelabs.com")
T.eq(
  "the nearest station's reading, today's high and tonight's low",
  json(w:reading()),
  json({ temperature = 43, high = 59, low = 42, text = "Cloudy", icon = "cloudy" })
)
T.eq("the panel is told", changes, 1)
T.contains("the installer sees it came", lastStatus(), "Updated")

project.TemperatureScale = "CELSIUS"
T.eq(
  "in a Celsius project, in Celsius",
  json(w:reading()),
  json({ temperature = 6, high = 15, low = 6, text = "Cloudy", icon = "cloudy" })
)
project.TemperatureScale = "FAHRENHEIT"

asked = {}
w:ask()
local again = {}
for _, ask in ipairs(asked) do
  table.insert(again, ask.url)
end
T.excludes("the forecast office is asked for once", table.concat(again, " "), "/points/")

nws({
  KAAA = observation(nil, 20, "Cloudy"),
  KBBB = observation(5, 300, "Cloudy"),
  KCCC = observation(4.4, 40, "Light Rain"),
})
w = weather({ provider = Weather.NWS, key = "", location = "" })
T.eq(
  "a station with no reading, or an old one, gives way to the next",
  json(w:reading()),
  json({ temperature = 40, high = 59, low = 42, text = "Light Rain", icon = "rainy" })
)
local stations = {}
for _, ask in ipairs(asked) do
  table.insert(stations, ask.url)
end
T.excludes("no more than the three nearest are asked", table.concat(stations, " "), "KDDD")

nws({})
w = weather({ provider = Weather.NWS, key = "", location = "" })
T.eq(
  "with no station reading, the forecast's own figure stands in",
  json(w:reading()),
  json({ temperature = 59, high = 59, low = 42, text = "Mostly Sunny", icon = "partly-cloudy" })
)

nws({ KAAA = observation(6.1, 20, "Cloudy") })
answers[NWS .. "/gridpoints/OHX/45,49/stations"] = { code = 503, headers = {}, body = "" }
w = weather({ provider = Weather.NWS, key = "", location = "" })
T.eq("with no stations, there is no weather yet", w:reading(), nil)
nws({ KAAA = observation(6.1, 20, "Cloudy") })
asked = {}
w:ask()
T.eq("the next ask starts again from the forecast office", asked[1] and asked[1].url, NWS .. "/points/35.93,-86.9")
T.eq("and gives the weather", w:reading() and w:reading().temperature, 43)
T.contains("the installer sees it came", lastStatus(), "Updated")

answers = { [NWS .. "/points/"] = { code = 404, headers = {}, body = "" } }
w = weather({ provider = Weather.NWS, key = "", location = "51.5, -0.12" })
T.eq("a latitude and longitude given are asked for", asked[1].url, NWS .. "/points/51.5,-0.12")
T.eq("outside the US there is no weather", w:reading(), nil)
T.eq("and the installer is told why", lastStatus(), "The National Weather Service has no forecast for this location")

---------------------------------------------------------------------------
T.section("MET Norway")
---------------------------------------------------------------------------

local MET = "https://api.met.no/weatherapi/locationforecast/2.0/compact"
local function hour(offset, temperature, symbol)
  return {
    time = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - NOW % 3600 + offset * 3600),
    data = {
      instant = { details = { air_temperature = temperature } },
      next_1_hours = { summary = { symbol_code = symbol } },
    },
  }
end
local series = { hour(0, 6.4, "cloudy") }
for offset = 1, 30 do
  table.insert(series, hour(offset, offset == 6 and 15 or offset == 20 and 3 or 8, "lightrain"))
end
answers = {
  [MET] = {
    code = 200,
    headers = {
      ["Content-Type"] = "application/json",
      Expires = os.date("!%a, %d %b %Y %H:%M:%S GMT", NOW + 2 * 3600),
      ["Last-Modified"] = "Mon, 30 Nov 2026 14:41:03 GMT",
    },
    body = { properties = { timeseries = series } },
  },
}
w = weather({ provider = Weather.MET, key = "", location = "" })
T.eq("MET is asked for the project's place", asked[1].url, MET .. "?lat=35.93&lon=-86.9")
T.eq(
  "the hour now, with the high and low of the next day's hours",
  json(w:reading()),
  json({ temperature = 44, high = 59, low = 37, text = "Cloudy", icon = "cloudy" })
)
T.truthy("and asked again only after its forecast's time", Timer.NavigatorWeather ~= nil)

answers[MET] = { code = 304, headers = {}, body = "" }
asked = {}
w:ask()
T.eq(
  "again, with the time of the forecast it gave",
  asked[1].headers["If-Modified-Since"],
  "Mon, 30 Nov 2026 14:41:03 GMT"
)
T.eq(
  "an unchanged forecast keeps the reading",
  json(w:reading()),
  json({ temperature = 44, high = 59, low = 37, text = "Cloudy", icon = "cloudy" })
)

---------------------------------------------------------------------------
T.section("Pirate Weather")
---------------------------------------------------------------------------

w = weather({ provider = Weather.PIRATE, key = "", location = "" })
T.eq("with no key, nothing is asked", #asked, 0)
T.eq("and the installer is told to enter one", lastStatus(), "Enter a Weather API Key")

answers = {
  ["https://api.pirateweather.net/forecast/"] = {
    code = 200,
    headers = {},
    body = {
      currently = { temperature = 43.4, icon = "partly-cloudy-day", summary = "Partly Cloudy" },
      daily = { data = { { temperatureMax = 58.6, temperatureMin = 41.2 } } },
    },
  },
}
w = weather({ provider = Weather.PIRATE, key = "abc123", location = "" })
T.contains("the key is in the address", asked[1].url, "/forecast/abc123/35.93,-86.9")
T.truthy("which is kept out of the logs", asked[1].options.privateUrl)
T.eq(
  "its reading",
  json(w:reading()),
  json({ temperature = 43, high = 59, low = 41, text = "Partly Cloudy", icon = "partly-cloudy" })
)

answers = { ["https://api.pirateweather.net/forecast/"] = { code = 401, headers = {}, body = "" } }
w = weather({ provider = Weather.PIRATE, key = "wrong", location = "" })
T.eq("a refused key is said", lastStatus(), "Pirate Weather refused the key")

---------------------------------------------------------------------------
T.section("A Control4 Weather Station")
---------------------------------------------------------------------------

local STATION, STATION_PROXY = 2297, 2298
deviceVariables = {
  [STATION] = {
    ["1001"] = { name = "CONDITIONS", value = "Mostly Sunny" },
    ["1002"] = { name = "CURRENT_TEMPERATURE", value = "43" },
    ["1019"] = { name = "FORECAST_NOW", value = "Mon: Mostly Sunny; low 42, high 59" },
  },
  [STATION_PROXY] = { ["1"] = { name = "SCALE", value = "FAHRENHEIT" } },
}
proxies = { [STATION] = { [STATION_PROXY] = "Weather Driver" } }

w = weather({ provider = Weather.STATION, key = "", location = "", station = nil })
T.eq("with no station chosen, there is no weather", w:reading(), nil)
T.eq("and the installer is told to choose one", lastStatus(), "Choose a Weather Station")

w = weather({ provider = Weather.STATION, key = "", location = "", station = STATION })
T.eq("nothing is asked of a service", #asked, 0)
T.eq(
  "its temperature and conditions, and today's low and high from its forecast",
  json(w:reading()),
  json({ temperature = 43, high = 59, low = 42, text = "Mostly Sunny", icon = "partly-cloudy" })
)
project.TemperatureScale = "CELSIUS"
T.eq(
  "in a Celsius project, in Celsius",
  json(w:reading()),
  json({ temperature = 6, high = 15, low = 6, text = "Mostly Sunny", icon = "partly-cloudy" })
)
project.TemperatureScale = "FAHRENHEIT"

---------------------------------------------------------------------------
T.section("The place")
---------------------------------------------------------------------------

project.Latitude, project.Longitude, project.ZipCode = "", "", ""
w = weather({ provider = Weather.NWS, key = "", location = "" })
T.eq("with no location anywhere, nothing is asked", #asked, 0)
T.eq("and the installer is told", lastStatus(), "No location: set the project's location or Weather Location")

local ZIP = "https://api.zippopotam.us/us/"
answers = {
  [ZIP .. "37064"] = {
    code = 200,
    headers = {},
    body = { places = { { latitude = "35.9089", longitude = "-86.8808" } } },
  },
}
w = weather({ provider = Weather.MET, key = "", location = "37064" })
T.eq("a ZIP code is looked up", asked[1].url, ZIP .. "37064")
T.eq("and its place asked for", asked[2] and asked[2].url, MET .. "?lat=35.91&lon=-86.88")
ShimPersistLand()
w = weather({ provider = Weather.MET, key = "", location = "37064" })
T.eq("once: it is kept", asked[1] and asked[1].url, MET .. "?lat=35.91&lon=-86.88")

project.ZipCode = "37064"
w = weather({ provider = Weather.MET, key = "", location = "" })
T.eq(
  "the project's own ZIP code stands in for a missing location",
  asked[1] and asked[1].url,
  MET .. "?lat=35.91&lon=-86.88"
)

w = weather({ provider = Weather.MET, key = "", location = "Franklin" })
T.eq(
  "a Weather Location that is neither is said",
  lastStatus(),
  "Weather Location is not a ZIP code or a latitude and longitude"
)
project.Latitude, project.Longitude = "35.927506", "-86.9040407"

---------------------------------------------------------------------------
T.section("An old reading")
---------------------------------------------------------------------------

nws({ KAAA = observation(6.1, 20, "Cloudy") })
w = weather({ provider = Weather.NWS, key = "", location = "" })
NOW = NOW + 3 * 3600 + 60
T.eq("is not shown after three hours", w:reading(), nil)
NOW = NOW - 3 * 3600 - 60

w:stop()
T.eq("Off forgets the reading", w:reading(), nil)
T.eq("and says so", lastStatus(), "Off")

os.time = realTime
T.finish()
