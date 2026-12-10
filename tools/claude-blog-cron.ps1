# claude-blog-cron.ps1 - deterministic claude.com/blog watcher (zero LLM tokens).
# Was a headless `claude -p` session; now pure PowerShell + Invoke-WebRequest, matching
# the poll-youtube deterministic pattern: fetch + stage to raw/_inbox/, and let
# compile-wiki do the synthesis (the only step that needs intelligence).
# Detection: the /blog index (regex /blog/<slug>). claude.com has NO blog RSS
# (/blog/rss.xml = 404) and sitemap.xml is the site map, so the index is the source.
# Dedup: the slug ledger PLUS already-compiled raw files (the ledger is known-incomplete).
# poll-claude-blog/SKILL.md is retained for the rare full-archive BACKFILL only.
# ASCII-only (PS 5.1 safe). Fail-soft: one bad post never aborts the rest.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File claude-blog-cron.ps1            # live
#   powershell -NoProfile -ExecutionPolicy Bypass -File claude-blog-cron.ps1 -DryRun    # report only
#   ... -Limit 1     # cap deposits this run (0 = unlimited)
#
# Register via tools\register-crons.ps1

[CmdletBinding()]
param([switch]$DryRun, [int]$Limit = 0)

$ErrorActionPreference = 'Stop'
$wiki      = 'C:\AI Projects\wiki'
$seenPath  = Join-Path $wiki 'config\claude-blog-seen.txt'
$rawDir    = Join-Path $wiki 'raw\research\anthropic\claude-blog'
$inbox     = Join-Path $wiki 'raw\_inbox'
$logPath   = Join-Path $wiki 'compiled\.compile-log.md'
$usagePath = Join-Path $wiki 'compiled\.usage-ledger.jsonl'
$index     = 'https://claude.com/blog'
$exclude   = @('category','tag','tags','author','authors','page','rss')

$start = Get-Date

$seen = New-Object System.Collections.Generic.HashSet[string]
if (Test-Path -LiteralPath $seenPath) {
    foreach ($s in (Get-Content -LiteralPath $seenPath)) { $t = $s.Trim(); if ($t) { [void]$seen.Add($t) } }
}

function Strip-Html([string]$h) {
    $h = [regex]::Replace($h, '(?s)<script.*?</script>', ' ')
    $h = [regex]::Replace($h, '(?s)<style.*?</style>', ' ')
    $h = [regex]::Replace($h, '(?s)<!--.*?-->', ' ')
    $h = $h -replace '<[^>]+>', ' '
    $h = $h -replace '&nbsp;', ' ' -replace '&amp;', '&' -replace '&lt;', '<' -replace '&gt;', '>' -replace '&quot;', '"' -replace '&#39;', "'" -replace '&#x27;', "'"
    $h = [regex]::Replace($h, '[ \t]+', ' ')
    $h = [regex]::Replace($h, '(\s*\r?\n\s*){2,}', "`n`n")
    return $h.Trim()
}
function Meta([string]$h, [string]$pat) { if ($h -match $pat) { return $matches[1].Trim() } return '' }

# --- prompt-injection scan (G9): SINGLE shared pattern source; stamp `injection_scan:`. ---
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

if (-not (Test-Path -LiteralPath $inbox)) { New-Item -ItemType Directory -Path $inbox -Force | Out-Null }

try {
    $idxHtml = (Invoke-WebRequest -Uri $index -UseBasicParsing -TimeoutSec 30).Content
} catch {
    Write-Host "[err index] $($_.Exception.Message)"; return
}
$slugs = [regex]::Matches($idxHtml, '/blog/([a-z0-9][a-z0-9-]+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique

$deposited = 0; $skipped = 0; $errors = 0
foreach ($slug in $slugs) {
    try {
        if ($exclude -contains $slug) { continue }
        if ($seen.Contains($slug) -or (Test-Path -LiteralPath (Join-Path $rawDir "claude-blog-$slug.md"))) { $skipped++; continue }
        if ($Limit -gt 0 -and $deposited -ge $Limit) { break }

        if ($DryRun) { Write-Host "  [WOULD DEPOSIT] $slug"; [void]$seen.Add($slug); $deposited++; continue }

        $url  = "$index/$slug"
        $html = (Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30).Content
        $title = Meta $html '<meta property="og:title" content="([^"]+)"'
        if (-not $title) { $title = Meta $html '<title>([^<]+)</title>' }
        $title = ($title -split '\s\|\s')[0].Trim()
        if (-not $title) { $title = $slug }
        $desc = Meta $html '<meta name="description" content="([^"]+)"'
        if (-not $desc) { $desc = Meta $html '<meta property="og:description" content="([^"]+)"' }
        $pub  = Meta $html '<meta property="article:published_time" content="([0-9]{4}-[0-9]{2}-[0-9]{2})'
        $body = Strip-Html $html

        $safeTitle = $title -replace '"', "'"
        $safeDesc  = $desc  -replace '"', "'"
        $fm = @(
            '---'
            ('title: "' + $safeTitle + '"')
            ('source: "' + $url + '"')
            ('published: ' + $pub)
            ('created: ' + (Get-Date).ToString('yyyy-MM-dd'))
            ('description: "' + $safeDesc + '"')
            'target_folder: raw/research/anthropic/claude-blog'
            ('injection_scan: ' + (Get-InjectionScan $body))
            'tags:'
            '  - clippings'
            '  - claude-blog'
            '---'
            ''
            ('# ' + $title)
            ''
            $body
        ) -join "`n"

        Set-Content -LiteralPath (Join-Path $inbox "claude-blog-$slug.md") -Value $fm -Encoding UTF8
        Add-Content -LiteralPath $seenPath -Value $slug -Encoding ascii
        [void]$seen.Add($slug)
        $deposited++
        Write-Host "  [deposited] $slug | $title"
    } catch { $errors++; Write-Host "  [err $slug] $($_.Exception.Message)" }
}

$dur  = [int]((Get-Date) - $start).TotalSeconds
$mode = if ($DryRun) { 'dryrun' } else { 'live' }
$summary = "- $((Get-Date).ToString('yyyy-MM-dd HH:mm')) :: claude-blog (deterministic, $mode): deposited $deposited, skipped $skipped, errors $errors"
if (-not $DryRun) {
    Add-Content -LiteralPath $logPath -Value $summary -Encoding UTF8
    $usage = '{"ts":"' + (Get-Date).ToString('o') + '","job":"claude-blog","sessions":0,"duration_s":' + $dur + ',"items":' + $deposited + ',"errors":' + $errors + '}'
    Add-Content -LiteralPath $usagePath -Value $usage -Encoding ascii
}
Write-Host $summary
