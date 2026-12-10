param(
  [Parameter(Position = 0, Mandatory = $true)]
  [string]$Query,
  [int]$Top = 5
)

$wiki = "C:\AI Projects\wiki"
$compiled = Join-Path $wiki "compiled"

if (-not (Test-Path $compiled)) {
  Write-Output "No compiled wiki found. Run compile-wiki first."
  exit 0
}

$terms = @($Query.ToLower() -split '\W+' | Where-Object { $_.Length -gt 2 })
if ($terms.Count -eq 0) { $terms = @($Query.ToLower()) }

# Split a compiled article into prose sections keyed by their nearest ## heading.
# Frontmatter and the single # title line are stripped; text before the first ##
# is the "(intro)" section. Used to locate the matched passage (G4 context window).
function Split-WikiSections {
  param([string[]]$Lines)
  $sections = New-Object System.Collections.ArrayList
  $heading = '(intro)'
  $buf = New-Object System.Collections.ArrayList
  $inFront = $false
  for ($i = 0; $i -lt $Lines.Count; $i++) {
    $ln = $Lines[$i]
    if ($i -eq 0 -and $ln.Trim() -eq '---') { $inFront = $true; continue }
    if ($inFront) { if ($ln.Trim() -eq '---') { $inFront = $false }; continue }
    if ($ln -match '^#\s+') { continue }
    if ($ln -match '^#{2,}\s+(.*)') {
      [void]$sections.Add([PSCustomObject]@{ Heading = $heading; Text = ($buf -join "`n") })
      $heading = ($Matches[1]).Trim()
      $buf = New-Object System.Collections.ArrayList
      continue
    }
    [void]$buf.Add($ln)
  }
  [void]$sections.Add([PSCustomObject]@{ Heading = $heading; Text = ($buf -join "`n") })
  return $sections
}

# Count total occurrences of every query term in a string (case-insensitive).
function Measure-TermHits {
  param([string]$Text, [string[]]$Terms)
  if (-not $Text) { return 0 }
  $low = $Text.ToLower()
  $n = 0
  foreach ($t in $Terms) {
    $n += ([regex]::Matches($low, [regex]::Escape($t))).Count
  }
  return $n
}

# Trim a passage to a single clean window (collapse whitespace, cap length on a
# word boundary). Keeps per-result token cost at/below the old one-line summary.
function Get-Window {
  param([string]$Text, [int]$Max = 220)
  if (-not $Text) { return "" }
  $s = ($Text -replace '\s+', ' ').Trim()
  if ($s.Length -le $Max) { return $s }
  $cut = $s.Substring(0, $Max)
  $sp = $cut.LastIndexOf(' ')
  if ($sp -gt 60) { $cut = $cut.Substring(0, $sp) }
  return ($cut.TrimEnd() + " ...")
}

$results = @()
# Exclude index.md and dot-prefixed meta files (.compile-log, .hygiene-report,
# .daily-brief, etc.) -- they are machinery, not knowledge articles.
$files = Get-ChildItem $compiled -Recurse -File -Filter *.md | Where-Object { $_.Name -ne "index.md" -and -not $_.Name.StartsWith(".") }

