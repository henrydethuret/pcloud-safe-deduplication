<#
.SYNOPSIS
    Identifies exact duplicate files from previously calculated SHA-256 hashes.

.DESCRIPTION
    Reads a SHA-256 results CSV produced by Get-CandidateHashes.ps1 and groups
    files having identical SHA-256 values.

    Only groups containing two or more files are reported as exact duplicate
    groups.

    This script operates exclusively on hash metadata. It does not access,
    hash, modify, move, rename, or delete source files.

    No KEEP or DELETE decision is made by this script.

.PARAMETER HashFile
    Path to candidate-hashes.csv produced by Get-CandidateHashes.ps1.

.PARAMETER OutputDirectory
    Directory in which the detailed duplicate report, group summary, and text
    summary will be written.

.EXAMPLE
    .\Find-ExactDuplicates.ps1 `
        -HashFile "C:\DedupAudit\Hashes\candidate-hashes.csv" `
        -OutputDirectory "C:\DedupAudit\Duplicates"

.NOTES
    This script is part of the pcloud-safe-deduplication project.

    Matching SHA-256 values are used to identify exact-content duplicate
    candidates that were previously selected by exact byte size.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$HashFile,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"


# ------------------------------------------------------------
# Validate input and prepare output paths
# ------------------------------------------------------------

if (-not (Test-Path -LiteralPath $HashFile -PathType Leaf)) {
    throw "Hash results file does not exist or is not accessible: $HashFile"
}

$ResolvedHashFile = (Resolve-Path -LiteralPath $HashFile).Path
$FullOutputPath = [System.IO.Path]::GetFullPath($OutputDirectory)

New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null

$DetailedReportFile = Join-Path `
    $FullOutputPath `
    "exact-duplicates.csv"

$GroupReportFile = Join-Path `
    $FullOutputPath `
    "exact-duplicate-groups.csv"

$SummaryFile = Join-Path `
    $FullOutputPath `
    "exact-duplicate-summary.txt"


