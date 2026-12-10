# poll-notebooklm-cron.ps1
# Launches a detached Claude Code session running the poll-notebooklm skill.
# Runs on Windows Task Scheduler every 30 min.
#
# Register via tools\register-crons.ps1

$ErrorActionPreference = "Stop"
$wiki = "C:\AI Projects\wiki"
$config = "$wiki\config\approved-notebooks.yaml"
$logFile = "$wiki\compiled\.compile-log.md"

# Skip entirely if no approved notebooks configured (avoid waking the model for nothing)
$cfg = Get-Content $config -Raw
if ($cfg -match '(?m)^notebooks:\s*\[\s*\]') {
  exit 0
}
if ($cfg -notmatch 'auto_poll:\s*true') {
  exit 0
}

Add-Content -Path $logFile -Value "- $(Get-Date -Format 'yyyy-MM-dd HH:mm') :: poll-notebooklm cron firing" -Encoding utf8

$prompt = "Read and follow the instructions in C:\AI Projects\wiki\.claude\skills\poll-notebooklm\SKILL.md (headless wiki-dir sessions do not auto-load wiki/.claude/skills, so read it by absolute path). Check approved notebooks for new sources, request analysis, export to raw/_inbox/."
Start-Process -FilePath "claude" `
  -ArgumentList @("-p", "`"$prompt`"", "--dangerously-skip-permissions") `
  -WorkingDirectory $wiki `
  -WindowStyle Hidden
