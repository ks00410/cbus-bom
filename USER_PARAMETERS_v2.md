<!--
DOCUMENT: USER_PARAMETERS_v2.md
VERSION: 1.2.0 (2026-12-19)
DESCRIPTION: The 33 new User Parameters needed by user_library_bom.lua 2.0.0.
CHANGELOG:
  v1.2.0 (2026-12-19): Adds BOM_Forecast_D0_Range to D6_Range (tag ids 1069 to 1075, String), created on the controller.
  v1.1.0 (2026-12-19): Created on the controller; all numbers are Float (datatype 14) to match the existing BOM parameters.
  v1.0.0 (2026-12-19): Initial list.
-->
# New User Parameters for BOM 2.0.0

Network 0, application 250 (User Parameters). Tag ids 1036 to 1068 were unused on the controller when checked (read-only, 2026-12-19; existing BOM tags are 1000 to 1035).
A parameter that does not exist is skipped with one log line, so they can be created gradually.

All 33 were created on 2026-12-19 and read back. Numbers are Float (datatype 14) with units, matching the existing BOM parameters; text is String (255).

| Tag id | Name | Type | Notes |
|---|---|---|---|
| 1036 | BOM_Forecast_D0_Icon | Float | BOM icon code, day 0 = today |
| 1037 | BOM_Forecast_D0_Max | Float | degrees C |
| 1038 | BOM_Forecast_D0_Min | Float | today's low so far |
| 1039 | BOM_Forecast_D0_Rain | Float | % |
| 1040 to 1043 | BOM_Forecast_D1_Icon / _Max / _Min / _Rain | Float x4 | day 1 |
| 1044 to 1047 | BOM_Forecast_D2_Icon / _Max / _Min / _Rain | Float x4 | day 2 |
| 1048 to 1051 | BOM_Forecast_D3_Icon / _Max / _Min / _Rain | Float x4 | day 3 |
| 1052 to 1055 | BOM_Forecast_D4_Icon / _Max / _Min / _Rain | Float x4 | day 4 |
| 1056 to 1059 | BOM_Forecast_D5_Icon / _Max / _Min / _Rain | Float x4 | day 5 |
| 1060 to 1063 | BOM_Forecast_D6_Icon / _Max / _Min / _Rain | Float x4 | day 6 |
| 1064 | BOM_Forecast_UVWindow | String | e.g. `8:50am to 5:40pm` |
| 1065 | BOM_Pressure | Float | hPa |
| 1066 | BOM_DewPoint | Float | degrees C |
| 1067 | BOM_ObsTime | String | observation time |
| 1068 | BOM_TodayLowSoFar | Float | lowest observed today |

| 1069 to 1075 | BOM_Forecast_D0_Range to D6_Range | String | BOM rain range for the day, e.g. `5 to 25 mm`. Empty on dry days. Added in library 2.1.0 |

Total: 28 forecast + 5 = 33, plus 7 range parameters = 40.
