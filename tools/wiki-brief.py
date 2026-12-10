# wiki-brief.py
# Deterministic (no-LLM, zero-token) DAILY BRIEF builder. The active-recall push
# (plan 2026-06-15 G1): a second brain must push knowledge at you, not just answer on
# demand. Summarizes what changed + what needs attention in the last window, by reading
# artifacts the other tools already produced (zero new computation, zero tokens):
#
#   - new compiled articles            (frontmatter last_compiled within the window)
#   - new superseded beliefs           (superseded-beliefs.md entries dated in window)
#   - open contradictions / dups       (compiled/.audit-report.md -- from wiki-audit)
#   - low-confidence / (inference)     (frontmatter confidence: Low / body markers)
#   - demand-log corpus gaps           (compiled/.demand-log.jsonl, gap:true in window)
#   - ghost-link article candidates    (compiled/.hygiene-report.md -- from wiki-hygiene)
#   - resurfaced notes (G2)            (compiled/.resurface.md -- from wiki-resurface)
#
# Writes compiled/.daily-brief.md (full, committed) and compiled/.daily-brief-telegram.txt
# (compact, <~3500 chars, for the morning Telegram push). wiki-brief.ps1 runs the
# resurfacer first, then this, then pushes + commits.
#
# Run:  python tools/wiki-brief.py [--days 1] [--hours 30]

import os, re, glob, json, argparse, datetime

WIKI = r"C:\AI Projects\wiki"
NOW = datetime.datetime.now()
TODAY = NOW.date()


def parse_args():
    p = argparse.ArgumentParser(description="Deterministic daily wiki brief.")
    p.add_argument("--root", default=os.path.join(WIKI, "compiled"))
    p.add_argument("--days", type=int, default=1, help="article date window (today minus N..today)")
    p.add_argument("--hours", type=int, default=30, help="log timestamp window")
    p.add_argument("--cap", type=int, default=5, help="max items shown per section")
    return p.parse_args()


def is_article(p):
    b = os.path.basename(p).lower()
    return b.endswith(".md") and not b.startswith(".") and b not in ("index.md", "superseded-beliefs.md")


def read(path):
    try:
        return open(path, encoding="utf-8").read()
    except Exception:
        return ""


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
    try:
        return datetime.date(int(m.group(1)), int(m.group(2)), int(m.group(3))) if m else None
    except Exception:
        return None


def title_of(body, fb):
    m = re.search(r"(?m)^#\s+(.+)$", body)
    return m.group(1).strip() if m else fb


