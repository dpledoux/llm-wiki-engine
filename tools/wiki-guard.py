# wiki-guard.py
# Deterministic (no-LLM) integrity gate for the compiled wiki. Two guards in one:
#
#   1. DESTRUCTIVE-MERGE / SHRINK GUARD. Compares each compiled article in the
#      working tree against its committed version (git). If an article SHRANK past
#      a threshold or DROPPED backlinks WITHOUT a matching new entry in
#      superseded-beliefs.md, that is the exact 800-words-lost failure -> BLOCK.
#      A legitimate supersession writes a superseded-beliefs entry, so it passes by
#      design; an accidental destructive merge does not.
#
#   2. FRONTMATTER PROVENANCE GATE. Every compiled article must carry the epistemics
#      provenance frontmatter (confidence + speaker + asserted + authority_tier +
#      corroboration + class). This makes compile-wiki's "no confident fiction" rule
#      deterministically enforced instead of merely instructed. compiled_from is a
#      WARNING (legacy articles predate the contract and sources cannot be fabricated).
#
# It is a GATE: nonzero exit blocks. compile-wiki runs it in its lint pass BEFORE the
# commit step (working tree vs HEAD), so a destructive merge / stripped provenance is
# caught before it is committed. Also runnable standalone for a standing audit.
#
# Run:   python tools/wiki-guard.py                 (gate articles changed vs HEAD)
#        python tools/wiki-guard.py --scope all     (audit provenance corpus-wide)
# Exit:  0 = clean, 1 = violation(s).

import os, re, glob, sys, argparse, subprocess

WIKI = r"C:\AI Projects\wiki"
HARD_FIELDS = ["confidence", "speaker", "asserted", "authority_tier", "corroboration", "class"]
WARN_FIELDS = ["compiled_from"]
LINK_RE = re.compile(r"\[\[")


def parse_args():
    p = argparse.ArgumentParser(description="Shrink-guard + provenance gate for compiled/.")
    p.add_argument("--repo", default=WIKI, help="git repo root (default: the wiki)")
    p.add_argument("--root", default="compiled", help="compiled dir relative to repo")
    p.add_argument("--base", default="HEAD", help="git ref to compare against (default HEAD)")
    p.add_argument("--scope", choices=["changed", "all"], default="changed",
                   help="frontmatter gate scope: changed-vs-base (default) or all")
    p.add_argument("--shrink-ratio", type=float, default=0.30)
    p.add_argument("--min-words-lost", type=int, default=120)
    p.add_argument("--hard-words-lost", type=int, default=400)
    p.add_argument("--backlink-drop", type=int, default=3)
    p.add_argument("--report", default=None)
    return p.parse_args()


