#!/bin/bash
# Checks manifest-columns.txt from a local checksumOnly run on sample files. Usage: ./test_columns_manifest.sh

set -u

appScript="$(cd "$(dirname "$0")" && pwd)/tapisjob_app.sh"
workDir=$(mktemp -d)
trap 'rm -rf "${workDir}"' EXIT

# Prints n copies of a character.
repeat() { head -c "$2" /dev/zero | tr '\0' "$1"; }

projectId=DRP-TEST
mkdir -p "${workDir}/${projectId}/sub"
cd "${workDir}/${projectId}" || exit 1
printf 'porosity,"sample, id",depth\r\n1,a,2\r\n' > crlf.csv
printf 'a\tb\tc\n1\t2\t3\n' > sub/table.tsv
printf 'x,y' > no-newline.csv
: > empty.csv
{ repeat a 65536; printf '\n1\n'; } > at-limit.csv
{ repeat a 65537; printf '\n1\n'; } > over-limit.csv
repeat b 1048576 > no-newline-huge.csv

env -i PATH="${PATH}" HOME="${workDir}" TAPIS_ENV_FILE="${workDir}/none" \
    publishedRootDir="${workDir}" projectId="${projectId}" ranchSystemId= ranchArchiveRootDir=/ \
    checksumOnly=true hashArchive=false bash "${appScript}" > "${workDir}/job.log" 2>&1
jobStatus=$?

manifest="${workDir}/archive/${projectId}/manifest-columns.txt"
if [ ! -f "${manifest}" ]; then
    echo "FAIL: ${manifest} not written"; cat "${workDir}/job.log"; exit 1
fi

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

[ "${jobStatus}" -eq 0 ] || fail "job exited ${jobStatus}, expected 0"

expect() {
    local key actual
    key=$(printf '%s' "${projectId}/$1" | base64 -w0)
    actual=$(awk -v k="${key}" '$1 == k { print $2 }' "${manifest}" | base64 -d)
    if [ "${actual}" = "$2" ]; then echo "ok   $1"; else fail "$1: expected ${#2} bytes, got ${#actual}"; fi
}

expect crlf.csv 'porosity,"sample, id",depth'
expect sub/table.tsv "$(printf 'a\tb\tc')"
expect no-newline.csv 'x,y'
expect empty.csv ''
expect at-limit.csv "$(repeat a 65536)"
expect over-limit.csv ''
expect no-newline-huge.csv ''

lines=$(wc -l < "${manifest}")
[ "${lines}" -eq 7 ] || fail "expected 7 manifest lines, got ${lines}"

if [ "${failures}" -ne 0 ]; then
    echo "${failures} check(s) failed."
    exit 1
fi
echo "All checks passed."
