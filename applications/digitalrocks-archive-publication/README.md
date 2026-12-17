# About
This app bundles a published project directory (`${projectId}`) into a single ZIP and places it under an `archive/` subfolder alongside the publication. It also creates a SHA-512 manifest for the published files and adds the manifest and JSON metadata file to the top level of that ZIP for distribution or long-term storage, plus a SHA-256 manifest the portal reads to publish per-file checksums (Croissant only accepts md5/sha256) and a manifest of CSV/TSV header rows it reads to publish each table's columns. This app is launched in 
the backend when the curator clicks "Publish Dataset".

## App details
From `tapisjobapp.sh`:
1. cd into `$(publishedRootDir)`
2. Ensure the publication is readable (`chmod -R 755 ${projectId}`)
3. Create archive location (`mkdir -p archive/${projectId}`)
4. Create the SHA-256 manifest the portal reads for Croissant file checksums (`manifest-sha256.txt`): hashed in parallel, sorted by path, and only written if every file hashes successfully
5. Write the CSV/TSV header manifest the portal reads for Croissant `recordSet` columns (`manifest-columns.txt`, 0.0.4+): each `.csv`/`.tsv` file's first line, with an empty entry for a file whose first line can't be read or is over 64 KiB
6. If `checksumOnly=true`, hash the existing ZIP when `hashArchive=true`, then stop here
7. Create the SHA-512 checksum manifest (`find ${projectId} -type f -print0 | xargs -0 sha512sum > archive/${projectId}/manifest-sha512.txt`)
8. Create/update the ZIP (`zip -r archive/${projectId}/${projectId}_archive.zip ${projectId}`)
9. Add `manifest-sha512.txt` and `${projectId}_metadata.json` at the top level of the ZIP
10. Set ZIP permissions to 755
11. If every ZIP step succeeded, write the ZIP's SHA-256 (`${projectId}_archive.zip.sha256`)
12. Submit a Tapis transfer to Ranch when transfer settings are provided

## Input
- publishedRootDir: Root directory for publications. Archives will be saved in ${publishedRootDir}/archive
- projectId: Project ID, e.g. DRP-1234. The data to be archived should be at ${publishedRootDir}/${projectId}
- ranchSystemId: Optional Tapis storage system ID for Ranch. If omitted, Ranch transfer is skipped.
- ranchDestinationDir: Optional full destination directory on Ranch, e.g. /scoutfs/projects/OTH21076/archive/DRP-1234
- ranchArchiveRootDir: Optional Ranch archive root. Used to build ${ranchArchiveRootDir}/archive/${projectId} when ranchDestinationDir is omitted.
- corralSystemId: Optional Tapis storage system ID for the Corral source. Defaults to cloud.data.
- tapisBaseUrl: Optional Tapis API base URL. Defaults to https://portals.tapis.io.
- checksumOnly: Optional, defaults to `false`. When `true`, only `manifest-sha256.txt` and `manifest-columns.txt` are written (no SHA-512 manifest, no ZIP, no Ranch transfer), hashing each file once and reading only the first line of each CSV/TSV file. Use it to backfill both manifests for publications archived before they were written (SHA-256 by v0.0.2 or earlier, CSV/TSV headers by v0.0.3 or earlier); the portal's `compute_publication_checksums` management command submits these jobs.
- hashArchive: Optional, defaults to `false`. With `checksumOnly=true`, also writes `${projectId}_archive.zip.sha256` for the publication's existing ZIP, reading it once more. A full run always hashes the ZIP it builds. The portal's `compute_publication_checksums` command sets it.
- checksumParallelism: Optional (not an app parameter; script default 16). Number of files hashed concurrently for the SHA-256 manifest.

## Output
ZIP file: ${publishedRootDir}/archive/${projectId}/${projectId}_archive.zip
Manifest file: ${publishedRootDir}/archive/${projectId}/manifest-sha512.txt
SHA-256 manifest: ${publishedRootDir}/archive/${projectId}/manifest-sha256.txt
ZIP SHA-256: ${publishedRootDir}/archive/${projectId}/${projectId}_archive.zip.sha256
CSV/TSV header manifest: ${publishedRootDir}/archive/${projectId}/manifest-columns.txt

