#!/bin/sh
# The version in its short form, as releases and the app show it:
#   0.54.0 -> 0.54     1.1.0-beta2 -> 1.1-beta2     1.1.0 -> 1.1
# Taken from the VERSION file, or from ORKX_VERSION when the release-for-everyone build sets it.
V="${ORKX_VERSION:-$(tr -d '[:space:]' < "$(dirname "$0")/../VERSION")}"
printf '%s\n' "$V" | sed -E 's/^([0-9]+\.[0-9]+)\.0(-beta[0-9]+)?$/\1\2/'
