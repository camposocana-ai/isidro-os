#!/bin/sh
# Copies what the Eye + Brain read at run time from the cr-eye folder into the bundle (crhome/), every build.
set -e
SRC="${PROJECT_DIR}/.."
DST="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/crhome"
rm -rf "$DST"; mkdir -p "$DST/data/troops" "$DST/templates" "$DST/samples"
cp "$SRC"/data/*.json "$DST/data/"
for d in decks collections card-art; do [ -d "$SRC/data/$d" ] && cp -R "$SRC/data/$d" "$DST/data/"; done
# card ids for the deck copy links (DeckPaste.ids reads data/royaleapi/cards.json): without it every "Copy to Clash" /
# "Copy link" button in the app stayed greyed out (Isidro, Dec 20 2026: "the copy deck on the perfect deck menu doesnt work")
mkdir -p "$DST/data/royaleapi"; cp "$SRC/data/royaleapi/cards.json" "$DST/data/royaleapi/"
# the troop namer's look-alikes for safe counter picks (tools/lookalikes.py, troop-lab 1.8)
[ -f "$SRC/data/troops/lookalikes.json" ] && cp "$SRC/data/troops/lookalikes.json" "$DST/data/troops/"
# learned from losses each night (tools/learn-counters.py): the Brain lays it over counters.json
[ -f "$SRC/data/counters/learned-live.json" ] && mkdir -p "$DST/data/counters" && cp "$SRC/data/counters/learned-live.json" "$DST/data/counters/"
# The troop namer's picture model costs ~38 MB on the phone (measured Dec 19 2026 on the test iPhone): the broadcast
# extension (50 MB cap) goes without it for now, so its Eye names no troops; the app keeps it for the bench.
# the troop namer goes in the extension too (Dec 19 2026: it peaks ~40 MB without it and iOS 27 leaves ~270 MB)
# the trained troop namer (Dec 20 2026, tools/troop-train.sh): a ~0.4 MB Create ML layer on the same Vision print. On the
# phone it goes ALONE: the few-shot files cost memory, not accuracy (measured Dec 20 on the Mac, one match: peak footprint
# 108 MB with the model only, 117 with prints.bin, 127 with protos.bin; held-out matches 88% named at 97.0% right with the
# model only vs 89% at 96.9% with protos.bin), and the extension already peaks 44-49 MB on the Duo. No model: prints.bin.
if [ -d "$SRC/data/troops/TroopNamer.mlmodelc" ]; then
  cp -R "$SRC/data/troops/TroopNamer.mlmodelc" "$DST/data/troops/"
else
  cp "$SRC/data/troops/prints.bin" "$DST/data/troops/"
fi
cp -R "$SRC"/templates/* "$DST/templates/"
# one battle frame (964 x 1448 reference) for the app's "time one read" button
cp "$SRC/tests/frames/f44.png" "$DST/samples/"
du -sh "$DST"
