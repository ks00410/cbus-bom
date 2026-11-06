-- =============================================================================
-- SCRIPT: user_library_bom.lua
-- VERSION: 1.1.0 (2025-07-11)
-- DESCRIPTION: BOM weather library — observations and 7-day forecast via
--              the BOM API v1.  Supports both resident and scheduled scripts.
--
-- CHANGELOG:
--   v1.1.0 (2025-07-11): Added B.Scheduled_Poll() for use with hourly
--                        scheduled scripts (no cycle-counting required).
--   v1.0.0 (2025-06-01): Initial release.
-- =============================================================================

-- =============================================================================
-- SECTION 1 — MODULE TABLE
-- =============================================================================

local https = require("ssl.https")
local ltn12 = require("ltn12")
local json  = require("json")

-- Public module table — registered as a global so resident scripts can call
-- bom.Resident_Poll()
local B = {}
bom = B

-- =============================================================================
-- SECTION 2 — CONFIGURATION
-- =============================================================================

-- 6-character BOM API geohash for the location.
-- Find yours: GET https://api.weather.bom.gov.au/v1/locations?search=<suburb>
local GEOHASH = "r1r0z4"

-- BOM API v1 base URL.
local BOM_BASE = "https://api.weather.bom.gov.au/v1"

-- C-Bus network index for all BOM user params (0 = first/only network).
local CBUS_NETWORK = 0

-- Name of the C-Bus user param used as a debug-logging toggle.
local DEBUG_PARAM = "Debug Logging"

-- Prefix for all BOM user params.  Change if you need to avoid conflicts.
local PARAM_PREFIX = "BOM_"

-- How many poll cycles between forecast refreshes.
-- Forecasts update approximately every 6 hours; no point re-fetching every
-- observation cycle.  At a 10-minute resident interval, 6 cycles = 1 hour.
local FORECAST_REFRESH_CYCLES = 6

-- C-Bus Measurement Application (app 228) device ID for BOM weather.
-- Must match the Device ID configured in the C-Bus project under
-- Applications → Measurement.  Channels 0–8 are used.
local MEAS_DEVICE = 11

-- =============================================================================
-- SECTION 3 — ID MAPS / CONSTANTS
-- =============================================================================

-- Wind direction cardinal → degrees (midpoint of each octant).
local WIND_DIR_DEGREES = {
  N=0, NNE=22, NE=45, ENE=67, E=90, ESE=112, SE=135, SSE=157,
  S=180, SSW=202, SW=225, WSW=247, W=270, WNW=292, NW=315, NNW=337,
}

-- =============================================================================
-- SECTION 4 — MODULE STATE
-- =============================================================================

local _missingParamWarned = {}

-- Forecast refresh cycle counter.
-- Forecast is fetched when this reaches zero, then reset to FORECAST_REFRESH_CYCLES.
local _forecastCyclesRemaining = 0

-- =============================================================================
-- SECTION 5 — LOGGING HELPERS
-- =============================================================================

local function isDebuggingEnabled()
  local ok, val = pcall(GetUserParam, CBUS_NETWORK, DEBUG_PARAM)
  return ok and toboolean(val) or false
end

local function debuglog(str, dbg)
  if dbg then log(str) end
end

-- =============================================================================
-- SECTION 6 — C-BUS I/O HELPERS
-- =============================================================================

local function safeSetUserParam(name, value, dbg)
  if value == nil then return end
  local ok = pcall(SetUserParam, CBUS_NETWORK, name, value)
  if not ok then
    local key = name
    if dbg or not _missingParamWarned[key] then
      log("BOM: UserParam '" .. name .. "' not found — skipping write")
      _missingParamWarned[key] = true
    end
  end
end

-- Unit codes for Measurement Application writes.
local MEAS_UNIT_CELSIUS = 0x00   -- °C
local MEAS_UNIT_PERCENT = 0x1A   -- %
local MEAS_UNIT_MS      = 0x1D   -- m/s  (wind speed — convert from km/h)
local MEAS_UNIT_MM      = 0x1E   -- mm   (rainfall)

-- Write a C-Bus Measurement Application value (app 228, device MEAS_DEVICE).
-- Silently skips nil values; warns once per channel on error.
local function safeMeasure(channel, value, unitCode, dbg)
  if value == nil then return end
  local ok, err = pcall(SetCBusMeasurement,
                        CBUS_NETWORK, MEAS_DEVICE, channel, value, unitCode)
  if not ok then
    local key = "meas:" .. channel
    if dbg or not _missingParamWarned[key] then
      log("BOM: SetCBusMeasurement ch=" .. channel
          .. " — " .. tostring(err)
          .. " (add Device " .. MEAS_DEVICE .. " Ch " .. channel
          .. " to app 228 in C-Bus project)")
      _missingParamWarned[key] = true
    end
  end
