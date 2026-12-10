# backfill-notebooks.ps1
# One-time backfill: pull EVERY source's full transcript from all approved
# notebooks into raw/. ID-based (skips sources already on disk). I/O heavy.
# Synthesis into compiled/ is a separate LLM step run after this completes.

$ErrorActionPreference = "Continue"
$nlm = "$env:USERPROFILE\AppData\Roaming\Python\Python313\Scripts\notebooklm.exe"
$wiki = "C:\AI Projects\wiki"
$log = "$wiki\compiled\.backfill-log.md"

function Log($m) { Add-Content -LiteralPath $log -Value "- $(Get-Date -Format 'HH:mm:ss') $m" -Encoding utf8 }

# Notebook registry (id, slug, target_folder) - mirrors approved-notebooks.yaml
$notebooks = @(
  @{ id="YOUR-NOTEBOOK-ID-2"; slug="aakash-gupta-podcast";  folder="raw\research\product" }
  @{ id="YOUR-NOTEBOOK-ID-1"; slug="how-i-ai-podcast";      folder="raw\research\ai-agents" }
  @{ id="YOUR-NOTEBOOK-ID-5"; slug="anthropic-youtube";     folder="raw\research\ai-agents" }
  @{ id="YOUR-NOTEBOOK-ID-4"; slug="matt-pocock-yt";        folder="raw\research\engineering" }
  @{ id="YOUR-NOTEBOOK-ID-3"; slug="ai-engineer-yt-channel";folder="raw\research\ai-agents" }
)

Set-Content -LiteralPath $log -Value "# Backfill log - $(Get-Date -Format 'yyyy-MM-dd HH:mm')`n" -Encoding utf8

$grandTotal = 0
foreach ($nb in $notebooks) {
  & $nlm use $nb.id 2>&1 | Out-Null
  $dest = Join-Path $wiki "$($nb.folder)\$($nb.slug)"
  New-Item -ItemType Directory -Path $dest -Force | Out-Null

  $sources = (& $nlm source list --json 2>&1 | Out-String | ConvertFrom-Json).sources
  Log "NOTEBOOK $($nb.slug): $($sources.Count) sources"

  $done = 0; $skipped = 0
  foreach ($s in $sources) {
    $slug = ($s.title -replace '[^\w\s-]','' -replace '\s+','-').ToLower()
    if (-not $slug) { $slug = $s.id }
    if ($slug.Length -gt 60) { $slug = $slug.Substring(0,60) }
    $outFile = Join-Path $dest "$slug.md"
    if (Test-Path -LiteralPath $outFile) { $skipped++; continue }

    try {
      # Pull clean content directly to file via -o (no JSON parse, no stderr pollution).
      & $nlm source fulltext $s.id --format markdown -o $outFile --force | Out-Null
      if (-not (Test-Path -LiteralPath $outFile)) { Log "  WARN no file: $slug"; continue }
      $body = Get-Content -LiteralPath $outFile -Raw
      if (-not $body) { Log "  WARN empty: $slug"; continue }
      $safeTitle = ($s.title -replace "'", "''")
      $nl = [Environment]::NewLine
      $header = @(
        '---'
        'source: notebooklm-fulltext'
        ('notebook: ' + $nb.slug)
        ("title: '" + $safeTitle + "'")
        ('url: ' + $s.url)
        ('type: ' + $s.type)
        ('captured: ' + (Get-Date -Format 'yyyy-MM-dd'))
        '---'
        ''
      ) -join $nl
      Set-Content -LiteralPath $outFile -Value ($header + $nl + $body) -Encoding utf8
      $done++
    } catch {
      Log ("  ERROR " + $slug + " : " + $_.Exception.Message)
    }
  }
  Log "  pulled $done, skipped $skipped (already on disk)"
  $grandTotal += $done
}
Log "DONE. Total new transcripts pulled: $grandTotal"
