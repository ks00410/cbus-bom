require("user.bom")

-- Resident script — calls bom.Resident_Poll() on every timer tick.
-- Recommended sleep interval: 10 minutes (600 seconds).
-- Observations refresh every cycle; forecast refreshes every
-- FORECAST_REFRESH_CYCLES cycles (default 6 = 1 hour at 10-minute intervals).
bom.Resident_Poll()
