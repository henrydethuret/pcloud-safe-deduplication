<#
.SYNOPSIS
    Creates a strictly validated manifest from a completed duplicate-review
    worksheet.

.DESCRIPTION
    Reads duplicate-review.csv produced by New-DuplicateReview.ps1 after a
    human reviewer has populated the Decision, Reviewer, and ReviewDate fields.

    A manifest is created only when every duplicate group passes all safety
    checks:

    - every row has a resolved decision
    - allowed finalized decisions are KEEP and DELETE-CANDIDATE
    - exactly one KEEP exists per group
    - at least one DELETE-CANDIDATE exists per group
    - all paths within a group are unique
    - all rows have identical SHA-256 values
    - all rows have identical SizeBytes values
    - Reviewer and ReviewDate are populated
    - special-review files include ReviewNotes

    EXCLUDE and MANUAL-REVIEW remain valid worksheet values, but they prevent
    the group from being finalized into a manifest.

    This script creates a manifest only. It does not access, hash, modify,
    move, rename, or delete source files.

.PARAMETER ReviewFile
    Path to duplicate-review.csv after explicit human review.

.PARAMETER OutputDirectory
    Directory in which the reviewed manifest and summary will be written.

.EXAMPLE
    .\New-ReviewedManifest.ps1 `
        -ReviewFile "C:\DedupAudit\Review\duplicate-review.csv" `
        -OutputDirectory "C:\DedupAudit\Manifest"

.NOTES
    DELETE-CANDIDATE is not permission for immediate deletion.

    A later live-validation stage must independently confirm source paths,
    file sizes, timestamps, SHA-256 evidence, and KEEP-file preservation.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ReviewFile,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"


# ------------------------------------------------------------
# Functions
# ------------------------------------------------------------

function ConvertTo-StrictBoolean {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Value,

        [Parameter(Mandatory)]
        [string]$ColumnName,

        [Parameter(Mandatory)]
        [string]$FilePath
    )

    $NormalizedValue = $Value.Trim().ToLowerInvariant()

    switch ($NormalizedValue) {
        "true" {
            return $true
        }

        "false" {
            return $false
        }

        default {
            throw (
                "Invalid Boolean value '{0}' in column '{1}' for '{2}'." -f
                $Value,
                $ColumnName,
                $FilePath
            )
        }
    }
}


function Test-ReviewDate {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ([System.String]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    [datetime]$ParsedDate = [System.DateTime]::MinValue

    return [System.DateTime]::TryParse(
        $Value,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AllowWhiteSpaces,
        [ref]$ParsedDate
    )
}


function Add-ValidationFailure {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$FailureList,

        [Parameter(Mandatory)]
        [int]$DuplicateGroup,

        [Parameter(Mandatory)]
        [string]$Validation,

        [Parameter(Mandatory)]
        [string]$Message,

        [string]$FullPath = ""
    )

    $FailureList.Add(
        [PSCustomObject]@{
            DuplicateGroup = $DuplicateGroup
            Validation     = $Validation
            Message        = $Message
            FullPath       = $FullPath
        }
    )
}


# ------------------------------------------------------------
# Validate input and prepare output paths
# ------------------------------------------------------------

if (-not (Test-Path -LiteralPath $ReviewFile -PathType Leaf)) {
    throw "Reviewed worksheet does not exist or is not accessible: $ReviewFile"
}

$ResolvedReviewFile =
    (Resolve-Path -LiteralPath $ReviewFile).Path

$FullOutputPath =
    [System.IO.Path]::GetFullPath($OutputDirectory)

New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null

$ManifestFile = Join-Path `
    $FullOutputPath `
    "reviewed-manifest.csv"

$SummaryFile = Join-Path `
    $FullOutputPath `
    "reviewed-manifest-summary.txt"

$ValidationFailureFile = Join-Path `
    $FullOutputPath `
    "manifest-validation-failures.csv"


# ------------------------------------------------------------
# Header
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host " REVIEWED MANIFEST VALIDATION" `
    -ForegroundColor Cyan

Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host ""
Write-Host "Review worksheet : $ResolvedReviewFile"
Write-Host "Manifest output  : $ManifestFile"
Write-Host ""
Write-Host "MANIFEST CREATION ONLY." `
    -ForegroundColor Yellow

