# wiki-brief.ps1
# The daily-brief DOER (manually runnable + called by wiki-brief-cron.ps1).
# Deterministic + zero-token: it runs two pure-Python steps, pushes the compact
# brief to Telegram, and git-commits the artifacts. It NEVER launches a Claude
# session, so a quiet day costs ~zero subscription tokens.
#
# Steps: wiki-resurface.py (advance spaced-recall, write .resurface.md)
#        -> wiki-brief.py  (build .daily-brief.md + .daily-brief-telegram.txt)
#        -> Telegram push  (the existing bot; fail-soft)
#        -> git commit      (the brief artifacts)
#
# Telegram creds (TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID) are SINGLE-SOURCED, not
# copied into the wiki. Resolution order: process env -> $env:WIKI_TELEGRAM_ENV ->
# wiki config\.env.telegram.local -> the project .claude\.env.telegram.local.

param([switch]$NoPush, [switch]$NoCommit)

$ErrorActionPreference = "Stop"
$wiki = "C:\AI Projects\wiki"
$compiled = "$wiki\compiled"
$logFile = "$compiled\.compile-log.md"
$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'

Set-Location $wiki

# 1. deterministic steps (zero-token)
& python "$wiki\tools\wiki-resurface.py" | Out-Null
& python "$wiki\tools\wiki-brief.py"
$tgFile = "$compiled\.daily-brief-telegram.txt"

# 2. Telegram push (fail-soft)
function Get-EnvVal($path, $key) {
  if (-not (Test-Path $path)) { return $null }
  foreach ($line in Get-Content -LiteralPath $path) {
    if ($line -match "^\s*$([regex]::Escape($key))\s*=\s*(.+?)\s*$") { return $Matches[1] }
  }
  return $null
}

$pushed = $false
if (-not $NoPush) {
  $token = $env:TELEGRAM_BOT_TOKEN
  $chatId = $env:TELEGRAM_CHAT_ID
  $candidates = @()
  if ($env:WIKI_TELEGRAM_ENV) { $candidates += $env:WIKI_TELEGRAM_ENV }
  $candidates += "$wiki\config\.env.telegram.local"
  $candidates += "C:\AI Projects\real-estate-deal-ecosystem\.claude\.env.telegram.local"
  foreach ($p in $candidates) {
    if (-not $token) { $token = Get-EnvVal $p "TELEGRAM_BOT_TOKEN" }
    if (-not $chatId) { $chatId = Get-EnvVal $p "TELEGRAM_CHAT_ID" }
  }

  if ($token -and $chatId -and (Test-Path $tgFile)) {
    $text = Get-Content -LiteralPath $tgFile -Raw
    try {
      $resp = Invoke-RestMethod -Method Post -Uri "https://api.telegram.org/bot$token/sendMessage" `
        -Body @{ chat_id = $chatId; text = $text } -TimeoutSec 30
      $pushed = [bool]$resp.ok
    } catch {
      Write-Warning "wiki-brief: Telegram push failed: $($_.Exception.Message)"
    }
  } else {
    Write-Warning "wiki-brief: no Telegram creds found; wrote the brief but did not push."
  }
}

# 3. commit the brief artifacts (best-effort; never fail the run on a commit issue)
if (-not $NoCommit) {
  try {
    & git -C $wiki add `
      "compiled/.daily-brief.md" "compiled/.daily-brief-telegram.txt" `
      "compiled/.resurface.md" "compiled/.resurface-state.json" 2>$null
    & git -C $wiki commit -q -m "auto: daily wiki brief $stamp (pushed=$pushed)" 2>$null | Out-Null
  } catch {}
}

Add-Content -Path $logFile -Value "- $stamp :: wiki-brief: built + $(if($pushed){'pushed to Telegram'}else{'NOT pushed'})" -Encoding utf8
Write-Host "wiki-brief done (pushed=$pushed)"
