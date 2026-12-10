---
name: wiki-export
description: Export the compiled wiki to JSONL fine-tuning training data. Use when the user asks to export the wiki for finetuning, build a training set, or prep the corpus for a custom model. Converts compiled/ articles into instruction→response pairs. This is Karpathy's endpoint — the wiki becomes training data so the LLM knows the domain in its weights, not just context. Gated on corpus size: meaningful only at ~200+ articles.
---

# wiki-export

The finetuning-path builder. Karpathy's stated north star: once the wiki is a real corpus, generate synthetic training data from it and fine-tune so the model "knows" the domain in its weights instead of pulling it into context every time.

This skill builds the export pipeline NOW. The actual training run waits on corpus size — but the button is installed.

## Critical rules (read first)

- **Quality gate.** A fine-tune on a thin corpus is worse than no fine-tune. Check article count first: under ~200 compiled articles, report the count and recommend waiting rather than exporting a weak set.
- **The wiki is the source of truth.** Export reads `compiled/` only — never `raw/` (raw is unsynthesized) and never invents Q&A pairs not grounded in an article.
- **Synthetic Q&A must be answerable from the article.** Each generated question must be answerable purely from its source article. No outside knowledge, no hallucinated specifics.
- **Provenance in every record.** Each JSONL line carries the source article path so a bad pair can be traced and removed.

## Prerequisites

- `compiled/` populated (run compile-wiki first)
- ~200+ articles for a meaningful run (fewer is fine for a pipeline smoke-test)

## The pass (run in order)

### 1. Gauge corpus
- Count `compiled/**/*.md` (excluding index.md).
- If < 200: report `Corpus: <N> articles. Below the 200-article threshold for a quality fine-tune. Pipeline verified; recommend waiting.` Then proceed only if the user explicitly wants a smoke-test export.

### 2. Generate Q&A pairs
For each compiled article, generate 3-8 instruction→response pairs:
- **Factual**: "What is X?" → the article's definition
- **Relational**: "How does X relate to Y?" → using the article's backlinks
- **Applied**: "When would you use X?" → from the article's application notes
- **Donovan-voice**: "What's Donovan's view on X?" → only where the article records a stated preference/decision

Each pair grounded strictly in the source article.

### 3. Write JSONL
Write to `wiki/outputs/training/wiki-corpus-YYYY-MM-DD.jsonl`. One record per line, in the messages format:

```json
{"messages":[{"role":"user","content":"<question>"},{"role":"assistant","content":"<answer>"}],"source":"compiled/concepts/llm-knowledge-base.md"}
```

### 4. Split
Produce a 90/10 train/validation split: `wiki-corpus-YYYY-MM-DD.train.jsonl` and `.val.jsonl`.

### 5. Report
```
wiki-export complete
- Articles processed: <N>
- Training pairs: <P>
- Train/val: <train>/<val>
- Output: wiki/outputs/training/wiki-corpus-YYYY-MM-DD.{train,val}.jsonl
- Ready for: <fine-tuning target>
```

## Fine-tuning target

JSONL messages-format is portable. Targets, in order of preference:
1. **OpenAI fine-tuning API** (gpt-4o-mini class) — most mature, accepts this format directly
2. **Together.ai / Fireworks** — open-model fine-tuning (Llama, Qwen) if a local/open model is wanted
3. **Local LoRA** (Unsloth/Axolotl) — full control, runs on a single GPU for Haiku-class models

Note: Anthropic does not currently offer open fine-tuning for Claude, so the trained student model will be a non-Claude model carrying Donovan's domain. It complements (not replaces) Claude + wiki-search retrieval.

## Automation

`wiki-cron` can call this on a monthly cadence once the corpus crosses 200 articles. Until then it stays manual — there's no value in re-exporting a thin corpus.

## Related
- `compile-wiki` — produces the `compiled/` corpus this exports
- Plan: `plans/2026-06-02-llm-knowledge-base-os.html` §04 Phase 4
- Karpathy's endpoint: "synthetic data generation + finetuning to have your LLM know the data in its weights instead of just context windows"
