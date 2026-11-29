<#
.SYNOPSIS
    Creates a human-review worksheet for confirmed exact duplicate files.

.DESCRIPTION
    Reads exact-duplicates.csv produced by Find-ExactDuplicates.ps1 and creates
    a deterministic review worksheet.

    The worksheet surfaces path, filename, directory, extension, size,
    timestamps, SHA-256 evidence, and special-review indicators.

    This script does not automatically select a KEEP file and does not create
    DELETE-CANDIDATE decisions.

    The Decision and ReviewNotes columns are intentionally left blank for
    explicit human review.

    This script operates only on CSV metadata. It does not access, hash,
    modify, move, rename, or delete source files.

.PARAMETER DuplicateFile
    Path to exact-duplicates.csv produced by Find-ExactDuplicates.ps1.

.PARAMETER OutputDirectory
    Directory in which the review worksheet, group summary, and text summary
    will be written.

.EXAMPLE
    .\New-DuplicateReview.ps1 `
        -DuplicateFile "C:\DedupAudit\Duplicates\exact-duplicates.csv" `
        -OutputDirectory "C:\DedupAudit\Review"

.NOTES
    This script is part of the pcloud-safe-deduplication project.

    Review decisions should use controlled values such as:
    - KEEP
    - DELETE-CANDIDATE
    - EXCLUDE
    - MANUAL-REVIEW

    No decision is applied automatically.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$DuplicateFile,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"


# ------------------------------------------------------------
# Functions
# ------------------------------------------------------------

function Test-SpecialReviewExtension {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Extension
    )

    $SpecialExtensions = @(
        ".pst",
        ".ost",
        ".edb",
        ".vhd",
        ".vhdx",
        ".vmdk",
        ".qcow",
        ".qcow2"
    )

    return (
        $Extension.ToLowerInvariant() -in $SpecialExtensions
    )
}


function Get-SpecialReviewReason {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Extension
    )

    $ExtensionLower = $Extension.ToLowerInvariant()

    switch ($ExtensionLower) {
        ".pst" {
            return "MAIL-DATA"
        }

        ".ost" {
            return "MAIL-DATA"
        }

        ".edb" {
            return "MAIL-DATABASE"
        }

        ".vhd" {
            return "VIRTUAL-DISK"
        }

        ".vhdx" {
            return "VIRTUAL-DISK"
        }

        ".vmdk" {
            return "VIRTUAL-DISK"
        }

        ".qcow" {
            return "VIRTUAL-DISK"
        }

        ".qcow2" {
            return "VIRTUAL-DISK"
        }

        default {
            return ""
        }
    }
}


# ------------------------------------------------------------
# Validate input and prepare output paths
# ------------------------------------------------------------

if (-not (Test-Path -LiteralPath $DuplicateFile -PathType Leaf)) {
    throw "Exact-duplicate report does not exist or is not accessible: $DuplicateFile"
}

$ResolvedDuplicateFile =
    (Resolve-Path -LiteralPath $DuplicateFile).Path

$FullOutputPath =
    [System.IO.Path]::GetFullPath($OutputDirectory)

New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null

$ReviewFile = Join-Path `
    $FullOutputPath `
    "duplicate-review.csv"

$GroupReviewFile = Join-Path `
    $FullOutputPath `
    "duplicate-review-groups.csv"

$SummaryFile = Join-Path `
    $FullOutputPath `
    "duplicate-review-summary.txt"


# ------------------------------------------------------------
# Header
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host " DUPLICATE HUMAN-REVIEW WORKSHEET" `
    -ForegroundColor Cyan

Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host ""
Write-Host "Exact duplicates : $ResolvedDuplicateFile"
Write-Host "Output           : $FullOutputPath"
Write-Host ""
Write-Host "Metadata review only."
Write-Host "No KEEP or DELETE decision will be generated automatically." `
    -ForegroundColor Yellow
Write-Host "Source files will not be accessed or modified." `
    -ForegroundColor Green
Write-Host ""


# ------------------------------------------------------------
# Load exact-duplicate records
# ------------------------------------------------------------

Write-Host "Loading exact-duplicate records..." `
    -ForegroundColor Yellow

$Duplicates = @(
    Import-Csv `
        -LiteralPath $ResolvedDuplicateFile `
        -ErrorAction Stop
)

$InputRecordCount = $Duplicates.Count

Write-Host (
    "Duplicate records loaded : {0:N0}" -f
    $InputRecordCount
)

if ($InputRecordCount -eq 0) {
    throw "The exact-duplicate report contains no records."
}