end

-- =============================================================================
-- SECTION 7 — UTILITY FUNCTIONS
-- =============================================================================

-- Safely extract a number from any value, returning nil if not numeric.
local function toNum(v)
  if v == nil then return nil end
  local n = tonumber(v)
  return n
end

-- Convert a wind direction string (e.g. "WNW") to degrees.
-- Returns nil if the string is not in the map.
local function windDirToDegrees(dir)
  if dir == nil then return nil end
  return WIND_DIR_DEGREES[tostring(dir):upper()]
end

-- Convert a UTC ISO-8601 timestamp string to a local time display string.
-- BOM returns times like "2025-06-05T20:31:10Z" (UTC).
-- Returns "HH:MM" in local time using os.time/os.date arithmetic.
-- If parsing fails, returns the raw string as a fallback.
local function utcIsoToLocalTime(isoStr)
  if not isoStr then return nil end
  local y, mo, d, h, mi, s = isoStr:match(
    "(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d):(%d%d)Z")
  if not y then return isoStr end
  -- os.time uses local time; subtract UTC offset by using the difference
  -- between os.time({}) and os.time(os.date("!*t")) to find the offset.
  local utcEpoch = os.time({
    year=tonumber(y), month=tonumber(mo), day=tonumber(d),
    hour=tonumber(h), min=tonumber(mi),  sec=tonumber(s),
    isdst = false,
  })
  -- os.time above already interprets as local time on most platforms.
  -- Correct to UTC by adding the UTC offset.
  local utcOffset = os.time() - os.time(os.date("!*t"))
  local localEpoch = utcEpoch + utcOffset
  return os.date("%H:%M", localEpoch)
end

-- =============================================================================
-- SECTION 8 — DERIVED VALUE FUNCTIONS
-- =============================================================================

