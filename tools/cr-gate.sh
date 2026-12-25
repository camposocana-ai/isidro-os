#!/bin/zsh
# tools/cr-gate.sh : one test every build must pass before it reaches Clash Hands or a phone (review Dec 20 2026, C15/N2;
# Isidro tapped "Yes, start in that order (Recommended)").
#   1. snapshots the code (Sources, Package.swift, iphone-bot) into work/gate/src, so later edits by other chats can't
#      slip in, and builds THAT snapshot (incremental, work/gate/build);
#   2. self-tests: cr-eye selftest (must say PASS), autodeck --selftest, perfect-deck --selftest, ClashHands --boards-selftest;
#   3. decision diff: replays the 40 frozen matches in tests/gate/corpus.txt with the new engine and compares every
#      decision line with tests/gate/golden/ (the last blessed build). Changes are shown, not failed (a fix is meant to
#      change decisions); --strict fails on any change. A crash or an empty replay fails;
#   4. iOS compile check of Clash Pilot from the same snapshot (skip with --no-ios: Mac-only installs).
# PASS -> work/gate/out/{cr-eye,ClashHands} are the tested binaries; tools/make-app.sh --from work/gate/out installs exactly
# those. work/gate/last.json says what was tested (source hash, result, decision changes).
# Usage: cr-gate.sh [--no-ios] [--strict] [--bless] [--force]     --bless: make this build's decisions the new golden.
#        Same source hash as the last run = the last answer, unless --force.     Log: work/gate/log.txt
set -u
cd "$(dirname "$0")/.." || exit 2
H=$PWD; G=$H/work/gate; S=$G/src; OUT=$G/out; NEW=$G/replay; GOLD=$H/tests/gate/golden
IOS=1; STRICT=0; BLESS=0; FORCE=0
for a in "$@"; do case $a in --no-ios) IOS=0;; --strict) STRICT=1;; --bless) BLESS=1;; --force) FORCE=1;; esac; done
mkdir -p $G $OUT $GOLD
# one gate at a time (Dec 21 2026: hands-update's gate started at 18:15 inside a running one; both share work/gate, 8
# replays were killed, exit 137): wait up to 20 min for the other; a lock older than 30 min (a killed gate) is taken over
L=$G/.lock; w=0
until mkdir $L 2>/dev/null; do
  if [[ -n $(find $L -maxdepth 0 -mmin +30 2>/dev/null) ]]; then rm -rf $L; continue; fi
  (( w++ == 0 )) && print -r -- "another gate is running: waiting for it"
  (( w > 240 )) && { print -r -- "GATE FAIL: another gate held work/gate for 20 min"; exit 1; }
  sleep 5
done
trap 'rm -rf $L' EXIT
LOG=$G/log.txt; : > $LOG
say() { print -r -- "$*"; print -r -- "$*" >> $LOG; }
fail() { say "GATE FAIL: $*"; print -r -- "{\"hash\":\"$HASH\",\"result\":\"fail\",\"why\":\"${*//\"/\'}\",\"at\":\"$(date '+%F %T')\",\"ios\":$IOS}" > $G/last.json; exit 1; }

# 1. snapshot + build
mkdir -p $S
rsync -a --delete $H/Sources/ $S/Sources/ && cp $H/Package.swift $S/
[[ -f $H/Package.resolved ]] && cp $H/Package.resolved $S/
rsync -a --delete --exclude build/ --exclude logs/ --exclude '*.log' --exclude '*.bak*' $H/iphone-bot/ $S/iphone-bot/
for d in data templates samples tests; do ln -sfn $H/$d $S/$d; done   # read-only inputs (the iOS copy script reads ../data etc.)
HASH=$(cd $S && find Sources Package.swift iphone-bot -type f ! -name '*.bak*' -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-12)
if (( ! FORCE )) && [[ -f $G/last.json ]] && grep -q "\"hash\":\"$HASH\"" $G/last.json && { (( ! IOS )) || grep -q '"ios":1' $G/last.json; }; then
  grep -q '"result":"pass"' $G/last.json && { say "GATE PASS (already tested $HASH)"; exit 0; } || { say "GATE FAIL (already tested $HASH: $(cat $G/last.json))"; exit 1; }
fi
say "cr-gate $(date '+%F %T')  source $HASH"
( cd $S && swift build -c release --scratch-path $G/build >> $LOG 2>&1 ) || fail "swift build failed (see $LOG)"
cp $G/build/release/cr-eye $G/build/release/ClashHands $OUT/ || fail "no binaries"
B=$OUT/cr-eye
say "  built"