# ------------------------------------------------------------
# Validate required columns
# ------------------------------------------------------------

$RequiredColumns = @(
    "DuplicateGroup",
    "CopyNumber",
    "CopiesInGroup",
    "SizeBytes",
    "SHA256",
    "Name",
    "Extension",
    "FullPath",
    "CurrentModified"
)

$AvailableColumns = @(
    $Duplicates[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredColumns) {
    if ($Column -notin $AvailableColumns) {
        throw "Required exact-duplicate column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Validate and normalize records
# ------------------------------------------------------------

Write-Host "Validating duplicate metadata..." `
    -ForegroundColor Yellow

$ValidatedDuplicates = @(
    foreach ($Item in $Duplicates) {

        [int]$ParsedGroup = 0
        [int]$ParsedCopyNumber = 0
        [int]$ParsedCopiesInGroup = 0
        [int64]$ParsedSize = 0

        $ValidGroup = [System.Int32]::TryParse(
            [string]$Item.DuplicateGroup,
            [ref]$ParsedGroup
        )

        $ValidCopyNumber = [System.Int32]::TryParse(
            [string]$Item.CopyNumber,
            [ref]$ParsedCopyNumber
        )

        $ValidCopiesInGroup = [System.Int32]::TryParse(
            [string]$Item.CopiesInGroup,
            [ref]$ParsedCopiesInGroup
        )

        $ValidSize = [System.Int64]::TryParse(
            [string]$Item.SizeBytes,
            [ref]$ParsedSize
        )

        $Path = [string]$Item.FullPath
        $Hash = ([string]$Item.SHA256).Trim().ToUpperInvariant()

        if (-not $ValidGroup) {
            continue
        }

        if (-not $ValidCopyNumber) {
            continue
        }

        if (-not $ValidCopiesInGroup) {
            continue
        }

        if (-not $ValidSize) {
            continue
        }

        if ($ParsedGroup -lt 1) {
            continue
        }

        if ($ParsedCopyNumber -lt 1) {
            continue
        }

        if ($ParsedCopiesInGroup -lt 2) {
            continue
        }

        if ($ParsedSize -lt 0) {
            continue
        }

        if ([System.String]::IsNullOrWhiteSpace($Path)) {
            continue
        }

        if ($Hash -notmatch "^[A-F0-9]{64}$") {
            continue
        }

        $Extension = [string]$Item.Extension

        $SpecialReview =
            Test-SpecialReviewExtension `
                -Extension $Extension

        $SpecialReason =
            Get-SpecialReviewReason `
                -Extension $Extension

        [PSCustomObject]@{
            DuplicateGroup  = $ParsedGroup
            OriginalCopyNumber = $ParsedCopyNumber
            CopiesInGroup   = $ParsedCopiesInGroup
            SizeBytes       = $ParsedSize
            SHA256          = $Hash
            Name            = [string]$Item.Name
            Extension       = $Extension
            FullPath        = $Path
            Directory       = [System.IO.Path]::GetDirectoryName($Path)
            CurrentModified = [string]$Item.CurrentModified
            SpecialReview   = $SpecialReview
            SpecialReason   = $SpecialReason
        }
    }
)

$ValidRecordCount = $ValidatedDuplicates.Count
$InvalidRecordCount = $InputRecordCount - $ValidRecordCount

Write-Host (
    "Valid records            : {0:N0}" -f
    $ValidRecordCount
)

Write-Host (
    "Invalid records ignored  : {0:N0}" -f
    $InvalidRecordCount
)

if ($ValidRecordCount -eq 0) {
    throw "No valid exact-duplicate records were found."
}


# ------------------------------------------------------------
# Group and validate exact duplicates
# ------------------------------------------------------------

$Groups = @(
    $ValidatedDuplicates |
        Group-Object DuplicateGroup |
        Sort-Object {
            [int]$_.Name
        }
)

$ReviewRows = New-Object `
    System.Collections.Generic.List[object]

$GroupRows = New-Object `
    System.Collections.Generic.List[object]

[int64]$TotalReviewFiles = 0
[decimal]$TotalRecoverableBytes = 0

[int64]$SpecialReviewGroupCount = 0
[int64]$NameDifferenceGroupCount = 0
[int64]$DirectoryDifferenceGroupCount = 0
[int64]$TimestampDifferenceGroupCount = 0


# ------------------------------------------------------------
# Build review worksheet
# ------------------------------------------------------------

foreach ($Group in $Groups) {

    $GroupNumber = [int]$Group.Name

    $GroupFiles = @(
        $Group.Group |
            Sort-Object FullPath
    )

    if ($GroupFiles.Count -lt 2) {
        throw "Duplicate group $GroupNumber contains fewer than two records."
    }

    $Hashes = @(
        $GroupFiles |
            Select-Object `
                -ExpandProperty SHA256 `
                -Unique
    )

    if ($Hashes.Count -ne 1) {
        throw "Duplicate group $GroupNumber contains inconsistent SHA-256 values."
    }

    $Sizes = @(
        $GroupFiles |
            Select-Object `
                -ExpandProperty SizeBytes `
                -Unique
    )

    if ($Sizes.Count -ne 1) {
        throw "Duplicate group $GroupNumber contains inconsistent SizeBytes values."
    }

    $DistinctNames = @(
        $GroupFiles |
            Select-Object `
                -ExpandProperty Name `
                -Unique
    )

    $DistinctDirectories = @(
        $GroupFiles |
            Select-Object `
                -ExpandProperty Directory `
                -Unique
    )

    $DistinctModifiedValues = @(
        $GroupFiles |
            Select-Object `
                -ExpandProperty CurrentModified `
                -Unique
    )

    $NamesDiffer =
        ($DistinctNames.Count -gt 1)

    $DirectoriesDiffer =
        ($DistinctDirectories.Count -gt 1)

    $TimestampsDiffer =
        ($DistinctModifiedValues.Count -gt 1)

    $ContainsSpecialReview = (
        @(
            $GroupFiles |
                Where-Object {
                    $_.SpecialReview -eq $true
                }
        ).Count -gt 0
    )

    if ($NamesDiffer) {
        $NameDifferenceGroupCount++
    }

    if ($DirectoriesDiffer) {
        $DirectoryDifferenceGroupCount++
    }

    if ($TimestampsDiffer) {
        $TimestampDifferenceGroupCount++
    }

    if ($ContainsSpecialReview) {
        $SpecialReviewGroupCount++
    }

    $GroupSizeBytes =
        [int64]$Sizes[0]

    [decimal]$GroupRecoverableBytes =
        [decimal]$GroupSizeBytes *
        ($GroupFiles.Count - 1)

    $TotalRecoverableBytes +=
        $GroupRecoverableBytes

    $ReviewPriority = "STANDARD"

    if ($ContainsSpecialReview) {
        $ReviewPriority = "SPECIAL-REVIEW"
    }
    elseif (
        $NamesDiffer -or
        $DirectoriesDiffer -or
        $TimestampsDiffer
    ) {
        $ReviewPriority = "CONTEXT-REVIEW"
    }

    $ReviewFlags = New-Object `
        System.Collections.Generic.List[string]

    if ($NamesDiffer) {
        $ReviewFlags.Add("FILENAMES-DIFFER")
    }

    if ($DirectoriesDiffer) {
        $ReviewFlags.Add("DIRECTORIES-DIFFER")
    }

    if ($TimestampsDiffer) {
        $ReviewFlags.Add("TIMESTAMPS-DIFFER")
    }

    if ($ContainsSpecialReview) {
        $ReviewFlags.Add("SPECIAL-FILE-TYPE")
    }

    if ($ReviewFlags.Count -eq 0) {
        $ReviewFlags.Add("NO-CONTEXT-DIFFERENCE-DETECTED")
    }

    $ReviewFlagText =
        $ReviewFlags -join "; "

    $ReviewCopyNumber = 0

    foreach ($File in $GroupFiles) {

        $ReviewCopyNumber++
        $TotalReviewFiles++

        $ReviewRows.Add(
            [PSCustomObject]@{
                DuplicateGroup   = $GroupNumber
                ReviewCopyNumber = $ReviewCopyNumber
                CopiesInGroup    = $GroupFiles.Count

                ReviewPriority   = $ReviewPriority
                ReviewFlags      = $ReviewFlagText

                NamesDiffer      = $NamesDiffer
                DirectoriesDiffer = $DirectoriesDiffer
                TimestampsDiffer = $TimestampsDiffer

                SpecialReview    = $File.SpecialReview
                SpecialReason    = $File.SpecialReason

                SizeBytes        = $File.SizeBytes
                SizeMB           = [System.Math]::Round(
                    $File.SizeBytes / 1MB,
                    3
                )

                SHA256           = $File.SHA256
                Name             = $File.Name
                Extension        = $File.Extension
                Directory        = $File.Directory
                CurrentModified  = $File.CurrentModified
                FullPath         = $File.FullPath

                Decision         = ""
                ReviewNotes      = ""
                Reviewer         = ""
                ReviewDate       = ""
            }
        )
    }

    $GroupRows.Add(
        [PSCustomObject]@{
            DuplicateGroup     = $GroupNumber
            Copies             = $GroupFiles.Count
            SizeBytes          = $GroupSizeBytes
            TotalBytes         = (
                [decimal]$GroupSizeBytes *
                $GroupFiles.Count
            )
            RecoverableBytes   = $GroupRecoverableBytes
            ReviewPriority     = $ReviewPriority
            ReviewFlags        = $ReviewFlagText
            NamesDiffer        = $NamesDiffer
            DirectoriesDiffer  = $DirectoriesDiffer
            TimestampsDiffer   = $TimestampsDiffer
            SpecialReview      = $ContainsSpecialReview
            SHA256             = [string]$Hashes[0]
            GroupDecision      = ""
            GroupReviewNotes   = ""
        }
    )
}


# ------------------------------------------------------------
# Export review worksheet
# ------------------------------------------------------------

$ReviewRows |
    Sort-Object `
        DuplicateGroup,
        ReviewCopyNumber |
    Export-Csv `
        -LiteralPath $ReviewFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Export group-level worksheet
# ------------------------------------------------------------

$GroupRows |
    Sort-Object `
        @{
            Expression = "RecoverableBytes"
            Descending = $true
        },
        @{
            Expression = "DuplicateGroup"
            Descending = $false
        } |
    Export-Csv `
        -LiteralPath $GroupReviewFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Summary calculations
# ------------------------------------------------------------

[decimal]$TotalRecoverableGB = 0

if ($TotalRecoverableBytes -gt 0) {
    $TotalRecoverableGB =
        $TotalRecoverableBytes / 1GB
}


# ------------------------------------------------------------
# Text summary
# ------------------------------------------------------------

$Summary = @"
Duplicate Human-Review Worksheet
================================

Input exact-duplicate report:
$ResolvedDuplicateFile

Input records:
$InputRecordCount

Valid review records:
$ValidRecordCount

Invalid records ignored:
$InvalidRecordCount

Duplicate groups:
$($Groups.Count)

Files requiring review:
$TotalReviewFiles

Theoretical recoverable space:
$TotalRecoverableBytes bytes
$("{0:N3}" -f $TotalRecoverableGB) GB

Groups with filename differences:
$NameDifferenceGroupCount

Groups with directory differences:
$DirectoryDifferenceGroupCount

Groups with timestamp differences:
$TimestampDifferenceGroupCount

Groups requiring special file-type review:
$SpecialReviewGroupCount

IMPORTANT
=========

This script does not automatically select a KEEP file.

This script does not create DELETE-CANDIDATE decisions.

The Decision, ReviewNotes, Reviewer, and ReviewDate columns are intentionally
blank and require explicit human review.

Recommended controlled Decision values:
- KEEP
- DELETE-CANDIDATE
- EXCLUDE
- MANUAL-REVIEW

No source files were accessed, hashed, modified, moved, renamed, or deleted.

Per-file review worksheet:
$ReviewFile

Per-group review worksheet:
$GroupReviewFile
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

Write-Host " DUPLICATE REVIEW WORKSHEET CREATED" `
    -ForegroundColor Green

Write-Host "============================================================" `
    -ForegroundColor Green

Write-Host ""

Write-Host (
    "Duplicate groups       : {0:N0}" -f
    $Groups.Count
)

Write-Host (
    "Files for review       : {0:N0}" -f
    $TotalReviewFiles
)

Write-Host (
    "Recoverable bytes      : {0:N0}" -f
    $TotalRecoverableBytes
)

Write-Host (
    "Filename differences   : {0:N0}" -f
    $NameDifferenceGroupCount
)

Write-Host (
    "Directory differences  : {0:N0}" -f
    $DirectoryDifferenceGroupCount
)

Write-Host (
    "Timestamp differences  : {0:N0}" -f
    $TimestampDifferenceGroupCount
)

Write-Host (
    "Special-review groups  : {0:N0}" -f
    $SpecialReviewGroupCount
)

Write-Host ""
Write-Host "Per-file review:"
Write-Host $ReviewFile

Write-Host ""
Write-Host "Per-group review:"
Write-Host $GroupReviewFile

Write-Host ""
Write-Host "Summary:"
Write-Host $SummaryFile

Write-Host ""
Write-Host "NO KEEP OR DELETE DECISIONS WERE GENERATED." `
    -ForegroundColor Yellow

Write-Host "NO SOURCE FILES WERE ACCESSED, MODIFIED, OR DELETED." `
    -ForegroundColor Green
