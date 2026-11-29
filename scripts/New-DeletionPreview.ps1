<#
.SYNOPSIS
    Creates a non-destructive deletion preview from a reviewed manifest and
    its successful live-validation report.

.DESCRIPTION
    Reads reviewed-manifest.csv produced by New-ReviewedManifest.ps1 and
    live-validation.csv produced by Test-ReviewedManifestLive.ps1.

    The script cross-checks both evidence artifacts before creating a preview.

    For every manifest row, it requires:

    - exactly one corresponding live-validation row
    - Validation equals PASS
    - Exists equals True
    - SizeMatch equals True
    - TimestampMatch equals True
    - HashMatch equals True
    - manifest and validation paths agree
    - manifest and validation actions agree
    - expected SizeBytes values agree
    - expected SHA-256 values agree
    - ReviewedKeepPath values agree

    For every duplicate group, it requires:

    - exactly one KEEP row
    - at least one DELETE-CANDIDATE row
    - exactly one protected KEEP path
    - all rows reference the same reviewed KEEP path
    - all manifest and validation rows pass cross-validation

    The generated preview uses these preview actions:

    - KEEP-PROTECTED
    - WOULD-DELETE

    This script has no execution mode and performs no deletion.

    Source files are not accessed by this script. It operates only on the
    reviewed manifest and live-validation CSV evidence.

.PARAMETER ManifestFile
    Path to reviewed-manifest.csv produced by New-ReviewedManifest.ps1.

.PARAMETER ValidationFile
    Path to live-validation.csv produced by Test-ReviewedManifestLive.ps1.

.PARAMETER OutputDirectory
    Directory in which the deletion preview, summary, and any validation
    failure report will be written.

.EXAMPLE
    .\New-DeletionPreview.ps1 `
        -ManifestFile "C:\DedupAudit\Manifest\reviewed-manifest.csv" `
        -ValidationFile "C:\DedupAudit\LiveValidation\live-validation.csv" `
        -OutputDirectory "C:\DedupAudit\Preview"

.NOTES
    A successful preview does not authorize deletion.

    The source filesystem must be validated again immediately before any
    future destructive operation.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ManifestFile,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ValidationFile,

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


function Add-PreviewFailure {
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


function Get-EvidenceKey {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [int]$DuplicateGroup,

        [Parameter(Mandatory)]
        [string]$FullPath
    )

    return (
        "{0}|{1}" -f
        $DuplicateGroup,
        $FullPath.ToUpperInvariant()
    )
}


# ------------------------------------------------------------
# Validate input files
# ------------------------------------------------------------

if (-not (Test-Path -LiteralPath $ManifestFile -PathType Leaf)) {
    throw "Reviewed manifest does not exist or is not accessible: $ManifestFile"
}

if (-not (Test-Path -LiteralPath $ValidationFile -PathType Leaf)) {
    throw "Live-validation report does not exist or is not accessible: $ValidationFile"
}

$ResolvedManifestFile =
    (Resolve-Path -LiteralPath $ManifestFile).Path

$ResolvedValidationFile =
    (Resolve-Path -LiteralPath $ValidationFile).Path

$FullOutputPath =
    [System.IO.Path]::GetFullPath($OutputDirectory)

New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null


# ------------------------------------------------------------
# Output paths
# ------------------------------------------------------------

$PreviewFile = Join-Path `
    $FullOutputPath `
    "deletion-preview.csv"

$SummaryFile = Join-Path `
    $FullOutputPath `
    "deletion-preview-summary.txt"

$FailureFile = Join-Path `
    $FullOutputPath `
    "deletion-preview-validation-failures.csv"


# ------------------------------------------------------------
# Protect prior preview artifacts
# ------------------------------------------------------------

$ProtectedOutputs = @(
    $PreviewFile,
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
The output directory already contains deletion-preview output.

Existing files:
$ExistingList

Deletion previews are auditable artifacts and will not be overwritten.

Use a new output directory or explicitly archive/remove the existing output.
"@
}

# A prior diagnostic failure report may be overwritten by the
# current validation attempt.
if (Test-Path -LiteralPath $FailureFile -PathType Leaf) {
    Clear-Content `
        -LiteralPath $FailureFile `
        -ErrorAction Stop
}


# ------------------------------------------------------------
# Header
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host " REVIEWED DUPLICATE DELETION PREVIEW" `
    -ForegroundColor Cyan