# ------------------------------------------------------------
# Header
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " EXACT DUPLICATE ANALYSIS" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Hash results : $ResolvedHashFile"
Write-Host "Output       : $FullOutputPath"
Write-Host ""
Write-Host "Analysing SHA-256 metadata only."
Write-Host "Source files will not be accessed or modified." `
    -ForegroundColor Green
Write-Host ""


# ------------------------------------------------------------
# Load hash records
# ------------------------------------------------------------

Write-Host "Loading SHA-256 results..." -ForegroundColor Yellow

$Hashes = @(
    Import-Csv `
        -LiteralPath $ResolvedHashFile `
        -ErrorAction Stop
)

$HashCount = $Hashes.Count

Write-Host ("Hash records loaded : {0:N0}" -f $HashCount)

if ($HashCount -eq 0) {
    throw "The hash results CSV contains no records."
}


# ------------------------------------------------------------
# Validate required columns
# ------------------------------------------------------------

$RequiredColumns = @(
    "FullPath",
    "Name",
    "Extension",
    "SizeBytes",
    "SHA256"
)

$AvailableColumns = @(
    $Hashes[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredColumns) {
    if ($Column -notin $AvailableColumns) {
        throw "Required hash-results column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Validate and normalize hash records
# ------------------------------------------------------------

Write-Host "Validating SHA-256 records..." -ForegroundColor Yellow

$ValidHashes = @(
    foreach ($Item in $Hashes) {

        $Path = [string]$Item.FullPath
        $Hash = ([string]$Item.SHA256).Trim().ToUpperInvariant()

        if ([System.String]::IsNullOrWhiteSpace($Path)) {
            continue
        }

        if ($Hash -notmatch "^[A-F0-9]{64}$") {
            continue
        }

        [int64]$ParsedSize = 0

        if (-not [System.Int64]::TryParse(
                [string]$Item.SizeBytes,
                [ref]$ParsedSize
            )) {
            continue
        }

        if ($ParsedSize -lt 0) {
            continue
        }

        [PSCustomObject]@{
            FullPath          = $Path
            Name              = [string]$Item.Name
            Extension         = [string]$Item.Extension
            SizeBytes         = $ParsedSize
            SHA256            = $Hash
            InventoryModified = [string]$Item.InventoryModified
            CurrentModified   = [string]$Item.CurrentModified
            HashStarted       = [string]$Item.HashStarted
            HashCompleted     = [string]$Item.HashCompleted
        }
    }
)

$ValidCount = $ValidHashes.Count
$InvalidCount = $HashCount - $ValidCount

Write-Host ("Valid hash records  : {0:N0}" -f $ValidCount)
Write-Host ("Invalid records     : {0:N0}" -f $InvalidCount)

if ($ValidCount -eq 0) {
    throw "No valid SHA-256 records were found."
}


# ------------------------------------------------------------
# Find exact duplicate groups
#
# SHA-256 must match and records must belong to the same
# exact SizeBytes value.
#
# The size check is deliberately retained as an additional
# consistency assertion even though SHA-256 is the primary
# content fingerprint.
# ------------------------------------------------------------

Write-Host ""
Write-Host "Grouping identical SHA-256 values..." -ForegroundColor Yellow

$DuplicateGroups = @(
    $ValidHashes |
        Group-Object SHA256 |
        Where-Object {
            $_.Count -gt 1
        } |
        Where-Object {

            $DistinctSizes = @(
                $_.Group |
                    Select-Object `
                        -ExpandProperty SizeBytes `
                        -Unique
            )

            $DistinctSizes.Count -eq 1
        }
)

$DuplicateGroupCount = $DuplicateGroups.Count


# ------------------------------------------------------------
# Calculate duplicate totals
# ------------------------------------------------------------

[int64]$DuplicateFileCount = 0

[decimal]$DuplicateDataBytes = 0
[decimal]$RecoverableBytes = 0

foreach ($Group in $DuplicateGroups) {

    $Copies = [int64]$Group.Count
    $SizeBytes = [int64]$Group.Group[0].SizeBytes

    $DuplicateFileCount += $Copies

    $DuplicateDataBytes +=
        ([decimal]$SizeBytes * $Copies)

    # One copy must remain.
    $RecoverableBytes +=
        ([decimal]$SizeBytes * ($Copies - 1))
}

$UniqueHashFiles =
    $ValidCount - $DuplicateFileCount

[decimal]$DuplicateDataGB = 0
[decimal]$RecoverableGB = 0

if ($DuplicateDataBytes -gt 0) {
    $DuplicateDataGB =
        $DuplicateDataBytes / 1GB
}

if ($RecoverableBytes -gt 0) {
    $RecoverableGB =
        $RecoverableBytes / 1GB
}


# ------------------------------------------------------------
# Build deterministic detailed duplicate report
#
# DuplicateGroup and CopyNumber are identifiers only.
#
# No KEEP, DELETE, or retention recommendation is made.
# ------------------------------------------------------------

$DetailedReport = @()

$SortedDuplicateGroups = @(
    $DuplicateGroups |
        Sort-Object `
            @{
                Expression = {
                    [int64]$_.Group[0].SizeBytes
                }
                Descending = $true
            },
            @{
                Expression = {
                    [string]$_.Name
                }
                Descending = $false
            }
)

$GroupNumber = 0

foreach ($Group in $SortedDuplicateGroups) {

    $GroupNumber++

    $SortedCopies = @(
        $Group.Group |
            Sort-Object FullPath
    )

    $CopyNumber = 0

    foreach ($File in $SortedCopies) {

        $CopyNumber++

        $SizeBytes = [int64]$File.SizeBytes

        $DetailedReport += [PSCustomObject]@{
            DuplicateGroup   = $GroupNumber
            CopyNumber       = $CopyNumber
            CopiesInGroup    = $Group.Count
            SizeBytes        = $SizeBytes
            SizeMB           = [System.Math]::Round(
                $SizeBytes / 1MB,
                3
            )
            SHA256           = [string]$File.SHA256
            Name             = [string]$File.Name
            Extension        = [string]$File.Extension
            FullPath         = [string]$File.FullPath
            CurrentModified  = [string]$File.CurrentModified
        }
    }
}


