---
name: wiki-now
description: The wiki express lane. Use when Donovan finds something (a URL, a YouTube video, a NotebookLM notebook/source, a pasted note, or a transcript already in raw/) and wants it in the knowledge base and explorable RIGHT NOW — not on the 15-min cron. Ingests it, compiles it into a backlinked compiled/ article immediately (inline, jumping the batch queue), marks it in the manifest so the cron skips it, commits, and surfaces the article for exploration. Trigger phrases: "add this to the wiki now", "fast-lane this", "I want to explore this right away", "wiki-now <thing>".
---

# wiki-now (the express lane)

The background `wiki-cron` drains the raw/ backlog 8-at-a-time every 15 minutes. This skill is the **jump-the-queue path** for something Donovan wants in the wiki and explorable immediately. Same compile quality as the cron — just now, inline, prioritized.

## When to use
- Donovan pastes a URL / YouTube link / article and says "add this" or "let's explore this."
- Donovan adds a source to a NotebookLM notebook and wants it pulled + compiled now (not on the 30-min poll).
- A specific transcript already in `raw/` should be compiled ahead of the backlog.

## The pass (run in order)

### 1. Ingest (only if not already in raw/)
Route by input type:
- **URL / article** → `WebFetch` it; write to `raw/_inbox/` (or the right `raw/<domain>/` folder) with frontmatter (`source`, `url`, `captured`).
- **YouTube / NotebookLM source** → use the `notebooklm` CLI (`%USERPROFILE%\AppData\Roaming\Python\Python313\Scripts\notebooklm.exe`): `use <notebook>` then `source fulltext <id> --format markdown -o <file>` (full transcript — text mode truncates at 2000 chars). See [poll-notebooklm] for the command map.
- **Pasted text** → write it to `raw/articles/<slug>.md` with a title + frontmatter.
- **Already in raw/** → skip ingest, go to compile.

### 2. Compile immediately (inline — do NOT wait for the cron)
Run the `compile-wiki` pass on **just this source**:
- Read it fully; expand thin docs by fetching their `source:` URL.
- Synthesize a `compiled/` article (right domain folder) with a one-line summary, distilled body, `[[backlinks]]` to existing concept hubs and related articles, and a `## Sources` section.
- Create/strengthen the concept-hub links so it connects to the core graph (don't leave it an island — link to existing concepts like [[context-engineering]], [[ralph-loop]], etc., and create a stub hub if a genuinely new cross-cutting concept appears).

### 3. Manifest + index + commit
- Append the raw path(s) to `compiled/.compiled-manifest.txt` so the cron won't reprocess it.
- Update `compiled/index.md` (recent articles, counts).
- `cd C:\AI Projects\wiki; git add -A; git commit -m "wiki-now: <title>"`.

### 4. Explore (the payoff)
Immediately offer to go deeper, using the freshly-compiled article:
- Surface the new article path + its key points.
- Run `wiki-search "<topic>"` to show related existing articles it now connects to.
- Invite follow-up questions; file any Q&A outputs back to `wiki/outputs/` so the exploration compounds.

## Notes
- This is the interactive twin of the unattended **priority inbox**: a file in `raw/_inbox/` is compiled FIRST on the next cron tick (ahead of the backlog). wiki-now is for "now," the inbox is for "within 15 min, unattended."
- Stay batch-of-one — don't drain the whole backlog here; that's the cron's job.

## Related
- `compile-wiki` — the same synthesis pass, batched, on the cron
- `poll-notebooklm` — the NotebookLM CLI command map for ingest
- `wiki-search` — for the explore step
- Plan: `plans/2026-06-02-llm-knowledge-base-os.html`