Both manifests use `sha*sum` format: `<hex digest>  ${projectId}/<path>`, one line per file. The portal removes the leading `${projectId}/` to match each line to the file's path on its published Tapis system. GNU `sha*sum` starts a line with `\` and escapes the path when a filename contains a backslash or newline; the portal's parser handles that.

`manifest-sha256.txt` is written to a temporary file and renamed into place only if every file hashed, so if it exists it's complete. Any copy from an earlier run is removed first, so a failed re-run leaves none rather than an old one. The portal reads it once the job ends, whatever the job's final status.

`manifest-columns.txt` has one line per `.csv`/`.tsv` file (case-insensitive extension), sorted by path: `<base64 of ${projectId}/<path>> <base64 of the file's first line>`, with the line's CR/LF removed. A header longer than 64 KiB is recorded as empty rather than cut off, so the portal gives that file no `recordSet` instead of naming a column it doesn't have; the limit keeps a huge file with no newline from being read whole. Base64 keeps any filename or header on one line. The portal parses each header as CSV (TSV for `.tsv`) and stores the column names, which give the file a Croissant `recordSet`. The first line is always taken as the header: a file that starts with data or a comment line gets column names made from that line, so CSV/TSV files must start with a header row to get a correct `recordSet`. It's written to a temporary file and renamed into place, so the portal never reads a partial manifest, but unlike the SHA-256 manifest it doesn't require every file to succeed: a file whose first line can't be read is listed with an empty header, which the portal skips. The manifest is left unwritten only if finding the files or writing the manifest fails.

`${projectId}_archive.zip.sha256` is one `sha256sum` line for the finished ZIP: `<hex digest>  ${projectId}_archive.zip`. It's written the same way, and only when every step building the ZIP succeeded (a `zip -u` with nothing to update, exit 12, counts as success; a missing `manifest-sha512.txt` or metadata JSON counts as failure). A full run deletes any earlier one before rebuilding the ZIP, and a `hashArchive` run before re-hashing it. The portal stores it with the publication and lists the ZIP, with this checksum, as a download in the landing page's Croissant/schema.org `distribution`.

## Job status

Every step runs even if an earlier one fails. The script then exits 1 if any step failed (SHA-256 manifest, CSV/TSV header manifest, building or hashing the ZIP, or submitting the Ranch transfer), so Tapis reports the job `FAILED`; otherwise it exits 0 (`FINISHED`). A failed job has still written the outputs of the steps that succeeded, and the portal loads them whatever the status. Before re-running a full job (which rebuilds the ZIP and transfers it to Ranch again), check which outputs are missing in the job's `ERROR` lines: a `checksumOnly` run is enough to replace missing manifests. A skipped Ranch transfer (no token or destination) doesn't count as a failure.

## Building and registering

Each `tapisjob_app.sh` change needs a new bundle and app version:

1. Bump `version` in `app.json` and `job.json`, and point `containerImage` at a new `v<N>/` folder. Never replace a registered version's bundle.
2. Run `./test_columns_manifest.sh`, then `./build.sh` from committed code. It prints the bundle path, commit, sha256 and upload path.
3. Upload the bundle to that path on `cloud.data` as `wma_prtl`.
4. Register it as `wma_prtl` (the app's owner and job user): `python initialize_tenant.py -t PORTALS -a digitalrocks-archive-publication`.
5. Submit `job.json` on pprd; expect `FINISHED` and no `ERROR` lines.
6. Then set `_PORTAL_PUBLICATION_ARCHIVE_APP_VERSION` in Core-Portal-Deployments.

## Ranch transfer
When `ranchSystemId` and a destination are provided, the script submits a Tapis transfer after the ZIP, its checksum and the checksum manifests are complete:

- Source URI: tapis://${corralSystemId}${publishedRootDir}/archive/${projectId}
- Destination URI: tapis://${ranchSystemId}${ranchDestinationDir}

The Tapis bearer token is not passed as a job parameter. The script sources `${HOME}/.digitalrocks-archive-publication.env` with command tracing disabled, then reads `TAPIS_ACCESS_TOKEN`.

Example env file:

```bash
export TAPIS_ACCESS_TOKEN="..."
```
