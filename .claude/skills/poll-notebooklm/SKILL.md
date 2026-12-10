---
name: poll-notebooklm
description: Poll pre-approved NotebookLM notebooks for new sources and pull their analysis into the wiki. Auto-invoke on the poll-notebooklm cron (~30 min) or when the user asks to sync/check NotebookLM. Reads wiki/config/approved-notebooks.yaml, detects newly-added sources per notebook, requests configured analysis types via notebooklm-py, exports structured .md to wiki/raw/_inbox/ for wiki-cron to route + compile. The approved-notebooks.yaml file is the editorial gate.
---

# poll-notebooklm

The NotebookLM auto-sync feeder. You add a source to a pre-approved notebook (via the Chrome extension, manual upload, anything); this skill detects it within ~30 min and pulls the analysis into the wiki — no manual export.

## Critical rules (read first)

- **The yaml is the gate.** Only notebooks listed in `wiki/config/approved-notebooks.yaml` with `auto_poll: true` are touched. Never poll a notebook not on the list.
- **Idempotent via `last_seen_sources`.** Only NEW sources (count beyond `last_seen_sources`) get analyzed. Update the counter after each successful poll so the next run doesn't re-process.
- **Deposit, don't compile.** This skill drops exports into `raw/_inbox/` with routing frontmatter. compile-wiki (via wiki-cron) does the synthesis. Stay in your lane.
- **Fail soft.** notebooklm-py is unofficial and may break. If a notebook fails, log it, skip it, continue with the others. Never crash the whole poll.

## Prerequisites

- `notebooklm-py` installed (`pip install notebooklm-py`). The CLI is `notebooklm` (package name differs from command).
  - On this machine the exe is at `%USERPROFILE%\AppData\Roaming\Python\Python313\Scripts\notebooklm.exe` (not on PATH by default — use the full path or add that Scripts dir to PATH).
- Authenticated once via `notebooklm login` (opens a browser; the human does this).
- `wiki/config/approved-notebooks.yaml` with at least one notebook entry, real `id`, `auto_poll: true`.

## Real CLI command map (notebooklm-py 0.6.0)

| Need | Command |
|---|---|
| Auth (browser, one-time) | `notebooklm login` |
| List notebooks + IDs | `notebooklm list` |
| Set active notebook | `notebooklm use <id>` |
| List a notebook's sources | `notebooklm source list` |
| Notebook metadata + sources | `notebooklm metadata` |
| AI summary | `notebooklm summary` |
| Ask a question | `notebooklm ask "<q>"` |

Source count for change-detection comes from `notebooklm source list` (count the rows) or `notebooklm metadata`.

## The pass (run in order)

### 1. Load config
Read `C:\AI Projects\wiki\config\approved-notebooks.yaml`. For each notebook with `auto_poll: true`, note its `id`, `name`, `target_folder`, `analysis_types`, `last_seen_sources`.

### 2. Check each notebook (ID-based, not count-based)
For each approved notebook:
- `notebooklm use <id>` then `notebooklm source list --json` — get the full list of source IDs.
- Compare against what's already captured: a source is "new" if no file for its ID/slug exists in the notebook's raw subfolder. **Track by source ID, not a bare count** — count-based detection silently misses sources when some are deleted/re-added, and can't tell which 3 of 50 you already have.

### 3. Pull FULL CONTENT per source (this is where the depth is)
**Do not rely on `notebooklm summary`** — it returns a single shallow notebook-wide paragraph, useless for a 50-source notebook. Pull each new source's real transcript/content:

```
notebooklm source fulltext <source-id> --format markdown -o <file>
```

Critical flags (learned the hard way):
- **Default text mode truncates at 2000 chars.** Always use `-o FILE` (writes full content) — a single YouTube source is often 40-50K chars.
- `--format markdown` needs the extra: `pip install "notebooklm-py[markdown]"`. Without it, fall back to `--json` and read the `.content` field (full, untruncated).
- Write one file per source to `<target_folder>/<notebook-slug>/<source-slug>.md` with frontmatter (title, url, type, notebook). The transcript is the durable raw record; compile-wiki distills it into compiled/ articles.

Optionally also capture the notebook-level `notebooklm summary` as a short header/overview — but it is the garnish, not the meal.

### 4. Export to inbox
Write a structured `.md` to `wiki/raw/_inbox/` named `notebooklm-<notebook-name-slug>-<date>.md`:

```markdown
---
source: notebooklm
notebook_id: <id>
notebook_name: <name>
target_folder: <target_folder from yaml>
captured: <date>
new_sources: <count>
---

# <notebook name> — <date> sync

## Summary
<summary text>

## Key Insights
<insights text>
```

The `target_folder` frontmatter is what wiki-cron uses to route the file.

### 5. Update the marker
Write the new source count back to `last_seen_sources` for each polled notebook in `approved-notebooks.yaml` (a cheap freshness signal). The authoritative idempotency check remains the per-source files on disk (step 2) — `last_seen_sources` is just a fast "did anything change" hint, never the sole gate.

### 6. Report
```
poll-notebooklm complete
- Notebooks checked: <N>
- Notebooks with new sources: <M>
- Files dropped to _inbox/: <K>
- Failures (skipped): <list>
```

## Fallback: if notebooklm-py breaks

If notebooklm-py errors (Google UI change), the skill should:
1. Log the failure to `wiki/compiled/.compile-log.md`
2. Fall back to a Playwright session: navigate to the notebook URL, request the analysis in the UI, copy the output to `_inbox/`
3. If Playwright also fails, surface to the user via the next report — manual WF-2 still works.

## Related
- `compile-wiki` — consumes what this drops into `_inbox/`
- `wiki-cron.ps1` — routes `_inbox/` files and triggers compile
- Config: `wiki/config/approved-notebooks.yaml`
- Plan: `plans/2026-06-02-llm-knowledge-base-os.html` §03b WF-2 Deep Dive
