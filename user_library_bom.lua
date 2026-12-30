-- =============================================================================
-- SCRIPT: user_library_bom.lua
-- VERSION: 2.2.0 (2026-12-30)
-- DESCRIPTION: BOM weather library. Live observations from the nearest BOM
--              station (JSON on reg.bom.gov.au) and a 7-day forecast, UV alert
--              and numeric icon codes from the BOM forecast XML.
--              Sunrise and sunset are calculated locally. Supports resident
--              and scheduled scripts.
--
--              Replaces the BOM API v1 (api.weather.bom.gov.au), which answers
--              HTTP 403 (Akamai) to this network. Neither source needs a key.
--
-- CHANGELOG:
--   v2.2.0 (2026-12-30): The site latitude and longitude (for sunrise and sunset) come from user.secrets
--                        (secrets.site.latitude / longitude), not from this file. Without them the sun times are
--                        not written and the log says so once; everything else works as before.
--   v2.1.0 (2026-12-19): Adds BOM_Forecast_D0..D6_Range (text, BOM precipitation_range such as
--                        "5 to 25 mm"). BOM only supplies it on days when rain is likely, so the
--                        parameter is written as "" on other days; otherwise a stale range would
--                        stay on a day after the forecast shifts by one.
--   v2.0.1 (2026-12-19): Forecast now fetched over HTTPS from
--                        reg.bom.gov.au/fwo/IDV10450.xml (identical file to the
--                        FTP copy). FTP failed on the controller ("FTP fetch
--                        failed"). FTP code and the socket.ftp dependency removed.
--   v2.0.0 (2026-12-19): New data sources (see above). Existing BOM_* parameter
--                        names are unchanged. Adds 7 days of numeric icon code,
--                        max, min and rain % (BOM_Forecast_D0..D6_*), the UV
--                        window, pressure, dew point and observation time.
--                        Today's minimum comes from the observation history
--                        because the forecast omits it. Status now reports
--                        observation and forecast failures together.
--   v1.1.0 (2025-07-11): Added B.Scheduled_Poll().
--   v1.0.0 (2025-06-01): Initial release (BOM API v1).
-- =============================================================================

-- =============================================================================
-- SECTION 1 - MODULE TABLE
-- =============================================================================

local https = require("ssl.https")
local ltn12 = require("ltn12")
local json  = require("json")

local B = {}
bom = B

-- =============================================================================
-- SECTION 2 - CONFIGURATION
-- =============================================================================

-- Observation station: product and WMO id, from
-- https://reg.bom.gov.au/vic/observations/melbourne.shtml (links read
-- /products/IDV60901/IDV60901.<wmo>.shtml). 95874 = Viewbank.
local OBS_URL = "https://reg.bom.gov.au/fwo/IDV60901/IDV60901.95874.json"

-- Forecast: Victorian forecast product (same file as the anonymous FTP copy,
-- served over HTTPS; checked byte-identical).
-- Only the Melbourne point (VIC_PT042) carries a full 7-day forecast; the other
-- points in this file hold today's maximum only. VIC_ME001 (metropolitan
-- Melbourne) carries the UV alert.
local FORECAST_URL     = "https://reg.bom.gov.au/fwo/IDV10450.xml"
local POINT_AAC        = "VIC_PT042"
local DISTRICT_AAC     = "VIC_ME001"

-- Location used to calculate sunrise and sunset: read from user.secrets (secrets.site.latitude, secrets.site.longitude),
-- so the site is never in this file. Example user.secrets entry:
--   s.site = { latitude = -33.87, longitude = 151.21 }
local function siteLocation()
  local ok, sec = pcall(require, "user.secrets")
  local site = ok and type(sec) == "table" and sec.site or nil
  local lat = site and tonumber(site.latitude)
  local lon = site and tonumber(site.longitude)
  if lat and lon and lat >= -90 and lat <= 90 and lon >= -180 and lon <= 180 then return lat, lon end
  return nil, nil
end
local _siteWarned = false

local CBUS_NETWORK = 0
local DEBUG_PARAM  = "Debug Logging"
local PARAM_PREFIX = "BOM_"

-- Resident script only: poll cycles between forecast refreshes.
-- At a 10 minute interval, 6 cycles = 1 hour.
local FORECAST_REFRESH_CYCLES = 6

