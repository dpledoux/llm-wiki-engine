# wiki-audit.py
# Deterministic (no-LLM, near-zero-cost) STANDING tension sweep over the whole
# compiled/ corpus. The twin of wiki-hygiene-check.py, for a different rot class:
# compile-wiki only reconciles articles *within one compile batch*, so duplicates
# and contradictions between articles written WEEKS APART are never re-detected.
# This is that missing standing re-scan (plan 2026-06-15 G3).
#
# Finds two classes of latent tension across compiled articles:
#   1. NEAR-DUPLICATES   - two articles whose prose overlaps past a threshold
#                          (exact normalized hash, or 3-word-shingle Jaccard).
#   2. CONTRADICTION CANDIDATES - two claim sentences from different articles that
#                          share rare topic terms but carry OPPOSING polarity
#                          markers (always/never, prefer/avoid, faster/slower...).
#
# It is a SENSOR, not the actuator. It only PROPOSES candidates; the wiki-audit
# skill (LLM) routes each into the existing entrenchment-gated epistemics actuator
# (supersede-with-log | competing-claims block | re-verify | cross-link), exactly
# like compile-wiki step 4. The contradiction heuristic is deliberately crude and
# tuned for precision (the actuator is the judgment layer; each finding costs an
# LLM session, so a healthy corpus must usually find nothing).
#
# Writes compiled/.audit-report.md and prints a one-line summary.
# Exit code: 0 = clean (cron skips the LLM launch), 1 = findings (cron launches
# the wiki-audit skill session to act on the report). Same cost gate as hygiene.
#
# Run standalone:  python tools/wiki-audit.py
#                  python tools/wiki-audit.py --shingle 0.30 --root compiled
# Invoked by:      tools/wiki-audit-cron.ps1 (weekly).

import os, re, glob, sys, hashlib, argparse, datetime

WIKI = r"C:\AI Projects\wiki"

STOP = set("""
a an the and or but if then else of to in on at by for with from into over under
is are was were be been being am do does did doing have has had having this that
these those it its as not no so than too very can could should would may might must
will shall here there what which who whom whose when where why how all any both each
few more most other some such only own same s t don dont not you your they them their
we our us he she his her i me my mine yours ours theirs about above after again against
between out off down up out per via vs etc eg ie also just like one two three new use
used using get got make made see way well much many lot less least first last next
""".split())

# Strong STANCE / comparison antonyms only. Weak/descriptive words (more, less,
# should, use, do, enable, "never coded") were dropped -- they fire on prose that
# merely DESCRIBES rather than takes an opposing position, and on a curated corpus
# (where corroboration is the norm) that buries the rare real contradiction in noise.
POS = {"always", "best", "better", "prefer", "preferred", "superior",
       "recommended", "recommend", "faster", "beats"}
NEG = {"never", "avoid", "avoids", "worse", "inferior", "antipattern",
       "anti-pattern", "deprecated", "slower", "reject", "rejects"}

SECTION_SKIP = ("sources", "related")


def parse_args():
    p = argparse.ArgumentParser(description="Standing dup/contradiction sweep over compiled/.")
    p.add_argument("--root", default=os.path.join(WIKI, "compiled"),
                   help="compiled/ directory to scan (default: the wiki compiled dir)")
    p.add_argument("--report", default=None, help="report path (default: <root>/.audit-report.md)")
    p.add_argument("--shingle", type=float, default=0.33,
                   help="3-word-shingle Jaccard threshold for near-duplicate (default 0.33)")
    p.add_argument("--prefilter", type=float, default=0.30,
                   help="token-set Jaccard pre-filter before shingle compare (default 0.30)")
    p.add_argument("--min-shared", type=int, default=4,
                   help="min shared rare terms for a contradiction candidate (default 4)")
    p.add_argument("--max-contra", type=int, default=25,
                   help="cap on contradiction candidates emitted (default 25)")
    return p.parse_args()


def strip_frontmatter(txt):
    if txt.startswith("---"):
        end = txt.find("\n---", 3)
        if end != -1:
            nl = txt.find("\n", end + 1)
            return txt[nl + 1:] if nl != -1 else ""
    return txt


def strip_boilerplate(txt):
    # drop trailing ## Sources / ## Related sections (link-dense navigation, not prose)
    lines = txt.split("\n")
    out, skip = [], False
    for ln in lines:
        m = re.match(r"^#{2,}\s+(.*)", ln)
        if m:
            skip = m.group(1).strip().lower().rstrip(":") in SECTION_SKIP
        if not skip:
            out.append(ln)
    return "\n".join(out)


def tokenize(txt):
    txt = re.sub(r"\[\[([^\]|#]+)(?:[#|][^\]]*)?\]\]", r"\1", txt)   # [[a|b]] -> a
    txt = re.sub(r"[`*_>#|\-]", " ", txt)
    toks = re.findall(r"[a-z0-9][a-z0-9']+", txt.lower())
    return [t.replace("'", "") for t in toks if len(t) >= 3 and t not in STOP]