def main():
    a = parse_args()
    root = a.root
    day_cut = TODAY - datetime.timedelta(days=a.days)
    ts_cut = NOW - datetime.timedelta(hours=a.hours)

    # ---- new compiled articles + low-confidence scan ---------------------
    new_articles, low_conf = [], []
    for f in glob.glob(os.path.join(root, "**", "*.md"), recursive=True):
        if not is_article(f):
            continue
        raw = read(f)
        fm, body = split_fm(raw)
        slug = os.path.basename(f)[:-3]
        lc = parse_date(fm_val(fm, "last_compiled"))
        if lc and lc >= day_cut:
            new_articles.append((slug, title_of(body, slug)))
        conf = (fm_val(fm, "confidence") or "").lower()
        if conf.startswith("low") or "(inference)" in body.lower():
            low_conf.append(slug)

    # ---- new superseded beliefs (entries dated in window) ----------------
    sup = read(os.path.join(root, "superseded-beliefs.md"))
    new_sup = []
    for m in re.finditer(r"(?m)^##\s+(\d{4}-\d{2}-\d{2})\s*::\s*(.+)$", sup):
        d = parse_date(m.group(1))
        if d and d >= day_cut:
            new_sup.append(m.group(2).strip())

    # ---- open contradictions / dups (from wiki-audit report) -------------
    audit = read(os.path.join(root, ".audit-report.md"))
    n_dup = n_con = 0
    md = re.search(r"Near-duplicate pairs.*?:\s*\*\*(\d+)\*\*", audit)
    mc = re.search(r"Contradiction candidates.*?:\s*\*\*(\d+)\*\*", audit)
    if md:
        n_dup = int(md.group(1))
    if mc:
        n_con = int(mc.group(1))

    # ---- demand-log corpus gaps (gap:true in window) ---------------------
    gaps = []
    for line in read(os.path.join(root, ".demand-log.jsonl")).splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            e = json.loads(line)
        except Exception:
            continue
        if not e.get("gap"):
            continue
        try:
            ts = datetime.datetime.fromisoformat(e.get("ts", "").split(".")[0])
        except Exception:
            ts = None
        if ts and ts >= ts_cut:
            gaps.append(e.get("query", "").strip())

    # ---- ghost-link article candidates (from hygiene report) ------------
    hyg = read(os.path.join(root, ".hygiene-report.md"))
    ghosts = re.findall(r"`\[\[([^\]]+)\]\]`", hyg)

    # ---- resurfaced notes (from wiki-resurface) -------------------------
    resurf = read(os.path.join(root, ".resurface.md"))
    resurf_items = []
    m = re.search(r"(?ms)^##\s+Worth revisiting\s*(.*?)^##", resurf + "\n## ")
    if m:
        for ln in m.group(1).splitlines():
            mm = re.match(r"^- \[\[([^\]]+)\]\] -- (.+?)\s+_\(", ln)
            if mm:
                resurf_items.append((mm.group(1), mm.group(2)))

    # ---- compose full brief ---------------------------------------------
    cap = a.cap
    L = [f"# Daily wiki brief -- {TODAY:%Y-%m-%d}", ""]
    L.append(f"_Generated {NOW:%Y-%m-%d %H:%M} by wiki-brief.py (deterministic, zero-token). "
             f"Window: articles since {day_cut}, logs last {a.hours}h._")
    L.append("")

    def section(title, items, fmt, empty="_nothing_"):
        L.append(f"## {title} ({len(items)})")
        if items:
            for it in items[:cap]:
                L.append(fmt(it))
            if len(items) > cap:
                L.append(f"- ...and {len(items) - cap} more")
        else:
            L.append(empty)
        L.append("")

    section("What changed -- new/updated articles", new_articles,
            lambda it: f"- [[{it[0]}]] -- {it[1]}")
    section("Changed its mind -- new superseded beliefs", new_sup,
            lambda it: f"- {it}")
    L.append(f"## Open tensions (audit)")
    L.append(f"- near-duplicate pairs: **{n_dup}** | contradiction candidates: **{n_con}**  "
             f"(see `.audit-report.md`)" if (n_dup or n_con) else "- none open (corpus reconciled)")
    L.append("")
    section("Corpus gaps -- recent queries answered poorly", gaps,
            lambda it: f"- {it}")
    section("Low-confidence / inference claims", low_conf,
            lambda it: f"- [[{it}]]")
    section("Ghost links -- article candidates", sorted(set(ghosts)),
            lambda it: f"- [[{it}]]")
    section("Resurfaced -- worth revisiting (G2)", resurf_items,
            lambda it: f"- [[{it[0]}]] -- {it[1]}")

    brief = "\n".join(L)
    open(os.path.join(root, ".daily-brief.md"), "w", encoding="utf-8").write(brief)

    # ---- compose compact Telegram body (<~3500 chars) -------------------
    T = [f"Wiki brief {TODAY:%Y-%m-%d}"]

    def tline(label, items, render):
        if items:
            shown = ", ".join(render(x) for x in items[:3])
            extra = f" +{len(items) - 3}" if len(items) > 3 else ""
            T.append(f"- {label} ({len(items)}): {shown}{extra}")

    tline("new/updated", new_articles, lambda x: x[1])
    tline("superseded", new_sup, lambda x: x[:40])
    if n_dup or n_con:
        T.append(f"- open tensions: {n_dup} dup / {n_con} contradiction")
    tline("corpus gaps", gaps, lambda x: x[:40])
    tline("low-confidence", low_conf, lambda x: x)
    tline("ghost candidates", sorted(set(ghosts)), lambda x: x)
    tline("resurfaced", resurf_items, lambda x: x[0])
    if len(T) == 1:
        T.append("(quiet day -- nothing new)")
    tg = "\n".join(T)[:3800]
    open(os.path.join(root, ".daily-brief-telegram.txt"), "w", encoding="utf-8").write(tg)

    quiet = (len(new_articles) + len(new_sup) + n_dup + n_con + len(gaps)) == 0
    print(f"wiki-brief: new={len(new_articles)} superseded={len(new_sup)} "
          f"tensions={n_dup + n_con} gaps={len(gaps)} low-conf={len(low_conf)} "
          f"ghosts={len(set(ghosts))} resurfaced={len(resurf_items)} "
          f"{'[QUIET]' if quiet else ''}")
    print("out -> compiled/.daily-brief.md + .daily-brief-telegram.txt")


if __name__ == "__main__":
    main()