-- A reading older than this is treated as stale (seconds).
local OBS_MAX_AGE = 3 * 3600

-- C-Bus Measurement Application (app 228) device id. Channels 0 to 7 are used.
local MEAS_DEVICE = 11

-- =============================================================================
-- SECTION 3 - CONSTANTS
-- =============================================================================

local WIND_DIR_DEGREES = {
  N=0, NNE=22, NE=45, ENE=67, E=90, ESE=112, SE=135, SSE=157,
  S=180, SSW=202, SW=225, WSW=247, W=270, WNW=292, NW=315, NNW=337,
}

-- BOM forecast_icon_code to a short descriptor.
-- Codes 1, 3, 4, 9, 11, 16, 17 were checked against 2,000+ live forecast
-- periods (code to precis text). The rest follow the BOM ADFD icon table and
-- are UNVERIFIED: confirm when one appears (BOM_Debug logs unknown codes).
local ICON_DESCRIPTOR = {
  [1]  = "sunny",         -- verified
  [2]  = "clear",
  [3]  = "partly_cloudy", -- verified ("Mostly sunny", "Partly cloudy", "Cloud clearing")
  [4]  = "cloudy",        -- verified
  [6]  = "haze",
  [8]  = "light_rain",
  [9]  = "windy",         -- verified ("Windy. Sunny.")
  [10] = "fog",
  [11] = "shower",        -- verified ("Shower or two", "Showers")
  [12] = "rain",
  [13] = "dusty",
  [14] = "frost",
  [15] = "snow",
  [16] = "storm",         -- verified ("Showers. Storm developing.")
  [17] = "light_shower",  -- verified ("Possible shower.")
  [18] = "heavy_shower",
  [19] = "cyclone",
}

-- =============================================================================
-- SECTION 4 - MODULE STATE
-- =============================================================================

local _missingParamWarned = {}
local _forecastCyclesRemaining = 0

-- Today's minimum so far, from the observation history. Set by UpdateObservations
-- and used by UpdateForecast, because the forecast has no minimum for today.
local _lowSoFar = nil

-- =============================================================================
-- SECTION 5 - LOGGING AND C-BUS I/O HELPERS
-- =============================================================================

local function isDebuggingEnabled()
  local ok, val = pcall(GetUserParam, CBUS_NETWORK, DEBUG_PARAM)
  return ok and toboolean(val) or false
end

local function debuglog(str, dbg)
  if dbg then log(str) end
end

local function safeSetUserParam(name, value, dbg)
  if value == nil then return end
  local ok = pcall(SetUserParam, CBUS_NETWORK, name, value)
  if not ok then
    if dbg or not _missingParamWarned[name] then
      log("BOM: UserParam '" .. name .. "' not found, skipping write")
      _missingParamWarned[name] = true
    end
  end
end

local MEAS_UNIT_CELSIUS = 0x00
local MEAS_UNIT_PERCENT = 0x1A
local MEAS_UNIT_MS      = 0x1D
local MEAS_UNIT_MM      = 0x1E

local function safeMeasure(channel, value, unitCode, dbg)
  if value == nil then return end
  local ok, err = pcall(SetCBusMeasurement,
                        CBUS_NETWORK, MEAS_DEVICE, channel, value, unitCode)
  if not ok then
    local key = "meas:" .. channel
    if dbg or not _missingParamWarned[key] then
      log("BOM: SetCBusMeasurement ch=" .. channel .. " - " .. tostring(err)
          .. " (add Device " .. MEAS_DEVICE .. " Ch " .. channel
          .. " to app 228 in the C-Bus project)")
      _missingParamWarned[key] = true
    end
  end
end

-- =============================================================================
-- SECTION 6 - UTILITIES
-- =============================================================================

local function toNum(v)
  if v == nil then return nil end
  return tonumber(v)
end

local function windDirToDegrees(dir)
  if dir == nil then return nil end
  return WIND_DIR_DEGREES[tostring(dir):upper()]
end

local function xmlDecode(s)
  if not s then return nil end
  s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"')
       :gsub("&apos;", "'"):gsub("&amp;", "&")
  return s
end

local function trim(s)
  if not s then return nil end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Local UTC offset in hours, from os.date("%z") ("+1100" gives 11).