def git(repo, *args):
    try:
        r = subprocess.run(["git", "-C", repo, *args],
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        return r.returncode, r.stdout
    except Exception:
        return 1, ""


def base_version(repo, base, relpath):
    rc, out = git(repo, "show", f"{base}:{relpath}")
    return out if rc == 0 else None


def is_article(p):
    b = os.path.basename(p).lower()
    return b.endswith(".md") and not b.startswith(".") and b not in ("index.md", "superseded-beliefs.md")


def strip_fm(t):
    if t.startswith("---"):
        e = t.find("\n---", 3)
        if e != -1:
            nl = t.find("\n", e + 1)
            return t[nl + 1:] if nl != -1 else ""
    return t


def frontmatter(t):
    if not t.startswith("---"):
        return None
    e = t.find("\n---", 3)
    return t[3:e] if e != -1 else None


def has_key(fm, key):
    return bool(fm) and re.search(r"(?m)^%s\s*:" % re.escape(key), fm)


def words(t):
    return len(re.findall(r"\S+", strip_fm(t)))


def backlinks(t):
    return len(LINK_RE.findall(t))


def changed_files(repo, base, root):
    rc, out = git(repo, "diff", "--name-only", base, "--", root)
    mod = [l.strip() for l in out.splitlines() if l.strip()]
    rc2, out2 = git(repo, "ls-files", "--others", "--exclude-standard", "--", root)
    new = [l.strip() for l in out2.splitlines() if l.strip()]
    return mod, new


def added_lines(base_text, work_text):
    base_set = set((base_text or "").splitlines())
    return [l for l in (work_text or "").splitlines() if l and l not in base_set]


def main():
    a = parse_args()
    repo = a.repo
    root_abs = os.path.join(repo, a.root)
    report = a.report or os.path.join(root_abs, ".guard-report.md")

    all_files = [p for p in glob.glob(os.path.join(root_abs, "**", "*.md"), recursive=True)
                 if is_article(p)]
    if not os.path.exists(os.path.join(repo, "compiled")) and not glob.glob(os.path.join(root_abs, "*.md")):
        pass

    def relp(p):
        return os.path.relpath(p, repo).replace("\\", "/")

    # ---- shrink / destructive-merge guard --------------------------------
    shrink_violations = []
    shrink_ok = []
    mod, new = changed_files(repo, a.base, a.root)
    sup_rel = f"{a.root}/superseded-beliefs.md"
    sup_base = base_version(repo, a.base, sup_rel) or ""
    sup_work = ""
    sup_path = os.path.join(repo, sup_rel)
    if os.path.exists(sup_path):
        sup_work = open(sup_path, encoding="utf-8").read()
    sup_added = "\n".join(added_lines(sup_base, sup_work)).lower()

    for rel in mod:
        if not is_article(rel):
            continue
        before = base_version(repo, a.base, rel)
        if before is None:
            continue
        path = os.path.join(repo, rel)
        if not os.path.exists(path):
            continue   # deletion is a separate concern
        after = open(path, encoding="utf-8").read()
        wb, wa = words(before), words(after)
        bb, ba = backlinks(before), backlinks(after)
        lost = wb - wa
        ratio = (lost / wb) if wb > 0 else 0.0
        shrank = wb >= 50 and ((lost >= a.min_words_lost and ratio >= a.shrink_ratio)
                               or lost >= a.hard_words_lost)
        bl_drop = (bb - ba) >= a.backlink_drop
        if not (shrank or bl_drop):
            continue
        slug = os.path.basename(rel)[:-3].lower()
        justified = (slug in sup_added) or (rel.lower() in sup_added)
        rec = {"rel": rel, "wb": wb, "wa": wa, "lost": lost, "ratio": round(ratio, 2),
               "bb": bb, "ba": ba, "shrank": shrank, "bl_drop": bl_drop}
        if justified:
            shrink_ok.append(rec)
        else:
            shrink_violations.append(rec)

    # ---- frontmatter provenance gate -------------------------------------
    if a.scope == "all":
        scope_files = [relp(p) for p in all_files]
    else:
        scope_files = [r for r in (mod + new) if is_article(r)]
    fm_hard = []     # (rel, [missing hard keys])
    fm_warn = []     # (rel, [missing warn keys])
    for rel in sorted(set(scope_files)):
        path = os.path.join(repo, rel)
        if not os.path.exists(path):
            continue
        t = open(path, encoding="utf-8").read()
        fm = frontmatter(t)
        miss_hard = [k for k in HARD_FIELDS if not has_key(fm, k)]
        miss_warn = [k for k in WARN_FIELDS if not has_key(fm, k)]
        if miss_hard:
            fm_hard.append((rel, miss_hard))
        if miss_warn:
            fm_warn.append((rel, miss_warn))

    # ---- report ----------------------------------------------------------
    n_sv, n_fh, n_fw = len(shrink_violations), len(fm_hard), len(fm_warn)
    L = ["# Wiki guard report (shrink-guard + provenance gate)", ""]
    L.append(f"_base={a.base} scope={a.scope}_")
    L.append("")
    L.append(f"- Destructive-shrink / backlink-loss VIOLATIONS (BLOCK): **{n_sv}**")
    L.append(f"- Provenance HARD violations (BLOCK): **{n_fh}**")
    L.append(f"- compiled_from warnings (report only): **{n_fw}**")
    L.append("")

    L.append("## Destructive-shrink / backlink-loss -- BLOCK")
    L.append("An article shrank past threshold or lost backlinks WITHOUT a matching new")
    L.append("`superseded-beliefs.md` entry. Either restore the lost content, or -- if this")
    L.append("is a real supersession -- record it in superseded-beliefs.md (then it passes).")
    L.append("")
    if shrink_violations:
        for r in shrink_violations:
            why = []
            if r["shrank"]:
                why.append(f"-{r['lost']}w ({int(r['ratio']*100)}%)")
            if r["bl_drop"]:
                why.append(f"backlinks {r['bb']}->{r['ba']}")
            L.append(f"- [ ] `{r['rel']}`  {', '.join(why)}")
    else:
        L.append("_none_")
    L.append("")
    if shrink_ok:
        L.append("## Shrinks ALLOWED (justified by a superseded-beliefs entry)")
        for r in shrink_ok:
            L.append(f"- `{r['rel']}`  -{r['lost']}w  (superseded entry found)")
        L.append("")

    L.append("## Provenance HARD violations -- BLOCK (run wiki-provenance-backfill.py)")
    L.append("Every compiled article must carry: " + ", ".join(HARD_FIELDS) + ".")
    L.append("")
    if fm_hard:
        for rel, miss in fm_hard:
            L.append(f"- [ ] `{rel}`  missing: {', '.join(miss)}")
    else:
        L.append("_none_")
    L.append("")

    L.append("## compiled_from -- WARN (legacy articles; cannot fabricate sources)")
    if fm_warn:
        for rel, miss in fm_warn:
            L.append(f"- `{rel}`")
    else:
        L.append("_none_")
    L.append("")

    os.makedirs(os.path.dirname(report), exist_ok=True)
    open(report, "w", encoding="utf-8").write("\n".join(L))

    print(f"wiki-guard: shrink-violations={n_sv} provenance-hard={n_fh} compiled_from-warn={n_fw}")
    print(f"report -> {report}")
    sys.exit(1 if (n_sv or n_fh) else 0)


if __name__ == "__main__":
    main()
