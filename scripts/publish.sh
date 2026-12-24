#!/usr/bin/env bash
# Publishes every chart version that is not in Artifactory yet. Never overwrites.
# REGISTRY example: mycompany.jfrog.io/helm-local   (run `helm registry login` first)
set -euo pipefail
: "${REGISTRY:?set REGISTRY}"
# PLAIN_HTTP=true is for the local lab registry only
flags=()
if [ "${PLAIN_HTTP:-false}" = "true" ]; then flags+=(--plain-http); fi
mkdir -p dist
for dir in charts/*/; do
  name=$(helm show chart "$dir" | awk '/^name:/{print $2}')
  version=$(helm show chart "$dir" | awk '/^version:/{print $2}')
  if helm show chart "oci://$REGISTRY/$name" --version "$version" "${flags[@]}" >/dev/null 2>&1; then
    echo "skip $name $version (already published)"
    continue
  fi
  helm lint "$dir"
  helm template "$name" "$dir" >/dev/null
  helm package "$dir" -d dist
  helm push "dist/$name-$version.tgz" "oci://$REGISTRY" "${flags[@]}"
done
