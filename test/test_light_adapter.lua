-- The ESPHome light adapter: each light family's commands and reports against the light library's
-- contract, and a non-finite brightness.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_light_adapter.lua

local T = require("testlib")

require("c4_shim")

--- The ESPHome light adapter against the light library's contract: each light family's commands as ENTITY_COMMAND
--- bodies, each report as the library takes it, and a stop mid mode change held where the light's fade has got to.
do
  require("lib.utils")

  local ColorMode = require("esphome.proto_schema").Enum.ColorMode
  local LightAdapter = require("esphome.light_adapter")
  local persist = require("lib.persist")

  local ESPHOME = 5002

  local now = 1000000
  function C4:GetTime()
    return now
  end

  -- xy as hue and saturation over their ranges, and Kelvin as x over a y that curves as the locus does: the shim
  -- converts no colors, and these invert exactly.
  function C4:ColorXYtoHSV(x, y)
    return x * 360, y * 100
  end
  function C4:ColorHSVtoXY(h, s)
    return h / 360, s / 100
  end
  function C4:ColorCCTtoXY(kelvin)
    local x = kelvin / 10000
    return x, 0.4 - (x - 0.45) ^ 2
  end
  function C4:ColorXYtoCCT(x)
    return x * 10000
  end

  local sent = {}
  function SendToProxy(idBinding, strCommand, tParams)
    sent[#sent + 1] = { binding = idBinding, command = strCommand, params = tParams }
  end

  --- The body of the last ENTITY_COMMAND, and how many went out since the last call.
  local function lastBody()
    local count, body = 0, nil
    for _, s in ipairs(sent) do
      if s.command == "ENTITY_COMMAND" then
        count = count + 1
        body = DeserializeSafe(s.params.body)
      end
    end
    sent = {}
    return body, count
  end

  local function near(a, b)
    return a ~= nil and b ~= nil and math.abs(a - b) < 1e-6
  end

  --- A connected light with these modes, and its first report.
  local function light(modes, mireds, state)
    persist:delete("white_point")
    local adapter = LightAdapter.new(ESPHOME)
    local entity = { key = 1, name = "Light", supported_color_modes = modes }
    for k, v in pairs(mireds or {}) do
      entity[k] = v
    end
    adapter:learn(entity)
    adapter:report(entity, state or { state = false })
    sent = {}
    return adapter, entity
  end

  local WHITE_2700 = { C4:ColorCCTtoXY(2700) }
  local RED = { x = 0.0, y = 1.0, mode = "xy" }

  --- A command, filled with the defaults of a change to `level` in `color`.
  local function command(fields)
    local cmd = {
      kind = "change",
      on = true,
      fromOff = false,
      level = 1,
      setsLevel = false,
      setsColor = false,
      transitionMs = 0,
      from = { level = 1 },
      colorUnchosen = false,
    }
    for k, v in pairs(fields) do
      cmd[k] = v
    end
    return cmd
  end

  ---------------------------------------------------------------------------
  T.section("the device facts")
  ---------------------------------------------------------------------------
  do
    local adapter = light({ ColorMode.COLOR_MODE_RGB_COLOR_TEMPERATURE }, { min_mireds = 153, max_mireds = 500 })
    local device = adapter:device()
    T.truthy("it dims", device.dims)
    T.truthy("it has color", device.color)
    T.eq("its color temperature range comes from its mireds", device.cct, { minK = 2000, maxK = 6536 })
    T.eq(
      "it fades as ESPHome eases, with a pre-on",
      device.fade,
      { kind = "device", curve = "smootherstep", preOn = true, retimes = true }
    )
    T.eq(
      "its reports show the target, are seen within a second, and a refresh re-enumerates it",
      device.feedback,
      { shows = "target", waitMs = 1000, refresh = false }
    )
    local plain = light({ ColorMode.COLOR_MODE_BRIGHTNESS }):device()
    T.falsy("a dimmer has no color", plain.color)
    T.eq("and no color temperature", plain.cct, nil)
  end

  ---------------------------------------------------------------------------
  T.section("an RGB light")
  ---------------------------------------------------------------------------
  do
    local adapter = light({ ColorMode.COLOR_MODE_RGB })
    T.eq(
      "a color and level change goes out as one command",
      adapter:send(command({ level = 0.5, setsLevel = true, setsColor = true, color = RED, transitionMs = 1000 })),
      nil
    )
    local body = lastBody()
    T.eq("it is on", body.state, true)
    T.truthy("at the level", near(body.brightness, 0.5))
    T.eq("over the command's time", body.transition_length, 1000)
    T.eq("in the RGB mode, named", body.color_mode, ColorMode.COLOR_MODE_RGB)
    T.truthy("in red", near(body.red, 1) and near(body.green, 0) and near(body.blue, 0))

    adapter:send(command({ setsColor = true, color = RED }))
    T.eq("a color alone carries no brightness", lastBody().has_brightness, nil)

    local report = adapter:report({ supported_color_modes = { ColorMode.COLOR_MODE_RGB } }, {
      state = true,
      brightness = 0.5,
      color_mode = ColorMode.COLOR_MODE_RGB,
      color_brightness = 1,
      red = 1,
      green = 0,
      blue = 0,
    })
    T.eq("its report is a push", report.kind, "push")
    T.truthy("on at the level", report.on and near(report.level, 0.5))
    T.truthy("in red, as xy", near(report.color.x, 0) and near(report.color.y, 1) and report.color.mode == "xy")
  end

  ---------------------------------------------------------------------------
  T.section("an RGBW light built with color_interlock")
  ---------------------------------------------------------------------------
  do
    local adapter = light({ ColorMode.COLOR_MODE_RGB, ColorMode.COLOR_MODE_WHITE })
    local picked = { x = WHITE_2700[1], y = WHITE_2700[2], mode = "xy" }
    adapter:send(command({ setsColor = true, color = picked }))
    local body = lastBody()
    T.eq("a white picked on the color wheel goes out in the white mode", body.color_mode, ColorMode.COLOR_MODE_WHITE)
    T.eq("at full white", body.white, 1)
    T.eq("its point is not sent", body.point, nil)
    local report = adapter:report(
      { supported_color_modes = { ColorMode.COLOR_MODE_RGB, ColorMode.COLOR_MODE_WHITE } },
      { state = true, brightness = 1, color_mode = ColorMode.COLOR_MODE_WHITE, white = 1 }
    )
    T.truthy(
      "the light's report of that white reads back as the color picked",
      near(report.color.x, picked.x) and near(report.color.y, picked.y) and report.color.mode == "xy"
    )
  end

  ---------------------------------------------------------------------------
  T.section("an RGBWW light built without color_interlock, with no mireds range")
  ---------------------------------------------------------------------------
  do
    local adapter = light({ ColorMode.COLOR_MODE_RGB_COLD_WARM_WHITE })
    local white = { x = WHITE_2700[1], y = WHITE_2700[2], mode = "cct", kelvin = 2700 }
    adapter:send(command({ setsColor = true, color = white }))
    local body = lastBody()
    T.eq("a white stays in the combined mode", body.color_mode, ColorMode.COLOR_MODE_RGB_COLD_WARM_WHITE)
    T.eq("with the color side off", body.color_brightness, 0)
    local ratio = (1e6 / 2700 - 153) / (500 - 153)
    T.truthy(
      "and cold and warm white split over the default range",
      near(body.cold_white, 1 - ratio) and near(body.warm_white, ratio)
    )
    adapter:send(command({ setsColor = true, color = RED }))
    body = lastBody()
    T.eq("a color stays in the combined mode too", body.color_mode, ColorMode.COLOR_MODE_RGB_COLD_WARM_WHITE)
    T.truthy("with the white side off", body.cold_white == 0 and body.warm_white == 0 and body.color_brightness == 1)
  end

  ---------------------------------------------------------------------------
  T.section("an RGBCT light built with color_interlock")
  ---------------------------------------------------------------------------
  do
    local modes = { ColorMode.COLOR_MODE_RGB, ColorMode.COLOR_MODE_COLOR_TEMPERATURE }
    local adapter = light(modes, { min_mireds = 153, max_mireds = 500 })
    local white = { x = WHITE_2700[1], y = WHITE_2700[2], mode = "cct", kelvin = 2700 }
    adapter:send(command({ on = false, level = 0, setsColor = true, color = white }))
    local body = lastBody()
    T.eq("a white set while off names the white mode", body.color_mode, ColorMode.COLOR_MODE_COLOR_TEMPERATURE)
    T.truthy("at the color temperature", near(body.color_temperature, 1e6 / 2700))
    T.eq("and stays off", body.state, false)

    adapter:send(command({ setsColor = true, color = white }))
    T.eq("a white sent while on leaves the light in its mode", lastBody().color_mode, nil)
  end

  ---------------------------------------------------------------------------
  T.section("a white picked as a color while the light shows that white")
  ---------------------------------------------------------------------------
  do
    local modes = { ColorMode.COLOR_MODE_RGB, ColorMode.COLOR_MODE_COLD_WARM_WHITE }
    local entity = { supported_color_modes = modes }
    local shows = {
      state = true,
      brightness = 1,
      color_mode = ColorMode.COLOR_MODE_COLD_WARM_WHITE,
      color_temperature = 1e6 / 3200,
      cold_white = 0.5,
      warm_white = 1,
    }
    local adapter = light(modes, { min_mireds = 153, max_mireds = 370 }, shows)
    local x, y = C4:ColorCCTtoXY(3200)
    local picked = { x = x, y = y, mode = "xy" }
    adapter:send(command({ setsColor = true, color = picked }))
    T.truthy("it goes out as the white the light shows", math.abs(lastBody().color_temperature - 312.5) < 0.01)
    local report = adapter:report(entity, shows)
    T.truthy(
      "the light's report of it reads back as the color picked",
      near(report.color.x, picked.x) and near(report.color.y, picked.y) and report.color.mode == "xy"
    )
    T.eq("and so does a repeat of that report", adapter:report(entity, shows).color.mode, "xy")
    adapter:send(command({ setsColor = true, color = { x = x, y = y, mode = "cct", kelvin = 3200 } }))
    lastBody()
    T.eq("a color temperature sent for that white reads back as one", adapter:report(entity, shows).color.mode, "cct")
  end

  ---------------------------------------------------------------------------
  T.section("a CCT light, and a cold and warm white one with no mireds range")
  ---------------------------------------------------------------------------
  do
    local adapter = light({ ColorMode.COLOR_MODE_COLOR_TEMPERATURE }, { min_mireds = 153, max_mireds = 500 })
    local white = { x = WHITE_2700[1], y = WHITE_2700[2], mode = "cct", kelvin = 2700 }
    adapter:send(command({ setsColor = true, color = white }))
    local body = lastBody()
    T.truthy("a CCT light takes the color temperature", near(body.color_temperature, 1e6 / 2700))
    local report = adapter:report(
      { supported_color_modes = { ColorMode.COLOR_MODE_COLOR_TEMPERATURE }, min_mireds = 153, max_mireds = 500 },
      {
        state = true,
        brightness = 1,
        color_mode = ColorMode.COLOR_MODE_COLOR_TEMPERATURE,
        color_temperature = 1e6 / 2700,
      }
    )
    T.eq("its report reads back as that white", report.color.mode, "cct")
    T.eq("at its Kelvin", report.color.kelvin, 2700)

    local cw = light({ ColorMode.COLOR_MODE_COLD_WARM_WHITE })
    cw:send(command({ setsLevel = true, setsColor = true, color = white }))
    body = lastBody()
    T.eq(
      "a cold and warm white light with no mireds range names its mode",
      body.color_mode,
      ColorMode.COLOR_MODE_COLD_WARM_WHITE
    )
    T.truthy("and gets its channels sent", body.has_cold_white and body.has_warm_white)
    local other = light({ ColorMode.COLOR_MODE_COLD_WARM_WHITE })
    report = other:report({ supported_color_modes = { ColorMode.COLOR_MODE_COLD_WARM_WHITE } }, {
      state = true,
      brightness = 1,
      color_mode = ColorMode.COLOR_MODE_COLD_WARM_WHITE,
      cold_white = body.cold_white,
      warm_white = body.warm_white,
    })
    T.truthy(
      "its report of a split with no color temperature reads back as the white the split shows",
      report.color and math.abs(report.color.kelvin - 2700) <= 1
    )
  end

  ---------------------------------------------------------------------------
  T.section("a pre-on, a light that does not dim, and a refresh")
  ---------------------------------------------------------------------------
  do
    local adapter = light({ ColorMode.COLOR_MODE_RGB })
    adapter:send(command({
      kind = "preOn",
      fromOff = true,
      level = 1 / 255,
      setsLevel = true,
      setsColor = true,
      color = RED,
      from = { level = 0 },
    }))
    local body = lastBody()
    T.truthy(
      "a pre-on lights the bottom step at once",
      body.state and near(body.brightness, 0.0039) and body.transition_length == 0
    )
    T.eq("in the color of the ramp that follows", body.color_mode, ColorMode.COLOR_MODE_RGB)

    local switch = light({ ColorMode.COLOR_MODE_ON_OFF })
    switch:send(command({ setsLevel = true, level = 1 }))
    body = lastBody()
    T.eq("a light that does not dim is switched with its state alone", body, { has_state = true, state = true })

    switch:refresh()
    T.eq("a refresh asks for the state", sent[1] and sent[1].command, "REFRESH_STATE")
    T.eq("on the ESPHome connection", sent[1] and sent[1].binding, ESPHOME)
  end

  ---------------------------------------------------------------------------
  T.section("a stop mid mode change is held where the light's fade has got to")
  ---------------------------------------------------------------------------
  do
    local modes = { ColorMode.COLOR_MODE_RGB, ColorMode.COLOR_MODE_COLOR_TEMPERATURE }
    local entity = { supported_color_modes = modes, min_mireds = 153, max_mireds = 500 }
    local adapter = light(modes, { min_mireds = 153, max_mireds = 500 }, {
      state = true,
      brightness = 1,
      color_mode = ColorMode.COLOR_MODE_RGB,
      color_brightness = 1,
      red = 1,
      green = 0,
      blue = 0,
    })
    local white = { x = WHITE_2700[1], y = WHITE_2700[2], mode = "cct", kelvin = 2700 }
    adapter:send(command({ setsLevel = true, setsColor = true, color = white, transitionMs = 2000 }))
    T.eq("a white from red changes the light's mode", lastBody().color_mode, ColorMode.COLOR_MODE_COLOR_TEMPERATURE)
    now = now + 500
    local rest = adapter:send(command({ kind = "stop", setsColor = true, color = white, transitionMs = 0 }))
    local body = lastBody()
    T.eq("a stop before the midpoint holds the light in red's mode", body.color_mode, ColorMode.COLOR_MODE_RGB)
    T.eq("easing it back up", body.transition_length, LightAdapter.MODE_STOP_RATE)
    T.truthy("and says it rests in red", rest and rest.color and near(rest.color.x, 0) and rest.color.mode == "xy")

    local echo = adapter:report(entity, {
      state = true,
      brightness = 1,
      color_mode = ColorMode.COLOR_MODE_RGB,
      color_brightness = 1,
      red = 1,
      green = 0,
      blue = 0,
    })
    T.truthy("the light's report of the hold reads back as red", near(echo.color.x, 0) and echo.color.mode == "xy")

    now = now + 1000
    adapter:send(command({ setsLevel = true, setsColor = true, color = white, transitionMs = 2000 }))
    lastBody()
    now = now + 1500
    rest = adapter:send(command({ kind = "stop", setsColor = true, color = { x = 0.1, y = 0.5, mode = "xy" } }))
    body = lastBody()
    T.eq("a stop past the midpoint holds the white the light has changed to", body.color_mode, nil)
    T.truthy("at its color temperature", near(body.color_temperature, 1e6 / 2700))
    T.truthy(
      "and says it rests in that white",
      rest and rest.color and rest.color.mode == "cct" and rest.color.kelvin == 2700
    )
    T.truthy(
      "a report of that hold reads back as where it rests",
      near(
        adapter:report(entity, {
          state = true,
          brightness = 1,
          color_mode = ColorMode.COLOR_MODE_COLOR_TEMPERATURE,
          color_temperature = 1e6 / 2700,
        }).color.x,
        rest.color.x
      )
    )
  end

  ---------------------------------------------------------------------------
  T.section("a report from before the last command keeps the light heading to it")
  ---------------------------------------------------------------------------
  do
    local modes = { ColorMode.COLOR_MODE_RGB }
    local entity = { supported_color_modes = modes }
    local adapter = light(
      modes,
      nil,
      { state = true, brightness = 1, color_mode = ColorMode.COLOR_MODE_RGB, color_brightness = 1, red = 1 }
    )
    local green = { x = 120 / 360, y = 1, mode = "xy" }
    local blue = { x = 240 / 360, y = 1, mode = "xy" }
    adapter:send(command({ setsColor = true, color = green, transitionMs = 1000 }))
    adapter:send(command({ setsColor = true, color = blue, transitionMs = 1000 }))
    lastBody()
    now = now + 100
    adapter:report(
      entity,
      { state = true, brightness = 1, color_mode = ColorMode.COLOR_MODE_RGB, color_brightness = 1, green = 1 }
    )
    T.truthy("its target is still the last color sent", near(adapter.target.blue, 1) and near(adapter.target.green, 0))
    T.truthy("and its fade still runs", adapter.fade ~= nil)
    adapter:report(
      entity,
      { state = true, brightness = 1, color_mode = ColorMode.COLOR_MODE_RGB, color_brightness = 1, red = 1, blue = 1 }
    )
    T.truthy(
      "a color never sent is the light's new target",
      near(adapter.target.red, 1) and near(adapter.target.blue, 1)
    )
    T.eq("and its fade is unknown", adapter.fade, nil)
  end

  ---------------------------------------------------------------------------
  T.section("a combined mode lit on both sides reports the mix it shows")
  ---------------------------------------------------------------------------
  do
    local function between(v, a, b)
      return v > math.min(a, b) + 1e-6 and v < math.max(a, b) - 1e-6
    end
    for _, case in ipairs({
      {
        "RGBWW with no mireds range",
        { ColorMode.COLOR_MODE_RGB_COLD_WARM_WHITE },
        nil,
        { cold_white = 0.5, warm_white = 0.5 },
      },
      {
        "RGBCT in one combined mode",
        { ColorMode.COLOR_MODE_RGB_COLOR_TEMPERATURE },
        { min_mireds = 153, max_mireds = 500 },
        { white = 0.5, color_temperature = 1e6 / 4000 },
      },
      -- An RGBW light's white is the default point its own white mode shows, with no white sent yet.
      { "RGBW in one combined mode", { ColorMode.COLOR_MODE_RGB_WHITE }, nil, { white = 0.5 }, true },
    }) do
      local name, modes, mireds, whitePart, defaultWhite = case[1], case[2], case[3], case[4], case[5]
      local adapter, entity = light(modes, mireds)
      local state =
        { state = true, brightness = 1, color_mode = modes[1], color_brightness = 1, red = 1, green = 0, blue = 0 }
      for k, v in pairs(whitePart) do
        state[k] = v
      end
      local color = adapter:report(entity, state).color
      local white = adapter:report(entity, {
        state = true,
        brightness = 1,
        color_mode = modes[1],
        color_brightness = 0,
        red = 1,
        white = whitePart.white,
        cold_white = whitePart.cold_white,
        warm_white = whitePart.warm_white,
        color_temperature = whitePart.color_temperature,
      }).color
      if defaultWhite then
        local x, y = adapter:takenColor(LightAdapter.DEFAULT_COLOR_X, LightAdapter.DEFAULT_COLOR_Y, 1)
        white = { x = x, y = y }
      end
      T.truthy(name .. ": the mix is a full color", color and color.mode == "xy")
      T.truthy(
        name .. ": between red and the light's white in x",
        color and white and between(color.x, 0, white.x),
        color and string.format("%.4f vs %.4f", color.x, white.x)
      )
      T.truthy(name .. ": and in y", color and white and between(color.y, 1, white.y))
    end
  end
end

-- A light reporting a non-finite brightness must fall back, not hand the NaN to
-- the light library.
--
-- ESPHome sends NaN for the brightness of a light that has not reported one, and
-- protobuf v0.6.9 decodes it as a real NaN. `tonumber(x) or 1.0` does not fall
-- back for a NaN, and the library drops a report with a non-finite value whole,
-- so the light would never show its state.
do
  T.section("the light adapter's source")
  require("lib.utils")

  local NAN = 0 / 0
  local ColorMode = require("esphome.proto_schema").Enum.ColorMode

  -- Resolved from this file rather than the working directory: make test runs from
  -- the driver root, test/run_test.sh does not.
  local root = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./") .. ".."

  local ESPHOME_BINDING = 1

  local fh = io.open(root .. "/src/esphome/light_adapter.lua", "r")
  local adapterSrc = fh and fh:read("*a")
  if fh then
    fh:close()
  end
  T.check("the light adapter's source was read", adapterSrc ~= nil, "missing")

  --- Load the light adapter from its source.
  --- @param source string The adapter's source.
  --- @return table LightAdapter
  local function loadAdapter(source)
    local chunk, err = loadstring(source, "light_adapter")
    T.check("the adapter compiles", chunk ~= nil, err)
    return chunk()
  end

  local LightAdapter = loadAdapter(adapterSrc)

  --- Report a state once through the real SerializeSafe hop the ESPHome bridge driver uses.
  --- @param Adapter table The adapter module.
  --- @param state table The entity state as ESPHome reported it.
  --- @return LightReport report What the adapter hands the library.
  local function drive(Adapter, state)
    local adapter = Adapter.new(ESPHOME_BINDING)
    local entity = { key = 91, name = "Hall Light", supported_color_modes = { ColorMode.COLOR_MODE_BRIGHTNESS } }
    adapter:learn(entity)
    return adapter:report(DeserializeSafe(SerializeSafe(entity)), DeserializeSafe(SerializeSafe(state)))
  end

  --------------------------------------------------------------------------------
  T.section("the NaN survives the hop into the adapter")
  --------------------------------------------------------------------------------

  -- Without this the brightness assertions could pass because the NaN never
  -- arrived, rather than because the adapter rejected it.
  local roundTripped = DeserializeSafe(SerializeSafe({ brightness = NAN, state = true }))
  T.check("SerializeSafe carries a NaN brightness", roundTripped.brightness ~= roundTripped.brightness)

  --------------------------------------------------------------------------------
  T.section("a non-finite brightness falls back instead of reaching the library")
  --------------------------------------------------------------------------------

  local nanLevel = drive(LightAdapter, { state = true, brightness = NAN }).level
  T.check("a NaN brightness is not reported", nanLevel == nanLevel, "reported " .. tostring(nanLevel))
  T.eq("it falls back to full brightness", nanLevel, 1.0)
  T.eq("infinity falls back the same way", drive(LightAdapter, { state = true, brightness = math.huge }).level, 1.0)

  --------------------------------------------------------------------------------
  T.section("a finite brightness is still reported as measured")
  --------------------------------------------------------------------------------

  -- Without these the fix could report every light at full and still pass above.
  T.eq("42 percent", drive(LightAdapter, { state = true, brightness = 0.42 }).level, 0.42)
  T.eq("full", drive(LightAdapter, { state = true, brightness = 1.0 }).level, 1.0)
  T.eq("an absent brightness assumes full", drive(LightAdapter, { state = true }).level, 1.0)
  local off = drive(LightAdapter, { state = false, brightness = 0.42 })
  T.eq("an off light reports off, with no level", { off.on, off.level }, { false, nil })

  --------------------------------------------------------------------------------
  T.section("reverting the fix puts the NaN case back")
  --------------------------------------------------------------------------------

  -- Reverts the adapter's `tofinite` to the `tonumber` the fix replaced, so the
  -- assertions above are shown to fail against the pre-fix source rather than
  -- passing for some unrelated reason.
  local revertedSrc, swaps =
    adapterSrc:gsub('tofinite%(Select%(state, "brightness"%)%)', 'tonumber(Select(state, "brightness"))')
  T.eq("the revert replaced exactly one call", swaps, 1)
  local reverted = loadAdapter(revertedSrc)

  local revertedLevel = drive(reverted, { state = true, brightness = NAN }).level
  T.check("the reverted source reports a NaN", revertedLevel ~= revertedLevel, "reported " .. tostring(revertedLevel))
  T.eq("and still agrees on a finite brightness", drive(reverted, { state = true, brightness = 0.42 }).level, 0.42)
end

T.finish()
