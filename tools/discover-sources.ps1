# discover-sources.ps1 - corpus-mined authority discovery (source-discovery P4a, deterministic).
# The corpus IS the authority graph: our trusted sources NAME other sources inside the content
# we ingest. This mines those mentions (interview title-guests, @handles, source URLs), weights
# each by the MENTIONER's authority tier x DISTINCT independent mentioners, drops already-followed
# and self-mentions, and ranks candidate NEW sources to consider following.
# Output: compiled/.discovery-candidates.md. Zero LLM tokens. ASCII-only.
# (P4b = LLM prose-name extraction + epistemics vetting; P4c = resolve to a feed + acquire.)

$ErrorActionPreference = 'Stop'
$wiki     = 'C:\AI Projects\wiki'
$rawRoot  = Join-Path $wiki 'raw\research'
$authPath = Join-Path $wiki 'config\source-authority.yaml'
$chanPath = Join-Path $wiki 'config\youtube-channels.yaml'
$outPath  = Join-Path $wiki 'compiled\.discovery-candidates.md'

$tierW = @{ high = 3; medium = 2; low = 1; deprecated = 0 }
$defaultTier = 'medium'

# parse source-authority.yaml channel_priors (name -> tier) + default_tier
$channelTier = @{}
if (Test-Path $authPath) {
  $inPriors = $false
  foreach ($line in (Get-Content -LiteralPath $authPath)) {
    if ($line -match '^\s*default_tier:\s*(\w+)') { $defaultTier = $matches[1]; continue }
    if ($line -match '^channel_priors:\s*$') { $inPriors = $true; continue }
    if ($inPriors) {
      if ($line -match '^\s{2,}"?([^":]+?)"?:\s*(\w+)\s*$') { $channelTier[$matches[1].Trim().ToLower()] = $matches[2] }
      elseif ($line -match '^\S') { $inPriors = $false }
    }
  }
}
function Get-Weight([string]$name) {
  if (-not $name) { return $tierW[$defaultTier] }
  $k = $name.Trim().ToLower()
  $t = if ($channelTier.ContainsKey($k)) { $channelTier[$k] } else { $defaultTier }
  if ($tierW.ContainsKey($t)) { return $tierW[$t] } else { return 2 }
}

# already-followed names (drop as candidates)
$followed = New-Object System.Collections.Generic.HashSet[string]
if (Test-Path $chanPath) {
  foreach ($line in (Get-Content -LiteralPath $chanPath)) {
    if ($line -match '^\s*-\s*name:\s*"?([^"]+?)"?\s*$') { [void]$followed.Add($matches[1].Trim().ToLower()) }
  }
}

$stop = @('gmail','media','import','example','user','username','handle','channel','youtube','com','x','2x','3x','keyframes','mixin','outlook','icloud','hotmail','yahoo','gmail.com')

# aggregate: key -> row
$agg = @{}
function Add-Mention([string]$entity, [string]$kind, [string]$mentioner, [int]$w, [string]$pillar) {
  $e = $entity.Trim(); if (-not $e) { return }
  $key = $kind + '::' + $e.ToLower()
  if (-not $agg.ContainsKey($key)) {
    $agg[$key] = [PSCustomObject]@{ Entity = $e; Kind = $kind; AuthSum = 0;
      Mentioners = (New-Object System.Collections.Generic.HashSet[string]);
      Pillars = (New-Object System.Collections.Generic.HashSet[string]) }
  }
  $agg[$key].AuthSum += $w
  [void]$agg[$key].Mentioners.Add($mentioner)
  if ($pillar) { [void]$agg[$key].Pillars.Add($pillar) }
}
function Pillar-From-Path([string]$rel) {
  $p = $rel.ToLower()
  if ($p -match 'ai-agents') { return 'ai' }
  if ($p -match '[\\/]product[\\/]') { return 'product' }
  if ($p -match '[\\/]engineering[\\/]') { return 'engineering' }
  if ($p -match '[\\/]design[\\/]') { return 'design' }
  return ''
}

