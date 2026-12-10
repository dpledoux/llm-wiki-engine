# llm-wiki-engine

The machinery behind a **self-maintaining, LLM-compiled knowledge base**: watchers that pull in talks, blogs and
research, a compiler that turns them into a sourced, cross-linked wiki, and an active-recall layer that pushes
knowledge back to me and to my agents.

> **About this copy.** This is the *engine only*. My working instance has compiled ~2,400 raw sources
> (conference talks, podcasts, papers, my own research) into ~1,400 interlinked articles over 500+ automated
> commits. That content is mostly other people's work, so it isn't published. The folders below are empty
> placeholders showing where everything goes. History is squashed.

---

## Why this exists (the intent)

I consume a lot of material on AI engineering and product. I wanted it to **compound** instead of evaporating:
every talk I watch and every research pass my agents run should make the next session smarter, without me
spending time filing notes.

The model is Andrej Karpathy's "LLM knowledge base": **the human feeds raw material; the LLM owns the write
path.** I never edit compiled articles. I drop sources in, and agents read, synthesize, link, revise and audit.

It's also infrastructure for my agents. My Claude Code projects consult this wiki *before* going to the web
(enforced by a hook in the harness). So decisions, prior research and vetted techniques get reused instead
of rediscovered, and research the agents do gets filed back in.

## The thinking

- **Raw is permanent; compiled is derived.** `raw/` is never deleted. `compiled/` can always be regenerated
  from it. Every compiled article links back to its sources, and every consumed source must receive a backlink
  (enforced by a lint pass), so nothing becomes an orphan.
- **Hold a current best belief, and revise it adversarially.** A wiki that only accumulates rots into a pile of
  contradictions. Each load-bearing claim records provenance (speaker, date, authority tier, independent
  corroboration). When a new claim contradicts an existing one, the less-entrenched claim yields. Supersessions
  are logged (was → now → why → who), and close calls are kept as "best belief + dissent" rather than silently
  overwritten. See `compile-wiki`'s epistemics section and [`config/source-authority.yaml`](config/source-authority.yaml).
- **Judge the speaker, not the feed, and never by popularity.** Authority is per-speaker and per-domain.
  Echoes of a single origin count as one source (anti-astroturf). Views and clicks are deliberately ignored
  (Goodhart).
- **Deterministic where possible, LLM only where judgment is needed.** Watchers, search, hygiene checks,
  audits, the daily brief and coverage maps are plain PowerShell/Python that cost **zero tokens**. The LLM is
  spent only on synthesis. Expensive sweeps run behind a cheap deterministic detector (a cost gate).
- **Untrusted input is treated as hostile.** Everything ingested is external text (captions, scraped
  blogs), which is a prompt-injection surface for the agents that compile it. `ingest-sanitize.py` and
  `config/injection-patterns.txt` neutralize it before compilation.
- **Guard the corpus against its own maintainer.** `wiki-guard.py` blocks destructive merges and article
  shrinkage, so a bad compile can't quietly delete knowledge.
- **A second brain should push, not just answer.** A daily brief and spaced resurfacing bring relevant old
  knowledge back to me (via Telegram) instead of waiting to be searched.
- **Know what you don't know.** Coverage maps and gap reports find thin areas, and source discovery mines
  the corpus for people and channels my trusted sources cite, so growth is directed rather than random.

## How it works

```
 sources                     ingest (zero-token)            compile (LLM)                 use
 ───────                     ───────────────────            ─────────────                 ───
 YouTube channels ──▶ poll-youtube.ps1 ─┐
 claude.com/blog  ──▶ claude-blog-cron ─┤
 NotebookLM       ──▶ poll-notebooklm ──┼─▶ raw/_inbox ─▶ ingest-sanitize ─▶ compile-wiki ─▶ compiled/ ─┬▶ wiki-search (agents, CLI)
 agent research   ──▶ deep-research ────┤      (cron, every 15 min: wiki-cron.ps1)    + index,  ├▶ daily brief / resurface
 manual drops     ──▶ wiki-now ─────────┘                                            backlinks, └▶ export
                                                                                       provenance
 maintenance (weekly, cost-gated): wiki-hygiene (link health) · wiki-audit (duplicates/contradictions) · wiki-guard
 growth: coverage-map + gap-report → discover-sources → add-source → back into the watchers
```

## How the three repos fit together

```
                 ┌──────────────────────────────────────────────┐
                 │  claude-harness       HOW agents behave      │
                 │  ships the wiki CALL PATH: wiki-lookup skill │
                 │  + wiki-before-web hook                      │
                 └───────────────┬──────────────────────────────┘
            ┌────────────────────┴─────────────────────┐
            ▼                                          ▼
┌────────────────────────────────┐      ┌────────────────────────────────┐
│  real-estate-deal-ecosystem    │ ◀──▶ │  llm-wiki-engine (this repo)   │
│  WHAT gets built               │ asks │  WHAT agents know              │
│                                │ files│                                │
└────────────────────────────────┘ back └────────────────────────────────┘
```