def shingles(tokens, k=3):
    if len(tokens) < k:
        return set(tokens)
    return set(" ".join(tokens[i:i + k]) for i in range(len(tokens) - k + 1))


def jaccard(a, b):
    if not a or not b:
        return 0.0
    inter = len(a & b)
    if inter == 0:
        return 0.0
    return inter / len(a | b)


def split_sentences(txt):
    # naive: break on sentence punctuation and hard newlines; good enough for a sensor
    parts = re.split(r"(?<=[.!?;])\s+|\n+", txt)
    return [s.strip() for s in parts if len(s.strip()) > 25]


def md_files(root):
    return [p for p in glob.glob(os.path.join(root, "**", "*.md"), recursive=True)
            if not os.path.basename(p).startswith(".")
            and os.path.basename(p).lower() != "index.md"]


def rel(p, root):
    try:
        return os.path.relpath(p, root).replace("\\", "/")
    except Exception:
        return os.path.basename(p)


def pair_key(kind, a, b, sa="", sb=""):
    # stable 8-char key for a finding so an adjudicated dismissal STICKS across runs
    # (a "this is a false positive" decision is a durable actuator action, not a
    # finding that re-fires the cron every week). Order-independent.
    one = a + "||" + sa[:80]
    two = b + "||" + sb[:80]
    canon = kind + "|" + "|".join(sorted([one, two]))
    return hashlib.md5(canon.encode("utf-8")).hexdigest()[:8]


def load_dismissed(root):
    # adjudicated false positives: one key (first token) per non-comment line
    path = os.path.join(root, ".audit-dismissed.txt")
    keys = set()
    if os.path.exists(path):
        for line in open(path, encoding="utf-8"):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            keys.add(line.split()[0])
    return keys