local function localUtcOffsetHours()
  local z = os.date("%z")
  local sign, hh, mm = z:match("([+-])(%d%d)(%d%d)")
  if not sign then return 0 end
  local h = tonumber(hh) + tonumber(mm) / 60
  return sign == "-" and -h or h
end

-- =============================================================================
-- SECTION 7 - SUNRISE AND SUNSET (NOAA general solar position, +/- 1 minute)
-- =============================================================================

local function sunTimes(lat, lon, utcOffsetHours, year, month, day)
  local rad = math.pi / 180
  local N1 = math.floor(275 * month / 9)
  local N2 = math.floor((month + 9) / 12)
  local N3 = 1 + math.floor((year - 4 * math.floor(year / 4) + 2) / 3)
  local N  = N1 - N2 * N3 + day - 30

  local function calc(isRise)
    local lngHour = lon / 15
    local t = N + ((isRise and 6 or 18) - lngHour) / 24
    local M = 0.9856 * t - 3.289
    local L = M + 1.916 * math.sin(M * rad) + 0.020 * math.sin(2 * M * rad) + 282.634
    L = L % 360
    local RA = math.atan(0.91764 * math.tan(L * rad)) / rad
    RA = RA % 360
    local Lq = math.floor(L / 90) * 90
    local RAq = math.floor(RA / 90) * 90
    RA = (RA + (Lq - RAq)) / 15
    local sinDec = 0.39782 * math.sin(L * rad)
    local cosDec = math.cos(math.asin(sinDec))
    local cosH = (math.cos(90.833 * rad) - sinDec * math.sin(lat * rad))
                 / (cosDec * math.cos(lat * rad))
    if cosH > 1 or cosH < -1 then return nil end
    local H = isRise and (360 - math.acos(cosH) / rad) or (math.acos(cosH) / rad)
    H = H / 15
    local T = H + RA - 0.06571 * t - 6.622
    local UT = (T - lngHour) % 24
    local localT = (UT + utcOffsetHours) % 24
    return localT
  end

  local function fmt(h)
    if not h then return nil end
    local m = math.floor(h * 60 + 0.5)
    return string.format("%02d:%02d", math.floor(m / 60) % 24, m % 60)
  end
  return fmt(calc(true)), fmt(calc(false))
end

-- =============================================================================
-- SECTION 8 - HTTP FETCH
-- =============================================================================