# 2. self-tests
t=$($B selftest 2>&1 | tail -1); [[ $t == PASS* ]] || fail "selftest: $t"; say "  selftest: $t"
$B autodeck --selftest > $G/autodeck.txt 2>&1 && grep -q 'all passed' $G/autodeck.txt || fail "autodeck --selftest: $(grep -m3 FAIL $G/autodeck.txt | tr '\n' ' ')"
say "  autodeck: $(tail -1 $G/autodeck.txt)"
$B perfect-deck --selftest > $G/perfect.txt 2>&1 && grep -q 'all passed' $G/perfect.txt || fail "perfect-deck --selftest: $(grep -m3 FAIL $G/perfect.txt | tr '\n' ' ')"
say "  perfect-deck: $(tail -1 $G/perfect.txt)"
$OUT/ClashHands --boards-selftest > $G/boards.txt 2>&1 || fail "ClashHands --boards-selftest: $(grep -m3 -i fail $G/boards.txt | tr '\n' ' ')"
say "  boards: $(tail -1 $G/boards.txt)"

# 3. decision diff on the frozen corpus (6 at a time; ~5 s a match)
rm -rf $NEW; mkdir -p $NEW
one() { local n=${1:t:r}; $B replay $H/$1 --account account-a > $NEW/$n.full 2>&1 || print "exit $?" >> $NEW/$n.full
  grep -E '^ *[0-9]+\.[0-9]s ' $NEW/$n.full | sed -E 's/ [0-9]+ms$//' > $NEW/$n.txt; }
for m in ${(f)"$(grep -v '^#' $H/tests/gate/corpus.txt | grep .)"}; do
  while (( ${#jobstates} >= 6 )); do sleep 0.2; done
  one $m &
done; wait
setopt null_glob; fulls=($NEW/*.full); (( ${#fulls} > 0 )) || fail "no replays ran"
nm=0; bad=0; changedM=0; changedL=0; first=""
for f in $fulls; do
  n=$(basename $f .full); nm=$((nm+1))
  if grep -q '^exit ' $f || [[ ! -s $NEW/$n.txt ]]; then bad=$((bad+1)); first="$first\n  CRASH/EMPTY $n: $(tail -2 $f | tr '\n' ' ')"; continue; fi
  if [[ -f $GOLD/$n.txt ]]; then
    d=$(diff $GOLD/$n.txt $NEW/$n.txt | grep -c '^[<>]')
    if (( d > 0 )); then changedM=$((changedM+1)); changedL=$((changedL+d))
      [[ $(print -- "$first" | grep -c .) -lt 10 ]] && first="$first\n  $n: $(diff $GOLD/$n.txt $NEW/$n.txt | grep -m1 '^>' | cut -c1-150)"; fi
  fi
done
(( bad == 0 )) || fail "$bad of $nm replays crashed or printed nothing:$first"
[[ -z $(ls $GOLD/*.txt 2>/dev/null) ]] && BLESS=1 && say "  no golden yet: this build becomes the golden"
say "  decision diff: $changedL decision lines changed in $changedM of $nm matches${first:+ (first changes below)}"
[[ -n $first ]] && print -- "$first" | sed '/^$/d' | tee -a $LOG
(( STRICT && changedM > 0 )) && fail "--strict and $changedM matches changed"

# 4. iOS compile check of the same snapshot
if (( IOS )); then
  ( cd $S/iphone-bot && xcodebuild -project ClashPilot.xcodeproj -scheme ClashPilot -configuration Release -destination 'generic/platform=iOS' \
      -derivedDataPath $G/ios DEVELOPMENT_TEAM=YOURTEAMID -allowProvisioningUpdates build > $G/ios.txt 2>&1 ) || fail "iOS build: $( { grep -m3 'error:' $G/ios.txt; grep -A2 'build commands failed' $G/ios.txt; } | tr '\n' ' ' | cut -c1-400)"
  say "  iOS: Clash Pilot builds ($G/ios/Build/Products/Release-iphoneos/ClashPilot.app)"
fi

if (( BLESS )); then rm -f $GOLD/*.txt; cp $NEW/*.txt $GOLD/; print -r -- "$HASH $(date '+%F %T')" > $GOLD/BLESSED; say "  blessed: golden = $HASH"; fi
print -r -- "{\"hash\":\"$HASH\",\"result\":\"pass\",\"changedMatches\":$changedM,\"changedLines\":$changedL,\"at\":\"$(date '+%F %T')\",\"ios\":$IOS}" > $G/last.json
say "GATE PASS $HASH  (tested binaries: $OUT)"
