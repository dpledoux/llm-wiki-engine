# poll-youtube.ps1 - deterministic YouTube-channel watcher (zero LLM tokens).
# Reads config/youtube-channels.yaml and, for each channel, finds NEW uploads
# within max_age_days via TWO passes, then fetches the transcript (yt-dlp
# auto-subs), cleans it, and drops a frontmatter'd .md into raw/_inbox/ for
# compile-wiki:
#   1. RSS pass    - the channel uploads RSS (fast, but YouTube caps it at the 15
#                    most-recent uploads; a high-velocity channel's RSS window is
#                    only ~1 week deep, so RSS alone NEVER reaches a backlog).
#   2. Uploads pass- enumerates the channel's full uploads list (yt-dlp
#                    --flat-playlist, newest-first), skips already-seen ids with
#                    zero network, date-probes each not-seen id, deposits those
#                    within max_age_days, and early-breaks once it crosses the age
#                    window. THIS is what actually honors max_age_days (RSS can't).
# The seen ledger dedups across both passes, so nothing is deposited twice.
# ASCII-only (PS 5.1 safe). Fail-soft: one bad video/channel never aborts the rest.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File poll-youtube.ps1                 # live
#   powershell -NoProfile -ExecutionPolicy Bypass -File poll-youtube.ps1 -DryRun         # report only
#   ... -Limit 20         # cap deposits this run (0 = unlimited)
#   ... -MaxAgeDays 365   # override config max_age_days for a one-time deeper sweep

[CmdletBinding()]
param(
    [switch]$DryRun,
    [int]$Limit = 0,
    [int]$MaxAgeDays = 0
)

$ErrorActionPreference = 'Stop'
# yt-dlp emits UTF-8; PS 5.1 otherwise decodes captured native stdout with the OEM
# codepage and mangles em-dashes / accented names in titles. Force UTF-8 capture.
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$wiki      = 'C:\AI Projects\wiki'
$cfgPath   = Join-Path $wiki 'config\youtube-channels.yaml'
$seenPath  = Join-Path $wiki 'config\youtube-seen.txt'
$inbox     = Join-Path $wiki 'raw\_inbox'
$logPath   = Join-Path $wiki 'compiled\.compile-log.md'
$usagePath = Join-Path $wiki 'compiled\.usage-ledger.jsonl'

$ytdlp = (Get-Command yt-dlp -ErrorAction SilentlyContinue).Source
if (-not $ytdlp) { $ytdlp = "$env:USERPROFILE\AppData\Local\Microsoft\WinGet\Links\yt-dlp.exe" }

$start = Get-Date

# --- parse watchlist (fixed-shape YAML; PS 5.1 has no YAML module) ---
$maxAgeDays = 180
$channels = @()
$cur = $null
foreach ($line in (Get-Content -LiteralPath $cfgPath)) {
    if ($line -match '^\s*max_age_days:\s*(\d+)') { $maxAgeDays = [int]$matches[1]; continue }
    if ($line -match '^\s*-\s*name:\s*"?([^"]+?)"?\s*$') {
        if ($cur) { $channels += $cur }
        $cur = [ordered]@{ name = $matches[1].Trim(); channel_id = ''; target_folder = '' }
        continue
    }
    if ($cur -and $line -match '^\s*channel_id:\s*"?([^"]+?)"?\s*$')    { $cur.channel_id = $matches[1].Trim(); continue }
    if ($cur -and $line -match '^\s*target_folder:\s*"?([^"]+?)"?\s*$') { $cur.target_folder = $matches[1].Trim(); continue }
}
if ($cur) { $channels += $cur }
if ($MaxAgeDays -gt 0) { $maxAgeDays = $MaxAgeDays }

# --- load seen ledger ---
$seen = New-Object System.Collections.Generic.HashSet[string]
if (Test-Path -LiteralPath $seenPath) {
    foreach ($id in (Get-Content -LiteralPath $seenPath)) { $t = $id.Trim(); if ($t) { [void]$seen.Add($t) } }
}

if (-not (Test-Path -LiteralPath $inbox)) { New-Item -ItemType Directory -Path $inbox -Force | Out-Null }

