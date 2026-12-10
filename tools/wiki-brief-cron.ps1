# wiki-brief-cron.ps1
# Scheduled (daily, morning) entry point for the active-recall daily brief.
# Thin wrapper around wiki-brief.ps1 so the schedule has a stable target and any
# cron-specific logging lives here. Deterministic + zero-token (no Claude session
# is ever launched), so this runs every morning at ~no cost.
#
# Register via tools\register-crons.ps1 (daily ~7am).

$ErrorActionPreference = "Stop"
$wiki = "C:\AI Projects\wiki"
$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'

try {
  & "$wiki\tools\wiki-brief.ps1"
} catch {
  Add-Content -Path "$wiki\compiled\.compile-log.md" `
    -Value "- $stamp :: wiki-brief cron: ERROR $($_.Exception.Message)" -Encoding utf8
  exit 1
}