Write-Host "NO SOURCE FILES WILL BE ACCESSED OR DELETED." `
    -ForegroundColor Green

Write-Host ""


# ------------------------------------------------------------
# ------------------------------------------------------------
# Protect previously created manifest output
#
# A reviewed manifest is an auditable artifact. Do not silently
# overwrite or delete one from an earlier successful run.
# Use a new or explicitly cleaned output directory instead.
# ------------------------------------------------------------

$ProtectedOutputs = @(
    $ManifestFile,
    $SummaryFile
)

$ExistingProtectedOutputs = @(
    $ProtectedOutputs |
        Where-Object {
            Test-Path -LiteralPath $_ -PathType Leaf
        }
)

if ($ExistingProtectedOutputs.Count -gt 0) {

    $ExistingList =
        $ExistingProtectedOutputs -join [System.Environment]::NewLine

    throw @"
The output directory already contains reviewed manifest output.

Existing files:
$ExistingList

Use a new output directory or explicitly archive/remove the existing
manifest before running this validation again.
"@
}

# A validation-failure report is diagnostic and may be replaced
# by the current validation attempt.
if (
    Test-Path `
        -LiteralPath $ValidationFailureFile `
        -PathType Leaf
) {
    Remove-Item `
        -LiteralPath $ValidationFailureFile `
        -Force
}
# ------------------------------------------------------------

foreach (
    $ExistingOutput in @(
        $ManifestFile,
        $SummaryFile,
        $ValidationFailureFile
    )
) {
    if (Test-Path -LiteralPath $ExistingOutput -PathType Leaf) {
        Remove-Item `
            -LiteralPath $ExistingOutput `
            -Force
    }
}


# ------------------------------------------------------------
# Load review worksheet
# ------------------------------------------------------------

Write-Host "Loading reviewed worksheet..." `
    -ForegroundColor Yellow

$ReviewRows = @(
    Import-Csv `
        -LiteralPath $ResolvedReviewFile `
        -ErrorAction Stop
)

$InputRecordCount = $ReviewRows.Count

Write-Host (
    "Review records loaded : {0:N0}" -f
    $InputRecordCount
)

if ($InputRecordCount -eq 0) {
    throw "The reviewed worksheet contains no records."
}


# ------------------------------------------------------------
# Validate required columns
# ------------------------------------------------------------

$RequiredColumns = @(
    "DuplicateGroup",
    "ReviewCopyNumber",
    "CopiesInGroup",
    "ReviewPriority",
    "ReviewFlags",
    "SpecialReview",
    "SpecialReason",
    "SizeBytes",
    "SHA256",
    "Name",
    "Extension",
    "Directory",
    "CurrentModified",
    "FullPath",
    "Decision",
    "ReviewNotes",
    "Reviewer",
    "ReviewDate"
)

