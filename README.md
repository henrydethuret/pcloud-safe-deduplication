# Safe pCloud Deduplication with PowerShell

A safety-first PowerShell workflow for identifying, reviewing, validating, and removing exact duplicate files from large cloud-mounted file systems.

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

This project uses a staged workflow designed to reduce unnecessary hashing while keeping destructive operations explicitly reviewed and auditable.

## Safety-first workflow

```text
Inventory
   |
Group by exact SizeBytes
   |
Identify same-size candidates
   |
SHA-256 verification
   |
Exact duplicate groups
   |
KEEP / DELETE-CANDIDATE review
   |
Live path and byte-size validation
   |
PREVIEW
   |
Controlled deletion
   |
Post-deletion KEEP verification
```