def main():
    args = parse_args()
    root = args.root
    report = args.report or os.path.join(root, ".audit-report.md")

    dismissed = load_dismissed(root)
    files = md_files(root)
    arts = []   # per-article record
    corpus_df = {}   # term -> number of articles containing it (for rareness)

    for f in files:
        try:
            raw = open(f, encoding="utf-8").read()
        except Exception:
            continue
        body = strip_boilerplate(strip_frontmatter(raw))
        toks = tokenize(body)
        if not toks:
            continue
        tset = set(toks)
        sh = shingles(toks)
        nhash = hashlib.md5(" ".join(toks).encode("utf-8")).hexdigest()
        arts.append({"path": f, "rel": rel(f, root), "toks": toks, "tset": tset,
                     "sh": sh, "hash": nhash, "raw_body": body})
        for t in tset:
            corpus_df[t] = corpus_df.get(t, 0) + 1

    n = len(arts)
    N = max(n, 1)

    # ---- near-duplicate detection -----------------------------------------
    dups = []
    by_hash = {}
    for a in arts:
        by_hash.setdefault(a["hash"], []).append(a)
    seen_pairs = set()
    for h, group in by_hash.items():
        if len(group) > 1:
            for i in range(len(group)):
                for j in range(i + 1, len(group)):
                    key = tuple(sorted((group[i]["rel"], group[j]["rel"])))
                    seen_pairs.add(key)
                    k = pair_key("dup", group[i]["rel"], group[j]["rel"])
                    if k in dismissed:
                        continue
                    dups.append({"a": group[i]["rel"], "b": group[j]["rel"],
                                 "sim": 1.0, "kind": "exact", "key": k})
    for i in range(n):
        for j in range(i + 1, n):
            a, b = arts[i], arts[j]
            key = tuple(sorted((a["rel"], b["rel"])))
            if key in seen_pairs:
                continue
            if jaccard(a["tset"], b["tset"]) < args.prefilter:
                continue
            s = jaccard(a["sh"], b["sh"])
            if s >= args.shingle:
                seen_pairs.add(key)
                k = pair_key("dup", a["rel"], b["rel"])
                if k in dismissed:
                    continue
                dups.append({"a": a["rel"], "b": b["rel"],
                             "sim": round(s, 3), "kind": "shingle", "key": k})
    dups.sort(key=lambda d: -d["sim"])

    # ---- contradiction candidates -----------------------------------------
    # claim sentence = a sentence carrying >=1 polarity marker; index by its RARE
    # topic terms (df <= ~12% of corpus) so common words don't link everything.
    rare_cap = max(3, int(0.12 * N))
    claims = []   # (art_rel, sentence, polarity{'pos'|'neg'|'both'}, rare_terms set)
    for a in arts:
        for sent in split_sentences(a["raw_body"]):
            low = re.findall(r"[a-z0-9']+", sent.lower())
            lowset = set(w.replace("'", "") for w in low)
            has_pos = bool(lowset & POS)
            has_neg = bool(lowset & NEG)
            # require a CLEAN stance: exactly one polarity. A mixed sentence is
            # ambiguous (often descriptive) and previously opposed everything.
            if has_pos == has_neg:
                continue
            terms = set(t for t in tokenize(sent)
                        if t not in POS and t not in NEG and corpus_df.get(t, 0) <= rare_cap)
            if len(terms) < args.min_shared:
                continue
            allterms = set(t for t in tokenize(sent) if t not in POS and t not in NEG)
            pol = "pos" if has_pos else "neg"
            claims.append({"rel": a["rel"], "sent": sent.strip(),
                           "pol": pol, "terms": terms, "all": allterms})

    contradictions = []
    seen_contra = set()
    for i in range(len(claims)):
        for j in range(i + 1, len(claims)):
            c1, c2 = claims[i], claims[j]
            if c1["rel"] == c2["rel"]:
                continue
            if c1["pol"] == c2["pol"]:        # opposing polarity only
                continue
            shared = c1["terms"] & c2["terms"]
            if len(shared) < args.min_shared:
                continue
            # echo-guard: near-identical sentences are the SAME claim restated
            # across cross-linked articles (corroboration), not a contradiction.
            if jaccard(c1["all"], c2["all"]) >= 0.5:
                continue
            seen = (c1["rel"], c1["sent"][:60], c2["rel"], c2["sent"][:60])
            if seen in seen_contra:
                continue
            seen_contra.add(seen)
            k = pair_key("contra", c1["rel"], c2["rel"], c1["sent"], c2["sent"])
            if k in dismissed:
                continue
            contradictions.append({"a": c1["rel"], "sa": c1["sent"],
                                   "b": c2["rel"], "sb": c2["sent"],
                                   "shared": sorted(shared), "key": k})
    contradictions.sort(key=lambda c: -len(c["shared"]))
    contradictions = contradictions[:args.max_contra]

    # ---- write report ------------------------------------------------------
    n_dup, n_con = len(dups), len(contradictions)
    total = n_dup + n_con
    L = []
    L.append("# Wiki audit report (standing tension sweep)")
    L.append("")
    L.append(f"_Generated {datetime.datetime.now():%Y-%m-%d %H:%M} by wiki-audit.py over {n} articles_")
    L.append("")
    L.append(f"- Near-duplicate pairs (ACT - consolidate additively, NEVER destructively merge): **{n_dup}**")
    L.append(f"- Contradiction candidates (ACT - route through the epistemics actuator): **{n_con}**")
    L.append("")
    L.append("> Each finding MUST terminate in a concrete actuator action (see the wiki-audit")
    L.append("> skill): supersede-with-log | competing-claims block | re-verify | cross-link |")
    L.append("> dismiss. This report is the input to that actuator, never the end state.")
    L.append("> A FALSE POSITIVE is dismissed durably: append its `key:` to")
    L.append("> `.audit-dismissed.txt` so it never re-fires the cron (the loop terminates).")
    L.append("")

    L.append("## Near-duplicate pairs -- ACT (consolidate, additively)")
    L.append("Two articles whose prose overlaps past threshold. Disposition: if a TRUE")
    L.append("duplicate, fold any unique content from the lesser into the more-entrenched")
    L.append("canonical article (additive), then replace the other with a redirect stub --")
    L.append("**discard nothing** (the 800-words-lost failure). If merely same-topic, add")
    L.append("`[[cross-links]]` and stop. Never destructively merge (P3 shrink-guard enforces this).")
    L.append("")
    if dups:
        for d in dups:
            L.append(f"- [ ] `{d['a']}`  <=>  `{d['b']}`  ({d['kind']}, sim={d['sim']}) key:{d['key']}")
    else:
        L.append("_none_")
    L.append("")

    L.append("## Contradiction candidates -- ACT (entrenchment-gated)")
    L.append("Opposing-polarity claims sharing rare topic terms. These are CANDIDATES, not")
    L.append("verdicts. Route each through the epistemics actuator (compile-wiki step 4):")
    L.append("supersede the less-entrenched side (log to `superseded-beliefs.md`) only when")
    L.append("entrenchment clearly favors one; else keep a **competing-claims** block + a")
    L.append("tracked item; if a side is stale/time-sensitive, route to **re-verify**. Many")
    L.append("candidates will be false positives (different context) -- dismiss those in-report.")
    L.append("")
    if contradictions:
        for c in contradictions:
            L.append(f"- [ ] shared: {', '.join(c['shared'])}  key:{c['key']}")
            L.append(f"      - `{c['a']}`: \"{c['sa'][:200]}\"")
            L.append(f"      - `{c['b']}`: \"{c['sb'][:200]}\"")
    else:
        L.append("_none_")
    L.append("")

    open(report, "w", encoding="utf-8").write("\n".join(L))

    print(f"wiki-audit: near-duplicates={n_dup} contradiction-candidates={n_con} (over {n} articles)")
    print(f"report -> {report}")
    sys.exit(1 if total else 0)


if __name__ == "__main__":
    main()