Write-Host "============================================================" `
    -ForegroundColor Cyan

Write-Host ""
Write-Host "Manifest        : $ResolvedManifestFile"
Write-Host "Live validation : $ResolvedValidationFile"
Write-Host "Output          : $FullOutputPath"
Write-Host ""

Write-Host "PREVIEW ONLY." `
    -ForegroundColor Green

Write-Host "The source filesystem will not be accessed." `
    -ForegroundColor Green

Write-Host "No files will be modified, moved, renamed, or deleted." `
    -ForegroundColor Green

Write-Host ""


# ------------------------------------------------------------
# Load evidence artifacts
# ------------------------------------------------------------

Write-Host "Loading reviewed manifest..." `
    -ForegroundColor Yellow

$ManifestRows = @(
    Import-Csv `
        -LiteralPath $ResolvedManifestFile `
        -ErrorAction Stop
)

Write-Host "Loading live-validation evidence..." `
    -ForegroundColor Yellow

$ValidationRows = @(
    Import-Csv `
        -LiteralPath $ResolvedValidationFile `
        -ErrorAction Stop
)

Write-Host (
    "Manifest rows loaded   : {0:N0}" -f
    $ManifestRows.Count
)

Write-Host (
    "Validation rows loaded : {0:N0}" -f
    $ValidationRows.Count
)

if ($ManifestRows.Count -eq 0) {
    throw "The reviewed manifest contains no rows."
}

if ($ValidationRows.Count -eq 0) {
    throw "The live-validation report contains no rows."
}


# ------------------------------------------------------------
# Validate required manifest columns
# ------------------------------------------------------------

$RequiredManifestColumns = @(
    "DuplicateGroup",
    "Reviewed",
    "Action",
    "SizeBytes",
    "SHA256",
    "CurrentModified",
    "Name",
    "Extension",
    "FullPath",
    "ReviewedKeepPath",
    "Reviewer",
    "ReviewDate"
)

