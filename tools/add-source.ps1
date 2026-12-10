# add-source.ps1 - resolve a YouTube channel and add it to the watcher (source-discovery P4c).
# The acquisition step of corpus-mined discovery: take a vetted candidate -> one-step it into
# config/youtube-channels.yaml so poll-youtube follows it. Resolves via yt-dlp (handle / channel
# URL / UCid / any video URL), dedups by channel_id, and on -Apply appends the entry.
# Dry run by default. Honest when there's no channel (guest-only / X / podcast). ASCII-only.
#
#   add-source.ps1 -Channel "@bcherny" -Pillar engineering          # dry run (resolve only)
#   add-source.ps1 -Channel "https://www.youtube.com/@claude" -Apply # resolve + add

param(
  [Parameter(Mandatory = $true)][string]$Channel,
  [string]$Pillar = 'ai-agents',
  [string]$Name = '',
  [switch]$Apply
)
$ErrorActionPreference = 'Stop'
$wiki = 'C:\AI Projects\wiki'
$chanPath = Join-Path $wiki 'config\youtube-channels.yaml'
$ytdlp = (Get-Command yt-dlp -ErrorAction SilentlyContinue).Source
if (-not $ytdlp) { $ytdlp = "$env:USERPROFILE\AppData\Local\Microsoft\WinGet\Links\yt-dlp.exe" }

$q = $Channel
if ($q -match '^@[A-Za-z0-9_.-]+$') { $q = "https://www.youtube.com/$q" }
$out = (& $ytdlp -I 1 --no-warnings --print "%(channel_id)s|%(channel)s" $q) | Select-Object -First 1
if (-not $out -or $out -notmatch '\|') {
  Write-Host "COULD NOT RESOLVE a YouTube channel from: $Channel"
  Write-Host "  -> no channel (the source may be guest-only / X / podcast). The YouTube watcher cannot follow it directly."
  Write-Host "     Options: follow a channel that regularly features them; build a non-YouTube feeder; or deep-research their content."
  return
}
$parts = $out -split '\|', 2
$cid = $parts[0].Trim()
$cname = if ($Name) { $Name } else { $parts[1].Trim() }
if (-not $cid.StartsWith('UC')) { Write-Host "Resolved id '$cid' is not a channel id (UC...). Aborting."; return }

$safeName = $cname -replace '"', "'"
$slug = ($cname.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
$target = "raw/research/$Pillar/$slug"

$existing = Get-Content -LiteralPath $chanPath -Raw
if ($existing -match [regex]::Escape($cid)) { Write-Host "ALREADY FOLLOWED: $cname ($cid)"; return }

Write-Host "Resolved channel: $cname"
Write-Host "  channel_id:    $cid"
Write-Host "  target_folder: $target"
if (-not $Apply) { Write-Host "DRY RUN - re-run with -Apply to append to youtube-channels.yaml."; return }

Add-Content -LiteralPath $chanPath -Encoding UTF8 -Value @(
  "  - name: `"$safeName`"",
  "    channel_id: `"$cid`"",
  "    target_folder: `"$target`""
)
Write-Host "ADDED '$cname' to youtube-channels.yaml. poll-youtube will ingest its recent uploads at the next run (4am; or run poll-youtube.ps1 now)."
