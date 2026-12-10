# coverage-map.ps1 - deterministic corpus coverage/balance map (zero LLM tokens).
# Source-discovery plan (plans/2026-06-05-wiki-source-discovery.html) P1: the wiki's
# self-awareness substrate. Walks compiled/, buckets articles into the four frontier
# pillars (AI / product / design / engineering), reports freshness + thin/empty spots,
# and emits a gap action-feed for the frontier-scan + discovery loop.
# Output: compiled/.coverage-map.md (re-runnable; no tokens). ASCII-only (PS 5.1 safe).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File coverage-map.ps1

$ErrorActionPreference = 'Stop'
$wiki     = 'C:\AI Projects\wiki'
$compiled = Join-Path $wiki 'compiled'
$outPath  = Join-Path $compiled '.coverage-map.md'

$pillars = 'ai','product','design','engineering'
$kw = @{
  ai          = 'ai|llm|agent|model|prompt|rag|inference|claude|gpt|anthropic|openai|eval'
  product     = 'product|roadmap|growth|market|launch|pricing|founder|startup|user research|pm interview'
  design      = 'design|ux|ui|figma|typography|layout|wireframe|visual|brand|prototype'
  engineering = 'engineering|coding|typescript|javascript|python|devops|refactor|architecture|api|build system|testing|debug'
}

$now = Get-Date
$byPillar = @{}; foreach ($p in $pillars) { $byPillar[$p] = 0 }
$unclassified = 0
$byFolder = @{}
$fresh30 = 0; $fresh90 = 0; $total = 0; $lowConf = 0

Get-ChildItem -Path $compiled -Recurse -File -Filter *.md | Where-Object { $_.Name -notlike '.*' } | ForEach-Object {
  $rel = $_.FullName.Substring($compiled.Length + 1)
  if ($rel -match '^domains[\\/]real-estate') { return }   # domain KB, not a general pillar

  $total++
  $top = ($rel -split '[\\/]')[0]
  if (-not $byFolder.ContainsKey($top)) { $byFolder[$top] = 0 }
  $byFolder[$top]++

  $c = Get-Content -LiteralPath $_.FullName -Raw
  $head = ($c.Substring(0, [Math]::Min(1400, $c.Length))).ToLower()

  $best = ''; $bestScore = 0
  foreach ($p in $pillars) {
    $score = ([regex]::Matches($head, $kw[$p])).Count
    if ($rel.ToLower() -match "domains[\\/]$p") { $score += 5 }
    if ($p -eq 'ai' -and $rel.ToLower() -match 'ai-agents') { $score += 5 }
    if ($score -gt $bestScore) { $bestScore = $score; $best = $p }
  }
  if ($best -and $bestScore -gt 0) { $byPillar[$best]++ } else { $unclassified++ }

  if ($c -match '(?im)^last_compiled:\s*(\d{4}-\d{2}-\d{2})') {
    try { $d = [datetime]$matches[1]; if (($now - $d).Days -le 30) { $fresh30++ }; if (($now - $d).Days -le 90) { $fresh90++ } } catch {}
  }
  if ($c -match '(?im)^confidence:\s*(Low|Med)') { $lowConf++ }
}

$denom = [Math]::Max(1, (($pillars | ForEach-Object { $byPillar[$_] }) | Measure-Object -Sum).Sum)

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# Coverage map - wiki corpus balance")
$lines.Add("")
$lines.Add("_Generated $($now.ToString('yyyy-MM-dd HH:mm')) by tools/coverage-map.ps1 (deterministic, zero-token). General/frontier wiki only - domain KBs (real-estate) excluded._")
$lines.Add("")
$lines.Add("Total general articles: **$total**  |  fresh <=30d: $fresh30  |  <=90d: $fresh90  |  low/med confidence: $lowConf")
$lines.Add("")
$lines.Add("## Four-pillar balance (the frontier north star)")
$lines.Add("| Pillar | Articles | Share | Signal |")
$lines.Add("|---|---|---|---|")
foreach ($p in $pillars) {
  $n = $byPillar[$p]; $pct = [Math]::Round(100.0 * $n / $denom, 1)
  $signal = if ($n -eq 0) { 'EMPTY - top gap' } elseif ($pct -lt 12) { 'THIN - candidate gap' } else { 'ok' }
  $lines.Add("| $p | $n | $pct% | $signal |")
}
$lines.Add("| (unclassified) | $unclassified | - | - |")
$lines.Add("")
$lines.Add("## By top-level folder")
$lines.Add("| Folder | Articles |")
$lines.Add("|---|---|")
foreach ($k in ($byFolder.Keys | Sort-Object)) { $lines.Add("| $k | $($byFolder[$k]) |") }
$lines.Add("")
$lines.Add("## Gaps (action feed for frontier-scan / discovery)")
$thin = $pillars | Where-Object { $byPillar[$_] -eq 0 -or (100.0 * $byPillar[$_] / $denom) -lt 12 }
if ($thin) { foreach ($p in $thin) { $lines.Add("- **$p** is under-covered ($($byPillar[$p]) articles) -> prioritize frontier-scan + source discovery here.") } }
else { $lines.Add("- pillars roughly balanced; none below 12%.") }

Set-Content -LiteralPath $outPath -Value ($lines -join "`n") -Encoding UTF8
Write-Host ($lines -join "`n")