$AvailableManifestColumns = @(
    $ManifestRows[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredManifestColumns) {
    if ($Column -notin $AvailableManifestColumns) {
        throw "Required manifest column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Validate required validation-report columns
# ------------------------------------------------------------

$RequiredValidationColumns = @(
    "DuplicateGroup",
    "Action",
    "Validation",
    "Exists",
    "SizeMatch",
    "TimestampMatch",
    "HashMatch",
    "ExpectedSizeBytes",
    "LiveSizeBytes",
    "ExpectedModified",
    "LiveModified",
    "ExpectedSHA256",
    "LiveSHA256",
    "FullPath",
    "ReviewedKeepPath",
    "FailureReason",
    "CheckedAt"
)

$AvailableValidationColumns = @(
    $ValidationRows[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredValidationColumns) {
    if ($Column -notin $AvailableValidationColumns) {
        throw "Required live-validation column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Normalize manifest
# ------------------------------------------------------------

$Failures = New-Object `
    System.Collections.Generic.List[object]

$NormalizedManifest = New-Object `
    System.Collections.Generic.List[object]

foreach ($Row in $ManifestRows) {

    [int]$ParsedGroup = 0
    [int64]$ParsedSize = 0

    $Path = ([string]$Row.FullPath).Trim()

    if ([System.String]::IsNullOrWhiteSpace($Path)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup 0 `
            -Validation "ManifestFullPath" `
            -Message "A manifest row contains an empty FullPath."

        continue
    }

    $ValidGroup = [System.Int32]::TryParse(
        [string]$Row.DuplicateGroup,
        [ref]$ParsedGroup
    )

    if (-not $ValidGroup -or $ParsedGroup -lt 1) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup 0 `
            -Validation "ManifestDuplicateGroup" `
            -Message "Invalid DuplicateGroup value '$($Row.DuplicateGroup)'." `
            -FullPath $Path

        continue
    }

    $ValidSize = [System.Int64]::TryParse(
        [string]$Row.SizeBytes,
        [ref]$ParsedSize
    )

    if (-not $ValidSize -or $ParsedSize -lt 0) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ManifestSizeBytes" `
            -Message "Invalid SizeBytes value '$($Row.SizeBytes)'." `
            -FullPath $Path

        continue
    }

    $Reviewed =
        ([string]$Row.Reviewed).Trim().ToUpperInvariant()

    if ($Reviewed -ne "YES") {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ManifestReviewed" `
            -Message "Reviewed must be YES." `
            -FullPath $Path
    }

    $Action =
        ([string]$Row.Action).Trim().ToUpperInvariant()

    if (
        $Action -ne "KEEP" -and
        $Action -ne "DELETE-CANDIDATE"
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ManifestAction" `
            -Message "Unsupported manifest Action '$Action'." `
            -FullPath $Path
    }

    $Hash =
        ([string]$Row.SHA256).Trim().ToUpperInvariant()

    if ($Hash -notmatch "^[A-F0-9]{64}$") {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ManifestSHA256" `
            -Message "Manifest SHA-256 is not 64 hexadecimal characters." `
            -FullPath $Path
    }

    $ReviewedKeepPath =
        ([string]$Row.ReviewedKeepPath).Trim()

    if ([System.String]::IsNullOrWhiteSpace($ReviewedKeepPath)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ManifestReviewedKeepPath" `
            -Message "ReviewedKeepPath is blank." `
            -FullPath $Path
    }

    $NormalizedManifest.Add(
        [PSCustomObject]@{
            DuplicateGroup  = $ParsedGroup
            Reviewed        = $Reviewed
            Action          = $Action

            SizeBytes       = $ParsedSize
            SHA256          = $Hash
            CurrentModified = ([string]$Row.CurrentModified).Trim()

            Name            = [string]$Row.Name
            Extension       = [string]$Row.Extension
            FullPath        = $Path

            ReviewedKeepPath = $ReviewedKeepPath

            Reviewer        = [string]$Row.Reviewer
            ReviewDate      = [string]$Row.ReviewDate
        }
    )
}


# ------------------------------------------------------------
# Normalize validation evidence
# ------------------------------------------------------------

$NormalizedValidation = New-Object `
    System.Collections.Generic.List[object]

foreach ($Row in $ValidationRows) {

    [int]$ParsedGroup = 0
    [int64]$ParsedExpectedSize = 0
    [int64]$ParsedLiveSize = 0

    $Path = ([string]$Row.FullPath).Trim()

    if ([System.String]::IsNullOrWhiteSpace($Path)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup 0 `
            -Validation "ValidationFullPath" `
            -Message "A live-validation row contains an empty FullPath."

        continue
    }

    $ValidGroup = [System.Int32]::TryParse(
        [string]$Row.DuplicateGroup,
        [ref]$ParsedGroup
    )

    if (-not $ValidGroup -or $ParsedGroup -lt 1) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup 0 `
            -Validation "ValidationDuplicateGroup" `
            -Message "Invalid live-validation DuplicateGroup." `
            -FullPath $Path

        continue
    }

    $ValidExpectedSize = [System.Int64]::TryParse(
        [string]$Row.ExpectedSizeBytes,
        [ref]$ParsedExpectedSize
    )

    $ValidLiveSize = [System.Int64]::TryParse(
        [string]$Row.LiveSizeBytes,
        [ref]$ParsedLiveSize
    )

    if (-not $ValidExpectedSize -or $ParsedExpectedSize -lt 0) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ValidationExpectedSize" `
            -Message "ExpectedSizeBytes is invalid." `
            -FullPath $Path

        continue
    }

    if (-not $ValidLiveSize -or $ParsedLiveSize -lt 0) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ValidationLiveSize" `
            -Message "LiveSizeBytes is invalid." `
            -FullPath $Path

        continue
    }

    try {
        $Exists = ConvertTo-StrictBoolean `
            -Value ([string]$Row.Exists) `
            -ColumnName "Exists" `
            -FilePath $Path

        $SizeMatch = ConvertTo-StrictBoolean `
            -Value ([string]$Row.SizeMatch) `
            -ColumnName "SizeMatch" `
            -FilePath $Path

        $TimestampMatch = ConvertTo-StrictBoolean `
            -Value ([string]$Row.TimestampMatch) `
            -ColumnName "TimestampMatch" `
            -FilePath $Path

        $HashMatch = ConvertTo-StrictBoolean `
            -Value ([string]$Row.HashMatch) `
            -ColumnName "HashMatch" `
            -FilePath $Path
    }
    catch {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ValidationBoolean" `
            -Message $_.Exception.Message `
            -FullPath $Path

        continue
    }

    $Action =
        ([string]$Row.Action).Trim().ToUpperInvariant()

    $ValidationStatus =
        ([string]$Row.Validation).Trim().ToUpperInvariant()

    $ExpectedHash =
        ([string]$Row.ExpectedSHA256).Trim().ToUpperInvariant()

    $LiveHash =
        ([string]$Row.LiveSHA256).Trim().ToUpperInvariant()

    if ($ExpectedHash -notmatch "^[A-F0-9]{64}$") {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ValidationExpectedSHA256" `
            -Message "ExpectedSHA256 is not 64 hexadecimal characters." `
            -FullPath $Path
    }

    if ($LiveHash -notmatch "^[A-F0-9]{64}$") {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ParsedGroup `
            -Validation "ValidationLiveSHA256" `
            -Message "LiveSHA256 is not 64 hexadecimal characters." `
            -FullPath $Path
    }

    $NormalizedValidation.Add(
        [PSCustomObject]@{
            DuplicateGroup = $ParsedGroup
            Action         = $Action
            Validation     = $ValidationStatus

            Exists         = $Exists
            SizeMatch      = $SizeMatch
            TimestampMatch = $TimestampMatch
            HashMatch      = $HashMatch

            ExpectedSizeBytes = $ParsedExpectedSize
            LiveSizeBytes     = $ParsedLiveSize

            ExpectedModified = ([string]$Row.ExpectedModified).Trim()
            LiveModified     = ([string]$Row.LiveModified).Trim()

            ExpectedSHA256 = $ExpectedHash
            LiveSHA256     = $LiveHash

            FullPath        = $Path
            ReviewedKeepPath = ([string]$Row.ReviewedKeepPath).Trim()

            FailureReason = [string]$Row.FailureReason
            CheckedAt     = [string]$Row.CheckedAt
        }
    )
}


# ------------------------------------------------------------
# Detect duplicate evidence keys
# ------------------------------------------------------------

$ManifestKeys = @{}

foreach ($Row in $NormalizedManifest) {

    $Key = Get-EvidenceKey `
        -DuplicateGroup $Row.DuplicateGroup `
        -FullPath $Row.FullPath

    if ($ManifestKeys.ContainsKey($Key)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $Row.DuplicateGroup `
            -Validation "DuplicateManifestKey" `
            -Message "The manifest contains a duplicate group/path key." `
            -FullPath $Row.FullPath
    }
    else {
        $ManifestKeys[$Key] = $Row
    }
}

$ValidationKeys = @{}

foreach ($Row in $NormalizedValidation) {

    $Key = Get-EvidenceKey `
        -DuplicateGroup $Row.DuplicateGroup `
        -FullPath $Row.FullPath

    if ($ValidationKeys.ContainsKey($Key)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $Row.DuplicateGroup `
            -Validation "DuplicateValidationKey" `
            -Message "The live-validation report contains a duplicate group/path key." `
            -FullPath $Row.FullPath
    }
    else {
        $ValidationKeys[$Key] = $Row
    }
}


# ------------------------------------------------------------
# Cross-check manifest rows against live-validation evidence
# ------------------------------------------------------------

$CrossCheckedRows = New-Object `
    System.Collections.Generic.List[object]

foreach ($ManifestRow in $NormalizedManifest) {

    $Key = Get-EvidenceKey `
        -DuplicateGroup $ManifestRow.DuplicateGroup `
        -FullPath $ManifestRow.FullPath

    if (-not $ValidationKeys.ContainsKey($Key)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "MissingValidationRow" `
            -Message "No corresponding live-validation row exists." `
            -FullPath $ManifestRow.FullPath

        continue
    }

    $ValidationRow = $ValidationKeys[$Key]

    if ($ValidationRow.Action -ne $ManifestRow.Action) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "ActionMismatch" `
            -Message "Manifest and validation Action values differ." `
            -FullPath $ManifestRow.FullPath
    }

    if ($ValidationRow.Validation -ne "PASS") {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveValidationStatus" `
            -Message "The corresponding live-validation row is not PASS." `
            -FullPath $ManifestRow.FullPath
    }

    if (-not $ValidationRow.Exists) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveExists" `
            -Message "Live-validation evidence does not confirm file existence." `
            -FullPath $ManifestRow.FullPath
    }

    if (-not $ValidationRow.SizeMatch) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveSizeMatch" `
            -Message "Live-validation evidence does not confirm SizeBytes." `
            -FullPath $ManifestRow.FullPath
    }

    if (-not $ValidationRow.TimestampMatch) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveTimestampMatch" `
            -Message "Live-validation evidence does not confirm CurrentModified." `
            -FullPath $ManifestRow.FullPath
    }

    if (-not $ValidationRow.HashMatch) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveHashMatch" `
            -Message "Live-validation evidence does not confirm SHA-256." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ManifestRow.SizeBytes -ne
        $ValidationRow.ExpectedSizeBytes
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "ExpectedSizeMismatch" `
            -Message "Manifest and validation expected sizes differ." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ValidationRow.ExpectedSizeBytes -ne
        $ValidationRow.LiveSizeBytes
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveSizeEvidenceMismatch" `
            -Message "Expected and live SizeBytes evidence differs." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ManifestRow.CurrentModified -ne
        $ValidationRow.ExpectedModified
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "ExpectedModifiedMismatch" `
            -Message "Manifest and validation expected timestamps differ." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ValidationRow.ExpectedModified -ne
        $ValidationRow.LiveModified
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveModifiedEvidenceMismatch" `
            -Message "Expected and live modification timestamps differ." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ManifestRow.SHA256 -ne
        $ValidationRow.ExpectedSHA256
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "ExpectedSHA256Mismatch" `
            -Message "Manifest and validation expected SHA-256 values differ." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ValidationRow.ExpectedSHA256 -ne
        $ValidationRow.LiveSHA256
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "LiveSHA256EvidenceMismatch" `
            -Message "Expected and live SHA-256 values differ." `
            -FullPath $ManifestRow.FullPath
    }

    if (
        $ManifestRow.ReviewedKeepPath -ne
        $ValidationRow.ReviewedKeepPath
    ) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ManifestRow.DuplicateGroup `
            -Validation "ReviewedKeepPathMismatch" `
            -Message "Manifest and validation ReviewedKeepPath values differ." `
            -FullPath $ManifestRow.FullPath
    }

    $CrossCheckedRows.Add(
        [PSCustomObject]@{
            DuplicateGroup = $ManifestRow.DuplicateGroup
            Action         = $ManifestRow.Action

            SizeBytes      = $ManifestRow.SizeBytes
            SHA256         = $ManifestRow.SHA256
            CurrentModified = $ManifestRow.CurrentModified

            Name           = $ManifestRow.Name
            Extension      = $ManifestRow.Extension
            FullPath       = $ManifestRow.FullPath

            ReviewedKeepPath = $ManifestRow.ReviewedKeepPath

            Reviewer       = $ManifestRow.Reviewer
            ReviewDate     = $ManifestRow.ReviewDate

            ValidationCheckedAt =
                $ValidationRow.CheckedAt
        }
    )
}


# ------------------------------------------------------------
# Reject unexpected validation rows
# ------------------------------------------------------------

foreach ($ValidationRow in $NormalizedValidation) {

    $Key = Get-EvidenceKey `
        -DuplicateGroup $ValidationRow.DuplicateGroup `
        -FullPath $ValidationRow.FullPath

    if (-not $ManifestKeys.ContainsKey($Key)) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $ValidationRow.DuplicateGroup `
            -Validation "UnexpectedValidationRow" `
            -Message "Validation contains a row not present in the manifest." `
            -FullPath $ValidationRow.FullPath
    }
}


# ------------------------------------------------------------
# Validate duplicate groups and protected KEEP relationships
# ------------------------------------------------------------

$ManifestGroups = @(
    $NormalizedManifest |
        Group-Object DuplicateGroup |
        Sort-Object {
            [int]$_.Name
        }
)

foreach ($Group in $ManifestGroups) {

    $GroupNumber = [int]$Group.Name

    $Rows = @(
        $Group.Group
    )

    if ($Rows.Count -lt 2) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $GroupNumber `
            -Validation "MinimumCopies" `
            -Message "The group contains fewer than two manifest rows."

        continue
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

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $GroupNumber `
            -Validation "KeepCount" `
            -Message (
                "The group must contain exactly one KEEP; found {0}." -f
                $KeepRows.Count
            )
    }

    if ($DeleteRows.Count -lt 1) {

        Add-PreviewFailure `
            -FailureList $Failures `
            -DuplicateGroup $GroupNumber `
            -Validation "DeleteCandidateCount" `
            -Message "The group has no DELETE-CANDIDATE."
    }

    if ($KeepRows.Count -eq 1) {

        $ProtectedKeepPath =
            [string]$KeepRows[0].FullPath

        foreach ($Row in $Rows) {

            if ($Row.ReviewedKeepPath -ne $ProtectedKeepPath) {

                Add-PreviewFailure `
                    -FailureList $Failures `
                    -DuplicateGroup $GroupNumber `
                    -Validation "ProtectedKeepPath" `
                    -Message "ReviewedKeepPath does not equal the group's KEEP path." `
                    -FullPath $Row.FullPath
            }
        }

        $KeepEvidenceKey = Get-EvidenceKey `
            -DuplicateGroup $GroupNumber `
            -FullPath $ProtectedKeepPath

        if (-not $ValidationKeys.ContainsKey($KeepEvidenceKey)) {

            Add-PreviewFailure `
                -FailureList $Failures `
                -DuplicateGroup $GroupNumber `
                -Validation "MissingKeepValidation" `
                -Message "The protected KEEP has no live-validation evidence." `
                -FullPath $ProtectedKeepPath
        }
        else {

            $KeepValidation =
                $ValidationKeys[$KeepEvidenceKey]

            if (
                $KeepValidation.Validation -ne "PASS" -or
                (-not $KeepValidation.Exists) -or
                (-not $KeepValidation.SizeMatch) -or
                (-not $KeepValidation.TimestampMatch) -or
                (-not $KeepValidation.HashMatch)
            ) {

                Add-PreviewFailure `
                    -FailureList $Failures `
                    -DuplicateGroup $GroupNumber `
                    -Validation "ProtectedKeepValidation" `
                    -Message "The protected KEEP did not pass all live checks." `
                    -FullPath $ProtectedKeepPath
            }
        }
    }
}