-- Derive a single-line forecast summary from daily forecast fields.
-- Returns: "Short text  (Rain 70%)  Max 13° Min 8°"
local function calcForecastSummary(day)
  if day == nil then return nil end
  local parts = {}
  if day.short_text and day.short_text ~= "" then
    parts[#parts + 1] = day.short_text
  end
  local chance = toNum(day.rain and day.rain.chance)
  if chance and chance > 0 then
    parts[#parts + 1] = "Rain " .. chance .. "%"
  end
  local hi = toNum(day.temp_max)
  local lo = toNum(day.temp_min)
  if hi then parts[#parts + 1] = "Max " .. hi .. "°" end
  if lo then parts[#parts + 1] = "Min " .. lo .. "°" end
  return #parts > 0 and table.concat(parts, "  ") or nil
end

-- =============================================================================
-- SECTION 9 — HTTP FETCH
-- =============================================================================

-- HTTPS GET a BOM API endpoint.  Returns decoded JSON table or nil.
local function bomGet(path, dbg)
  local url = BOM_BASE .. path
  local body = {}
  local ok, code, _, status = https.request({
    url     = url,
    method  = "GET",
    headers = { ["Accept"] = "application/json" },
    sink    = ltn12.sink.table(body),
    verify  = "none",
  })
  local responseStr = table.concat(body)
  debuglog("BOM GET " .. url
           .. "\n  code: " .. tostring(code)
           .. "\n  body: " .. tostring(responseStr):sub(1, 300), dbg)
  if not ok or (type(code) == "number" and code ~= 200) then
    log("BOM: HTTP " .. tostring(code) .. " for " .. path)
    return nil
  end
  local t = json.decode(responseStr)
  if not t then
    log("BOM: JSON decode failed for " .. path)
    return nil
  end
  return t
end

-- =============================================================================
-- SECTION 10 — PAYLOAD PARSERS
-- =============================================================================

-- Parse the observations response and write params.
-- Returns true on success, false on failure.
function B.UpdateObservations(dbg)
  local t = bomGet("/locations/" .. GEOHASH .. "/observations", dbg)
  if not t or not t.data then return false end
  local d = t.data

  local temp       = toNum(d.temp)
  local feelsLike  = toNum(d.temp_feels_like)
  local humidity   = toNum(d.humidity)
  local rainSince9 = toNum(d.rain_since_9am)

  local windSpeedKmh  = toNum(d.wind   and d.wind.speed_kilometre)
  local windSpeedKnot = toNum(d.wind   and d.wind.speed_knot)
  local windDirStr    = d.wind and d.wind.direction
  local windDir       = windDirToDegrees(windDirStr)
  local gustKmh       = toNum(d.gust   and d.gust.speed_kilometre)
  local gustKnot      = toNum(d.gust   and d.gust.speed_knot)

  local stationName = d.station and d.station.name
  local stationDist = toNum(d.station and d.station.distance)

  -- All numeric values stored as floats (or integers where unit is whole number)
  safeSetUserParam(PARAM_PREFIX .. "CurrentTemp",    temp,          dbg)
  safeSetUserParam(PARAM_PREFIX .. "FeelsLike",      feelsLike,     dbg)
  safeSetUserParam(PARAM_PREFIX .. "Humidity",       humidity,      dbg)
  safeSetUserParam(PARAM_PREFIX .. "RainSince9am",   rainSince9,    dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindSpeed",      windSpeedKmh,  dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindSpeedKnot",  windSpeedKnot, dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindDirection",  windDir,       dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindDirText",    windDirStr,    dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindGust",       gustKmh,       dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindGustKnot",   gustKnot,      dbg)
  safeSetUserParam(PARAM_PREFIX .. "Station",        stationName,   dbg)
  safeSetUserParam(PARAM_PREFIX .. "StationDist",    stationDist,   dbg)

  -- ── Measurement Application writes (app 228, device MEAS_DEVICE) ──────────
  -- Wind speed and gust stored as m/s (BOM values are in km/h — convert ÷3.6).
  local windMs = windSpeedKmh ~= nil and (windSpeedKmh / 3.6) or nil
  local gustMs = gustKmh      ~= nil and (gustKmh      / 3.6) or nil

  safeMeasure(0, temp,        MEAS_UNIT_CELSIUS, dbg)  -- Current Temp (°C)
  safeMeasure(1, feelsLike,   MEAS_UNIT_CELSIUS, dbg)  -- Feels Like (°C)
  safeMeasure(2, humidity,    MEAS_UNIT_PERCENT, dbg)  -- Humidity (%)
  safeMeasure(3, windMs,      MEAS_UNIT_MS,      dbg)  -- Wind Speed (m/s)
  safeMeasure(4, gustMs,      MEAS_UNIT_MS,      dbg)  -- Wind Gust (m/s)
  safeMeasure(5, rainSince9,  MEAS_UNIT_MM,      dbg)  -- Rain Since 9am (mm)
  -- Channels 6 & 7 (Today Max/Min) are written in UpdateForecast below.

  debuglog(string.format(
    "BOM obs: %.1f°C  feels %.1f°C  hum %d%%  wind %s %d km/h  gust %d km/h  rain %.1f mm",
    temp or 0, feelsLike or 0, humidity or 0,
    tostring(windDirStr), windSpeedKmh or 0, gustKmh or 0, rainSince9 or 0), dbg)

  return true
end

-- Parse the 7-day daily forecast and write params for today and tomorrow.
-- Returns true on success, false on failure.
function B.UpdateForecast(dbg)
  local t = bomGet("/locations/" .. GEOHASH .. "/forecasts/daily", dbg)
  if not t or not t.data or #t.data == 0 then return false end

  local meta = t.metadata or {}

  -- day[1] = today (or most recent period), day[2] = tomorrow, etc.
  local today    = t.data[1]
  local tomorrow = t.data[2]

  -- Today
  if today then
    local sunrise = utcIsoToLocalTime(today.astronomical and today.astronomical.sunrise_time)
    local sunset  = utcIsoToLocalTime(today.astronomical and today.astronomical.sunset_time)
    local uvCat   = today.uv and today.uv.category
    local uvIdx   = toNum(today.uv and today.uv.max_index)
    local todayMax = toNum(today.temp_max)
    local todayMin = toNum(today.temp_min)

    safeSetUserParam(PARAM_PREFIX .. "Forecast_Today",       today.short_text,             dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayExt",    today.extended_text,           dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayMax",    todayMax,                      dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayMin",    todayMin,                      dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayRainPct",toNum(today.rain and today.rain.chance), dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayIcon",   today.icon_descriptor,         dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_UV",          uvCat,                         dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_UVIndex",     uvIdx,                         dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Sunrise",     sunrise,                       dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Sunset",      sunset,                        dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Summary",     calcForecastSummary(today),    dbg)

    -- Measurement Application: Ch 6 = Today Max, Ch 7 = Today Min, Ch 8 = UV Index
    safeMeasure(6, todayMax, MEAS_UNIT_CELSIUS, dbg)  -- Today Max Temp (°C)
    safeMeasure(7, todayMin, MEAS_UNIT_CELSIUS, dbg)  -- Today Min Temp (°C)
    -- UV Index has no official Measurement App unit code — skip (UserParam only)
  end

  -- Tomorrow
  if tomorrow then
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Tomorrow",       tomorrow.short_text,                           dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowMax",    toNum(tomorrow.temp_max),                      dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowMin",    toNum(tomorrow.temp_min),                      dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowRainPct",toNum(tomorrow.rain and tomorrow.rain.chance), dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowIcon",   tomorrow.icon_descriptor,                      dbg)
  end

  -- Day 3–7 summaries (compact per-day strings for scrolling panels)
  for i = 3, math.min(7, #t.data) do
    local day    = t.data[i]
    local dayKey = PARAM_PREFIX .. "Forecast_Day" .. i
    safeSetUserParam(dayKey, calcForecastSummary(day), dbg)
  end

  -- Issue metadata
  local issueTime = meta.issue_time
  if issueTime then
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Issued", issueTime, dbg)
  end

  debuglog(string.format(
    "BOM forecast: today=%s  max=%s  min=%s  rain=%s%%  UV=%s  sunrise=%s",
    tostring(today and today.short_text),
    tostring(today and today.temp_max),
    tostring(today and today.temp_min),
    tostring(today and today.rain and today.rain.chance),
    tostring(today and today.uv and today.uv.category),
    tostring(today and today.astronomical and today.astronomical.sunrise_time)), dbg)

  return true
end

-- =============================================================================
-- SECTION 11 — POLL ENTRY POINTS
-- =============================================================================

-- Scheduled poll — call this from a scheduled (event/timer) script that runs
-- once per hour.  Fetches both observations and the full 7-day forecast on
-- every invocation; no cycle-counting is needed because the scheduler handles
-- the timing.
function B.Scheduled_Poll()
  local dbg     = isDebuggingEnabled()
  local nowtext = os.date("%d %b %Y, %H:%M")

  local obsOk = B.UpdateObservations(dbg)
  if not obsOk then
    safeSetUserParam(PARAM_PREFIX .. "Status", "Observations unavailable", dbg)
  end

  local fcOk = B.UpdateForecast(dbg)
  if not fcOk then
    safeSetUserParam(PARAM_PREFIX .. "Status", "Forecast unavailable", dbg)
  end

  if obsOk then
    safeSetUserParam(PARAM_PREFIX .. "Status",      "Online",  dbg)
    safeSetUserParam(PARAM_PREFIX .. "LastUpdated", nowtext,   dbg)
  end

  debuglog("BOM: scheduled poll complete", dbg)
end

-- Resident poll — call this from a resident script on every timer tick.
-- Observations are fetched every cycle; forecast is throttled to once every
-- FORECAST_REFRESH_CYCLES cycles (default 6 = 1 hour at 10-minute intervals).
function B.Resident_Poll()
  local dbg     = isDebuggingEnabled()   -- cached once; passed to all helpers
  local nowtext = os.date("%d %b %Y, %H:%M")

  -- ── Observations (every poll cycle) ───────────────────────────────────────
  local obsOk = B.UpdateObservations(dbg)
  if not obsOk then
    safeSetUserParam(PARAM_PREFIX .. "Status", "Observations unavailable", dbg)
  end

  -- ── Forecast (every FORECAST_REFRESH_CYCLES cycles) ───────────────────────
  _forecastCyclesRemaining = _forecastCyclesRemaining - 1
  if _forecastCyclesRemaining <= 0 then
    local fcOk = B.UpdateForecast(dbg)
    if not fcOk then
      safeSetUserParam(PARAM_PREFIX .. "Status", "Forecast unavailable", dbg)
    end
    _forecastCyclesRemaining = FORECAST_REFRESH_CYCLES
  end

  -- ── Summary params ────────────────────────────────────────────────────────
  if obsOk then
    safeSetUserParam(PARAM_PREFIX .. "Status",      "Online",  dbg)
    safeSetUserParam(PARAM_PREFIX .. "LastUpdated", nowtext,   dbg)
  end

  debuglog("BOM: poll complete (forecast refresh in "
           .. _forecastCyclesRemaining .. " cycle(s))", dbg)
end
