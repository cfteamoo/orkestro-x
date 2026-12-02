#!/bin/sh
# Every L.t("key") literal in the sources must exist in the English table.
cd "$(dirname "$0")/.."
missing=0
for k in $(grep -rhoE 'L\.t\("[a-zA-Z0-9_.-]+"' Sources | sed 's/L\.t("//; s/"$//' | sort -u); do
  grep -q "\"$k\":" Sources/OrkestroCore/L10n/Strings+en.swift || { echo "missing string: $k"; missing=1; }
done
exit $missing