# ------------------------------------------------------------
# Export detailed per-file duplicate report
# ------------------------------------------------------------

$DetailedReport |
    Export-Csv `
        -LiteralPath $DetailedReportFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Build one-row-per-group summary
# ------------------------------------------------------------

$GroupSummary = @()

$GroupNumber = 0

foreach ($Group in $SortedDuplicateGroups) {

    $GroupNumber++

    $SizeBytes = [int64]$Group.Group[0].SizeBytes
    $Copies = [int64]$Group.Count

    [decimal]$GroupDataBytes =
        [decimal]$SizeBytes * $Copies

    [decimal]$GroupRecoverableBytes =
        [decimal]$SizeBytes * ($Copies - 1)

    $GroupSummary += [PSCustomObject]@{
        DuplicateGroup   = $GroupNumber
        Copies           = $Copies
        SizeBytes        = $SizeBytes
        TotalBytes       = $GroupDataBytes
        RecoverableBytes = $GroupRecoverableBytes
        SizeMB           = [System.Math]::Round(
            $SizeBytes / 1MB,
            3
        )
        RecoverableMB    = [System.Math]::Round(
            $GroupRecoverableBytes / 1MB,
            3
        )
        SHA256           = [string]$Group.Name
    }
}

$GroupSummary |
    Export-Csv `
        -LiteralPath $GroupReportFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Summary
# ------------------------------------------------------------

$Summary = @"
Exact Duplicate Analysis
========================

Input hash file:
$ResolvedHashFile

Input hash records:
$HashCount

Valid SHA-256 records:
$ValidCount

Invalid records ignored:
$InvalidCount

Exact duplicate groups:
$DuplicateGroupCount

Files belonging to exact duplicate groups:
$DuplicateFileCount

Files with unique SHA-256 values:
$UniqueHashFiles

Duplicate-group data:
$DuplicateDataBytes bytes
$("{0:N3}" -f $DuplicateDataGB) GB

Confirmed theoretical recoverable space:
$RecoverableBytes bytes
$("{0:N3}" -f $RecoverableGB) GB

IMPORTANT
=========

Exact duplicate groups require:
- identical SHA-256 values
- identical SizeBytes values

This script makes no KEEP or DELETE decision.

DuplicateGroup and CopyNumber are deterministic report identifiers only.

Source files were not accessed, hashed, modified, moved, renamed, or deleted.

Detailed duplicate report:
$DetailedReportFile

Group summary:
$GroupReportFile
"@

Set-Content `
    -LiteralPath $SummaryFile `
    -Value $Summary `
    -Encoding UTF8


# ------------------------------------------------------------
# Completion
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" `
    -ForegroundColor Green

Write-Host " EXACT DUPLICATE ANALYSIS COMPLETE" `
    -ForegroundColor Green

Write-Host "============================================================" `
    -ForegroundColor Green

Write-Host ""

Write-Host (
    "Input hash records       : {0:N0}" -f
    $HashCount
)

Write-Host (
    "Valid hashes             : {0:N0}" -f
    $ValidCount
)

Write-Host (
    "Invalid records          : {0:N0}" -f
    $InvalidCount
)

Write-Host (
    "Exact duplicate groups   : {0:N0}" -f
    $DuplicateGroupCount
)

Write-Host (
    "Files in duplicate groups: {0:N0}" -f
    $DuplicateFileCount
)

Write-Host (
    "Unique hashed files      : {0:N0}" -f
    $UniqueHashFiles
)

Write-Host (
    "Duplicate-group bytes    : {0:N0}" -f
    $DuplicateDataBytes
)

Write-Host (
    "Recoverable bytes        : {0:N0}" -f
    $RecoverableBytes
)

Write-Host ""
Write-Host "Detailed report:"
Write-Host $DetailedReportFile

Write-Host ""
Write-Host "Group summary:"
Write-Host $GroupReportFile

Write-Host ""
Write-Host "Summary:"
Write-Host $SummaryFile

Write-Host ""
Write-Host "NO SOURCE FILES WERE ACCESSED, MODIFIED, OR DELETED." `
    -ForegroundColor Green
