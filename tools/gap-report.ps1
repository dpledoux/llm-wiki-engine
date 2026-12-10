# gap-report.ps1 - the discovery engine's prioritized action feed (source-discovery P2).
# Merges the two zero-token gap-sensors - coverage map (supply gaps: thin frontier pillars)
# + demand log (demand gaps: poorly-answered queries) - into ONE prioritized report where
# every gap ends in a concrete fill ACTION (a deep-research run), so no gap is a dead end.
# Refreshes the coverage map first (single source of pillar classification - no duplication).
# Output: compiled/.gap-report.md. Zero LLM tokens. ASCII-only.

$ErrorActionPreference = 'Stop'
$wiki      = 'C:\AI Projects\wiki'
$compiled  = Join-Path $wiki 'compiled'
$covMap    = Join-Path $compiled '.coverage-map.md'
$demandLog = Join-Path $compiled '.demand-log.jsonl'
$outPath   = Join-Path $compiled '.gap-report.md'

# refresh the coverage map first (single source of pillar classification)
try { & (Join-Path $PSScriptRoot 'coverage-map.ps1') | Out-Null } catch {}

# supply gaps: thin/empty pillars from the coverage table
$pillarGaps = @()
if (Test-Path $covMap) {
  foreach ($line in (Get-Content -LiteralPath $covMap)) {
    if ($line -match '^\|\s*(ai|product|design|engineering)\s*\|\s*(\d+)\s*\|\s*([\d.]+)%\s*\|\s*(.+?)\s*\|') {
      if ($matches[4].Trim() -notmatch '^ok') {
        $pillarGaps += [PSCustomObject]@{ pillar = $matches[1]; count = [int]$matches[2]; pct = $matches[3]; signal = $matches[4].Trim() }
      }
    }
  }
}

# demand gaps: poorly-answered queries from the demand log (dedupe by query, keep weakest)
$demandGaps = @{}
if (Test-Path $demandLog) {
  foreach ($l in (Get-Content -LiteralPath $demandLog)) {
    try {
      $o = $l | ConvertFrom-Json
      $score = [double]$o.top_score
      if ($o.gap -eq $true -or $score -lt 8) {
        $k = [string]$o.query
        if (-not $demandGaps.ContainsKey($k) -or $score -lt $demandGaps[$k]) { $demandGaps[$k] = $score }
      }
    } catch {}
  }
}

$now = Get-Date
$L = New-Object System.Collections.Generic.List[string]
$L.Add("# Gap report - what the wiki should go learn next")
$L.Add("")
$L.Add("_Generated $($now.ToString('yyyy-MM-dd HH:mm')) by tools/gap-report.ps1 (deterministic, zero-token)._")
$L.Add("_Merges the coverage map (supply) + demand log (demand). Every gap ends in a fill ACTION (sensor -> actuator)._")
$L.Add("")
$L.Add("## Supply gaps - under-covered frontier pillars (thinnest first)")
if ($pillarGaps.Count) {
  foreach ($g in ($pillarGaps | Sort-Object count)) {
    $L.Add("- **$($g.pillar)** - $($g.count) articles ($($g.pct)%) - $($g.signal)")
    $L.Add("  - FILL: deep-research -> find the most authoritative current sources on '$($g.pillar)' (people, blogs, papers, channels); add the best to the wiki feeds (youtube-channels.yaml / a blog feeder), vetted by the epistemics authority model.")
  }
} else { $L.Add("- pillars balanced; no supply gap.") }
$L.Add("")
$L.Add("## Demand gaps - questions the wiki answered poorly (lowest score first)")
if ($demandGaps.Count) {
  foreach ($q in ($demandGaps.Keys | Sort-Object { $demandGaps[$_] })) {
    $L.Add("- '$q' (top score $($demandGaps[$q]))")
    $L.Add("  - FILL: deep-research -> '$q'; file findings to raw/research/ for compile-wiki to synthesize.")
  }
} else { $L.Add("- none logged yet (the wiki has not been queried much; this populates as wiki-search is used).") }
$L.Add("")
$L.Add("## Closing the loop")
$L.Add("Each gap terminates in a concrete deep-research action (no dead ends). Running an action -> deep-research finds authoritative sources -> raw/research/ -> compile-wiki synthesizes -> the pillar's coverage rises on the next run. A future OPT-IN cron could auto-run the top action on a low cadence (a new standing LLM cost - left MANUAL by default for cost control).")

Set-Content -LiteralPath $outPath -Value ($L -join "`n") -Encoding UTF8
Write-Host ($L -join "`n")
