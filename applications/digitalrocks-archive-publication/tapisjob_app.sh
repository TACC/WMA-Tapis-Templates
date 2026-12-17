#!/bin/bash

set -x

# Steps that failed. Every step still runs; the job exits 1 at the end if any failed, so Tapis
# reports FAILED. Outputs are written only by steps that succeeded, so the portal reads them whatever
# the job's status.
failedSteps=0

finish() {
    if [ ${failedSteps} -gt 0 ]; then
        echo "ERROR: ${failedSteps} step(s) failed; see the ERROR lines above. Outputs of the steps that succeeded were written."
        exit 1
    fi
    exit 0
}

pushd ${publishedRootDir}

# Ensure that the published files are world-readable
chmod -R 755 ${projectId}

mkdir -p archive/${projectId}

# SHA-256 manifest for the portal: the published landing page's Croissant JSON-LD only accepts
# md5/sha256 file checksums (SHA-512 is rejected), so the portal reads per-file hashes from here
# instead of downloading every file to hash it.
#  - One file per sha256sum call (-n 1), in parallel (-P) across the node's cores: each call then
#    writes one short line to the pipe, which the kernel keeps whole, so parallel output can't
#    interleave mid-line. sort makes the manifest's order stable across runs.
#  - -r: with no files, xargs would otherwise still run sha256sum once and hash its empty stdin,
#    adding a bogus "<hash>  -" line.
#  - pipefail + a .tmp file: if any file fails to hash, no manifest is written at all, so the
#    portal never reads a partial one; it just leaves the publication's files unhashed. A manifest
#    from an earlier run is removed first, so a failed re-run can't leave it looking current.
sha256Manifest=archive/${projectId}/manifest-sha256.txt
rm -f ${sha256Manifest}
if ( set -o pipefail
     find ${projectId} -type f -print0 \
         | xargs -0 -r -n 1 -P "${checksumParallelism:-16}" sha256sum \
         | LC_ALL=C sort -k2 > ${sha256Manifest}.tmp ); then
    mv ${sha256Manifest}.tmp ${sha256Manifest}
    chmod 755 ${sha256Manifest}
else
    echo "ERROR: sha256sum failed for one or more files in ${projectId}; ${sha256Manifest} not written."
    rm -f ${sha256Manifest}.tmp
    failedSteps=$((failedSteps + 1))
fi

# CSV/TSV header manifest for the portal (app 0.0.4+), which turns it into each file's Croissant
# recordSet columns: one `<base64 path> <base64 header row>` line per .csv/.tsv file, paths as in the
# SHA-256 manifest. Base64 keeps any filename or header text on one line. Tracing is off for the
# loop, which would otherwise log every file; the manifest is written to a .tmp file and renamed into
# place, and one from an earlier run is removed first, like the SHA-256 manifest.
# Only each file's first line is read, up to maxHeaderBytes, so a huge file with no newline (e.g. raw
# data named .csv) isn't read whole into memory. A longer header gets an empty entry, which the portal
# skips (no recordSet for that file), rather than a cut-off one naming a column the file doesn't have.
columnsManifest=archive/${projectId}/manifest-columns.txt
maxHeaderBytes=65536
rm -f ${columnsManifest}
{ set +x; } 2>/dev/null
if ( set -o pipefail
     find ${projectId} -type f \( -iname '*.csv' -o -iname '*.tsv' \) -print0 \
         | LC_ALL=C sort -z \
         | while IFS= read -r -d '' csvFile; do
               # Two bytes past the limit leaves room for a CR/LF, so over-long headers show up as longer.
               header=$(head -n 1 -- "${csvFile}" | head -c $((maxHeaderBytes + 2)) | tr -d '\r\n' | base64 -w0)
               if [ "$(printf '%s' "${header}" | base64 -d | wc -c)" -gt "${maxHeaderBytes}" ]; then
                   echo "Header of ${csvFile} is over ${maxHeaderBytes} bytes; recording no columns for it." >&2
                   header=""
               fi
               printf '%s %s\n' "$(printf '%s' "${csvFile}" | base64 -w0)" "${header}"
           done > ${columnsManifest}.tmp ); then
    mv ${columnsManifest}.tmp ${columnsManifest}
    chmod 755 ${columnsManifest}
else
    echo "ERROR: reading CSV/TSV headers in ${projectId} failed; ${columnsManifest} not written."
    rm -f ${columnsManifest}.tmp
    failedSteps=$((failedSteps + 1))
fi
set -x

zipFile=${projectId}_archive.zip

# SHA-256 of the finished ZIP, for the portal's Croissant/Google `distribution` entry for it. Run
# from archive/${projectId}. Written to a .tmp file and renamed into place, so the portal never
# reads a partial hash.
hash_archive() {
    if sha256sum ${zipFile} > ${zipFile}.sha256.tmp; then
        mv ${zipFile}.sha256.tmp ${zipFile}.sha256
        chmod 755 ${zipFile}.sha256
    else
        echo "ERROR: sha256sum failed for ${zipFile}; ${zipFile}.sha256 not written."
        rm -f ${zipFile}.sha256.tmp
        failedSteps=$((failedSteps + 1))
    fi
}

# Backfill mode: existing publications already have their SHA-512 manifest, ZIP (DRP-1149's is
# 89 GB) and Ranch copy, so only the SHA-256 and CSV/TSV header manifests (written above) are
# generated -- one read of the data, plus each CSV/TSV file's first line. With hashArchive=true the
# existing ZIP is hashed too, which reads it once more.
if [ "${checksumOnly}" = "true" ]; then
    echo "checksumOnly=true: skipping SHA-512 manifest, ZIP archive and Ranch transfer."
    if [ "${hashArchive}" = "true" ] && [ -f archive/${projectId}/${zipFile} ]; then
        pushd archive/${projectId}
        # Removed first, so a failed re-hash can't leave the old one looking current.
        rm -f ${zipFile}.sha256
        hash_archive
        popd
    fi
    popd
    finish
fi

find ${projectId} -type f -print0 | xargs -0 sha512sum > archive/${projectId}/manifest-sha512.txt
# A hash from an earlier run would no longer match once the ZIP is rebuilt below.
rm -f archive/${projectId}/${zipFile}.sha256
zipStatus=0
zip -r archive/${projectId}/${zipFile} ${projectId} || zipStatus=$?

# Move to archive folder to add manifest and metadata JSON at the top level of the archive
pushd archive/${projectId}
# zip -u exits 12 when there's nothing to update (a re-run of an unchanged archive): not a failure.
# It also exits 12 for a file that doesn't exist, so a missing file is checked for separately.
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

# Only a ZIP every step succeeded on is hashed, so the portal never publishes a broken archive.
if [ ${zipStatus} -eq 0 ]; then
    hash_archive
else
    echo "ERROR: building ${zipFile} failed (zip exit ${zipStatus}); ${zipFile}.sha256 not written."
    failedSteps=$((failedSteps + 1))
fi

popd

# Transfer the completed archive directory to Ranch when transfer settings are provided.
# Preserve and disable xtrace so the token-bearing cURL command is not printed in job logs.
xtrace_was_enabled=0
case "$-" in
    *x*) xtrace_was_enabled=1 ;;
esac
set +x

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

if [ "${xtrace_was_enabled}" -eq 1 ]; then
    set -x
fi

popd

finish
