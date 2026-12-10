---
name: wiki-audit
description: Act on the standing tension sweep over the compiled wiki. Auto-invoke on the wiki-audit cron (~weekly) or when the user asks to "audit the wiki for duplicates/contradictions", "run the wiki tension sweep", or "reconcile the wiki across articles". Runs the deterministic detector (tools/wiki-audit.py), then ROUTES each finding into the existing entrenchment-gated epistemics actuator -- near-duplicates consolidate additively (never destructively merge), contradiction candidates supersede-with-log OR become a competing-claims block OR route to re-verify, and false positives are dismissed durably. Detection is free (no LLM); this skill only spends tokens when there is a finding to act on.
---

# wiki-audit

The standing cross-corpus reconciliation pass. `compile-wiki` only reconciles
articles **within one compile batch**, so a duplicate or contradiction between two
articles written **weeks apart** is never re-detected. This skill is that missing
standing re-scan, and its hard rule is the plan's whole point: **a finding must
terminate in a concrete actuator action, never a dead report.**

Lives in and runs from the wiki repo (`C:\AI Projects\wiki`). Paths are relative
to the wiki root. The actuator semantics ARE the epistemics layer already defined
in `compile-wiki` (step 4 + "The epistemics layer") -- this skill applies them
*standing* instead of *at compile time*. Read those rules; do not invent new ones.

## The two finding classes and their dispositions

| Class | What it is | Disposition (the actuator) |
|---|---|---|
| **Near-duplicate** | two articles whose prose overlaps past threshold | **consolidate additively** OR **cross-link** OR **dismiss** |
| **Contradiction candidate** | opposing-polarity claims sharing rare topic terms | **supersede-with-log** OR **competing-claims block** OR **re-verify** OR **dismiss** |

## Critical rules (read first)

- **Never destructively merge.** This is the cautionary tale the plan was built on
  (an agent collapsed two notes and discarded 800 words). When two articles are a
  TRUE duplicate, fold any unique content from the lesser into the more-entrenched
  **canonical** article (additive only), then replace the other with a short
  **redirect stub** (`# Title` + `Merged into [[canonical]].`) -- **discard nothing.**
  Raw is immutable, so the source remains; but compiled prose must not be lost.
  (P3's shrink-guard will block a destructive merge if you slip -- do not rely on it.)
- **A contradiction is decided by entrenchment, not by recency or by you.** Resolve
  the SPEAKER, scope to the topic, weight by `authority x recency x independent
  corroboration` per `config/source-authority.yaml`. **Supersede only when the new
  claim is clearly more entrenched** -> append to `compiled/superseded-beliefs.md`
  (was->now->why->source->article->reversible) and update the article. Otherwise
  hold **both** as a "current best belief + dissent" block in the article **and**
  add a tracked open item. When unsure, prefer competing-claims over auto-supersede
  (the conservative default).
- **Candidates are not verdicts.** The contradiction detector is deliberately crude
  (high precision, but prose is ambiguous). Many candidates are different-context
  non-issues. Adjudicate honestly; do NOT manufacture a contradiction to act on.
- **Dismissal is a real, durable action.** A false positive is not "left in the
  report" -- append its `key:` (shown on the finding line) to
  `compiled/.audit-dismissed.txt` with a one-line reason. That stops it re-firing
  the cron every week (the loop terminates). This is the only way a finding may end
  WITHOUT a content change.
- **Stay in `compiled/`.** Never touch `raw/` or `_inbox/`.

## The pass (run in order)

### 1. Detect
Run `python tools/wiki-audit.py`. It writes `compiled/.audit-report.md` and prints a
one-line summary. If it exits 0 (clean), jump to step 5 and report "clean".

### 2. Act on near-duplicate pairs
For each pair under **Near-duplicate pairs**:
- Open both articles. Decide: TRUE duplicate (same subject, redundant prose) vs.
  same-topic-but-distinct (legitimately separate concepts that share vocabulary).
- **TRUE duplicate** -> pick the canonical (higher `confidence`/entrenchment, richer
  `## Concrete techniques`, more backlinks). Fold any unique content from the other
  into it additively. Replace the other file's body with a redirect stub pointing at
  the canonical, and repoint inbound `[[links]]` to the canonical. Discard nothing.
- **Same-topic-but-distinct** -> add reciprocal `[[cross-links]]` (in each article's
  prose or `## Related`) so the relationship is explicit, and **dismiss** the pair
  (append its key) so it does not re-fire.
- **False positive** (boilerplate-driven overlap, etc.) -> dismiss (append key).

### 3. Act on contradiction candidates
For each candidate under **Contradiction candidates**, apply the epistemics actuator:
- **Genuine contradiction, entrenchment clearly favors one side** -> supersede:
  append an entry to `compiled/superseded-beliefs.md` and update the losing article
  to the current best belief.
- **Genuine contradiction, peer-level / ambiguous** -> write a **competing-claims**
  ("current best belief + dissent") block into the most relevant article AND add a
  tracked open item to `index.md`'s Open Threads. Do not supersede.
- **One side is `time-sensitive` and stale** -> route to **re-verify** (note it for a
  `deep-research` / verify pass; mark the stale claim pending re-check).
- **False positive** (the two claims are about different things / different axes) ->
  dismiss (append the key with the reason). Most candidates end here -- that is fine.

### 4. Verify
Re-run `python tools/wiki-audit.py`. Confirm every finding is now either resolved
(content changed) or dismissed (key recorded) -- the run should exit 0, or only show
findings you have a recorded reason for leaving. No finding may be silently dropped.

### 5. Commit + log
- `git -C "C:\AI Projects\wiki" add -A && git -C "C:\AI Projects\wiki" commit -m "audit: <D> dups consolidated, <C> contradictions resolved, <X> dismissed"` (skip if nothing changed).
- Append one line to `compiled/.compile-log.md`:
  `- <date time> :: wiki-audit: <D> dups, <C> contradictions acted, <X> dismissed`

### 6. Report
```
wiki-audit complete
- Near-duplicates: consolidated <a>, cross-linked <b>, dismissed <c>
- Contradictions: superseded <d>, competing-claims <e>, re-verify <f>, dismissed <g>
- Verify: re-run exit <0?>
```

## Notes
- **Cost shape:** the detector is deterministic Python (no tokens). The cron
  (`tools/wiki-audit-cron.ps1`) runs it first and **only launches this session when
  findings exist** -- a clean (and fully-adjudicated) corpus costs ~zero. Honor that:
  do only what the report requires.
- The contradiction detector is tuned for **precision over recall** on a curated
  corpus; if it is noisy or misses real conflicts, that is a retro-tuning signal
  (thresholds: `--shingle`, `--min-shared`), not a reason to act on noise.

## Related
- `tools/wiki-audit.py` -- the deterministic detector (run by this skill + the cron)
- `tools/wiki-audit-cron.ps1` -- weekly runner (gates the LLM launch on the detector)
- `compile-wiki` -- defines the epistemics actuator this skill applies standing
- `compiled/superseded-beliefs.md` -- the belief-revision audit trail (supersede target)
- `config/source-authority.yaml` -- the de-biased authority prior for entrenchment
- `compiled/.audit-dismissed.txt` -- durable false-positive ledger (dismiss target)
- `wiki-hygiene` -- the sibling standing sweep for link-graph rot (different class)