foreach ($f in (Get-ChildItem -Path $rawRoot -Recurse -File -Filter *.md -ErrorAction SilentlyContinue)) {
  $c = Get-Content -LiteralPath $f.FullName -Raw
  if (-not $c) { continue }
  $rel = $f.FullName.Substring($wiki.Length + 1)
  $pillar = Pillar-From-Path $rel

  $mentioner = ''
  if ($c -match '(?im)^channel:\s*"?([^"\r\n]+?)"?\s*$') { $mentioner = $matches[1].Trim() }
  elseif ($c -match '(?im)^notebook:\s*"?([^"\r\n]+?)"?\s*$') { $mentioner = $matches[1].Trim() }
  if (-not $mentioner) { continue }
  $w = Get-Weight $mentioner
  if ($w -le 0) { continue }
  $mentLower = $mentioner.ToLower()

  # 1. interview title-guest: "Title | Guest"
  if ($c -match '(?im)^title:\s*(.+?)\s*$') {
    $title = $matches[1].Trim().Trim('"').Trim("'")
    if ($title -match '\|\s*([^|]+?)\s*$') {
      $guest = $matches[1].Trim().Trim('"').Trim("'").TrimEnd('.', ',')
      $wc = @($guest -split '\s+').Count
      if ($wc -ge 1 -and $wc -le 4 -and $guest -match '^[A-Z]' -and $guest -notmatch '[0-9]') {
        if ($guest.ToLower() -ne $mentLower -and -not $followed.Contains($guest.ToLower())) {
          Add-Mention $guest 'person' $mentioner $w $pillar
        }
      }
    }
  }

  # 2. @handles in body
  foreach ($m in [regex]::Matches($c, '(?<![A-Za-z0-9_.])@([A-Za-z0-9_]{3,20})(?![A-Za-z0-9_.])')) {
    $h = $m.Groups[1].Value
    if ($stop -contains $h.ToLower() -or $h.ToLower() -eq $mentLower) { continue }
    if ($followed.Contains(('@' + $h).ToLower()) -or $followed.Contains($h.ToLower())) { continue }
    Add-Mention ('@' + $h) 'handle' $mentioner $w $pillar
  }

  # 3. substack source URLs
  foreach ($m in [regex]::Matches($c, 'https?://([A-Za-z0-9._-]+\.substack\.com)')) {
    Add-Mention $m.Groups[1].Value 'url' $mentioner $w $pillar
  }
}

# rank: score = authSum * distinct mentioners
$rows = foreach ($r in $agg.Values) {
  [PSCustomObject]@{
    Entity = $r.Entity; Kind = $r.Kind; AuthSum = $r.AuthSum;
    Distinct = $r.Mentioners.Count; Score = ($r.AuthSum * $r.Mentioners.Count);
    By = (($r.Mentioners | Select-Object -First 3) -join ', ');
    Pillar = (($r.Pillars | Where-Object { $_ }) -join '/')
  }
}
$ranked = @($rows | Sort-Object Score, AuthSum, Distinct -Descending | Select-Object -First 40)

$now = Get-Date
$L = New-Object System.Collections.Generic.List[string]
$L.Add("# Discovery candidates - sources our trusted nodes keep naming")
$L.Add("")
$L.Add("_Generated $($now.ToString('yyyy-MM-dd HH:mm')) by tools/discover-sources.ps1 (deterministic, zero-token, P4a)._")
$L.Add("_The corpus IS the authority graph: ranked by mentioner-authority x DISTINCT independent mentioners. Already-followed + self-mentions dropped. Next: vet top candidates (P4b / epistemics) -> resolve to a feed -> add (P4c)._")
$L.Add("")
$L.Add("Candidates found: $($agg.Count) (showing top $($ranked.Count))")
$L.Add("")
$L.Add("| Candidate | Kind | Score | Distinct mentioners | Named by | Pillar |")
$L.Add("|---|---|---|---|---|---|")
foreach ($r in $ranked) {
  $L.Add("| $($r.Entity) | $($r.Kind) | $($r.Score) | $($r.Distinct) | $($r.By) | $($r.Pillar) |")
}
$L.Add("")
$L.Add("**How to read:** higher Distinct = corroborated by more independent trusted sources (the strong signal). A score from a single mentioner is a lead, not a verdict. Persons may duplicate their @handle (entity-resolution is P4b). To act on one: vet via the epistemics authority model, resolve to a feed (yt-dlp --print channel_id / blog / substack), then add to youtube-channels.yaml or a blog feed.")

Set-Content -LiteralPath $outPath -Value ($L -join "`n") -Encoding UTF8
Write-Host ($L -join "`n")
