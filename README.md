# BOM Weather — C-Bus Integration

Live weather observations and 7-day forecasts from the Australian Bureau of Meteorology, via the BOM API v1.

No API key or authentication required. Cloud connection required (no local fallback).

## Files

| File | Purpose |
|---|---|
| `user_library_bom.lua` | User Library — load as `user.bom` |
| `script_resident_poll.lua` | Resident script — 10-minute poll cycle |

## How it works

Each poll cycle fetches current observations from the nearest BOM station. Forecast data (7-day daily) is fetched once per `FORECAST_REFRESH_CYCLES` cycles to avoid unnecessary cloud requests (default: every 6th cycle = hourly at a 10-minute interval).

## Setup

### 1. Find your geohash

The BOM API requires a 6-character geohash identifying your location. Find yours once:

```
GET https://api.weather.bom.gov.au/v1/locations?search=<your suburb>
```

Take the `geohash` value from the response and truncate to 6 characters.

**Pre-configured:** `r1r1nz` → Templestowe, VIC 3106 (observations from Viewbank station, ~4.5 km away).

### 2. Configure the library

Edit `user_library_bom.lua`:

```lua
local GEOHASH = "r1r1nz"         -- your 6-character geohash
local CBUS_NETWORK = 0            -- C-Bus network index for user params
local FORECAST_REFRESH_CYCLES = 6 -- forecast refresh every N observation cycles
```

### 3. C-Bus User Parameters

Create the following User Parameters on network 0.

**Observation params** (updated every poll cycle):
```
BOM_CurrentTemp       (Float, °C)
BOM_FeelsLike         (Float, °C)
BOM_Humidity          (Number, %)
BOM_RainSince9am      (Float, mm)
BOM_WindSpeed         (Number, km/h)
BOM_WindSpeedKnot     (Number, knots)
BOM_WindDirection     (Number, degrees — converted from cardinal)
BOM_WindDirText       (String — "WNW" etc.)
BOM_WindGust          (Number, km/h)
BOM_WindGustKnot      (Number, knots)
BOM_Station           (String — "Viewbank" etc.)
BOM_StationDist       (Number, metres from location)
```

**Forecast params** (updated every FORECAST_REFRESH_CYCLES cycles):
```
BOM_Forecast_Today        (String — "Sunny.")
BOM_Forecast_TodayExt     (String — extended forecast text)
BOM_Forecast_TodayMax     (Number, °C)
BOM_Forecast_TodayMin     (Number, °C)
BOM_Forecast_TodayRainPct (Number, %)
BOM_Forecast_TodayIcon    (String — "mostly_sunny", "shower" etc.)
BOM_Forecast_UV           (String — "moderate", "very_high" etc.)
BOM_Forecast_UVIndex      (Number)
BOM_Forecast_Sunrise      (String — "06:31" local time)
BOM_Forecast_Sunset       (String — "18:04" local time)
BOM_Forecast_Summary      (String — compact "Sunny.  Rain 5%  Max 17°  Min 5°")
BOM_Forecast_Tomorrow     (String — short text)
BOM_Forecast_TomorrowMax  (Number, °C)
BOM_Forecast_TomorrowMin  (Number, °C)
BOM_Forecast_TomorrowRainPct (Number, %)
BOM_Forecast_TomorrowIcon (String)
BOM_Forecast_Day3 … BOM_Forecast_Day7 (String — compact summary per day)
BOM_Forecast_Issued       (String — issue timestamp from BOM)
```

**Global params:**
```
BOM_Status          (String — "Online" / "Observations unavailable" / "Forecast unavailable")
BOM_LastUpdated     (String — timestamp of last successful observation fetch)
Debug Logging       (Boolean — set to true for verbose output)
```

### 4. Scripts

1. Load `user_library_bom.lua` as a User Library named `bom`.
2. Create a **Resident script** with sleep interval **600 seconds (10 minutes)**, paste `script_resident_poll.lua`.

## Notes

- **Unofficial API.** The BOM API v1 (`api.weather.bom.gov.au`) is publicly accessible and used by the official BOM app, but is not formally documented with a developer agreement. BOM may introduce authentication or change endpoints without notice. If this happens, the legacy `http://www.bom.gov.au/fwo/<product_id>.json` endpoint is a fallback.
- **Nearest station.** Observations are sourced from the nearest BOM station, which may be several kilometres away. Ecowitt provides hyper-local data; BOM provides the regional picture and UV/forecast data.
- **UTC times.** Sunrise, sunset, and issue times are converted from UTC ISO-8601 to local `HH:MM` using the controller's system clock offset.
- **No rate limit published.** Polling more frequently than every 10 minutes is not recommended.
