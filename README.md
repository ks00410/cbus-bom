# BOM Weather - C-Bus Integration

Live observations and a 7-day forecast from the Australian Bureau of Meteorology, written to C-Bus User Parameters.

Version 2.1.0 (2026-12-19). No API key. Needs internet access from the controller.

## Why v2

BOM API v1 (`api.weather.bom.gov.au`) answers HTTP 403 (Akamai) from the home network, so v1.x stopped updating. v2 uses two BOM sources that answer normally:

| Data | Source |
|---|---|
| Live observations | `https://reg.bom.gov.au/fwo/IDV60901/IDV60901.<wmo>.json` (Viewbank, 95874) |
| 7-day forecast, rain, numeric icon, UV alert | `https://reg.bom.gov.au/fwo/IDV10450.xml` (same file as the anonymous FTP copy; FTP failed on the controller) |
| Sunrise and sunset | Calculated in Lua from the site's latitude and longitude in `user.secrets` |

BOM's terms: free, not for commercial use, no availability guarantee. See reg.bom.gov.au/catalogue/data-feeds.shtml.

## Files

| File | Purpose |
|---|---|
| `user_library_bom.lua` | User Library, load as `user.bom` |
| `script_resident_poll.lua` | Resident script, 10-minute cycle (observations every cycle, forecast hourly) |
| `script_scheduled_hourly.lua` | Alternative: scheduled hourly script |

Use one of the two scripts, not both.

## Configuration (top of `user_library_bom.lua`)

- `OBS_URL`: the station JSON. Pick a station from `reg.bom.gov.au/vic/observations/melbourne.shtml`.
- `POINT_AAC`: `VIC_PT042` (Melbourne). Only this point has a full 7-day forecast in the file; the others (Scoresby, Watsonia...) hold today's maximum only.
- `DISTRICT_AAC`: `VIC_ME001`, source of the UV alert.
- Site location for sunrise and sunset: in `user.secrets`, not in this library:
  ```lua
  s.site = { latitude = -33.87, longitude = 151.21 }   -- your own location
  ```
  Without it everything else works and the sun times are left empty (logged once).

## User Parameters (network 0, app 250)

Existing from v1.x (unchanged names): `BOM_CurrentTemp`, `BOM_FeelsLike`, `BOM_Humidity`, `BOM_RainSince9am`, `BOM_WindSpeed`, `BOM_WindSpeedKnot`, `BOM_WindDirection`, `BOM_WindDirText`, `BOM_WindGust`, `BOM_WindGustKnot`, `BOM_Station`, `BOM_Forecast_Today`, `BOM_Forecast_TodayExt`, `BOM_Forecast_TodayMax`, `BOM_Forecast_TodayMin`, `BOM_Forecast_TodayRainPct`, `BOM_Forecast_TodayIcon`, `BOM_Forecast_UV`, `BOM_Forecast_UVIndex`, `BOM_Forecast_Sunrise`, `BOM_Forecast_Sunset`, `BOM_Forecast_Summary`, `BOM_Forecast_Tomorrow*` (Max, Min, RainPct, Icon), `BOM_Forecast_Day3` to `Day7`, `BOM_Forecast_Issued`, `BOM_Status`, `BOM_LastUpdated`, `Debug Logging`.

**New in v2.0.0 (create these):**

| Name | Type | Meaning |
|---|---|---|
| `BOM_Forecast_D0_Icon` to `D6_Icon` | Number | BOM forecast icon code, day 0 = today |
| `BOM_Forecast_D0_Max` to `D6_Max` | Number | Maximum, degrees C |
| `BOM_Forecast_D0_Min` to `D6_Min` | Number | Minimum. Day 0 uses today's low so far |
| `BOM_Forecast_D0_Rain` to `D6_Rain` | Number | Chance of rain, % |
| `BOM_Forecast_D0_Range` to `D6_Range` | String | BOM rain range for the day, e.g. `5 to 25 mm`. Empty on dry days |
| `BOM_Forecast_UVWindow` | String | Sun protection window, e.g. `8:50am to 5:40pm` |
| `BOM_Pressure` | Number | hPa |
| `BOM_DewPoint` | Number | degrees C |
| `BOM_ObsTime` | String | Time of the observation |
| `BOM_TodayLowSoFar` | Number | Lowest observed temperature today |

28 icon, max, min and rain parameters plus 5 more is 33 to create. A missing parameter is skipped with one log line, so you can create them gradually.

**No longer written:** `BOM_StationDist` (the JSON has no distance).

## Icon codes

| Code | Meaning | Status |
|---|---|---|
| 1 | Sunny | verified |
| 3 | Mostly sunny, partly cloudy, cloud clearing | verified |
| 4 | Cloudy | verified |
| 9 | Windy | verified |
| 11 | Shower or two, showers | verified |
| 16 | Showers with storm | verified |
| 17 | Possible shower | verified |
| 2, 6, 8, 10, 12 to 15, 18, 19 | clear, haze, light rain, fog, rain, dusty, frost, snow, heavy shower, cyclone | **unverified**, from the BOM ADFD table |

Verified means matched to the forecast text in over 2,000 real forecast periods across seven BOM products. An unknown code is logged.

## Notes

- UV is today's predicted maximum and window, not a live reading, and only for today.
- Sunrise and sunset need the controller clock and timezone to be correct (`os.date("%z")`). Checked against Open-Meteo for 19 Dec: BOM-library 05:53 / 20:40, Open-Meteo 05:53 / 20:39.
- An observation older than 3 hours is rejected and `BOM_Status` shows `Observations unavailable`.
- Forecasts are issued a few times a day, so hourly is plenty.