local function httpGet(url, dbg)
  local body = {}
  local ok, code = https.request({
    url     = url,
    method  = "GET",
    headers = { ["User-Agent"] = "Mozilla/5.0 (C-Bus controller)" },
    sink    = ltn12.sink.table(body),
    verify  = "none",
  })
  local s = table.concat(body)
  debuglog("BOM GET " .. url .. " code=" .. tostring(code) .. " bytes=" .. #s, dbg)
  if not ok or (type(code) == "number" and code ~= 200) then
    log("BOM: HTTP " .. tostring(code) .. " for " .. url)
    return nil
  end
  return s
end

-- =============================================================================
-- SECTION 9 - PARSERS (pure functions, no I/O: testable off the controller)
-- =============================================================================

-- Observations JSON: returns { latest = {...}, todayMin = number|nil } or nil.
-- Only the first (newest) entry is decoded in full. The other entries are read
-- just for today's minimum temperature.
function B.ParseObservations(body)
  local dataBlock = body and body:match('"data"%s*:%s*(%b[])')
  if not dataBlock then return nil end

  local latest, latestDate, todayMin
  for obj in dataBlock:gmatch("%b{}") do
    local stamp = obj:match('"local_date_time_full"%s*:%s*"(%d+)"')
    if stamp then
      local date = stamp:sub(1, 8)
      if not latest then
        local ok, t = pcall(json.decode, obj)
        if not ok or type(t) ~= "table" then return nil end
        latest, latestDate = t, date
      end
      if date == latestDate then
        local v = toNum(obj:match('"air_temp"%s*:%s*(-?[%d%.]+)'))
        if v and (not todayMin or v < todayMin) then todayMin = v end
      end
    end
  end
  if not latest then return nil end
  return { latest = latest, todayMin = todayMin }
end

-- Forecast XML: returns
--   { issued = "...", days = { [0..6] = {icon,max,min,rain,range,precis,date} },
--     uvAlert = "...", uvIndex = n, uvWindow = "8:50am to 5:40pm", uvCategory = "Extreme" }
function B.ParseForecast(xml)
  if not xml then return nil end
  local out = { days = {} }

  out.issued = xml:match("<issue%-time%-local[^>]*>([^<]+)</issue%-time%-local>")

  local function areaBlock(aac)
    local s, e = xml:find('<area aac="' .. aac .. '"', 1, true)
    if not s then return nil end
    local close = xml:find("</area>", e, true)
    return close and xml:sub(e, close) or nil
  end

  local point = areaBlock(POINT_AAC)
  if not point then return nil end
  for idx, startLocal, body in point:gmatch(
      '<forecast%-period index="(%d+)" start%-time%-local="([^"]+)"[^>]*>(.-)</forecast%-period>') do
    local d = { date = startLocal:sub(1, 10) }
    for typ, val in body:gmatch('<element type="([^"]+)"[^>]*>([^<]*)</element>') do
      if typ == "forecast_icon_code"        then d.icon = toNum(val)
      elseif typ == "air_temperature_maximum" then d.max  = toNum(val)
      elseif typ == "air_temperature_minimum" then d.min  = toNum(val)
      elseif typ == "precipitation_range"     then d.range = trim(val) end
    end
    for typ, val in body:gmatch('<text type="([^"]+)"[^>]*>([^<]*)</text>') do
      if typ == "precis" then d.precis = trim(xmlDecode(val))
      elseif typ == "probability_of_precipitation" then d.rain = toNum((val:gsub("%%", ""))) end
    end
    out.days[tonumber(idx)] = d
  end

  local district = areaBlock(DISTRICT_AAC)
  if district then
    local alert = district:match('<text type="uv_alert"[^>]*>([^<]*)</text>')
    if alert then
      alert = trim(xmlDecode(alert))
      out.uvAlert = alert
      out.uvIndex = toNum(alert:match("reach%s+(%d+)"))
      out.uvCategory = alert:match("%[([^%]]+)%]")
      out.uvWindow = alert:match("Sun protection%s+(.-),")
    end
  end

  if not out.days[0] then return nil end
  return out
end

-- One line summary, e.g. "Partly cloudy.  Rain 5%  Max 26 Min 13".
local function summary(d)
  if not d then return nil end
  local parts = {}
  if d.precis and d.precis ~= "" then parts[#parts + 1] = d.precis end
  if d.rain and d.rain > 0 then parts[#parts + 1] = "Rain " .. d.rain .. "%" end
  if d.max then parts[#parts + 1] = "Max " .. d.max .. "\194\176" end
  if d.min then parts[#parts + 1] = "Min " .. d.min .. "\194\176" end
  return #parts > 0 and table.concat(parts, "  ") or nil
end

-- BOM timestamps like 20261219123000 (local time) to epoch.
local function stampToEpoch(stamp)
  local y, mo, d, h, mi, s = tostring(stamp or ""):match(
    "^(%d%d%d%d)(%d%d)(%d%d)(%d%d)(%d%d)(%d%d)$")
  if not y then return nil end
  return os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
                   hour = tonumber(h), min = tonumber(mi), sec = tonumber(s) })
end

-- =============================================================================
-- SECTION 10 - UPDATERS
-- =============================================================================

function B.UpdateObservations(dbg)
  local body = httpGet(OBS_URL, dbg)
  if not body then return false end
  local parsed = B.ParseObservations(body)
  if not parsed then
    log("BOM: could not parse observations")
    return false
  end
  local d = parsed.latest

  local obsEpoch = stampToEpoch(d.local_date_time_full)
  if obsEpoch and (os.time() - obsEpoch) > OBS_MAX_AGE then
    log("BOM: observation is stale (" .. tostring(d.local_date_time_full) .. ")")
    return false
  end

  local temp       = toNum(d.air_temp)
  local feelsLike  = toNum(d.apparent_t)
  local humidity   = toNum(d.rel_hum)
  local rainSince9 = toNum(d.rain_trace)
  local windKmh    = toNum(d.wind_spd_kmh)
  local windKnot   = toNum(d.wind_spd_kt)
  local windDirStr = d.wind_dir
  if windDirStr == "-" or windDirStr == "CALM" then windDirStr = nil end
  local gustKmh    = toNum(d.gust_kmh)
  local gustKnot   = toNum(d.gust_kt)

  safeSetUserParam(PARAM_PREFIX .. "CurrentTemp",   temp,       dbg)
  safeSetUserParam(PARAM_PREFIX .. "FeelsLike",     feelsLike,  dbg)
  safeSetUserParam(PARAM_PREFIX .. "Humidity",      humidity,   dbg)
  safeSetUserParam(PARAM_PREFIX .. "RainSince9am",  rainSince9, dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindSpeed",     windKmh,    dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindSpeedKnot", windKnot,   dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindDirection", windDirToDegrees(windDirStr), dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindDirText",   windDirStr, dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindGust",      gustKmh,    dbg)
  safeSetUserParam(PARAM_PREFIX .. "WindGustKnot",  gustKnot,   dbg)
  safeSetUserParam(PARAM_PREFIX .. "Station",       d.name,     dbg)
  -- New in 2.0.0
  safeSetUserParam(PARAM_PREFIX .. "Pressure",      toNum(d.press),  dbg)
  safeSetUserParam(PARAM_PREFIX .. "DewPoint",      toNum(d.dewpt),  dbg)
  safeSetUserParam(PARAM_PREFIX .. "ObsTime",
    obsEpoch and os.date("%d %b %Y, %H:%M", obsEpoch) or nil, dbg)
  -- Minimum so far today. Used as today's low, because the forecast omits it.
  safeSetUserParam(PARAM_PREFIX .. "TodayLowSoFar", parsed.todayMin, dbg)
  _lowSoFar = parsed.todayMin

  local windMs = windKmh and (windKmh / 3.6) or nil
  local gustMs = gustKmh and (gustKmh / 3.6) or nil
  safeMeasure(0, temp,       MEAS_UNIT_CELSIUS, dbg)
  safeMeasure(1, feelsLike,  MEAS_UNIT_CELSIUS, dbg)
  safeMeasure(2, humidity,   MEAS_UNIT_PERCENT, dbg)
  safeMeasure(3, windMs,     MEAS_UNIT_MS,      dbg)
  safeMeasure(4, gustMs,     MEAS_UNIT_MS,      dbg)
  safeMeasure(5, rainSince9, MEAS_UNIT_MM,      dbg)

  debuglog(string.format("BOM obs: %s %s C feels %s hum %s wind %s %s km/h gust %s",
    tostring(d.name), tostring(temp), tostring(feelsLike), tostring(humidity),
    tostring(windDirStr), tostring(windKmh), tostring(gustKmh)), dbg)
  return true
end

function B.UpdateForecast(dbg)
  local lowSoFar = _lowSoFar
  local xml = httpGet(FORECAST_URL, dbg)
  if not xml then return false end
  local f = B.ParseForecast(xml)
  if not f then
    log("BOM: could not parse forecast for " .. POINT_AAC)
    return false
  end

  -- Seven days of numeric values: BOM_Forecast_D0_Icon, _Max, _Min, _Rain.
  for i = 0, 6 do
    local d = f.days[i]
    if d then
      local p = PARAM_PREFIX .. "Forecast_D" .. i .. "_"
      local mn = d.min
      if i == 0 and mn == nil then mn = lowSoFar end
      safeSetUserParam(p .. "Icon", d.icon, dbg)
      safeSetUserParam(p .. "Max",  d.max,  dbg)
      safeSetUserParam(p .. "Min",  mn,     dbg)
      safeSetUserParam(p .. "Rain", d.rain, dbg)
      safeSetUserParam(p .. "Range", d.range or "", dbg)
      if d.icon and not ICON_DESCRIPTOR[d.icon] then
        log("BOM: unknown icon code " .. d.icon .. " (" .. tostring(d.precis) .. ")")
      end
    end
  end

  -- Existing parameters, same names and meaning as before.
  local today, tomorrow = f.days[0], f.days[1]
  local todayMin = today.min or lowSoFar

  safeSetUserParam(PARAM_PREFIX .. "Forecast_Today",        today.precis, dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayExt",     today.precis, dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayMax",     today.max,    dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayMin",     todayMin,     dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayRainPct", today.rain,   dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_TodayIcon",
    today.icon and (ICON_DESCRIPTOR[today.icon] or tostring(today.icon)) or nil, dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_Summary",
    summary({ precis = today.precis, rain = today.rain, max = today.max, min = todayMin }), dbg)

  if tomorrow then
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Tomorrow",        tomorrow.precis, dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowMax",     tomorrow.max,    dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowMin",     tomorrow.min,    dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowRainPct", tomorrow.rain,   dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_TomorrowIcon",
      tomorrow.icon and (ICON_DESCRIPTOR[tomorrow.icon] or tostring(tomorrow.icon)) or nil, dbg)
  end

  -- Days 3 to 7 as one-line summaries (kept for the existing Day3..Day7 params).
  for i = 2, 6 do
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Day" .. (i + 1), summary(f.days[i]), dbg)
  end

  -- UV: today's predicted peak, its category and the sun-protection window.
  safeSetUserParam(PARAM_PREFIX .. "Forecast_UVIndex",  f.uvIndex,    dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_UV",       f.uvCategory and f.uvCategory:lower() or nil, dbg)
  safeSetUserParam(PARAM_PREFIX .. "Forecast_UVWindow", f.uvWindow,   dbg)

  -- Sunrise and sunset, calculated for the configured location.
  local t = os.date("*t")
  local lat, lon = siteLocation()
  if lat then
    local rise, set = sunTimes(lat, lon, localUtcOffsetHours(), t.year, t.month, t.day)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Sunrise", rise, dbg)
    safeSetUserParam(PARAM_PREFIX .. "Forecast_Sunset",  set,  dbg)
  elseif not _siteWarned then
    _siteWarned = true
    log("BOM: no site location in user.secrets (s.site = { latitude = ..., longitude = ... }); sunrise and sunset not written")
  end

  safeSetUserParam(PARAM_PREFIX .. "Forecast_Issued", f.issued, dbg)

  safeMeasure(6, today.max, MEAS_UNIT_CELSIUS, dbg)
  safeMeasure(7, todayMin,  MEAS_UNIT_CELSIUS, dbg)

  debuglog(string.format("BOM forecast: %s max=%s min=%s rain=%s%% icon=%s UV=%s sun %s-%s",
    tostring(today.precis), tostring(today.max), tostring(todayMin),
    tostring(today.rain), tostring(today.icon), tostring(f.uvIndex),
    tostring(rise), tostring(set)), dbg)
  return true
end

-- =============================================================================
-- SECTION 11 - POLL ENTRY POINTS
-- =============================================================================

local function finish(obsOk, fcOk, dbg)
  local status
  if obsOk and fcOk then status = "Online"
  elseif obsOk then status = "Forecast unavailable"
  elseif fcOk then status = "Observations unavailable"
  else status = "Offline" end
  safeSetUserParam(PARAM_PREFIX .. "Status", status, dbg)
  if obsOk then
    safeSetUserParam(PARAM_PREFIX .. "LastUpdated", os.date("%d %b %Y, %H:%M"), dbg)
  end
end

-- Scheduled poll: run once an hour. Fetches observations and forecast.
function B.Scheduled_Poll()
  local dbg = isDebuggingEnabled()
  local obsOk = B.UpdateObservations(dbg)
  local fcOk  = B.UpdateForecast(dbg)
  finish(obsOk, fcOk, dbg)
  debuglog("BOM: scheduled poll complete", dbg)
end

-- Resident poll: observations every cycle, forecast every
-- FORECAST_REFRESH_CYCLES cycles.
function B.Resident_Poll()
  local dbg = isDebuggingEnabled()
  local obsOk = B.UpdateObservations(dbg)
  local fcOk = true
  _forecastCyclesRemaining = _forecastCyclesRemaining - 1
  if _forecastCyclesRemaining <= 0 then
    fcOk = B.UpdateForecast(dbg)
    _forecastCyclesRemaining = fcOk and FORECAST_REFRESH_CYCLES or 1
  end
  finish(obsOk, fcOk, dbg)
  debuglog("BOM: poll complete (forecast refresh in "
           .. _forecastCyclesRemaining .. " cycle(s))", dbg)
end
