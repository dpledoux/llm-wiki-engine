# wiki-resurface.py
# Deterministic (no-LLM, zero-token) SPACED RESURFACING of relevant old notes.
# The active-recall gap (plan 2026-06-15 G2): today knowledge surfaces only when you
# search for it. This pushes a few still-relevant OLD articles back at you, chosen by
# relevance to what you've been doing AND weighted by the epistemics layer -- durable,
# higher-authority, better-corroborated notes resurface first; stale time-sensitive
# ones route to RE-VERIFY instead of being surfaced as if fresh. Anti-repeat state
# keeps it from showing you the same note twice. Feeds a section of the daily brief.
#
# Relevance context = what you've been engaging with:
#   - recent demand-log queries (compiled/.demand-log.jsonl) -- explicit interest
#   - recently compiled articles (frontmatter last_compiled within --recent-days)
#   - the index Open Threads section -- unfinished business
# Candidates = OLDER articles (not recently compiled) not in the anti-repeat cooldown.
#
# Writes compiled/.resurface.md (read by the daily brief) + compiled/.resurface-state.json.
# Run:  python tools/wiki-resurface.py            (apply, update state)
#       python tools/wiki-resurface.py --no-state (preview, do not record)

import os, re, glob, json, argparse, datetime

WIKI = r"C:\AI Projects\wiki"
TODAY = datetime.date.today()

STOP = set("""
a an the and or but if then else of to in on at by for with from into over under is
are was were be been being am do does did doing have has had having this that these
those it its as not no so than too very can could should would may might must will
shall what which who when where why how all any both each more most other some such
only own same you your they them their we our us i me my new use used using get make
see way also just like one two three per via vs etc here there about above after again
""".split())


def parse_args():
    p = argparse.ArgumentParser(description="Epistemics-weighted spaced resurfacing.")
    p.add_argument("--root", default=os.path.join(WIKI, "compiled"))
    p.add_argument("--top", type=int, default=5)
    p.add_argument("--recent-days", type=int, default=10, help="a compile this recent is context, not a candidate")
    p.add_argument("--cooldown", type=int, default=30, help="do not resurface the same note within N days")
    p.add_argument("--demand", type=int, default=40, help="how many recent demand-log queries to weigh")
    p.add_argument("--reverify-half-life", type=int, default=90, help="time-sensitive older than this -> re-verify")
    p.add_argument("--no-state", action="store_true", help="preview: do not write the anti-repeat state")
    return p.parse_args()


def is_article(p):
    b = os.path.basename(p).lower()
    return b.endswith(".md") and not b.startswith(".") and b not in ("index.md", "superseded-beliefs.md")


def tokenize(t):
    t = re.sub(r"\[\[([^\]|#]+)(?:[#|][^\]]*)?\]\]", r"\1", t)
    t = re.sub(r"[`*_>#|\-]", " ", t)
    return [w for w in re.findall(r"[a-z0-9][a-z0-9']+", t.lower())
            if len(w) >= 3 and w not in STOP]


def split_fm(t):
    if t.startswith("---"):
        e = t.find("\n---", 3)
        if e != -1:
            bs = t.find("\n", e + 1)
            return t[3:e], (t[bs + 1:] if bs != -1 else "")
    return "", t


def fm_val(fm, key):
    m = re.search(r"(?m)^%s\s*:\s*(.+?)\s*$" % re.escape(key), fm)
    return m.group(1).strip() if m else None


def parse_date(s):
    if not s:
        return None
    m = re.match(r"(\d{4})-(\d{2})-(\d{2})", s)
    if not m:
        return None
    try:
        return datetime.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except Exception:
        return None


def title_of(body, fallback):
    m = re.search(r"(?m)^#\s+(.+)$", body)
    return m.group(1).strip() if m else fallback


def first_line(body):
    for ln in body.splitlines():
        s = ln.strip()
        if s and not s.startswith("#") and not s.startswith("["):
            return s
    return ""


AUTH_MULT = {"high": 1.3, "medium": 1.0, "low": 0.8, "deprecated": 0.4}


