<#
.SYNOPSIS
    Validates a human-reviewed duplicate manifest against the live filesystem.

.DESCRIPTION
    Reads reviewed-manifest.csv produced by New-ReviewedManifest.ps1 and
    independently validates every KEEP and DELETE-CANDIDATE file.

    For every manifest row, the script verifies:

    - the source file still exists
    - the current byte size matches SizeBytes
    - the current modification timestamp matches CurrentModified
    - the current SHA-256 matches the reviewed evidence
    - ReviewedKeepPath matches the group's one KEEP path

    Each duplicate group must contain exactly one validated KEEP and at least
    one validated DELETE-CANDIDATE.

    The script is read-only against source files. It does not modify, move,
    rename, or delete files.

.PARAMETER ManifestFile
    Path to reviewed-manifest.csv produced by New-ReviewedManifest.ps1.

.PARAMETER OutputDirectory
    Directory in which the live-validation report and summary will be written.

.EXAMPLE
    .\Test-ReviewedManifestLive.ps1 `
        -ManifestFile "C:\DedupAudit\Manifest\reviewed-manifest.csv" `
        -OutputDirectory "C:\DedupAudit\LiveValidation"

.NOTES
    A PASS result authorizes only the creation of a deletion preview.

    A PASS result does not itself authorize deletion.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ManifestFile,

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

    switch ($Value.Trim().ToLowerInvariant()) {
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


function Test-IsoTimestamp {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ([System.String]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    [datetime]$ParsedValue = [System.DateTime]::MinValue

    return [System.DateTime]::TryParse(
        $Value,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::RoundtripKind,
        [ref]$ParsedValue
    )
}


# ------------------------------------------------------------
# Validate input and prepare output paths
# ------------------------------------------------------------

if (-not (Test-Path -LiteralPath $ManifestFile -PathType Leaf)) {
    throw "Reviewed manifest does not exist or is not accessible: $ManifestFile"
}

$ResolvedManifestFile =
    (Resolve-Path -LiteralPath $ManifestFile).Path

$FullOutputPath =
    [System.IO.Path]::GetFullPath($OutputDirectory)

New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null

$ValidationFile = Join-Path `
    $FullOutputPath `
    "live-validation.csv"

$SummaryFile = Join-Path `
    $FullOutputPath `
    "live-validation-summary.txt"

$StructureFailureFile = Join-Path `
    $FullOutputPath `
    "live-validation-structure-failures.csv"


# ------------------------------------------------------------
# Protect prior validation artifacts
# ------------------------------------------------------------

$ProtectedOutputs = @(
    $ValidationFile,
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
The output directory already contains live-validation output.

Existing files:
$ExistingList

Live-validation reports are auditable artifacts and will not be overwritten.

Use a new output directory or explicitly archive/remove the existing output.
"@
}

if (
    Test-Path `
        -LiteralPath $StructureFailureFile `
        -PathType Leaf
) {
    Remove-Item `
        -LiteralPath $StructureFailureFile `
        -Force
}


# ------------------------------------------------------------
# Header
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host " LIVE REVIEWED-MANIFEST VALIDATION" `
    -ForegroundColor Cyan

Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host ""
Write-Host "Manifest : $ResolvedManifestFile"
Write-Host "Output   : $FullOutputPath"
Write-Host ""

Write-Host "READ ONLY against source files." `
    -ForegroundColor Green

Write-Host "Files will be re-hashed with SHA-256."

Write-Host "NO FILES WILL BE MODIFIED, MOVED, RENAMED, OR DELETED." `
    -ForegroundColor Green

Write-Host ""


# ------------------------------------------------------------
# Load reviewed manifest
# ------------------------------------------------------------

Write-Host "Loading reviewed manifest..." `
    -ForegroundColor Yellow

$Manifest = @(
    Import-Csv `
        -LiteralPath $ResolvedManifestFile `
        -ErrorAction Stop
)

$ManifestRecordCount = $Manifest.Count

Write-Host (
    "Manifest rows loaded : {0:N0}" -f
    $ManifestRecordCount
)

if ($ManifestRecordCount -eq 0) {
    throw "The reviewed manifest contains no records."
}


# ------------------------------------------------------------
# Validate required columns
# ------------------------------------------------------------

$RequiredColumns = @(
    "DuplicateGroup",
    "Reviewed",
    "Action",
    "SizeBytes",
    "SHA256",
    "CurrentModified",
    "Name",
    "Extension",
    "Directory",
    "FullPath",
    "ReviewedKeepPath",
    "SpecialReview",
    "Reviewer",
    "ReviewDate"
)

$AvailableColumns = @(
    $Manifest[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredColumns) {
    if ($Column -notin $AvailableColumns) {
        throw "Required manifest column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Normalize and validate manifest structure
# ------------------------------------------------------------

Write-Host "Validating manifest structure..." `
    -ForegroundColor Yellow

$StructureFailures = New-Object `
    System.Collections.Generic.List[object]

$NormalizedManifest = New-Object `
    System.Collections.Generic.List[object]

foreach ($Row in $Manifest) {

    [int]$ParsedGroup = 0
    [int64]$ParsedSize = 0

    $Path = [string]$Row.FullPath

    if ([System.String]::IsNullOrWhiteSpace($Path)) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup 0 `
            -Validation "FullPath" `
            -Message "A manifest row contains an empty FullPath."

        continue
    }

    $ValidGroup = [System.Int32]::TryParse(
        [string]$Row.DuplicateGroup,
        [ref]$ParsedGroup
    )

    if (-not $ValidGroup -or $ParsedGroup -lt 1) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup 0 `
            -Validation "DuplicateGroup" `
            -Message "Invalid DuplicateGroup value '$($Row.DuplicateGroup)'." `
            -FullPath $Path

        continue
    }

    $ValidSize = [System.Int64]::TryParse(
        [string]$Row.SizeBytes,
        [ref]$ParsedSize
    )

    if (-not $ValidSize -or $ParsedSize -lt 0) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SizeBytes" `
            -Message "Invalid SizeBytes value '$($Row.SizeBytes)'." `
            -FullPath $Path

        continue
    }

    $Reviewed =
        ([string]$Row.Reviewed).Trim().ToUpperInvariant()

    if ($Reviewed -ne "YES") {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "Reviewed" `
            -Message "Reviewed must be YES." `
            -FullPath $Path
    }

    $Action =
        ([string]$Row.Action).Trim().ToUpperInvariant()

    if (
        $Action -ne "KEEP" -and
        $Action -ne "DELETE-CANDIDATE"
    ) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "Action" `
            -Message "Unsupported manifest Action '$Action'." `
            -FullPath $Path
    }

    $Hash =
        ([string]$Row.SHA256).Trim().ToUpperInvariant()

    if ($Hash -notmatch "^[A-F0-9]{64}$") {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SHA256" `
            -Message "SHA256 is not 64 hexadecimal characters." `
            -FullPath $Path
    }

    $ManifestModified =
        ([string]$Row.CurrentModified).Trim()

    if (-not (Test-IsoTimestamp -Value $ManifestModified)) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "CurrentModified" `
            -Message "CurrentModified is blank or invalid." `
            -FullPath $Path
    }

    $ReviewedKeepPath =
        ([string]$Row.ReviewedKeepPath).Trim()

    if ([System.String]::IsNullOrWhiteSpace($ReviewedKeepPath)) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ReviewedKeepPath" `
            -Message "ReviewedKeepPath is blank." `
            -FullPath $Path
    }

    try {
        $SpecialReview = ConvertTo-StrictBoolean `
            -Value ([string]$Row.SpecialReview) `
            -ColumnName "SpecialReview" `
            -FilePath $Path
    }
    catch {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $ParsedGroup `
            -Validation "SpecialReview" `
            -Message $_.Exception.Message `
            -FullPath $Path

        $SpecialReview = $false
    }

    $NormalizedManifest.Add(
        [PSCustomObject]@{
            DuplicateGroup  = $ParsedGroup
            Reviewed        = $Reviewed
            Action          = $Action

            SizeBytes       = $ParsedSize
            SHA256          = $Hash
            CurrentModified = $ManifestModified

            Name            = [string]$Row.Name
            Extension       = [string]$Row.Extension
            Directory       = [string]$Row.Directory
            FullPath        = $Path

            ReviewedKeepPath = $ReviewedKeepPath

            SpecialReview   = $SpecialReview
            Reviewer        = [string]$Row.Reviewer
            ReviewDate      = [string]$Row.ReviewDate
        }
    )
}


# ------------------------------------------------------------
# Validate manifest groups
# ------------------------------------------------------------

$Groups = @(
    $NormalizedManifest |
        Group-Object DuplicateGroup |
        Sort-Object {
            [int]$_.Name
        }
)

foreach ($Group in $Groups) {

    $GroupNumber = [int]$Group.Name

    $Rows = @(
        $Group.Group
    )

    if ($Rows.Count -lt 2) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "MinimumCopies" `
            -Message "The manifest group contains fewer than two rows."

        continue
    }

    $UniquePaths = @(
        $Rows |
            Select-Object `
                -ExpandProperty FullPath |
            Sort-Object -Unique
    )

    if ($UniquePaths.Count -ne $Rows.Count) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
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
            -FailureList $StructureFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "SHA256Consistency" `
            -Message "The group contains inconsistent SHA-256 values."
    }

    $Sizes = @(
        $Rows |
            Select-Object `
                -ExpandProperty SizeBytes `
                -Unique
    )

    if ($Sizes.Count -ne 1) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "SizeConsistency" `
            -Message "The group contains inconsistent SizeBytes values."
    }

    $KeepRows = @(
        $Rows |
            Where-Object {
                $_.Action -eq "KEEP"
            }
    )

    $DeleteRows = @(
        $Rows |
            Where-Object {
                $_.Action -eq "DELETE-CANDIDATE"
            }
    )

    if ($KeepRows.Count -ne 1) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "KeepCount" `
            -Message (
                "The group must contain exactly one KEEP; found {0}." -f
                $KeepRows.Count
            )
    }

    if ($DeleteRows.Count -lt 1) {

        Add-ValidationFailure `
            -FailureList $StructureFailures `
            -DuplicateGroup $GroupNumber `
            -Validation "DeleteCandidateCount" `
            -Message "The group must contain at least one DELETE-CANDIDATE."
    }

    if ($KeepRows.Count -eq 1) {

        $ExpectedKeepPath =
            [string]$KeepRows[0].FullPath

        foreach ($Row in $Rows) {

            if ($Row.ReviewedKeepPath -ne $ExpectedKeepPath) {

                Add-ValidationFailure `
                    -FailureList $StructureFailures `
                    -DuplicateGroup $GroupNumber `
                    -Validation "ReviewedKeepPathConsistency" `
                    -Message (
                        "ReviewedKeepPath does not match the group's KEEP path."
                    ) `
                    -FullPath $Row.FullPath
            }
        }
    }
}


# ------------------------------------------------------------
# Abort if manifest structure is invalid
# ------------------------------------------------------------

if ($StructureFailures.Count -gt 0) {

    $StructureFailures |
        Sort-Object `
            DuplicateGroup,
            Validation,
            FullPath |
        Export-Csv `
            -LiteralPath $StructureFailureFile `
            -NoTypeInformation `
            -Encoding UTF8

    Write-Host ""
    Write-Host "============================================================" `
        -ForegroundColor Red

    Write-Host " MANIFEST STRUCTURE INVALID" `
        -ForegroundColor Red

    Write-Host "============================================================" `
        -ForegroundColor Red

    Write-Host ""

    Write-Host (
        "Structure failures : {0:N0}" -f
        $StructureFailures.Count
    ) -ForegroundColor Red

    Write-Host ""
    Write-Host "Failure report:"
    Write-Host $StructureFailureFile

    Write-Host ""
    Write-Host "LIVE FILE VALIDATION WAS NOT STARTED." `
        -ForegroundColor Yellow

    Write-Host "NO SOURCE FILES WERE ACCESSED OR DELETED." `
        -ForegroundColor Green

    throw "Reviewed manifest structure validation failed."
}

Write-Host "Manifest structure : PASS" `
    -ForegroundColor Green

Write-Host ""


# ------------------------------------------------------------
# Live file validation
# ------------------------------------------------------------

$ValidationRows = New-Object `
    System.Collections.Generic.List[object]

[int64]$LiveFailureCount = 0
[int64]$Position = 0

$ValidationStarted = Get-Date

foreach ($Row in $NormalizedManifest) {

    $Position++

    $GroupNumber = [int]$Row.DuplicateGroup
    $Action = [string]$Row.Action
    $Path = [string]$Row.FullPath

    $ExpectedSize = [int64]$Row.SizeBytes
    $ExpectedModified = [string]$Row.CurrentModified
    $ExpectedHash = [string]$Row.SHA256

    Write-Host (
        "[{0}/{1}] Group {2} - {3}" -f
        $Position,
        $NormalizedManifest.Count,
        $GroupNumber,
        $Action
    )

    Write-Host $Path

    $Exists = $false
    $SizeMatch = $false
    $TimestampMatch = $false
    $HashMatch = $false

    [int64]$LiveSize = -1

    $LiveModified = ""
    $LiveHash = ""

    $Status = "FAIL"
    $FailureReasons = New-Object `
        System.Collections.Generic.List[string]

    try {
        $Exists = Test-Path `
            -LiteralPath $Path `
            -PathType Leaf `
            -ErrorAction Stop
    }
    catch {
        $Exists = $false
        $FailureReasons.Add(
            "Test-Path failed: $($_.Exception.Message)"
        )
    }

    if (-not $Exists) {

        if ($FailureReasons.Count -eq 0) {
            $FailureReasons.Add(
                "Live file does not exist."
            )
        }
    }
    else {

        try {
            $LiveItem = Get-Item `
                -LiteralPath $Path `
                -Force `
                -ErrorAction Stop

            $LiveSize =
                [int64]$LiveItem.Length

            $LiveModified =
                $LiveItem.LastWriteTime.ToString("o")

            $SizeMatch =
                ($LiveSize -eq $ExpectedSize)

            $TimestampMatch =
                ($LiveModified -eq $ExpectedModified)

            if (-not $SizeMatch) {
                $FailureReasons.Add(
                    "Live byte size differs from the reviewed manifest."
                )
            }

            if (-not $TimestampMatch) {
                $FailureReasons.Add(
                    "Live modification timestamp differs from the reviewed manifest."
                )
            }
        }
        catch {
            $FailureReasons.Add(
                "Get-Item failed: $($_.Exception.Message)"
            )
        }

        if ($SizeMatch -and $TimestampMatch) {

            try {
                $HashResult = Get-FileHash `
                    -LiteralPath $Path `
                    -Algorithm SHA256 `
                    -ErrorAction Stop

                $LiveHash =
                    ([string]$HashResult.Hash).ToUpperInvariant()

                $HashMatch =
                    ($LiveHash -eq $ExpectedHash)

                if (-not $HashMatch) {
                    $FailureReasons.Add(
                        "Live SHA-256 differs from the reviewed manifest."
                    )
                }
            }
            catch {
                $FailureReasons.Add(
                    "Get-FileHash failed: $($_.Exception.Message)"
                )
            }
        }
        else {
            $FailureReasons.Add(
                "SHA-256 was not recalculated because prerequisite metadata validation failed."
            )
        }
    }

    if (
        $Exists -and
        $SizeMatch -and
        $TimestampMatch -and
        $HashMatch -and
        $FailureReasons.Count -eq 0
    ) {
        $Status = "PASS"

        Write-Host (
            "  PASS: path, size, timestamp, and SHA-256 match."
        ) -ForegroundColor Green
    }
    else {
        $LiveFailureCount++

        Write-Host (
            "  FAIL: {0}" -f
            ($FailureReasons -join "; ")
        ) -ForegroundColor Red
    }

    $ValidationRows.Add(
        [PSCustomObject]@{
            DuplicateGroup       = $GroupNumber
            Action               = $Action
            Validation           = $Status

            Exists               = $Exists
            SizeMatch            = $SizeMatch
            TimestampMatch       = $TimestampMatch
            HashMatch            = $HashMatch

            ExpectedSizeBytes    = $ExpectedSize
            LiveSizeBytes        = $LiveSize

            ExpectedModified     = $ExpectedModified
            LiveModified         = $LiveModified

            ExpectedSHA256       = $ExpectedHash
            LiveSHA256           = $LiveHash

            FullPath             = $Path
            ReviewedKeepPath     = $Row.ReviewedKeepPath

            FailureReason        = (
                $FailureReasons -join "; "
            )

            CheckedAt            = (Get-Date).ToString("o")
        }
    )

    Write-Host ""
}


# ------------------------------------------------------------
# Post-live group safety validation
# ------------------------------------------------------------

[int64]$GroupFailureCount = 0

$GroupValidationRows = New-Object `
    System.Collections.Generic.List[object]

foreach ($Group in $Groups) {

    $GroupNumber = [int]$Group.Name

    $Rows = @(
        $ValidationRows |
            Where-Object {
                $_.DuplicateGroup -eq $GroupNumber
            }
    )

    $KeepRows = @(
        $Rows |
            Where-Object {
                $_.Action -eq "KEEP"
            }
    )

    $DeleteRows = @(
        $Rows |
            Where-Object {
                $_.Action -eq "DELETE-CANDIDATE"
            }
    )

    $ValidatedKeepCount = @(
        $KeepRows |
            Where-Object {
                $_.Validation -eq "PASS"
            }
    ).Count

    $ValidatedDeleteCount = @(
        $DeleteRows |
            Where-Object {
                $_.Validation -eq "PASS"
            }
    ).Count

    $GroupStatus = "PASS"
    $GroupFailureReason = ""

    if ($ValidatedKeepCount -ne 1) {
        $GroupStatus = "FAIL"
        $GroupFailureReason =
            "The group does not have exactly one validated live KEEP."
    }
    elseif ($ValidatedDeleteCount -ne $DeleteRows.Count) {
        $GroupStatus = "FAIL"
        $GroupFailureReason =
            "One or more DELETE-CANDIDATE files failed live validation."
    }

    if ($GroupStatus -eq "FAIL") {
        $GroupFailureCount++

        Write-Host (
            "GROUP SAFETY FAILURE: Group {0}: {1}" -f
            $GroupNumber,
            $GroupFailureReason
        ) -ForegroundColor Red
    }

    $GroupValidationRows.Add(
        [PSCustomObject]@{
            DuplicateGroup       = $GroupNumber
            GroupValidation      = $GroupStatus
            KEEPFiles            = $KeepRows.Count
            DELETECandidates     = $DeleteRows.Count
            ValidatedKEEP        = $ValidatedKeepCount
            ValidatedDELETE      = $ValidatedDeleteCount
            GroupFailureReason   = $GroupFailureReason
        }
    )
}


# ------------------------------------------------------------
# Calculate validated recovery
# ------------------------------------------------------------

$ValidatedDeleteRows = @(
    $ValidationRows |
        Where-Object {
            $_.Action -eq "DELETE-CANDIDATE" -and
            $_.Validation -eq "PASS"
        }
)

[decimal]$ValidatedDeleteBytes = 0

foreach ($Row in $ValidatedDeleteRows) {
    $ValidatedDeleteBytes +=
        [decimal][int64]$Row.ExpectedSizeBytes
}

[decimal]$ValidatedDeleteGB = 0

if ($ValidatedDeleteBytes -gt 0) {
    $ValidatedDeleteGB =
        $ValidatedDeleteBytes / 1GB
}


# ------------------------------------------------------------
# Global readiness decision
# ------------------------------------------------------------

$ExpectedDeleteCount = @(
    $NormalizedManifest |
        Where-Object {
            $_.Action -eq "DELETE-CANDIDATE"
        }
).Count

$ReadyForDeletionPreview = (
    $LiveFailureCount -eq 0 -and
    $GroupFailureCount -eq 0 -and
    $ValidatedDeleteRows.Count -eq $ExpectedDeleteCount
)

if ($ReadyForDeletionPreview) {
    $Readiness =
        "PASS - READY FOR DELETION PREVIEW"
}
else {
    $Readiness =
        "FAIL - DO NOT CREATE DELETION PREVIEW"
}

$ValidationCompleted = Get-Date
$ValidationDuration =
    $ValidationCompleted - $ValidationStarted


# ------------------------------------------------------------
# Export validation report
# ------------------------------------------------------------

$ValidationRows |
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
        -LiteralPath $ValidationFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Write summary
# ------------------------------------------------------------

$TotalKeepCount = @(
    $NormalizedManifest |
        Where-Object {
            $_.Action -eq "KEEP"
        }
).Count

$TotalDeleteCount = @(
    $NormalizedManifest |
        Where-Object {
            $_.Action -eq "DELETE-CANDIDATE"
        }
).Count

$Summary = @"
Live Reviewed-Manifest Validation
=================================

Manifest:
$ResolvedManifestFile

Manifest rows:
$($NormalizedManifest.Count)

Duplicate groups:
$($Groups.Count)

KEEP rows:
$TotalKeepCount

DELETE-CANDIDATE rows:
$TotalDeleteCount

Individual live-validation failures:
$LiveFailureCount

Group safety failures:
$GroupFailureCount

Validated DELETE-CANDIDATE rows:
$($ValidatedDeleteRows.Count)

Validated potential recovery:
$ValidatedDeleteBytes bytes
$("{0:N3}" -f $ValidatedDeleteGB) GB

Validation started:
$ValidationStarted

Validation completed:
$ValidationCompleted

Validation duration:
$ValidationDuration

FINAL READINESS
===============

$Readiness

IMPORTANT
=========

This validation was read-only against source files.

Every source file was independently checked for:
- current path existence
- exact SizeBytes match
- exact CurrentModified timestamp match
- current SHA-256 match

Every group was checked for:
- exactly one validated KEEP
- all DELETE-CANDIDATE files passing live validation
- consistent ReviewedKeepPath protection

No source files were modified, moved, renamed, or deleted.

A PASS result authorizes only creation of a deletion preview.

A PASS result does not authorize immediate deletion.

Validation report:
$ValidationFile
"@

Set-Content `
    -LiteralPath $SummaryFile `
    -Value $Summary `
    -Encoding UTF8


# ------------------------------------------------------------
# Completion
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================"

if ($ReadyForDeletionPreview) {
    Write-Host " LIVE VALIDATION PASSED" `
        -ForegroundColor Green
}
else {
    Write-Host " LIVE VALIDATION FAILED" `
        -ForegroundColor Red
}

Write-Host "============================================================"
Write-Host ""

Write-Host (
    "Manifest rows          : {0:N0}" -f
    $NormalizedManifest.Count
)

Write-Host (
    "Duplicate groups       : {0:N0}" -f
    $Groups.Count
)

Write-Host (
    "KEEP files             : {0:N0}" -f
    $TotalKeepCount
)

Write-Host (
    "DELETE candidates      : {0:N0}" -f
    $TotalDeleteCount
)

Write-Host (
    "Live failures          : {0:N0}" -f
    $LiveFailureCount
)

Write-Host (
    "Group safety failures  : {0:N0}" -f
    $GroupFailureCount
)

Write-Host (
    "Validated recovery     : {0:N0} bytes" -f
    $ValidatedDeleteBytes
)

Write-Host ""
Write-Host "FINAL READINESS:"
Write-Host $Readiness

Write-Host ""
Write-Host "Validation report:"
Write-Host $ValidationFile

Write-Host ""
Write-Host "Summary:"
Write-Host $SummaryFile

Write-Host ""
Write-Host "NO SOURCE FILES WERE MODIFIED OR DELETED." `
    -ForegroundColor Green
