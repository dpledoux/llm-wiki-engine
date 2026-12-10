# wiki-hygiene-check.py
# Deterministic (no-LLM, near-zero-cost) wiki hygiene scanner.
# Generalizes the one-off tools/_dangler_check_*.py scripts into one standing check.
#
# Finds three classes of rot in the compiled knowledge layer:
#   1. GHOST links     - [[X]] in a compiled article where X is neither a compiled
#                        article nor a raw source. Needs human/LLM judgment -> REPORT.
#   2. ORPHAN sources  - a raw source listed in .compiled-manifest.txt that NO compiled
#                        article backlinks. Mechanically fixable (additive) -> AUTO-FIX.
#   3. TRUE orphans    - a compiled article with zero links in AND out -> REPORT.
#
# Writes a structured report to compiled/.hygiene-report.md and prints a summary.
# Exit code: 0 = clean (cron skips the LLM launch), 1 = issues found (cron launches the
# wiki-hygiene skill session to act on the report).
#
# Run standalone:  python tools/wiki-hygiene-check.py
# Invoked by:      tools/wiki-hygiene-cron.ps1 (weekly), and compile-wiki's lint pass.

import os, re, glob, sys, datetime

WIKI = r"C:\AI Projects\wiki"
os.chdir(WIKI)

LINK_RE = re.compile(r"\[\[([^\]]+)\]\]")
MANIFEST = "compiled/.compiled-manifest.txt"
REPORT = "compiled/.hygiene-report.md"


def slug_of(path):
    b = os.path.basename(path.replace("\\", "/"))
    return b[:-3].lower() if b.lower().endswith(".md") else b.lower()


def md_files(pattern):
    return [p for p in glob.glob(pattern, recursive=True)
            if not os.path.basename(p).startswith(".")]


# --- build slug universes ---------------------------------------------------
compiled_files = md_files("compiled/**/*.md")
raw_files = md_files("raw/**/*.md")
other_files = md_files("memory/**/*.md") + md_files("*.md")

compiled_slugs = set(slug_of(p) for p in compiled_files)
raw_slugs = set(slug_of(p) for p in raw_files)
all_slugs = compiled_slugs | raw_slugs | set(slug_of(p) for p in other_files)

# --- scan compiled articles -------------------------------------------------
ghost = {}            # target text -> sorted list of articles that link it
incoming_raw = set()  # raw slug that has >=1 incoming link from a compiled article
deg = {}              # compiled article path -> link count (in+out), for true-orphan check
for f in compiled_files:
    deg.setdefault(f, 0)

for f in compiled_files:
    try:
        txt = open(f, encoding="utf-8").read()
    except Exception:
        continue
    for m in LINK_RE.findall(txt):
        target = m.split("|")[0].split("#")[0].strip()
        if not target:
            continue
        t = slug_of(target)
        deg[f] += 1                      # outgoing edge
        if target.startswith("raw/") or t in raw_slugs:
            incoming_raw.add(t)
            continue
        if t in compiled_slugs:
            # incoming edge to the target compiled article
            for cf in compiled_files:
                if slug_of(cf) == t:
                    deg[cf] = deg.get(cf, 0) + 1
                    break
            continue
        if t not in all_slugs:
            ghost.setdefault(target, []).append(os.path.basename(f))

# --- orphan sources (in manifest, no compiled backlink) ---------------------
orphan_sources = []
if os.path.exists(MANIFEST):
    for line in open(MANIFEST, encoding="utf-8"):
        line = line.strip()
        if not line:
            continue
        if slug_of(line) not in incoming_raw:
            orphan_sources.append(line.replace("\\", "/"))

# --- true orphans (compiled article, zero links in+out) ---------------------
true_orphans = sorted(os.path.relpath(f).replace("\\", "/")
                      for f in compiled_files if deg.get(f, 0) == 0)

# --- write report -----------------------------------------------------------
n_ghost = len(ghost)
n_orphan = len(orphan_sources)
n_true = len(true_orphans)
total = n_ghost + n_orphan + n_true

lines = []
lines.append("# Wiki hygiene report")
lines.append("")
lines.append(f"_Generated {datetime.datetime.now():%Y-%m-%d %H:%M} by wiki-hygiene-check.py_")
lines.append("")
lines.append(f"- Ghost links (REPORT - needs judgment): **{n_ghost}**")
lines.append(f"- Orphan sources (AUTO-FIX - add backlink): **{n_orphan}**")
lines.append(f"- True orphans (compiled, fully disconnected): **{n_true}**")
lines.append("")

lines.append("## Orphan sources -- AUTO-FIX (add a backlink)")
lines.append("Each is a raw source in the compiled manifest that no compiled article cites.")
lines.append("Fix: find the compiled article whose content this source fed and append it to")
lines.append("that article's Sources/Related backlinks. Additive only -- do not rewrite prose.")
lines.append("")
if orphan_sources:
    for s in sorted(orphan_sources):
        lines.append(f"- [ ] `{s}`  -> `[[{slug_of(s)}]]`")
else:
    lines.append("_none_")
lines.append("")

lines.append("## Ghost links -- REPORT (needs judgment, do NOT auto-rewrite)")
lines.append("A `[[target]]` pointing at no existing note. Either the target article should")
lines.append("be created, or the link is mis-slugged and should be corrected. Propose a")
lines.append("resolution per ghost; apply only the unambiguous ones, leave the rest checked-off here.")
lines.append("")
if ghost:
    for t in sorted(ghost):
        srcs = sorted(set(ghost[t]))
        lines.append(f"- [ ] `[[{t}]]`  <- {srcs}")
else:
    lines.append("_none_")
lines.append("")

lines.append("## True orphans -- REPORT (compiled article with no links at all)")
if true_orphans:
    for f in true_orphans:
        lines.append(f"- [ ] `{f}`")
else:
    lines.append("_none_")
lines.append("")

open(REPORT, "w", encoding="utf-8").write("\n".join(lines))

print(f"wiki-hygiene: ghosts={n_ghost} orphan-sources={n_orphan} true-orphans={n_true}")
print(f"report -> {REPORT}")
sys.exit(1 if total else 0)