def main():
    a = parse_args()
    root = a.root
    state_path = os.path.join(root, ".resurface-state.json")
    out_path = os.path.join(root, ".resurface.md")

    # anti-repeat state
    surfaced = {}
    if os.path.exists(state_path):
        try:
            surfaced = json.load(open(state_path, encoding="utf-8")).get("surfaced", {})
        except Exception:
            surfaced = {}

    # ---- build the relevance profile (term -> weight) --------------------
    profile = {}

    def add_terms(text, weight):
        for w in set(tokenize(text)):   # set: presence, not raw frequency, per source
            profile[w] = profile.get(w, 0.0) + weight

    # demand-log queries (explicit interest, strongest signal)
    dlog = os.path.join(root, ".demand-log.jsonl")
    if os.path.exists(dlog):
        lines = [l for l in open(dlog, encoding="utf-8").read().splitlines() if l.strip()]
        for line in lines[-a.demand:]:
            try:
                add_terms(json.loads(line).get("query", ""), 3.0)
            except Exception:
                pass

    # index Open Threads (unfinished business)
    idx = os.path.join(root, "index.md")
    if os.path.exists(idx):
        it = open(idx, encoding="utf-8").read()
        m = re.search(r"(?ms)^##\s+Open Threads.*?(?=^\Z)", it)
        if m:
            add_terms(m.group(0), 2.0)

    # ---- load all articles ----------------------------------------------
    arts = []
    for f in glob.glob(os.path.join(root, "**", "*.md"), recursive=True):
        if not is_article(f):
            continue
        raw = open(f, encoding="utf-8").read()
        fm, body = split_fm(raw)
        rel = os.path.relpath(f, root).replace("\\", "/")
        lc = parse_date(fm_val(fm, "last_compiled"))
        arts.append({
            "rel": rel,
            "slug": os.path.basename(f)[:-3],
            "title": title_of(body, os.path.basename(f)[:-3]),
            "summary": first_line(body),
            "terms": set(tokenize(body)),
            "last_compiled": lc,
            "authority": (fm_val(fm, "authority_tier") or "medium").lower(),
            "corro": int(re.sub(r"\D", "", fm_val(fm, "corroboration") or "1") or "1"),
            "klass": (fm_val(fm, "class") or "durable").lower(),
            "asserted": parse_date(fm_val(fm, "asserted")),
        })

    # recently compiled articles feed the profile and are NOT candidates
    recent_cut = TODAY - datetime.timedelta(days=a.recent_days)
    cooldown_cut = TODAY - datetime.timedelta(days=a.cooldown)
    hl_cut = TODAY - datetime.timedelta(days=a.reverify_half_life)

    for art in arts:
        if art["last_compiled"] and art["last_compiled"] >= recent_cut:
            add_terms(" ".join(art["title"].split()), 1.0)

    # ---- score candidates -----------------------------------------------
    surface, reverify = [], []
    for art in arts:
        # candidate gate: not recently compiled
        if art["last_compiled"] and art["last_compiled"] >= recent_cut:
            continue
        # anti-repeat cooldown
        last = parse_date(surfaced.get(art["rel"]))
        if last and last >= cooldown_cut:
            continue
        # stale time-sensitive -> re-verify lane (not surfaced as fresh)
        if art["klass"].startswith("time") and art["asserted"] and art["asserted"] < hl_cut:
            reverify.append(art)
            continue
        overlap = sum(profile[t] for t in art["terms"] if t in profile)
        if overlap <= 0:
            continue
        denom = max(1.0, (len(art["terms"]) ** 0.5))
        base = overlap / denom
        w = AUTH_MULT.get(art["authority"], 1.0) \
            * (1 + min(art["corro"], 5) * 0.06) \
            * (1.15 if art["klass"] == "durable" else 1.0)
        art["score"] = round(base * w, 2)
        surface.append(art)

    surface.sort(key=lambda x: -x["score"])
    top = surface[:a.top]
    reverify.sort(key=lambda x: (x["asserted"] or datetime.date.min))

    # ---- write output ----------------------------------------------------
    L = ["# Resurfaced notes (G2 -- spaced, epistemics-weighted)", ""]
    L.append(f"_Generated {datetime.datetime.now():%Y-%m-%d %H:%M} by wiki-resurface.py "
             f"-- relevant to recent queries + compiles + open threads, durable/corroborated first_")
    L.append("")
    L.append("## Worth revisiting")
    if top:
        for art in top:
            L.append(f"- [[{art['slug']}]] -- {art['title']}  "
                     f"_(auth:{art['authority']} corro:{art['corro']} {art['klass']}; score {art['score']})_")
            if art["summary"]:
                L.append(f"  > {art['summary'][:200]}")
    else:
        L.append("_nothing relevant past the cooldown this run_")
    L.append("")
    L.append("## Stale -> route to re-verify (time-sensitive, past half-life)")
    if reverify:
        for art in reverify[:a.top]:
            L.append(f"- [[{art['slug']}]] -- asserted {art['asserted']} (> {a.reverify_half_life}d) -- re-check against current sources")
    else:
        L.append("_none_")
    L.append("")
    open(out_path, "w", encoding="utf-8").write("\n".join(L))

    # ---- update anti-repeat state ---------------------------------------
    if not a.no_state:
        for art in top:
            surfaced[art["rel"]] = TODAY.isoformat()
        json.dump({"surfaced": surfaced}, open(state_path, "w", encoding="utf-8"), indent=0)

    print(f"wiki-resurface: surfaced={len(top)} reverify={len(reverify)} "
          f"candidates-scored={len(surface)} (state {'NOT ' if a.no_state else ''}updated)")
    print(f"out -> {out_path}")


if __name__ == "__main__":
    main()
