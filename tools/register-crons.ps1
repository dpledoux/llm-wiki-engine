# register-crons.ps1
# Run this ONCE, yourself, from an ELEVATED PowerShell (Run as Administrator).
# Registers the two wiki automation jobs to run like FactoryHeartbeat:
#   - LogonType S4U  -> runs whether you are logged on or not (no stored password)
#   - WakeToRun      -> wakes the machine from sleep to run
#   - runs as your user (needed: the detached claude sessions use your NotebookLM
#     login + Claude auth from your profile)
#
# These launch detached Claude Code sessions with --dangerously-skip-permissions
# on a standing schedule. That is persistent autonomous execution: your call.
#
# To remove later:
#   Unregister-ScheduledTask -TaskName wiki-cron -Confirm:$false
#   Unregister-ScheduledTask -TaskName poll-notebooklm -Confirm:$false
#   Unregister-ScheduledTask -TaskName claude-blog-poll -Confirm:$false
#   Unregister-ScheduledTask -TaskName poll-youtube -Confirm:$false
#   Unregister-ScheduledTask -TaskName wiki-hygiene -Confirm:$false
#   Unregister-ScheduledTask -TaskName wiki-audit -Confirm:$false
#   Unregister-ScheduledTask -TaskName wiki-brief -Confirm:$false

$ErrorActionPreference = "Stop"
$user = "$env:USERDOMAIN\$env:USERNAME"

function Register-WikiCron($name, $script, $everyMinutes) {
  $action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`""

  $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Minutes $everyMinutes)

  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Limited

  $settings = New-ScheduledTaskSettingsSet -WakeToRun `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1)

  Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Force | Out-Null
  Write-Host "Registered $name (every $everyMinutes min, S4U, WakeToRun)" -ForegroundColor Green
}

function Register-WikiCronDaily($name, $script, $atTime, $extraArgs = "") {
  $argline = "-NoProfile -ExecutionPolicy Bypass -File `"$script`""
  if ($extraArgs) { $argline += " $extraArgs" }
  $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argline

  $trigger = New-ScheduledTaskTrigger -Daily -At $atTime

  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Limited

  $settings = New-ScheduledTaskSettingsSet -WakeToRun `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1)

  Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Force | Out-Null
  Write-Host "Registered $name (daily at $atTime, S4U, WakeToRun)" -ForegroundColor Green
}

function Register-WikiCronWeekly($name, $script, $dayOfWeek, $atTime) {
  $action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`""

  $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $dayOfWeek -At $atTime

  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Limited

  $settings = New-ScheduledTaskSettingsSet -WakeToRun `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1)

  Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Force | Out-Null
  Write-Host "Registered $name (weekly $dayOfWeek at $atTime, S4U, WakeToRun)" -ForegroundColor Green
}

# wiki-cron at 5 min is SAFE because wiki-cron.ps1 holds a single-compile lock:
# it fires often but only launches a compile when the previous batch (~8 min) has
# finished, so the backlog drains at full back-to-back speed with no overlap.
# Set to 15 if you prefer a gentler cadence once the backlog is cleared.
Register-WikiCron "wiki-cron"       "C:\AI Projects\wiki\tools\wiki-cron.ps1"              5
# poll-notebooklm DECOMMISSIONED 2026-06-06 - the deterministic YouTube watcher (poll-youtube)
# supersedes it for the followed channels, and its NotebookLM auth had been expired ~3.5 days
# (wasting a session every 30 min). To revive: run `notebooklm login`, then uncomment + re-run.
# Register-WikiCron "poll-notebooklm" "C:\AI Projects\wiki\tools\poll-notebooklm-cron.ps1"  30

# claude-blog poll is DAILY (the blog posts ~weekly; daily catches everything with
# near-zero wasted wake-ups). It only stages into raw/_inbox; wiki-cron compiles.
Register-WikiCronDaily "claude-blog-poll" "C:\AI Projects\wiki\tools\claude-blog-cron.ps1" "7am"

# poll-youtube is DAILY and DETERMINISTIC (pure PowerShell + yt-dlp + channel RSS;
# NO Claude session - zero tokens at fetch time; compile-wiki does the synthesis).
# -Limit 20 caps deposits per run so the one-time recent-backlog (~68 videos) drains
# over a few days instead of one spike; steady-state (a few new videos/day) is well
# under 20, so the cap is a no-op then. Raise/remove -Limit to go faster.
Register-WikiCronDaily "poll-youtube" "C:\AI Projects\wiki\tools\poll-youtube.ps1" "4am" "-Limit 20"

# wiki-hygiene is WEEKLY (link-graph drift accrues slowly; compile-wiki's lint pass
# prevents most of it at compile time, so this just sweeps residue). The runner gates
# on a free deterministic detector and only launches an LLM session if issues exist,
# so a clean wiki costs ~zero subscription tokens.
Register-WikiCronWeekly "wiki-hygiene" "C:\AI Projects\wiki\tools\wiki-hygiene-cron.ps1" "Monday" "8am"

# wiki-audit is WEEKLY (cross-corpus duplicate/contradiction drift accrues slowly;
# compile-wiki reconciles WITHIN a batch, this catches tension between articles
# written weeks apart). Same cost gate as hygiene: a free deterministic detector
# (tools/wiki-audit.py) runs first and only launches an LLM actuator session if a
# non-dismissed finding exists, so a clean/adjudicated corpus costs ~zero tokens.
Register-WikiCronWeekly "wiki-audit" "C:\AI Projects\wiki\tools\wiki-audit-cron.ps1" "Tuesday" "8am"

# wiki-brief is DAILY (morning) and DETERMINISTIC (pure Python + a Telegram POST;
# NO Claude session - zero tokens). It pushes the active-recall daily brief (what
# changed / superseded / open tensions / corpus gaps / low-confidence / ghost
# candidates / resurfaced notes) to Telegram and git-commits the artifacts. It also
# DRIVES wiki-resurface.py, so the spaced-recall anti-repeat state advances exactly
# once per brief (no separate resurface schedule, by design).
Register-WikiCronDaily "wiki-brief" "C:\AI Projects\wiki\tools\wiki-brief-cron.ps1" "7am"

Write-Host ""
Write-Host "Verify:" -ForegroundColor Cyan
Write-Host "  Get-ScheduledTask -TaskName wiki-cron, poll-notebooklm, claude-blog-poll | Select TaskName, State"
Write-Host ""
Write-Host "poll-notebooklm exits immediately until config\approved-notebooks.yaml"
Write-Host "has auto_poll notebooks (it does), so it is safe to run now."
