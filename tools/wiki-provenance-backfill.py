# wiki-provenance-backfill.py
# One-time (idempotent) deterministic backfill of the epistemics provenance
# frontmatter for compiled articles that predate the epistemics layer. ADDITIVE
# ONLY: it inserts missing HARD keys (speaker/asserted/authority_tier/corroboration/
# class, + confidence if absent) using the SAME defaults compile-wiki is instructed
# to use when raw data is thin (config/source-authority.yaml default_tier; a single
# source -> corroboration 1; multi-source -> "multiple"; class durable). It NEVER
# edits the article body, never changes an existing value, and marks each touched
# article with `backfilled: <date>` so a future recompile can refine the defaults.
#
# This is the companion that lets wiki-guard's provenance gate pass corpus-wide.
# Run:   python tools/wiki-provenance-backfill.py            (apply)
#        python tools/wiki-provenance-backfill.py --dry-run  (report only)

import os, re, glob, sys, argparse, datetime

WIKI = r"C:\AI Projects\wiki"
DEFAULT_TIER = "medium"     # mirrors config/source-authority.yaml default_tier
TODAY = datetime.date.today().isoformat()


def parse_args():
    p = argparse.ArgumentParser(description="Additive backfill of epistemics frontmatter.")
    p.add_argument("--root", default=os.path.join(WIKI, "compiled"))
    p.add_argument("--dry-run", action="store_true")
    return p.parse_args()


def is_article(p):
    b = os.path.basename(p).lower()
    return not b.startswith(".") and b not in ("index.md", "superseded-beliefs.md")


def split_fm(t):
    if t.startswith("---"):
        e = t.find("\n---", 3)
        if e != -1:
            body_start = t.find("\n", e + 1)
            return t[3:e], t[body_start + 1:] if body_start != -1 else ""
    return None, t


def has_key(fm, key):
    return bool(fm) and re.search(r"(?m)^%s\s*:" % re.escape(key), fm)


def get_value(fm, key):
    m = re.search(r"(?m)^%s\s*:\s*(.+?)\s*$" % re.escape(key), fm or "")
    return m.group(1).strip() if m else None


def count_compiled_from(fm):
    if not fm:
        return 0
    m = re.search(r"(?m)^compiled_from\s*:\s*(.*)$", fm)
    if not m:
        return 0
    inline = m.group(1).strip()
    if inline.startswith("["):
        items = [x for x in inline.strip("[]").split(",") if x.strip()]
        return len(items) or 1
    if inline:
        return 1   # single inline value
    # block list: count subsequent '  - ' lines
    lines = fm.splitlines()
    start = None
    for i, ln in enumerate(lines):
        if re.match(r"^compiled_from\s*:\s*$", ln):
            start = i + 1
            break
    if start is None:
        return 1
    n = 0
    for ln in lines[start:]:
        if re.match(r"^\s*-\s+", ln):
            n += 1
        elif ln.strip() == "":
            continue
        else:
            break
    return n or 1


def main():
    a = parse_args()
    files = [p for p in glob.glob(os.path.join(a.root, "**", "*.md"), recursive=True)
             if is_article(p)]
    touched = 0
    for f in files:
        t = open(f, encoding="utf-8").read()
        fm, body = split_fm(t)
        had_fm = fm is not None
        fm = fm or ""

        corro = count_compiled_from(fm) if had_fm else 0
        if corro <= 0:
            corro = 1
        defaults = {
            "speaker": "multiple" if corro > 1 else "unknown",
            "asserted": get_value(fm, "last_compiled") or "unknown",
            "authority_tier": DEFAULT_TIER,
            "corroboration": str(corro),
            "class": "durable",
        }
        additions = []
        if not has_key(fm, "confidence"):
            additions.append(("confidence", "Med"))
        for k in ["speaker", "asserted", "authority_tier", "corroboration", "class"]:
            if not has_key(fm, k):
                additions.append((k, defaults[k]))
        if not additions:
            continue

        touched += 1
        if a.dry_run:
            print(f"would backfill {os.path.relpath(f, a.root)}: {[k for k, _ in additions]}")
            continue

        add_lines = [f"{k}: {v}" for k, v in additions]
        if not has_key(fm, "backfilled"):
            add_lines.append(f"backfilled: {TODAY}")
        fm_body = fm.strip("\n")
        new_fm = fm_body + ("\n" if fm_body else "") + "\n".join(add_lines)
        new_text = "---\n" + new_fm + "\n---\n" + (body if had_fm else t)
        # if there was no frontmatter, body==t already holds the whole original file
        with open(f, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(new_text)

    print(f"backfill {'(dry-run) ' if a.dry_run else ''}complete: {touched} articles "
          f"{'would be ' if a.dry_run else ''}touched (additive frontmatter only)")


if __name__ == "__main__":
    main()