$cutoff = (Get-Date).AddDays(-$maxAgeDays)
$deposited = 0; $skippedSeen = 0; $skippedOld = 0; $noCaps = 0; $errors = 0
$tmpRoot = Join-Path $env:TEMP ('ytpoll_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null

function Clean-Srt([string]$srtPath) {
    $out = New-Object System.Collections.Generic.List[string]
    $last = ''
    foreach ($l in (Get-Content -LiteralPath $srtPath -Encoding UTF8)) {
        $t = $l.Trim()
        if ($t -eq '') { continue }
        if ($t -match '^\d+$') { continue }
        if ($t -match '^\d{2}:\d{2}:\d{2}[\.,]\d{3}\s*-->') { continue }
        $t = ($t -replace '<[^>]+>', '') -replace '&nbsp;', ' '
        $t = $t.Trim()
        if ($t -eq '' -or $t -eq $last) { continue }
        $out.Add($t); $last = $t
    }
    return ($out -join "`n")
}

# --- prompt-injection scan (G9): load the SINGLE shared pattern source; stamp a
#     `injection_scan:` flag so compile-wiki treats flagged bodies as untrusted data.
$injPatternFile = Join-Path $wiki 'config\injection-patterns.txt'
$injPatterns = @()
if (Test-Path -LiteralPath $injPatternFile) {
    foreach ($pl in (Get-Content -LiteralPath $injPatternFile)) {
        $p = $pl.Trim()
        if ($p -and -not $p.StartsWith('#')) { $injPatterns += $p }
    }
}
function Get-InjectionScan([string]$text) {
    $n = 0
    foreach ($pat in $injPatterns) {
        try { if ([regex]::IsMatch($text, $pat, 'IgnoreCase')) { $n++ } } catch {}
    }
    if ($n -gt 0) { return "flagged:$n" } else { return 'clean' }
}

# --- metadata-only upload-date probe (no subtitle download; used by the uploads
#     pass to age-filter a not-seen id before paying for the transcript). ---
function Get-UploadDate([string]$vid) {
    try {
        $raw = & $ytdlp --no-warnings --skip-download --print "%(upload_date)s" "https://www.youtube.com/watch?v=$vid" 2>$null
        $d = ([string]($raw | Select-Object -First 1)).Trim()
        if ($d -match '^\d{8}$') { return [datetime]::ParseExact($d, 'yyyyMMdd', $null) }
    } catch {}
    return $null
}

# --- shared deposit: fetch transcript, clean, write frontmatter'd .md to _inbox,
#     append to the seen ledger. Returns 'deposited' | 'nocaps' | 'dryrun'.
#     Counters are owned by the caller (returns a status; caller tallies). ---
function Invoke-Deposit($ch, [string]$vid, [string]$title, $pub) {
    if ($DryRun) {
        Write-Host "  [WOULD DEPOSIT] $vid | $($ch.name) | $title"
        [void]$seen.Add($vid)
        return 'dryrun'
    }
    $url = "https://www.youtube.com/watch?v=$vid"
    & $ytdlp --skip-download --write-auto-subs --write-subs --sub-langs "en.*" --convert-subs srt --no-warnings -o (Join-Path $tmpRoot '%(id)s.%(ext)s') $url *> $null
    $srt = Get-ChildItem -LiteralPath $tmpRoot -Filter "$vid*.srt" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $srt) { Write-Host "  [no captions] $vid | $title"; return 'nocaps' }
    $body = Clean-Srt $srt.FullName
    if (-not $body) { return 'nocaps' }

    $pubStr = if ($pub) { $pub.ToString('yyyy-MM-dd') } else { '' }
    $safeTitle = $title -replace '"', "'"
    $fm = @(
        '---'
        'source: youtube-direct'
        ('channel: "' + $ch.name + '"')
        ('video_id: ' + $vid)
        ('title: "' + $safeTitle + '"')
        ('url: https://www.youtube.com/watch?v=' + $vid)
        'type: youtube'
        ('captured: ' + (Get-Date).ToString('yyyy-MM-dd'))
        ('published: ' + $pubStr)
        ('target_folder: ' + $ch.target_folder)
        ('injection_scan: ' + (Get-InjectionScan $body))
        '---'
        ''
        ('# ' + $title)
        ''
        $body
    ) -join "`n"

    Set-Content -LiteralPath (Join-Path $inbox "youtube-$vid.md") -Value $fm -Encoding UTF8
    Add-Content -LiteralPath $seenPath -Value $vid -Encoding ascii
    [void]$seen.Add($vid)
    Write-Host "  [deposited] $vid | $($ch.name) | $title"
    return 'deposited'
}

