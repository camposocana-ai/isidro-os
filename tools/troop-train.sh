#!/bin/sh
# troop-train.sh [WORKDIR] [--install | --install-only] : trains the troop namer (Dec 20 2026, Isidro: "Yes, train it" / "lets make enemy
# recognition spotless") from every labelled picture, tests it on whole held-out matches, and with --install copies it
# into data/troops (TroopNamer.mlmodelc + protos.bin), where TroopID (Mac) and the iPhone app (copy-crhome.sh) load it.
#
#   1. tools/troop-autolabel.py      our own units from our plays            -> data/troops/auto
#   2. tools/troop-manifest.py       all labels (auto, labels.json, enemy clusters, replay labels) -> WORK/man.json
#   3. troopbench feats              Vision feature prints + variants (our units recoloured red, flipped, zoomed)
#   4. troopbench clean              2-fold check by battle: pictures whose label a namer that never saw their battle
#                                    flatly rejects are left out
#   5. troopbench train              Create ML logistic regression on the prints (L2 3, the best calibrated) + few-shot
#                                    examples (protos.bin)
#   6. troopbench eval               held-out matches (data/troops/split.json): named %, precision, per card, confusions,
#                                    rare cards with and without the game-fact fusion
# New enemy pictures: `troopbench mine OUT match-folders...` then `troopbench cluster OUT MODEL K SHEETS`, look at the
# sheets, write {cluster id: card} and run tools/troop-cluster-label.py. Builds go to a scratch path, never .build.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:-${TMPDIR:-/tmp}/troop-train}"; INSTALL=""; ONLY=""
for a in "$@"; do [ "$a" = "--install" ] && INSTALL=1; [ "$a" = "--install-only" ] && INSTALL=1 && ONLY=1; done
case "$WORK" in --*) WORK="${TMPDIR:-/tmp}/troop-train";; esac
mkdir -p "$WORK"
install_model() {
  [ -d "$WORK/model/TroopNamer.mlmodelc" ] || { echo "no model in $WORK/model"; exit 1; }
  rm -rf "$ROOT/data/troops/TroopNamer.mlmodelc.new"; cp -R "$WORK/model/TroopNamer.mlmodelc" "$ROOT/data/troops/TroopNamer.mlmodelc.new"
  [ -d "$ROOT/data/troops/TroopNamer.mlmodelc" ] && mv "$ROOT/data/troops/TroopNamer.mlmodelc" "$WORK/TroopNamer.mlmodelc.old.$(date +%s)"
  mv "$ROOT/data/troops/TroopNamer.mlmodelc.new" "$ROOT/data/troops/TroopNamer.mlmodelc"
  cp "$WORK/model/protos.bin" "$WORK/model/classes.json" "$ROOT/data/troops/"
  echo "installed: data/troops/TroopNamer.mlmodelc, protos.bin, classes.json (old model kept in $WORK)"
  # the new namer's look-alikes for the BRAIN's safe counter picks (troop-lab 1.8)
  ls "$WORK"/eval-heldout-*.txt >/dev/null 2>&1 && python3 "$ROOT/tools/lookalikes.py" --out "$ROOT/data/troops/lookalikes.json" "$WORK"/eval-heldout-*.txt | head -1
}
# --install-only: put WORKDIR's already trained and checked model in place, nothing else
[ -n "$ONLY" ] && { install_model; exit 0; }
TB="$ROOT/tools/troopbench"
# the bench compiles the EYE's own sources (all but main.swift) through links
for f in "$ROOT"/Sources/CREye/*.swift; do b=$(basename "$f"); [ "$b" = main.swift ] || ln -sf "../../../../Sources/CREye/$b" "$TB/Sources/TB/$b"; done
nice -n 10 swift build -c release --package-path "$TB" --scratch-path "$WORK/build" 2>&1 | grep -E "error|Compiling|Build complete" | tail -3
BIN="$WORK/build/release/troopbench"
nice -n 10 python3 "$ROOT/tools/troop-autolabel.py" | tail -2
python3 "$ROOT/tools/troop-manifest.py" "$WORK/man.json"
nice -n 10 "$BIN" feats "$WORK/man.json" "$WORK/feats" | tail -1
nice -n 10 "$BIN" clean "$WORK/drop-all.txt" "$WORK/feats" | head -1
# replay labels are exact (the card seen leaving the hand): the check keeps them, it only drops our own guessed labels
grep -v "/replay-crops/" "$WORK/drop-all.txt" > "$WORK/drop.txt" || true
TB_L2=${TB_L2:-3} TB_DROP="$WORK/drop.txt" nice -n 10 "$BIN" train "$WORK/model" "$WORK/feats" | grep -v '^\s*$' | tail -3
python3 - "$WORK" "$ROOT" <<'EOF'
import json, sys
w, root = sys.argv[1], sys.argv[2]
m = json.load(open(f"{w}/man.json"))
L = {}
try:
    for l in json.load(open(f"{root}/data/troops/enemy/labels.json")): L[l["file"]] = l
except Exception: pass
out = []
for r in m:
    if r["side"] != "enemy": continue
    l = L.get(r["path"].split("/")[-1], {})
    out.append(dict(path=r["path"], card=r["card"], battle=r["battle"], t=l.get("t"), group=l.get("group"), track=l.get("track"), y=l.get("y")))
json.dump(out, open(f"{w}/truth.json", "w"))
EOF
cp "$ROOT/data/troops/prints.bin" "$WORK/model/" 2>/dev/null || true
nice -n 10 "$BIN" eval "$WORK/model" "$WORK/truth.json" "$WORK/man.json" | tee "$WORK/eval.txt" | grep -E "fusion|rare|namer alone >= 0.8"
[ -n "$INSTALL" ] && install_model