# ------------------------------------------------------------
# Abort preview creation on any validation failure
# ------------------------------------------------------------

if ($Failures.Count -gt 0) {

    $Failures |
        Sort-Object `
            DuplicateGroup,
            Validation,
            FullPath |
        Export-Csv `
            -LiteralPath $FailureFile `
            -NoTypeInformation `
            -Encoding UTF8

    Write-Host ""
    Write-Host "============================================================" `
        -ForegroundColor Red

    Write-Host " DELETION PREVIEW NOT CREATED" `
        -ForegroundColor Red

    Write-Host "============================================================" `
        -ForegroundColor Red

    Write-Host ""

    Write-Host (
        "Validation failures : {0:N0}" -f
        $Failures.Count
    ) -ForegroundColor Red

    Write-Host ""
    Write-Host "Failure report:"
    Write-Host $FailureFile

    Write-Host ""
    Write-Host "No deletion preview was created." `
        -ForegroundColor Yellow

    Write-Host "NO SOURCE FILES WERE ACCESSED OR DELETED." `
        -ForegroundColor Green

    throw "Deletion preview validation failed."
}


# ------------------------------------------------------------
# Build deletion preview
# ------------------------------------------------------------

$PreviewRows = New-Object `
    System.Collections.Generic.List[object]

$PreviewCreated =
    (Get-Date).ToString("o")

foreach ($Row in $CrossCheckedRows) {

    if ($Row.Action -eq "KEEP") {
        $PreviewAction = "KEEP-PROTECTED"
    }
    elseif ($Row.Action -eq "DELETE-CANDIDATE") {
        $PreviewAction = "WOULD-DELETE"
    }
    else {
        throw "Unexpected normalized Action '$($Row.Action)'."
    }

    $PreviewRows.Add(
        [PSCustomObject]@{
            DuplicateGroup = $Row.DuplicateGroup
            PreviewAction  = $PreviewAction

            SizeBytes      = $Row.SizeBytes
            SHA256         = $Row.SHA256
            CurrentModified = $Row.CurrentModified

            Name           = $Row.Name
            Extension      = $Row.Extension
            FullPath       = $Row.FullPath

            ProtectedKeepPath = $Row.ReviewedKeepPath

            Reviewer       = $Row.Reviewer
            ReviewDate     = $Row.ReviewDate

            LiveValidation = "PASS"
            ValidationCheckedAt =
                $Row.ValidationCheckedAt

            PreviewCreated = $PreviewCreated
            Source         = "Reviewed-Manifest-And-Live-Validation"
        }
    )
}


# ------------------------------------------------------------
# Preview totals
# ------------------------------------------------------------

$ProtectedKeepRows = @(
    $PreviewRows |
        Where-Object {
            $_.PreviewAction -eq "KEEP-PROTECTED"
        }
)

$WouldDeleteRows = @(
    $PreviewRows |
        Where-Object {
            $_.PreviewAction -eq "WOULD-DELETE"
        }
)

[decimal]$PotentialRecoveryBytes = 0

foreach ($Row in $WouldDeleteRows) {
    $PotentialRecoveryBytes +=
        [decimal][int64]$Row.SizeBytes
}

[decimal]$PotentialRecoveryGB = 0

if ($PotentialRecoveryBytes -gt 0) {
    $PotentialRecoveryGB =
        $PotentialRecoveryBytes / 1GB
}


# ------------------------------------------------------------
# Export preview
# ------------------------------------------------------------

$PreviewRows |
    Sort-Object `
        DuplicateGroup,
        @{
            Expression = {
                if ($_.PreviewAction -eq "KEEP-PROTECTED") {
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
        -LiteralPath $PreviewFile `
        -NoTypeInformation `
        -Encoding UTF8


# ------------------------------------------------------------
# Write summary
# ------------------------------------------------------------

$Summary = @"
Reviewed Duplicate Deletion Preview
===================================

Reviewed manifest:
$ResolvedManifestFile

Live-validation report:
$ResolvedValidationFile

Duplicate groups:
$($ManifestGroups.Count)

Preview rows:
$($PreviewRows.Count)

Protected KEEP files:
$($ProtectedKeepRows.Count)

WOULD-DELETE files:
$($WouldDeleteRows.Count)

Potential recovery:
$PotentialRecoveryBytes bytes
$("{0:N3}" -f $PotentialRecoveryGB) GB

Validation failures:
0

PREVIEW STATUS
==============

PASS - PREVIEW ONLY

IMPORTANT
=========

This preview was generated only after cross-checking the reviewed manifest
against successful live-validation evidence.

Every preview row passed evidence checks for:
- DuplicateGroup
- FullPath
- Action
- SizeBytes
- CurrentModified
- SHA-256
- ReviewedKeepPath
- live path existence
- live size match
- live timestamp match
- live SHA-256 match

Every group contains:
- exactly one KEEP-PROTECTED file
- at least one WOULD-DELETE file
- a consistently referenced protected KEEP path

This script did not access source files.

This script did not modify, move, rename, or delete source files.

WOULD-DELETE is preview information only.

A future destructive operation must independently revalidate the live source
files immediately before each deletion.

Deletion preview:
$PreviewFile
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

Write-Host " DELETION PREVIEW CREATED" `
    -ForegroundColor Green

Write-Host "============================================================" `
    -ForegroundColor Green

Write-Host ""

Write-Host (
    "Duplicate groups       : {0:N0}" -f
    $ManifestGroups.Count
)

Write-Host (
    "Preview rows           : {0:N0}" -f
    $PreviewRows.Count
)

Write-Host (
    "Protected KEEP files   : {0:N0}" -f
    $ProtectedKeepRows.Count
)

Write-Host (
    "WOULD-DELETE files     : {0:N0}" -f
    $WouldDeleteRows.Count
)

Write-Host (
    "Potential recovery     : {0:N0} bytes" -f
    $PotentialRecoveryBytes
)

Write-Host (
    "Validation failures    : 0"
)

Write-Host ""
Write-Host "PREVIEW STATUS:"
Write-Host "PASS - PREVIEW ONLY" `
    -ForegroundColor Green

Write-Host ""
Write-Host "Preview:"
Write-Host $PreviewFile

Write-Host ""
Write-Host "Summary:"
Write-Host $SummaryFile

Write-Host ""
Write-Host "NO SOURCE FILES WERE ACCESSED OR DELETED." `
    -ForegroundColor Green
