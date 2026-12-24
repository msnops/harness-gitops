#!/usr/bin/env bash
# Fails a pull request that changes a chart without raising its version.
set -euo pipefail
base="${1:?base ref}"
status=0
for dir in charts/*/; do
  git diff --quiet "$base"...HEAD -- "$dir" && continue
  old=$(git show "$base:${dir}Chart.yaml" 2>/dev/null | awk '/^version:/{print $2}' || true)
  new=$(awk '/^version:/{print $2}' "${dir}Chart.yaml")
  if [ "$old" = "$new" ]; then echo "$dir changed but version is still $new"; status=1; fi
done
exit $status
