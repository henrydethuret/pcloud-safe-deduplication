# Safe pCloud Deduplication with PowerShell

A safety-first PowerShell workflow for identifying, reviewing, validating, and previewing the removal of exact duplicate files from large cloud-mounted file systems.

## Real-world case study

This project was developed while cleaning a large pCloud dataset:

- **654,690 files**
- **1,193.91 GB** starting dataset
- **287.37 GB** of SHA-256-confirmed duplicate data removed
- Approximately **24.1% storage reduction**
- **0 reported deletion failures** across the completed >=50 MB tiers

No file was deleted solely because its filename or file size matched another file.

## Why this project exists

Large backup and cloud-storage collections often accumulate duplicate data through:

- Restored backups
- Cloud migrations
- Repeated downloads
- Archive copies
- Renamed files
- Device backups
- Duplicated media libraries

Deleting files based only on names or sizes is unsafe.

This project uses a staged workflow designed to reduce unnecessary hashing while keeping review decisions and potentially destructive operations explicitly separated and auditable.

## Architecture

The project separates duplicate detection, human review, and destructive action into distinct stages.

Each stage produces an auditable artifact that becomes the input to the next stage.

```text
1. File inventory
   Get-FileInventory.ps1
          |
          v
   file-inventory.csv

2. Candidate reduction
   Find-DuplicateCandidates.ps1
          |
          v
   duplicate-candidates.csv

3. SHA-256 verification
   Get-CandidateHashes.ps1
          |
          v
   candidate-hashes.csv

4. Exact duplicate analysis
   Find-ExactDuplicates.ps1
          |
          v
   exact-duplicates.csv

5. Human-review worksheet
   New-DuplicateReview.ps1
          |
          v
   duplicate-review.csv
          |
          v
   [ HUMAN DECISION BOUNDARY ]

6. Reviewed manifest validation
   New-ReviewedManifest.ps1
          |
          v
   reviewed-manifest.csv

7. Live pre-deletion validation
   Test-ReviewedManifestLive.ps1
          |
          v
   live-validation.csv

8. Safe deletion preview
   New-DeletionPreview.ps1
          |
          v
   deletion-preview.csv
```

## Safety boundaries

The workflow deliberately separates **evidence**, **human decisions**, and **destructive operations**.

### 1. File size is only a candidate filter

Files with identical `SizeBytes` values are treated as candidates only.

Matching size does not prove that two files contain the same data.

### 2. SHA-256 establishes exact-content groups

Candidate files are hashed with SHA-256 before they can enter an exact-duplicate group.

Hashing is resumable, and each successful result is persisted immediately.

### 3. Duplicate detection does not decide what to delete

`Find-ExactDuplicates.ps1` reports confirmed duplicate groups but deliberately makes no `KEEP` or `DELETE` decision.

### 4. Retention decisions require explicit human review

`New-DuplicateReview.ps1` creates a worksheet containing file paths, names, timestamps, hashes, and contextual review flags.

Decision fields are intentionally left blank.

A human reviewer must explicitly choose the retained and redundant copies.

### 5. Human decisions are independently validated

`New-ReviewedManifest.ps1` refuses to create a manifest unless every finalized duplicate group contains:

- Exactly one `KEEP`
- At least one `DELETE-CANDIDATE`
- One consistent SHA-256 value
- One consistent `SizeBytes` value
- Unique file paths
- Explicit reviewer and review-date information

`DELETE-CANDIDATE` means that a file has passed the human-review boundary. It does not mean that deletion has occurred.

### 6. The live filesystem is revalidated

Before a deletion preview can be created, `Test-ReviewedManifestLive.ps1` independently checks every protected and redundant copy against the live filesystem.

It verifies:

- Path existence
- Exact byte size
- Modification timestamp
- SHA-256
- Protected `KEEP` relationship

If the reviewed `KEEP` is missing, changed, or otherwise fails validation, the entire duplicate group fails closed.

### 7. Preview remains non-destructive

`New-DeletionPreview.ps1` cross-checks the reviewed manifest against successful live-validation evidence.

Its only proposed actions are:

- `KEEP-PROTECTED`
- `WOULD-DELETE`

The script contains no deletion operation and does not access the source filesystem.

A successful preview means:

> The reviewed evidence is internally consistent and was successfully validated against the live files.

It does **not** mean that deletion has occurred or is automatically authorized.

## Design principle

The project follows one central rule:

**detect → prove → review → decide → validate → preview**

No file should progress toward deletion solely because its name, path, file size, or an automated heuristic suggests that it is redundant.


---
## Historical Results (November 2026)
Historical execution logs record 754 successful deletions across 754 distinct file paths, representing approximately 287.37 GB of deleted file data. These are historical recorded results, not independently verified current storage savings.

## Safety and Limitations
This repository preserves historical PowerShell scripts for documentation and educational purposes. The scripts are NOT production-ready or currently validated.

Known limitations include possible replacement of generated validation reports during repeated runs. Use separate output directories and preserve all audit evidence.

The public repository excludes private inventories, deletion manifests, execution logs and personal data. The complete historical deletion-execution workflow is not included.

Do not run these scripts against production data without reviewing the code, testing with disposable files and independently validating all operations.

