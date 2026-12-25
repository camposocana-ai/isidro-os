#!/bin/zsh
# junkbench: builds against the EYE's own sources (all but main.swift) through links, like troopbench.
# usage: tools/junkbench/build.sh SCRATCH   -> SCRATCH/release/junkbench
set -e
TB=${0:A:h}; ROOT=${TB:h:h}; SCR=${1:?scratch path}
for f in "$ROOT"/Sources/CREye/*.swift; do b=$(basename "$f"); [ "$b" = main.swift ] || ln -sf "../../../../Sources/CREye/$b" "$TB/Sources/JB/$b"; done
swift build -c release --package-path "$TB" --scratch-path "$SCR" 2>&1 | grep -E "error|warning: unre|Compiling|Build" | grep -v "^.*warning" | tail -5