- **This repo** is a standalone knowledge service. It owns its machinery and doesn't depend on any project.
- **[claude-harness](https://github.com/dpledoux/claude-harness-public)** gives every agent the way *in*: the
  `wiki-lookup` skill and a `wiki-before-web` hook that check the wiki before any web search. Its
  `WIKI-COVERAGE.md` tracks which wiki ideas were implemented, rejected or backlogged.
- **[real-estate-deal-ecosystem](https://github.com/dpledoux/real-estate-deal-ecosystem-public)** is the main
  consumer. Many of its factory design decisions (evals, effort policy, outcome-level Definition of Done) trace
  back to compiled articles here, and its `deep-research` outputs are filed back into `raw/research/`.

## What's inside

| Path | What |
|---|---|
| [`.claude/skills/compile-wiki`](.claude/skills/compile-wiki/SKILL.md) | **The core.** Batched, idempotent compile pass: route inbox → synthesize articles with backlinks and provenance → revise beliefs → lint → update index → commit |
| [`.claude/skills/poll-notebooklm`](.claude/skills/poll-notebooklm/SKILL.md) · [`wiki-now`](.claude/skills/wiki-now/SKILL.md) | Ingest paths: NotebookLM notebooks, and "add this right now" |
| [`.claude/skills/wiki-hygiene`](.claude/skills/wiki-hygiene/SKILL.md) · [`wiki-audit`](.claude/skills/wiki-audit/SKILL.md) · [`wiki-export`](.claude/skills/wiki-export/SKILL.md) | Maintenance and export |
| [`tools/wiki-search/`](tools/wiki-search/) | Zero-token ranked search over compiled articles, with the matched passage in context (what agents call) |
| [`tools/poll-youtube.ps1`](tools/poll-youtube.ps1) · [`claude-blog-cron.ps1`](tools/claude-blog-cron.ps1) · [`backfill-notebooks.ps1`](tools/backfill-notebooks.ps1) | Deterministic watchers with dedup ledgers |
| [`tools/ingest-sanitize.py`](tools/ingest-sanitize.py) · [`wiki-guard.py`](tools/wiki-guard.py) | Injection hardening and corpus integrity guard |
| [`tools/wiki-hygiene-check.py`](tools/wiki-hygiene-check.py) · [`wiki-audit.py`](tools/wiki-audit.py) | Deterministic detectors that gate the LLM sweeps |
| [`tools/wiki-brief.py`](tools/wiki-brief.py) · [`wiki-resurface.py`](tools/wiki-resurface.py) | Active recall: daily brief and spaced resurfacing |
| [`tools/coverage-map.ps1`](tools/coverage-map.ps1) · [`gap-report.ps1`](tools/gap-report.ps1) · [`discover-sources.ps1`](tools/discover-sources.ps1) · [`add-source.ps1`](tools/add-source.ps1) | Directed growth: find gaps, find authorities, follow them |
| [`tools/wiki-cron.ps1`](tools/wiki-cron.ps1) · [`register-crons.ps1`](tools/register-crons.ps1) | Scheduling (Windows Task Scheduler; headless Claude Code sessions) |
| [`config/`](config/) | Source authority model, watched channels, approved notebooks (placeholder IDs), injection patterns |
| `raw/` · `compiled/` · `memory/` · `outputs/` | Empty in this copy: input corpus, compiled wiki, agent memory, generated outputs |

## Start here (for humans and agents)

1. [`.claude/skills/compile-wiki/SKILL.md`](.claude/skills/compile-wiki/SKILL.md): the whole philosophy in one file,
   especially the epistemics layer.
2. [`config/source-authority.yaml`](config/source-authority.yaml): how trust is modeled.
3. [`tools/wiki-cron.ps1`](tools/wiki-cron.ps1): how it runs unattended.
4. [`tools/ingest-sanitize.py`](tools/ingest-sanitize.py) and [`tools/wiki-guard.py`](tools/wiki-guard.py): how it stays safe.

## Running it

Windows-first: PowerShell 5.1+, Python 3, [Claude Code](https://claude.com/claude-code), `yt-dlp` for
YouTube, and the `notebooklm` CLI for NotebookLM. Adjust the absolute paths in the tools to your location
(the original lived at `C:\AI Projects\wiki`), add sources to `config/`, run `tools/register-crons.ps1` from an
elevated shell, and drop something into `raw/_inbox/`. The whole thing is also an Obsidian vault: open the
folder in Obsidian to browse the graph.

## License

MIT, see [LICENSE](LICENSE). (Applies to the engine. Any corpus you build is subject to its sources' own terms.)
