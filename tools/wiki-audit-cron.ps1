# wiki-audit-cron.ps1
# Weekly standing tension sweep (cross-corpus duplicates + contradictions).
# Twin of wiki-hygiene-cron.ps1, same cost gate.
#
# COST GATE: first runs the deterministic detector (tools/wiki-audit.py), which
# spends NO LLM tokens. Only if it finds a non-dismissed finding (exit 1) does this
# launch a detached Claude Code session running the wiki-audit skill to ACT on the
# report (route each finding into the epistemics actuator). A clean (and fully
# adjudicated) corpus costs ~zero -- every detached session draws the shared
# Claude subscription pool.
#
# The wiki-audit skill is self-contained in the wiki repo. Claude Code does NOT
# auto-load project skills from the wiki dir in headless (-p) mode, so we point the
# session AT the skill file by absolute path -- same pattern as wiki-hygiene-cron.ps1.
#
# Register via tools\register-crons.ps1

$ErrorActionPreference = "Stop"
$wiki = "C:\AI Projects\wiki"
$logFile = "$wiki\compiled\.compile-log.md"
$skill = "$wiki\.claude\skills\wiki-audit\SKILL.md"
$check = "$wiki\tools\wiki-audit.py"

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'

# 1. deterministic detector (free, no LLM)
Set-Location $wiki
& python $check
$code = $LASTEXITCODE

if ($code -eq 0) {
  Add-Content -Path $logFile -Value "- $stamp :: wiki-audit cron: clean (no launch)" -Encoding utf8
  exit 0
}

# 2. findings -> launch the LLM actuator session
Add-Content -Path $logFile -Value "- $stamp :: wiki-audit cron: findings, launching actuator session" -Encoding utf8

$prompt = "Read $skill and execute it. The audit report is already generated at compiled\.audit-report.md. Route each finding into the epistemics actuator (consolidate-additively / cross-link / supersede-with-log / competing-claims / re-verify), or dismiss a false positive by appending its key to compiled\.audit-dismissed.txt. Never destructively merge. Verify, commit, and log."
Start-Process -FilePath "claude" `
  -ArgumentList @("-p", "`"$prompt`"", "--dangerously-skip-permissions") `
  -WorkingDirectory $wiki `
  -WindowStyle Hidden
