-- =============================================================================
-- SCRIPT: script_scheduled_hourly.lua
-- VERSION: 1.0.0 (2025-07-11)
-- DESCRIPTION: Scheduled script — fetches BOM observations AND forecast once
--              per run.  Intended to be triggered every hour by the C-Bus
--              scheduler.  No cycle-counting required.
--
-- CHANGELOG:
--   v1.0.0 (2025-07-11): Initial release.
-- =============================================================================

require("user.bom")

bom.Scheduled_Poll()
