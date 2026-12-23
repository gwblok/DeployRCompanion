# Fixes and Features

## Fixes
- If upgrade fails due to open software, have a button to retry the installer
- when service is starting, it has odd chars in the activity window (see screen shot in Lenovo's history)
- Confirm Step Def import

## Features
- Generate OSD Statistics History
  - For each deivce in the logs folder that ran OSD, grab the deployr.log (perhaps json too) and backup to ProgramData OSD History folder, setup a maintence routeen that will flush the history based on time / size providing drop down to choose time and string for months or size in MB for log files.  This would be in a new settings sub area dedicated to OSD stats.
  - This would be the data to drive a new Statitiscs History report with overview of X OSD, X success, X Fail (filter on time), with details list of machine name / date / TS / run time / downloaded content (P2P + Source) / who started it (if using User Auth) + more options, which are configurable.