foreach ($ch in $channels) {
    if (-not $ch.channel_id) { continue }

    # --- pass 1: RSS (fast path for the most-recent <=15 uploads) ---
    try {
        $rss  = "https://www.youtube.com/feeds/videos.xml?channel_id=$($ch.channel_id)"
        $resp = Invoke-WebRequest -Uri $rss -UseBasicParsing -TimeoutSec 30
        [xml]$xml = $resp.Content
        foreach ($entry in $xml.feed.entry) {
            try {
                $vid = [string]$entry.videoId
                if (-not $vid -and $entry.id -match 'video:([A-Za-z0-9_-]{11})') { $vid = $matches[1] }
                if (-not $vid) { continue }
                $title = [string]$entry.title
                $pub = $null; try { $pub = [datetime]$entry.published } catch {}
                if ($pub -and $pub -lt $cutoff) { $skippedOld++; continue }
                if ($seen.Contains($vid)) { $skippedSeen++; continue }
                if ($Limit -gt 0 -and $deposited -ge $Limit) { break }

                $res = Invoke-Deposit $ch $vid $title $pub
                switch ($res) { 'deposited' { $deposited++ } 'dryrun' { $deposited++ } 'nocaps' { $noCaps++ } }
            } catch { $errors++; Write-Host "  [err video] $($_.Exception.Message)" }
        }
    } catch { $errors++; Write-Host "  [err rss $($ch.name)] $($_.Exception.Message)" }

    # --- pass 2: uploads enumeration (the backfill the 15-entry RSS window can't reach) ---
    if ($Limit -le 0 -or $deposited -lt $Limit) {
        try {
            $videosUrl = "https://www.youtube.com/channel/$($ch.channel_id)/videos"
            $rows = & $ytdlp --no-warnings --flat-playlist --print "%(id)s|=|%(upload_date)s|=|%(title)s" $videosUrl 2>$null
            $consecutiveOld = 0
            foreach ($row in $rows) {
                try {
                    $parts = ([string]$row).Split([string[]]@('|=|'), [System.StringSplitOptions]::None)
                    $vid = $parts[0].Trim()
                    if ($vid.Length -ne 11) { continue }
                    if ($seen.Contains($vid)) { $skippedSeen++; continue }   # zero-network skip
                    if ($Limit -gt 0 -and $deposited -ge $Limit) { break }

                    # date: prefer the flat field when present, else a metadata-only probe.
                    $pub = $null
                    if ($parts.Count -ge 2 -and $parts[1].Trim() -match '^\d{8}$') {
                        $pub = [datetime]::ParseExact($parts[1].Trim(), 'yyyyMMdd', $null)
                    } else {
                        $pub = Get-UploadDate $vid
                    }
                    if ($pub -and $pub -lt $cutoff) {
                        $skippedOld++; $consecutiveOld++
                        if ($consecutiveOld -ge 5) { break }   # reverse-chron: past the age window
                        continue
                    }
                    $consecutiveOld = 0

                    $title = if ($parts.Count -ge 3 -and $parts[2].Trim()) { $parts[2].Trim() } else { $vid }
                    $res = Invoke-Deposit $ch $vid $title $pub
                    switch ($res) { 'deposited' { $deposited++ } 'dryrun' { $deposited++ } 'nocaps' { $noCaps++ } }
                } catch { $errors++; Write-Host "  [err upload row] $($_.Exception.Message)" }
            }
        } catch { $errors++; Write-Host "  [err uploads $($ch.name)] $($_.Exception.Message)" }
    }
}

try { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}

$dur  = [int]((Get-Date) - $start).TotalSeconds
$mode = if ($DryRun) { 'dryrun' } else { 'live' }
$summary = "- $((Get-Date).ToString('yyyy-MM-dd HH:mm')) :: poll-youtube ($mode): deposited $deposited, skipped-seen $skippedSeen, skipped-old $skippedOld, no-captions $noCaps, errors $errors"
if (-not $DryRun) {
    Add-Content -LiteralPath $logPath -Value $summary -Encoding UTF8
    $usage = '{"ts":"' + (Get-Date).ToString('o') + '","job":"poll-youtube","sessions":0,"duration_s":' + $dur + ',"items":' + $deposited + ',"errors":' + $errors + '}'
    Add-Content -LiteralPath $usagePath -Value $usage -Encoding ascii
}
Write-Host $summary
