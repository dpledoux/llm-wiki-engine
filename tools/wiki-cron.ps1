# wiki-cron.ps1
# Unattended wiki maintenance. Runs on Windows Task Scheduler every 15 min.
# Routes raw/_inbox/ files, detects new raw/ material, and signals compile-wiki.
#
# This script does the DETERMINISTIC part (routing, change detection, git).
# The LLM compile step is invoked separately via a detached Claude Code session
# (see the launch block at the bottom) because synthesis needs the model.
#
# Register via tools\register-crons.ps1

$ErrorActionPreference = "Stop"
$wiki = "C:\AI Projects\wiki"
$inbox = "$wiki\raw\_inbox"
$logFile = "$wiki\compiled\.compile-log.md"
$stateFile = "$wiki\config\.cron-state.json"

function Write-Log($msg) {
  $line = "- $(Get-Date -Format 'yyyy-MM-dd HH:mm') :: $msg"
  Add-Content -Path $logFile -Value $line -Encoding utf8
}

# 1. Route inbox files by frontmatter target_folder (deterministic)
$routed = 0
if (Test-Path $inbox) {
  Get-ChildItem $inbox -File -Filter *.md | ForEach-Object {
    $content = Get-Content $_.FullName -Raw
    $target = "raw\articles"  # default
    if ($content -match '(?m)^target_folder:\s*["'']?([^"''\r\n]+)') {
      $target = $matches[1].Trim() -replace '/', '\'
    }
    $destDir = "$wiki\$target"
    if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
    Move-Item $_.FullName "$destDir\$($_.Name)" -Force
    $routed++
  }
}

# 2. Determine pending work: raw files NOT yet in the compiled manifest.
#    Manifest tracks which raw files compile-wiki has already synthesized, so
#    a large backlog (e.g. 235 transcripts) drains in bounded batches instead
#    of all-at-once, and nothing is orphaned.
$manifest = "$wiki\compiled\.compiled-manifest.txt"
$done = @{}
if (Test-Path $manifest) {
  # Manifest is UTF-8 (paths can contain non-ASCII, e.g. "patrick-löber.md").
  # Bare Get-Content uses the Win-1252 codepage on PS5.1 and mojibakes those
  # bytes (ö -> Ã¶), so the line never matches the Unicode name Get-ChildItem
  # returns -> the file reads as perpetually "pending" and the cron launches a
  # wasted compile session every tick. Force UTF-8.
  # Normalize backslashes to forward slashes: the manifest is appended by
  # multiple writers (Python finalize, bash, this script) and mixes path
  # styles (e.g. 650 entries use "raw\..." while 45 use "raw/..."). Comparing
  # raw FullName (always backslash on Windows) against an unnormalized manifest
  # makes the forward-slash entries never match -> those N files read as
  # perpetually "pending" and the cron relaunches a wasted compile session
  # every tick. tools/_pending_scan.py normalizes both sides; mirror it here.
  Get-Content $manifest -Encoding utf8 | Where-Object { $_ } | ForEach-Object { $done[$_.Replace('\', '/')] = $true }
}
$pending = 0
Get-ChildItem "$wiki\raw" -Recurse -File -Filter *.md | ForEach-Object {
  $rel = $_.FullName.Substring($wiki.Length + 1).Replace('\', '/')
  if (-not $done.ContainsKey($rel)) { $pending++ }
}

# 3. If nothing routed and nothing pending, exit quietly (no wasted LLM session).
#    The FIRST time the backlog reaches zero, stamp the revert-interval reminder
#    so Donovan knows it is safe to drop the 5-min cadence back to 15 min.
if ($routed -eq 0 -and $pending -eq 0) {
  $flag = "$wiki\.backlog-cleared.flag"
  if (-not (Test-Path $flag)) {
    $now = Get-Date -Format 'yyyy-MM-dd HH:mm'
    Set-Content -LiteralPath $flag -Value $now -Encoding ascii
    $reminder = "$wiki\_REMINDER-revert-cron-interval.md"
    if (Test-Path $reminder) {
      Add-Content -LiteralPath $reminder -Encoding utf8 -Value @"

## BACKLOG CLEARED $now -- ACTION NOW
All raw sources are compiled. Revert wiki-cron 5min -> 15min:
edit tools\register-crons.ps1 (wiki-cron interval 5 -> 15) and re-run it elevated.
"@
    }
    Write-Log "wiki-cron: BACKLOG CLEARED at $now -- reminder stamped, revert 5min->15min"
  }
  exit 0
}

# 3b. LOCK: only one compile session at a time. A batch takes ~8 min and runs
#     detached, so without this a faster cron interval would launch overlapping
#     sessions that race on the manifest and git. The lock stores the compile
#     session PID; if that process is still alive, skip this tick. This makes a
#     short interval (e.g. 5 min) safe: it fires often but only launches when the
#     previous batch has finished, draining the backlog at full back-to-back speed.
$lock = "$wiki\compiled\.compile.lock"
if (Test-Path $lock) {
  $lpid = (Get-Content $lock -Raw).Trim()
  $ageMin = ((Get-Date) - (Get-Item -LiteralPath $lock).LastWriteTime).TotalMinutes
  $alive = $false
  if ($lpid) {
    $p = Get-Process -Id $lpid -ErrorAction SilentlyContinue
    if ($p -and $p.ProcessName -eq "claude") { $alive = $true }
  }
  # Honor the lock only if the process is alive AND it is younger than 30 min
  # (a normal batch is ~8 min; older than 30 means it hung -> reclaim).
  if ($alive -and $ageMin -lt 30) {
    Write-Log "wiki-cron: compile session (pid $lpid) still running, skipping this tick"
    exit 0
  } else {
    Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue  # stale or hung lock
  }
}

Write-Log "wiki-cron: routed $routed inbox files, $pending raw files pending compile"

# 4. Launch detached compile-wiki session (the LLM does synthesis, one batch)
$prompt = "Read and follow the instructions in C:\AI Projects\wiki\.claude\skills\compile-wiki\SKILL.md (headless wiki-dir sessions do not auto-load wiki/.claude/skills, so read it by absolute path). $pending raw files are pending in the manifest. Process the next BATCH (up to 8), synthesize compiled/ articles, append processed paths to compiled/.compiled-manifest.txt, update index.md, lint, and git commit."
$proc = Start-Process -FilePath "claude" `
  -ArgumentList @("-p", "`"$prompt`"", "--dangerously-skip-permissions") `
  -WorkingDirectory $wiki `
  -WindowStyle Hidden -PassThru
Set-Content -LiteralPath $lock -Value $proc.Id -Encoding ascii

Write-Log "wiki-cron: compile session launched"
