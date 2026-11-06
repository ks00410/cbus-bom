# Changelog

All notable changes to this project will be documented in this file.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), following [Semantic Versioning](https://semver.org/).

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