foreach ($f in $files) {
  $content = Get-Content $f.FullName -Raw -Encoding UTF8
  if (-not $content) { continue }
  $lower = $content.ToLower()
  $lines = $content -split "`n"
  $titleLine = $lines | Where-Object { $_ -match '^#\s' } | Select-Object -First 1
  $title = if ($titleLine) { $titleLine -replace '^#\s*', '' } else { $f.BaseName }
  $titleLower = $title.ToLower()
  $headers = ($lines | Where-Object { $_ -match '^#{2,}\s' }) -join " "
  $headersLower = $headers.ToLower()
  $linksText = (([regex]::Matches($content, '\[\[([^\]]+)\]\]')) | ForEach-Object { $_.Groups[1].Value }) -join " "
  $linksLower = $linksText.ToLower()

  # scoring: preserved title*3 / headers*2 / body*1 + backlink bonus, plus links*2 (new field)
  $score = 0.0
  foreach ($t in $terms) {
    $esc = [regex]::Escape($t)
    $score += ([regex]::Matches($titleLower, $esc)).Count * 3
    $score += ([regex]::Matches($headersLower, $esc)).Count * 2
    $score += ([regex]::Matches($linksLower, $esc)).Count * 2
    $score += ([regex]::Matches($lower, $esc)).Count
  }
  $backlinks = ([regex]::Matches($content, '\[\[')).Count
  $bonus = [Math]::Min($backlinks, 5) * 0.5
  $score += $bonus

  if ($score -gt 0) {
    $rel = $f.FullName.Substring($wiki.Length + 1)

    # which fields matched (prose body detected from sections, excluding title/headings)
    $sections = Split-WikiSections -Lines $lines
    $bodyProse = ($sections | ForEach-Object { $_.Text }) -join "`n"
    $matched = @()
    if ((Measure-TermHits $titleLower $terms) -gt 0) { $matched += 'title' }
    if ((Measure-TermHits $headersLower $terms) -gt 0) { $matched += 'headings' }
    if ((Measure-TermHits $bodyProse $terms) -gt 0) { $matched += 'body' }
    if ((Measure-TermHits $linksLower $terms) -gt 0) { $matched += 'links' }
    if ($matched.Count -eq 0) { $matched += 'title' }

    # best-matching section, then best line within it -> the real passage window.
    # Skip the trailing boilerplate (Sources/Related): link-dense, wins on raw term
    # count but is navigation, not prose. Only fall back to it if nothing else hit.
    $boiler = @('sources', 'related')
    $candidates = $sections | Where-Object { $boiler -notcontains $_.Heading.ToLower() }
    if (-not $candidates) { $candidates = $sections }
    $bestSection = $null
    $bestSectionHits = -1
    foreach ($sec in $candidates) {
      $h = Measure-TermHits $sec.Text $terms
      if ($h -gt $bestSectionHits) { $bestSectionHits = $h; $bestSection = $sec }
    }
    $passage = ""
    $heading = ""
    if ($bestSection -and $bestSectionHits -gt 0) {
      $heading = $bestSection.Heading
      $bestLine = ""
      $bestLineHits = -1
      foreach ($bl in ($bestSection.Text -split "`n")) {
        if ($bl -notmatch '\S') { continue }
        $h = Measure-TermHits $bl $terms
        if ($h -gt $bestLineHits) { $bestLineHits = $h; $bestLine = $bl }
      }
      $passage = Get-Window $bestLine
    }
    else {
      # title/heading/link-only match: fall back to the intro's first real line
      $introSec = $sections | Where-Object { $_.Heading -eq '(intro)' } | Select-Object -First 1
      if ($introSec) {
        $fl = ($introSec.Text -split "`n" | Where-Object { $_ -match '\S' } | Select-Object -First 1)
        $heading = '(intro)'
        $passage = Get-Window $fl
      }
    }

    $results += [PSCustomObject]@{
      Score   = [Math]::Round($score, 1)
      Title   = $title
      Path    = $rel
      Fields  = ($matched -join ', ')
      Heading = $heading
      Passage = $passage
    }
  }
}

$ranked = @($results | Sort-Object Score -Descending | Select-Object -First $Top)
$total = @($results).Count

# Demand-side gap sensor (source-discovery P3): log every query + whether the corpus
# answered it well. A zero-result or low-top-score query is a demand-driven gap candidate
# that the frontier-scan / discovery loop consumes. Deterministic, zero-token, fail-soft.
try {
  $topScore = if ($ranked.Count -gt 0) { [double]$ranked[0].Score } else { 0 }
  $isGap = ($ranked.Count -eq 0) -or ($topScore -lt 5)
  $q = ($Query -replace '\\', '/') -replace '"', "'"
  $entry = '{"ts":"' + (Get-Date).ToString('o') + '","query":"' + $q + '","top_score":' + $topScore + ',"results":' + $ranked.Count + ',"gap":' + $isGap.ToString().ToLower() + '}'
  Add-Content -LiteralPath (Join-Path $compiled '.demand-log.jsonl') -Value $entry -Encoding ascii
} catch {}

if ($ranked.Count -eq 0) {
  Write-Output "No wiki matches for: $Query"
  Write-Output "help: fall back to web search, then file findings to raw/research/ (wiki may be sparse)"
  exit 0
}

Write-Output "wiki-search: $($ranked.Count) of $total matches for: $Query"
Write-Output "--------------------------------------------------"
foreach ($r in $ranked) {
  Write-Output ""
  Write-Output "[$($r.Score)] $($r.Title)"
  Write-Output "  $($r.Path)"
  Write-Output "  fields: $($r.Fields)"
  if ($r.Passage) {
    $hd = if ($r.Heading -and $r.Heading -ne '(intro)') { $r.Heading } else { 'intro' }
    Write-Output "  > [$hd] $($r.Passage)"
  }
}

Write-Output ""
Write-Output "help: read the top path above for the full article"
if ($total -gt $ranked.Count) {
  Write-Output "help: re-run with -Top $total to see all $total matches"
}
