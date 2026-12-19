#!/bin/bash

set -x

# Every step runs; the job exits 1 at the end if any failed. The portal reads whatever was written.
failedSteps=0

finish() {
    [ ${failedSteps} -eq 0 ] || { echo "ERROR: ${failedSteps} step(s) failed."; exit 1; }
    exit 0
}

# Writes the output of "$@" to $1 via a .tmp file, so it's never partial; an old $1 is removed first,
# so a failed re-run can't leave it looking current.
write_output() {
    local target=$1 label=$2
    shift 2
    rm -f "${target}"
    if ( set -o pipefail; "$@" ) > "${target}.tmp"; then
        mv "${target}.tmp" "${target}"
        chmod 755 "${target}"
    else
        echo "ERROR: ${label} failed; ${target} not written."
        rm -f "${target}.tmp"
        failedSteps=$((failedSteps + 1))
    fi
}

# Per-file sha256s for Croissant (which rejects sha512). -n 1 keeps parallel output lines whole; -r
# skips hashing empty stdin when there are no files.
sha256_lines() {
    find ${projectId} -type f -print0 \
        | xargs -0 -r -n 1 -P "${checksumParallelism:-16}" sha256sum \
        | LC_ALL=C sort -k2
}

# `<base64 path> <base64 first line>` per CSV/TSV file, for Croissant recordSet columns. At most
# maxHeaderBytes are read (no reading a newline-free file whole); a longer header is left empty
# rather than cut off mid-column.
maxHeaderBytes=65536
column_lines() {
    find ${projectId} -type f \( -iname '*.csv' -o -iname '*.tsv' \) -print0 \
        | LC_ALL=C sort -z \
        | while IFS= read -r -d '' csvFile; do
              # +2 leaves room for CR/LF, so an over-long header still measures over the limit.
              header=$(head -n 1 -- "${csvFile}" | head -c $((maxHeaderBytes + 2)) | tr -d '\r\n' | base64 -w0)
              if [ "$(printf '%s' "${header}" | base64 -d | wc -c)" -gt "${maxHeaderBytes}" ]; then
                  echo "Header of ${csvFile} is over ${maxHeaderBytes} bytes; recording no columns for it." >&2
                  header=""
              fi
              printf '%s %s\n' "$(printf '%s' "${csvFile}" | base64 -w0)" "${header}"
          done
}

pushd ${publishedRootDir}

# Ensure that the published files are world-readable
chmod -R 755 ${projectId}

mkdir -p archive/${projectId}

write_output archive/${projectId}/manifest-sha256.txt "hashing ${projectId}" sha256_lines

# Tracing off, so the loop doesn't log every file.
{ set +x; } 2>/dev/null
write_output archive/${projectId}/manifest-columns.txt "reading CSV/TSV headers in ${projectId}" column_lines
set -x

zipFile=${projectId}_archive.zip

# Backfill mode: the ZIP, SHA-512 manifest and Ranch copy already exist; hashArchive re-hashes the ZIP.
if [ "${checksumOnly}" = "true" ]; then
    echo "checksumOnly=true: skipping SHA-512 manifest, ZIP archive and Ranch transfer."
    if [ "${hashArchive}" = "true" ] && [ -f archive/${projectId}/${zipFile} ]; then
        pushd archive/${projectId}
        write_output ${zipFile}.sha256 "hashing ${zipFile}" sha256sum ${zipFile}
        popd
    fi
    popd
    finish
fi

find ${projectId} -type f -print0 | xargs -0 sha512sum > archive/${projectId}/manifest-sha512.txt
# Removed before rebuilding, in case the build fails and the ZIP isn't re-hashed.
rm -f archive/${projectId}/${zipFile}.sha256
zipStatus=0
zip -r archive/${projectId}/${zipFile} ${projectId} || zipStatus=$?

# Move to archive folder to add manifest and metadata JSON at the top level of the archive
pushd archive/${projectId}
# zip -u exits 12 when there's nothing to update, but also for a missing file, checked separately.
for extraFile in manifest-sha512.txt ${projectId}_metadata.json; do
    if [ ! -f ${extraFile} ]; then
        echo "ERROR: ${extraFile} not found; it can't be added to ${zipFile}."
        zipStatus=1
        continue
    fi
    zip -u ${zipFile} ${extraFile}
    rc=$?
    if [ ${rc} -ne 0 ] && [ ${rc} -ne 12 ]; then
        zipStatus=${rc}
    fi
done
chmod -R 755 ${zipFile}

# Only a fully built ZIP is hashed, so the portal never lists a broken archive.
if [ ${zipStatus} -eq 0 ]; then
    write_output ${zipFile}.sha256 "hashing ${zipFile}" sha256sum ${zipFile}
else
    echo "ERROR: building ${zipFile} failed (zip exit ${zipStatus}); ${zipFile}.sha256 not written."
    failedSteps=$((failedSteps + 1))
fi

popd

# Transfer the archive directory to Ranch when transfer settings are provided. Tracing is off so the
# token isn't logged.
{ set +x; } 2>/dev/null

tapisEnvFile="${TAPIS_ENV_FILE:-${HOME}/.digitalrocks-archive-publication.env}"
if [ -f "${tapisEnvFile}" ]; then
    . "${tapisEnvFile}"
else
    echo "Tapis env file not found at ${tapisEnvFile}; Ranch transfer may be skipped."
fi

tapisTransferToken="${TAPIS_ACCESS_TOKEN:-}"
tapisBaseUrl="${tapisBaseUrl:-https://portals.tapis.io}"
corralSystemId="${corralSystemId:-cloud.data}"

if [ -z "${ranchDestinationDir}" ] && [ -n "${ranchArchiveRootDir}" ]; then
    ranchDestinationDir="${ranchArchiveRootDir%/}/archive/${projectId}"
fi

if [ -n "${tapisTransferToken}" ] && [ -n "${ranchSystemId}" ] && [ -n "${ranchDestinationDir}" ]; then
    echo "Submitting Tapis transfer for ${projectId} archive to Ranch"
    if ! curl --fail --show-error --silent \
        -X POST "${tapisBaseUrl}/v3/files/transfers" \
        -H "X-Tapis-Token: ${tapisTransferToken}" \
        -H "Content-Type: application/json" \
        --data "{
            \"tag\": \"digitalrocks-archive-publication-${projectId}\",
            \"elements\": [
                {
                    \"sourceURI\": \"tapis://${corralSystemId}${publishedRootDir}/archive/${projectId}\",
                    \"destinationURI\": \"tapis://${ranchSystemId}${ranchDestinationDir}\"
                }
            ]
        }"; then
        echo "ERROR: submitting the Ranch transfer for ${projectId} failed."
        failedSteps=$((failedSteps + 1))
    fi
else
    echo "Skipping Ranch transfer; TAPIS_ACCESS_TOKEN from ${tapisEnvFile}, ranchSystemId, and ranchDestinationDir or ranchArchiveRootDir are required."
fi

set -x

popd

finish
