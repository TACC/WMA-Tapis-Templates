# About
This app bundles a published project directory (`${projectId}`) into a single ZIP under an `archive/` subfolder alongside the publication, with a SHA-512 manifest and the JSON metadata file at the ZIP's top level, for distribution or long-term storage. It also writes the SHA-256 and CSV/TSV header manifests the portal reads for the landing page's Croissant metadata. The portal launches it when the curator clicks "Publish Dataset".

## App details
From `tapisjob_app.sh`, in `${publishedRootDir}`:
1. Make the publication readable (`chmod -R 755 ${projectId}`) and create `archive/${projectId}`
2. Write `manifest-sha256.txt` and `manifest-columns.txt` (see Output)
3. If `checksumOnly=true`, hash the existing ZIP when `hashArchive=true`, then stop
4. Write `manifest-sha512.txt`, build the ZIP, and add the manifest and `${projectId}_metadata.json` to it
5. If the ZIP built, write its SHA-256
6. Submit a Tapis transfer to Ranch when transfer settings are provided

## Input
- publishedRootDir: Root directory for publications. Archives will be saved in ${publishedRootDir}/archive
- projectId: Project ID, e.g. DRP-1234. The data to be archived should be at ${publishedRootDir}/${projectId}
- ranchSystemId: Optional Tapis storage system ID for Ranch. If omitted, Ranch transfer is skipped.
- ranchDestinationDir: Optional full destination directory on Ranch, e.g. /scoutfs/projects/OTH21076/archive/DRP-1234
- ranchArchiveRootDir: Optional Ranch archive root. Used to build ${ranchArchiveRootDir}/archive/${projectId} when ranchDestinationDir is omitted.
- corralSystemId: Optional Tapis storage system ID for the Corral source. Defaults to cloud.data.
- tapisBaseUrl: Optional Tapis API base URL. Defaults to https://portals.tapis.io.
- checksumOnly: Optional, default `false`. `true` writes only the SHA-256 and CSV/TSV header manifests (no SHA-512 manifest, ZIP or Ranch transfer), to backfill them for existing publications. The portal's `compute_publication_checksums` command submits these jobs.
- hashArchive: Optional, default `false`. With `checksumOnly=true`, also hashes the existing ZIP.
- checksumParallelism: Optional (not an app parameter; default 16). Files hashed concurrently.

## Output
In `${publishedRootDir}/archive/${projectId}/`:
- `${projectId}_archive.zip`
- `manifest-sha512.txt` and `manifest-sha256.txt`: `sha*sum` lines, `<hex digest>  ${projectId}/<path>`. GNU `sha*sum` escapes paths with a backslash or newline (line starts with `\`); the portal's parser handles that.
- `manifest-columns.txt`: `<base64 of ${projectId}/<path>> <base64 of the first line>` per `.csv`/`.tsv` file (any case), sorted by path, CR/LF removed. The portal turns each header into a Croissant `recordSet`. The first line is always taken as the header, so files must start with a header row. A header over 64 KiB, or one that can't be read, is recorded empty and the file gets no `recordSet`.
- `${projectId}_archive.zip.sha256`: one `sha256sum` line, written only if every ZIP step succeeded. The portal lists the ZIP with it as a download.

Each manifest and the ZIP's SHA-256 are written through a temporary file, so they're never partial, and any copy from an earlier run is removed first. `manifest-sha256.txt` is written only if every file hashed.

## Job status
Every step runs even if an earlier one fails, then the job exits 1 (`FAILED`) if any did: a manifest, building or hashing the ZIP, or submitting the Ranch transfer. A skipped Ranch transfer isn't a failure. The portal loads whatever outputs exist whatever the status, so check the job's `ERROR` lines before re-running a full job; a `checksumOnly` run replaces missing manifests.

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
