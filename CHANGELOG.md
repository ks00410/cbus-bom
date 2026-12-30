# Changelog

All notable changes to this project will be documented in this file.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), following [Semantic Versioning](https://semver.org/).


## [2.2.0] - 2026-12-30
### Changed
- The site latitude and longitude for sunrise and sunset moved from the library to `user.secrets` (`s.site = { latitude, longitude }`), so the repository no longer carries a location. Without the entry the library logs once and skips the sun times.

## [2.1.0] - 2026-12-19

### Added
- `BOM_Forecast_D0_Range` to `D6_Range` (text): BOM's `precipitation_range` per day, for example `5 to 25 mm`. BOM supplies it only when rain is likely, so it is written as an empty string on other days (otherwise a stale range stays on a day once the forecast shifts by one).

## [2.0.1] - 2026-12-19

### Fixed
- Forecast fetch failed on the controller (`BOM: FTP fetch failed`). The forecast is now fetched over HTTPS from `https://reg.bom.gov.au/fwo/IDV10450.xml`, the same file as the FTP copy (checked byte-identical). The FTP code and the `socket.ftp` dependency are removed.

## [2.0.0] - 2026-12-19

### Changed
- **Data sources replaced.** BOM API v1 returns HTTP 403 from the home network, so v1.x stopped updating (controller showed `BOM_Status` "Forecast unavailable", last update 9 Dec). Observations now come from `reg.bom.gov.au/fwo/IDV60901/IDV60901.95874.json` (Viewbank) and the forecast from anonymous FTP `IDV10450.xml`. Existing `BOM_*` parameter names are unchanged.
- Today's low comes from the observation history, because the forecast has none for today.
- `BOM_Status` reports observation and forecast failures together (`Online`, `Forecast unavailable`, `Observations unavailable`, `Offline`). Stale observations (over 3 hours) are rejected.
- `BOM_Forecast_TodayIcon` and `TomorrowIcon` now hold a descriptor mapped from the numeric code (`partly_cloudy`, `shower`...).
- `BOM_Forecast_TodayExt` now holds the precis, not extended text (the feed has none).

### Added
- Seven days of numeric `BOM_Forecast_D0..D6_Icon / _Max / _Min / _Rain`.
- `BOM_Forecast_UVWindow`, `BOM_Pressure`, `BOM_DewPoint`, `BOM_ObsTime`, `BOM_TodayLowSoFar`.
- UV peak, category and sun-protection window from the district forecast text.
- Sunrise and sunset calculated locally (no BOM source).
- Parsers `B.ParseObservations` and `B.ParseForecast` are pure functions, tested on real BOM files.

### Removed
- `BOM_StationDist` (not in the JSON). Geohash configuration (API v1 only).

## [1.1.0] - 2025-07-11

### Added
- `B.Scheduled_Poll()` entry point in `user_library_bom.lua` — fetches observations and the full 7-day forecast on every invocation, with no cycle-counting logic. Intended for hourly scheduled scripts.
- `script_scheduled_hourly.lua` — minimal scheduled script that calls `bom.Scheduled_Poll()`. Configure in C-Bus as a scheduled event (e.g. every hour).

### Changed
- `user_library_bom.lua`: renamed section 11 from "RESIDENT POLL" to "POLL ENTRY POINTS" to reflect both entry points.
- Added version header and changelog block to `user_library_bom.lua`.

## [1.0.0] - 2025-06-01

### Added
- Initial release: `user_library_bom.lua` with observations and 7-day forecast support via BOM API v1.
- `script_resident_poll.lua` — resident script with configurable forecast refresh cycle.
