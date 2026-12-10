# wiki-hygiene-cron.ps1
# Weekly wiki link-health sweep. Runs on Windows Task Scheduler.
#
# COST GATE: first runs the deterministic detector (tools/wiki-hygiene-check.py),
# which spends NO LLM tokens. Only if it finds issues (exit 1) does this launch a
# detached Claude Code session running the wiki-hygiene skill to act on the report.
# A clean wiki costs ~zero -- important because every detached session draws the
# shared Claude subscription pool.
#
# The wiki-hygiene skill is self-contained in the wiki repo. Claude Code does NOT
# auto-load project skills from the wiki dir in headless (-p) mode, so we point the
# session AT the skill file by absolute path -- same pattern as claude-blog-cron.ps1.
#
# Register via tools\register-crons.ps1

$ErrorActionPreference = "Stop"
$wiki = "C:\AI Projects\wiki"
$logFile = "$wiki\compiled\.compile-log.md"
$skill = "$wiki\.claude\skills\wiki-hygiene\SKILL.md"
$check = "$wiki\tools\wiki-hygiene-check.py"

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'

# 1. deterministic detector (free, no LLM)
Set-Location $wiki
& python $check
$code = $LASTEXITCODE

if ($code -eq 0) {
  Add-Content -Path $logFile -Value "- $stamp :: wiki-hygiene cron: clean (no launch)" -Encoding utf8
  exit 0
}

# 2. issues found -> launch the LLM fixer session
Add-Content -Path $logFile -Value "- $stamp :: wiki-hygiene cron: issues found, launching fix session" -Encoding utf8

$prompt = "Read $skill and execute it. The hygiene report is already generated at compiled\.hygiene-report.md. Auto-fix the orphan-source backlinks (additive only), triage the ghost links per the skill rules, verify clean, commit, and log."
Start-Process -FilePath "claude" `
  -ArgumentList @("-p", "`"$prompt`"", "--dangerously-skip-permissions") `
  -WorkingDirectory $wiki `
  -WindowStyle Hidden