$AvailableColumns = @(
    $ReviewRows[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredColumns) {
    if ($Column -notin $AvailableColumns) {
        throw "Required review column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Normalize worksheet records
# ------------------------------------------------------------

Write-Host "Validating worksheet values..." `
    -ForegroundColor Yellow

$ValidationFailures = New-Object `
    System.Collections.Generic.List[object]

$NormalizedRows = New-Object `
    System.Collections.Generic.List[object]

foreach ($Row in $ReviewRows) {

    [int]$ParsedGroup = 0
    [int]$ParsedCopyNumber = 0
    [int]$ParsedCopiesInGroup = 0
    [int64]$ParsedSize = 0

    $Path = [string]$Row.FullPath

    if ([System.String]::IsNullOrWhiteSpace($Path)) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup 0 `
            -Validation "FullPath" `
            -Message "A worksheet row contains an empty FullPath."

        continue
    }

    $ValidGroup = [System.Int32]::TryParse(
        [string]$Row.DuplicateGroup,
        [ref]$ParsedGroup
    )

    $ValidCopyNumber = [System.Int32]::TryParse(
        [string]$Row.ReviewCopyNumber,
        [ref]$ParsedCopyNumber
    )

    $ValidCopiesInGroup = [System.Int32]::TryParse(
        [string]$Row.CopiesInGroup,
        [ref]$ParsedCopiesInGroup
    )

    $ValidSize = [System.Int64]::TryParse(
        [string]$Row.SizeBytes,
        [ref]$ParsedSize
    )

    if (-not $ValidGroup -or $ParsedGroup -lt 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup 0 `
            -Validation "DuplicateGroup" `
            -Message "Invalid DuplicateGroup value '$($Row.DuplicateGroup)'." `
            -FullPath $Path

        continue
    }

    if (-not $ValidCopyNumber -or $ParsedCopyNumber -lt 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ReviewCopyNumber" `
            -Message "Invalid ReviewCopyNumber value '$($Row.ReviewCopyNumber)'." `
            -FullPath $Path

        continue
    }

    if (-not $ValidCopiesInGroup -or $ParsedCopiesInGroup -lt 2) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "CopiesInGroup" `
            -Message "Invalid CopiesInGroup value '$($Row.CopiesInGroup)'." `
            -FullPath $Path

        continue
    }

    if (-not $ValidSize -or $ParsedSize -lt 0) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SizeBytes" `
            -Message "Invalid SizeBytes value '$($Row.SizeBytes)'." `
            -FullPath $Path

        continue
    }

    $Hash = ([string]$Row.SHA256).Trim().ToUpperInvariant()

    if ($Hash -notmatch "^[A-F0-9]{64}$") {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SHA256" `
            -Message "The SHA-256 value is not 64 hexadecimal characters." `
            -FullPath $Path

        continue
    }

    try {
        $SpecialReview = ConvertTo-StrictBoolean `
            -Value ([string]$Row.SpecialReview) `
            -ColumnName "SpecialReview" `
            -FilePath $Path
    }
    catch {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SpecialReview" `
            -Message $_.Exception.Message `
            -FullPath $Path

        continue
    }

    $Decision =
        ([string]$Row.Decision).Trim().ToUpperInvariant()

    $ReviewNotes =
        ([string]$Row.ReviewNotes).Trim()

    $Reviewer =
        ([string]$Row.Reviewer).Trim()

    $ReviewDate =
        ([string]$Row.ReviewDate).Trim()

    $AllowedWorksheetDecisions = @(
        "KEEP",
        "DELETE-CANDIDATE",
        "EXCLUDE",
        "MANUAL-REVIEW"
    )

    if ([System.String]::IsNullOrWhiteSpace($Decision)) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "Decision" `
            -Message "Decision is blank." `
            -FullPath $Path
    }
    elseif ($Decision -notin $AllowedWorksheetDecisions) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "Decision" `
            -Message (
                "Unsupported Decision value '{0}'." -f
                $Decision
            ) `
            -FullPath $Path
    }
    elseif (
        $Decision -eq "EXCLUDE" -or
        $Decision -eq "MANUAL-REVIEW"
    ) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "UnresolvedDecision" `
            -Message (
                "Decision '{0}' prevents this group from being finalized." -f
                $Decision
            ) `
            -FullPath $Path
    }

    if ([System.String]::IsNullOrWhiteSpace($Reviewer)) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "Reviewer" `
            -Message "Reviewer is blank." `
            -FullPath $Path
    }

    if (-not (Test-ReviewDate -Value $ReviewDate)) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ReviewDate" `
            -Message (
                "ReviewDate '{0}' is blank or invalid." -f
                $ReviewDate
            ) `
            -FullPath $Path
    }

    if (
        $SpecialReview -and
        [System.String]::IsNullOrWhiteSpace($ReviewNotes)
    ) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SpecialReviewNotes" `
            -Message (
                "Special-review files require explicit ReviewNotes."
            ) `
            -FullPath $Path
    }

    $NormalizedRows.Add(
        [PSCustomObject]@{
            DuplicateGroup  = $ParsedGroup
            ReviewCopyNumber = $ParsedCopyNumber
            CopiesInGroup   = $ParsedCopiesInGroup

            ReviewPriority  = [string]$Row.ReviewPriority
            ReviewFlags     = [string]$Row.ReviewFlags

            SpecialReview   = $SpecialReview
            SpecialReason   = [string]$Row.SpecialReason

            Decision        = $Decision
            ReviewNotes     = $ReviewNotes
            Reviewer        = $Reviewer
            ReviewDate      = $ReviewDate

            SizeBytes       = $ParsedSize
            SHA256          = $Hash

            Name            = [string]$Row.Name
            Extension       = [string]$Row.Extension
            Directory       = [string]$Row.Directory
            CurrentModified = [string]$Row.CurrentModified
            FullPath        = $Path
        }
    )
}


# ------------------------------------------------------------
# Validate each duplicate group
# ------------------------------------------------------------

$Groups = @(
    $NormalizedRows |
        Group-Object DuplicateGroup |
        Sort-Object {
            [int]$_.Name
        }
)

foreach ($Group in $Groups) {

    $GroupNumber = [int]$Group.Name

    $Rows = @(
        $Group.Group |
            Sort-Object ReviewCopyNumber
    )

    if ($Rows.Count -lt 2) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "MinimumCopies" `
            -Message "The group contains fewer than two rows."

        continue
    }

    $DeclaredCopyCounts = @(
        $Rows |
            Select-Object `
                -ExpandProperty CopiesInGroup `
                -Unique
    )

    if ($DeclaredCopyCounts.Count -ne 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "CopiesInGroupConsistency" `
            -Message "Rows contain inconsistent CopiesInGroup values."
    }
    elseif (
        [int]$DeclaredCopyCounts[0] -ne
        $Rows.Count
    ) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "CopiesInGroupCount" `
            -Message (
                "CopiesInGroup declares {0}, but the worksheet contains {1} rows." -f
                $DeclaredCopyCounts[0],
                $Rows.Count
            )
    }

    $Paths = @(
        $Rows |
            Select-Object `
                -ExpandProperty FullPath
    )

    $UniquePaths = @(
        $Paths |
            Sort-Object -Unique
    )

    if ($UniquePaths.Count -ne $Rows.Count) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "UniquePaths" `
            -Message "The group contains duplicate FullPath values."
    }

    $Hashes = @(
        $Rows |
            Select-Object `
                -ExpandProperty SHA256 `
                -Unique
    )

    if ($Hashes.Count -ne 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "SHA256Consistency" `
            -Message "The group does not contain exactly one SHA-256 value."
    }

    $Sizes = @(
        $Rows |
            Select-Object `
                -ExpandProperty SizeBytes `
                -Unique
    )

    if ($Sizes.Count -ne 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "SizeConsistency" `
            -Message "The group does not contain exactly one SizeBytes value."
    }

    $KeepRows = @(
        $Rows |
            Where-Object {
                $_.Decision -eq "KEEP"
            }
    )

    $DeleteRows = @(
        $Rows |
            Where-Object {
                $_.Decision -eq "DELETE-CANDIDATE"
            }
    )

    $UnresolvedRows = @(
        $Rows |
            Where-Object {
                $_.Decision -ne "KEEP" -and
                $_.Decision -ne "DELETE-CANDIDATE"
            }
    )

    if ($KeepRows.Count -ne 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "KeepCount" `
            -Message (
                "The group must contain exactly one KEEP row; found {0}." -f
                $KeepRows.Count
            )
    }

    if ($DeleteRows.Count -lt 1) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "DeleteCandidateCount" `
            -Message "The group must contain at least one DELETE-CANDIDATE row."
    }

    if ($UnresolvedRows.Count -gt 0) {

        Add-ValidationFailure `
            -FailureList $ValidationFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "ResolvedGroup" `
            -Message (
                "The group contains {0} unresolved decision row(s)." -f
                $UnresolvedRows.Count
            )
    }
}


# ------------------------------------------------------------
# Abort manifest creation if any validation failed
# ------------------------------------------------------------

if ($ValidationFailures.Count -gt 0) {

    $ValidationFailures |
        Sort-Object `
            DuplicateGroup,
            Validation,
            FullPath |
        Export-Csv `
            -LiteralPath $ValidationFailureFile `
            -NoTypeInformation `
            -Encoding UTF8

    Write-Host ""
    Write-Host "============================================================" `
        -ForegroundColor Red

    Write-Host " MANIFEST NOT CREATED" `
        -ForegroundColor Red

    Write-Host "============================================================" `
        -ForegroundColor Red

    Write-Host ""

    Write-Host (
        "Validation failures : {0:N0}" -f
        $ValidationFailures.Count
    ) -ForegroundColor Red

    Write-Host ""
    Write-Host "Validation report:"
    Write-Host $ValidationFailureFile

    Write-Host ""
    Write-Host "Correct the worksheet and run validation again." `
        -ForegroundColor Yellow

    Write-Host ""
    Write-Host "NO SOURCE FILES WERE ACCESSED OR DELETED." `
        -ForegroundColor Green

    throw "Reviewed manifest validation failed."
}


# ------------------------------------------------------------
# Build validated manifest
# ------------------------------------------------------------

$ManifestRows = New-Object `
    System.Collections.Generic.List[object]

foreach ($Group in $Groups) {

    $GroupNumber = [int]$Group.Name

    $Rows = @(
        $Group.Group |
            Sort-Object `
                @{
                    Expression = {
                        if ($_.Decision -eq "KEEP") {
                            0
                        }
                        else {
                            1
                        }
                    }
                    Descending = $false
                },
                @{
                    Expression = "FullPath"
                    Descending = $false
                }
    )

    $KeepRow = @(
        $Rows |
            Where-Object {
                $_.Decision -eq "KEEP"
            }
    )[0]

    foreach ($Row in $Rows) {

        $ManifestRows.Add(
            [PSCustomObject]@{
                DuplicateGroup   = $GroupNumber
                Reviewed         = "YES"
                Action           = $Row.Decision

                SizeBytes        = $Row.SizeBytes
                SHA256           = $Row.SHA256
                CurrentModified  = $Row.CurrentModified

                Name             = $Row.Name
                Extension        = $Row.Extension
                Directory        = $Row.Directory
                FullPath         = $Row.FullPath

                ReviewedKeepPath = $KeepRow.FullPath

                ReviewPriority   = $Row.ReviewPriority
                ReviewFlags      = $Row.ReviewFlags
                SpecialReview    = $Row.SpecialReview
                SpecialReason    = $Row.SpecialReason

                ReviewNotes      = $Row.ReviewNotes
                Reviewer         = $Row.Reviewer
                ReviewDate       = $Row.ReviewDate

                ManifestCreated  = (Get-Date).ToString("o")
                Source           = "Human-Reviewed-Worksheet"
            }
        )
    }
}


# ------------------------------------------------------------
# Calculate totals
# ------------------------------------------------------------

$KeepRows = @(
    $ManifestRows |
        Where-Object {
            $_.Action -eq "KEEP"
        }
)

$DeleteRows = @(
    $ManifestRows |
        Where-Object {
            $_.Action -eq "DELETE-CANDIDATE"
        }
)

[decimal]$DeletionBytes = 0

foreach ($Row in $DeleteRows) {
    $DeletionBytes += [decimal][int64]$Row.SizeBytes
}

[decimal]$DeletionGB = 0

if ($DeletionBytes -gt 0) {
    $DeletionGB = $DeletionBytes / 1GB
}


# ------------------------------------------------------------
# Export manifest
# ------------------------------------------------------------

$ManifestRows |
    Sort-Object `
        DuplicateGroup,
        @{
            Expression = {
                if ($_.Action -eq "KEEP") {
                    0
                }
                else {
                    1
                }
            }
            Descending = $false
        },
        @{
            Expression = "FullPath"
            Descending = $false
        } |
    Export-Csv `
        -LiteralPath $ManifestFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Write summary
# ------------------------------------------------------------

$Summary = @"
Reviewed Duplicate Manifest
===========================

Input review worksheet:
$ResolvedReviewFile

Reviewed groups:
$($Groups.Count)

Manifest rows:
$($ManifestRows.Count)

KEEP files:
$($KeepRows.Count)

DELETE-CANDIDATE files:
$($DeleteRows.Count)

Confirmed duplicate data represented by DELETE-CANDIDATE rows:
$DeletionBytes bytes
$("{0:N3}" -f $DeletionGB) GB

VALIDATION RULES
================

Every finalized group contains:
- exactly one KEEP
- at least one DELETE-CANDIDATE
- one consistent SHA-256 value
- one consistent SizeBytes value
- unique FullPath values
- explicit Reviewer and ReviewDate values

Special-review files require explicit ReviewNotes.

IMPORTANT
=========

This file is a manifest only.

No source files were accessed, hashed, deleted, moved, renamed, or modified.

DELETE-CANDIDATE means:
- the file belongs to a SHA-256-confirmed exact-duplicate group
- a human reviewer explicitly selected the file as the redundant copy
- exactly one reviewed KEEP file is preserved in the group

DELETE-CANDIDATE does not mean deletion has occurred.

A future live-validation stage must independently verify:
- KEEP file still exists
- DELETE-CANDIDATE file still exists
- current SizeBytes matches the manifest
- current modification timestamp matches the manifest
- current SHA-256 matches the reviewed evidence
- exactly one KEEP remains protected per group

Manifest:
$ManifestFile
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

Write-Host " REVIEWED MANIFEST CREATED" `
    -ForegroundColor Green

Write-Host "============================================================" `
    -ForegroundColor Green

Write-Host ""

Write-Host (
    "Reviewed groups     : {0:N0}" -f
    $Groups.Count
)

Write-Host (
    "Manifest rows       : {0:N0}" -f
    $ManifestRows.Count
)

Write-Host (
    "KEEP files          : {0:N0}" -f
    $KeepRows.Count
)

Write-Host (
    "DELETE candidates   : {0:N0}" -f
    $DeleteRows.Count
)

Write-Host (
    "Potential recovery  : {0:N0} bytes" -f
    $DeletionBytes
)

Write-Host ""
Write-Host "Manifest:"
Write-Host $ManifestFile

Write-Host ""
Write-Host "Summary:"
Write-Host $SummaryFile

Write-Host ""
Write-Host "NO SOURCE FILES WERE ACCESSED OR DELETED." `
    -ForegroundColor Green


