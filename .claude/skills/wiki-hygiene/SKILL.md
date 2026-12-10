---
name: wiki-hygiene
description: Keep the compiled wiki's link graph healthy. Auto-invoke on the wiki-hygiene cron (~weekly) or when the user asks to "clean up the wiki graph", fix orphans/danglers, check wiki link health, or "run wiki hygiene". Runs the deterministic detector (tools/wiki-hygiene-check.py), AUTO-FIXES missing source backlinks (additive, safe), and REPORTS ghost/dangling links for judgment (never auto-rewrites a link target). Re-runs the detector to verify clean. Detection is free (no LLM); this skill only spends tokens when there is something to fix.
---

# wiki-hygiene

The standing link-health pass for the compiled knowledge layer. It generalizes the
one-off `tools/_dangler_check_*.py` scripts into one recurring routine, and complements
`compile-wiki` (which now runs the same checks at compile time so new material can't
create rot — this skill sweeps pre-existing drift).

This skill lives in and runs from the wiki repo (`C:\AI Projects\wiki`). Paths below are
relative to the wiki root.

## The three issue classes

| Class | What it is | Disposition |
|---|---|---|
| **Orphan source** | a raw source in `compiled/.compiled-manifest.txt` that no compiled article backlinks | **AUTO-FIX** (additive backlink) |
| **Ghost link** | `[[X]]` in a compiled article where `X` is neither a compiled article nor a raw source | **REPORT** (needs judgment) |
| **True orphan** | a compiled article with zero links in AND out | **REPORT** |

## Critical rules (read first)

- **Additive fixes only.** The only thing you write automatically is a **backlink** added
  to an existing article's Sources/Related section. Never rewrite prose, never delete, never
  change an existing link target. A wrong edit to the source-of-truth is worse than an orphan.
- **Never auto-resolve a ghost link.** Resolving `[[X]]` means either creating article `X`
  or guessing the intended target — both are judgment calls. Propose a resolution in the
  report; only apply a ghost fix if it is an unambiguous typo of an existing slug (e.g.
  `[[context-windows]]` -> `[[context-window]]`). When unsure, leave it for the human.
- **Verify before done.** Re-run the detector at the end; the report must show the
  auto-fix class cleared. Report honestly what you fixed vs. what you left.
- **Stay in `compiled/`.** Do not touch `raw/` source files or `_inbox/`.

## The pass (run in order)

### 1. Detect
Run `python tools/wiki-hygiene-check.py`. It writes `compiled/.hygiene-report.md` and
prints a one-line summary. If it exits 0 (clean), jump to step 5 and report "clean".

### 2. Auto-fix orphan sources (additive backlinks)
For each entry under **Orphan sources** in the report:
- Read the raw source's title/topic (frontmatter + first lines).
- Find the **best-matching compiled article** — the one whose subject this source fed.
  Prefer the article in the matching domain/concept; confirm by topic, not just folder.
- Append the source backlink to that article's existing **`## Sources`** (or `## Related`)
  list as `- [[<source-slug>]]`. If the article has no such section, add a minimal
  `## Sources` section at the end. Do not edit anything else in the article.
- If no compiled article plausibly covers the source (genuinely off-topic, e.g. a generic
  JS-newsletter post that was never distilled), do **not** invent a backlink — list it under
  "Left unfixed" with the reason `off-topic / not distilled` so the human can decide to prune
  the source instead. (Pruning a raw source is a human call, never automatic.)

### 3. Triage ghost links (report, fix only the unambiguous)
For each **Ghost link**: decide if it is (a) an obvious typo/slug-drift of an existing
compiled article -> fix the link in place; or (b) a reference to an article that should
exist but doesn't -> leave it, note "create `[[X]]`"; or (c) stale/meaningless -> note
"remove or rephrase". Apply only (a). Record (b)/(c) decisions in the report checklist.

### 4. Verify
Re-run `python tools/wiki-hygiene-check.py`. Confirm `orphan-sources=0`. Ghosts may remain
(the (b)/(c) ones are intentionally human-gated) — that is expected and fine.

### 5. Commit + log
- `git -C "C:\AI Projects\wiki" add -A && git -C "C:\AI Projects\wiki" commit -m "hygiene: <N> backlinks added, <M> ghost links triaged"` (skip the commit if nothing changed).
- Append one line to `compiled/.compile-log.md`:
  `- <date time> :: wiki-hygiene: fixed <N> backlinks, <ghosts> ghosts remain (<created>/<typo-fixed>/<left>)`

### 6. Report
```
wiki-hygiene complete
- Orphan sources fixed (backlinks added): <N>
- Orphan sources left unfixed (off-topic): <list>
- Ghost links: typo-fixed <a>, flagged-to-create <b>, flagged-to-remove <c>
- True orphans: <list or none>
- Verify: orphan-sources now <0?>
```

## Notes
- **Cost shape:** the detector is deterministic Python (no API/subscription tokens). The
  cron runner (`tools/wiki-hygiene-cron.ps1`) runs it first and **only launches this LLM
  session when issues exist** — a clean wiki costs ~zero. Honor that: don't do exploratory
  work beyond the report.
- This is the cleanup twin of the prevention check folded into `compile-wiki`'s lint pass.

## Related
- `tools/wiki-hygiene-check.py` — the deterministic detector (run by this skill + the cron)
- `tools/wiki-hygiene-cron.ps1` — weekly runner (gates the LLM launch on the detector)
- `compile-wiki` — runs the same checks at compile time (prevention); this skill sweeps drift
- Manifest: `compiled/.compiled-manifest.txt` — the source-of-record this checks backlinks against
- Report: `compiled/.hygiene-report.md` — regenerated each run
