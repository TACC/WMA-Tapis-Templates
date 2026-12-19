#!/bin/bash
# Builds the app bundle (containerImage): tapisjob_app.sh, executable. Usage: ./build.sh [output.zip]

set -euo pipefail

appDir="$(cd "$(dirname "$0")" && pwd)"
output="${1:-${appDir}/dist/dpm_archive_publication.zip}"
mkdir -p "$(dirname "${output}")"
bash -n "${appDir}/tapisjob_app.sh"

# Fixed timestamp, so identical scripts give identical bundles.
python3 -I - "${appDir}/tapisjob_app.sh" "${output}" <<'EOF'
import sys, zipfile

info = zipfile.ZipInfo("tapisjob_app.sh", date_time=(1980, 1, 1, 0, 0, 0))
info.external_attr = 0o100755 << 16
info.compress_type = zipfile.ZIP_DEFLATED
with zipfile.ZipFile(sys.argv[2], "w") as bundle:
    bundle.writestr(info, open(sys.argv[1], "rb").read())
EOF

commit=$(git -C "${appDir}" log -1 --format=%h -- tapisjob_app.sh 2>/dev/null || echo unknown)
git -C "${appDir}" diff --quiet HEAD -- tapisjob_app.sh 2>/dev/null || commit="${commit}+uncommitted"
echo "${output}"
echo "commit ${commit}, sha256 $(sha256sum "${output}" | cut -d' ' -f1)"
echo "upload to $(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["containerImage"])' "${appDir}/app.json")"
