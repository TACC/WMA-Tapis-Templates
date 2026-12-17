#!/bin/bash
# Checks manifest-columns.txt from tapisjob_app.sh, run locally in checksumOnly mode (no ZIP, no Ranch
# transfer) against generated sample files. Not part of the app's zip. Usage: ./test_columns_manifest.sh

set -u

appScript="$(cd "$(dirname "$0")" && pwd)/tapisjob_app.sh"
workDir=$(mktemp -d)
trap 'rm -rf "${workDir}"' EXIT

projectId=DRP-TEST
mkdir -p "${workDir}/${projectId}/sub"
cd "${workDir}/${projectId}"
printf 'porosity,"sample, id",depth\r\n1,a,2\r\n' > crlf.csv
printf 'a\tb\tc\n1\t2\t3\n' > sub/table.tsv
printf 'x,y' > no-newline.csv
: > empty.csv
# Header exactly at the limit (kept) and one byte over it (recorded empty).
head -c 65536 /dev/zero | tr '\0' 'a' > at-limit.csv && printf '\n1\n' >> at-limit.csv
head -c 65537 /dev/zero | tr '\0' 'a' > over-limit.csv && printf '\n1\n' >> over-limit.csv
# No newline at all: must not be read whole.
head -c 1048576 /dev/zero | tr '\0' 'b' > no-newline-huge.csv

env -i PATH="${PATH}" HOME="${workDir}" TAPIS_ENV_FILE="${workDir}/none" \
    publishedRootDir="${workDir}" projectId="${projectId}" ranchSystemId= ranchArchiveRootDir=/ \
    checksumOnly=true hashArchive=false bash "${appScript}" > "${workDir}/job.log" 2>&1
jobStatus=$?

manifest="${workDir}/archive/${projectId}/manifest-columns.txt"
failures=0

# Every step succeeds here, so the job must report success.
if [ "${jobStatus}" -ne 0 ]; then
    echo "FAIL: job exited ${jobStatus}, expected 0"; failures=$((failures + 1))
fi

# Prints the decoded header recorded for `path` (relative to the project).
header_of() {
    local encodedPath
    encodedPath=$(printf '%s' "${projectId}/$1" | base64 -w0)
    awk -v p="${encodedPath}" '$1 == p { print $2 }' "${manifest}" | base64 -d
}

expect() {
    local path=$1 expected=$2 actual
    actual=$(header_of "${path}")
    if [ "${actual}" = "${expected}" ]; then
        echo "ok   ${path}"
    else
        echo "FAIL ${path}: expected ${#expected} bytes, got ${#actual}"
        failures=$((failures + 1))
    fi
}

if [ ! -f "${manifest}" ]; then
    echo "FAIL: ${manifest} not written"; cat "${workDir}/job.log"; exit 1
fi
expect crlf.csv 'porosity,"sample, id",depth'
expect sub/table.tsv "$(printf 'a\tb\tc')"
expect no-newline.csv 'x,y'
expect empty.csv ''
expect at-limit.csv "$(head -c 65536 /dev/zero | tr '\0' 'a')"
expect over-limit.csv ''
expect no-newline-huge.csv ''

lines=$(wc -l < "${manifest}")
if [ "${lines}" -ne 7 ]; then
    echo "FAIL: expected 7 manifest lines, got ${lines}"; failures=$((failures + 1))
fi

[ "${failures}" -eq 0 ] && echo "All checks passed." || { echo "${failures} check(s) failed."; exit 1; }
