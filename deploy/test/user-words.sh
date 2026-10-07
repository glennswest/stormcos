#!/usr/bin/env bash
# The words users see (#253): "image" and "container", never "golden" or "CoW".
#
#   sc-build deploy/test/user-words.sh
#
# Checks the user-facing docs: the README up to its engineering section, and
# the docs written for operators. Code spans (`golden-stormpump-…`,
# `build-goldens.sh`) and link targets are internal names and are allowed;
# prose is not. docs/GLOSSARY.md maps the two vocabularies, and the
# engineering docs keep the build's own words.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import re, sys
CHECKED = ["docs/CLUSTER.md", "docs/storage-story.md", "docs/INSTALL-CONFIG.md",
           "docs/NETWORK-TYPE.md", "docs/presentation.md"]
WORDS = re.compile(r"\bgoldens?\b|\bCoW\b|copy-on-write", re.I)
def prose(text):
    text = re.sub(r"```.*?```", "", text, flags=re.S)        # code blocks
    text = re.sub(r"`[^`\n]*`", "", text)                      # code spans
    return re.sub(r"\]\([^)]*\)", "]", text)                   # link targets
texts = {}
readme = open("README.md").read()
cut = readme.find("## How it is built and released")
texts["README.md (overview)"] = readme[:cut if cut >= 0 else None]
for f in CHECKED:
    texts[f] = open(f).read()
fails = 0
for name, text in texts.items():
    for n, line in enumerate(prose(text).splitlines(), 1):
        if WORDS.search(line):
            fails += 1
            print(f"   [FAIL] {name}: {line.strip()[:120]}")
    if not any(WORDS.search(l) for l in prose(text).splitlines()):
        print(f"   [ok] {name}")
if fails:
    print(f"FAIL: {fails} line(s) say golden/CoW where users read (docs/GLOSSARY.md)")
    sys.exit(1)
PY
echo "PASS: user-words"
