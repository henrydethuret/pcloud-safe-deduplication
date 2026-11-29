# Get-CandidateHashes.ps1
#
# Calculates SHA-256 hashes for files listed in a candidate CSV.
#
# The script treats candidate source files as read-only. It does not rename,
# move, modify, or delete source files.
#
# Each successful hash is written immediately, allowing interrupted runs
# to resume without repeating completed work.
#
# Example:
#
# .\Get-CandidateHashes.ps1 `
#     -CandidateFile "C:\DedupAudit\duplicate-candidates.csv" `
#     -OutputDirectory "C:\DedupAudit\Hashes"

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$CandidateFile,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"


# ------------------------------------------------------------
# Functions
# ------------------------------------------------------------

function Write-HashError {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$ErrorFile,

        [Parameter(Mandatory)]
        [string]$Stage,

        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [int64]$ExpectedSize,

        [Parameter(Mandatory)]
        [string]$Message,

        [int]$Position = 0,

        [int]$Total = 0,

        [string]$SHA256 = ""
    )

    $ErrorText = @"
Timestamp: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
Position: $Position of $Total
File: $FilePath
ExpectedSizeBytes: $ExpectedSize
Stage: $Stage
SHA256: $SHA256
Error: $Message

"@

    Add-Content `
        -LiteralPath $ErrorFile `
        -Value $ErrorText `
        -Encoding UTF8
}


function Get-ResumeKey {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [int64]$SizeBytes,

        [Parameter(Mandatory)]
        [string]$Modified
    )

    return (
        "{0}|{1}|{2}" -f
        $FilePath.ToUpperInvariant(),
        $SizeBytes,
        $Modified
    )
}


# ------------------------------------------------------------
# Validate input and prepare output paths
# ------------------------------------------------------------

if (-not (Test-Path -LiteralPath $CandidateFile -PathType Leaf)) {
    throw "Candidate file does not exist or is not accessible: $CandidateFile"
}

$ResolvedCandidateFile = (Resolve-Path -LiteralPath $CandidateFile).Path
$FullOutputPath = [System.IO.Path]::GetFullPath($OutputDirectory)

New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null

$HashFile = Join-Path `
    $FullOutputPath `
    "candidate-hashes.csv"

$ErrorFile = Join-Path `
    $FullOutputPath `
    "hash-errors.log"

$SummaryFile = Join-Path `
    $FullOutputPath `
    "hashing-summary.txt"


# ------------------------------------------------------------
# Header
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " SHA-256 CANDIDATE HASHING" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Candidates : $ResolvedCandidateFile"
Write-Host "Results    : $HashFile"
Write-Host ""
Write-Host "Source files are treated as read-only." -ForegroundColor Green
Write-Host "Each successful hash will be saved immediately."
Write-Host ""


# ------------------------------------------------------------
# Load candidate records
# ------------------------------------------------------------

Write-Host "Loading candidate records..." -ForegroundColor Yellow

$Candidates = @(
    Import-Csv `
        -LiteralPath $ResolvedCandidateFile `
        -ErrorAction Stop
)

$CandidateCount = $Candidates.Count

Write-Host ("Candidate rows loaded : {0:N0}" -f $CandidateCount)

if ($CandidateCount -eq 0) {
    throw "The candidate CSV contains no file records."
}


# ------------------------------------------------------------
# Validate required columns
# ------------------------------------------------------------

$RequiredColumns = @(
    "FullPath",
    "Name",
    "Extension",
    "SizeBytes",
    "Modified"
)

$AvailableColumns = @(
    $Candidates[0].PSObject.Properties.Name
)

foreach ($Column in $RequiredColumns) {
    if ($Column -notin $AvailableColumns) {
        throw "Required candidate column is missing: $Column"
    }
}


# ------------------------------------------------------------
# Validate and normalize candidate records
# ------------------------------------------------------------

Write-Host "Validating candidate metadata..." -ForegroundColor Yellow

$ValidatedCandidates = @(
    foreach ($Candidate in $Candidates) {

        [int64]$ParsedSize = 0

        if (-not [System.Int64]::TryParse(
                [string]$Candidate.SizeBytes,
                [ref]$ParsedSize
            )) {

            throw (
                "Invalid SizeBytes value '{0}' for candidate '{1}'." -f
                $Candidate.SizeBytes,
                $Candidate.FullPath
            )
        }

        if ($ParsedSize -lt 0) {
            throw "Negative SizeBytes value for candidate '$($Candidate.FullPath)'."
        }

        $CandidatePath = [string]$Candidate.FullPath

        if ([System.String]::IsNullOrWhiteSpace($CandidatePath)) {
            throw "A candidate contains an empty FullPath value."
        }

        [PSCustomObject]@{
            FullPath  = $CandidatePath
            Name      = [string]$Candidate.Name
            Extension = [string]$Candidate.Extension
            SizeBytes = $ParsedSize
            Modified  = [string]$Candidate.Modified
        }
    }
)


# ------------------------------------------------------------
# Candidate totals
# ------------------------------------------------------------

[decimal]$CandidateBytes = 0

foreach ($Candidate in $ValidatedCandidates) {
    $CandidateBytes += [decimal]$Candidate.SizeBytes
}

[decimal]$CandidateGB = 0

if ($CandidateBytes -gt 0) {
    $CandidateGB = $CandidateBytes / 1GB
}

Write-Host ""
Write-Host "------------------------------------------------------------"
Write-Host ("Candidate files : {0:N0}" -f $ValidatedCandidates.Count)
Write-Host ("Data to hash    : {0:N3} GB" -f $CandidateGB)
Write-Host "------------------------------------------------------------"
Write-Host ""


# ------------------------------------------------------------
# Load previously completed hashes
#
# A stored result is reusable only when it contains:
#   - a non-empty path
#   - a valid SizeBytes value
#   - a CurrentModified timestamp
#   - a 64-character hexadecimal SHA-256 value
#
# The resume key combines:
#   FullPath + SizeBytes + CurrentModified
#
# This reduces the risk of trusting a stale hash if a file is
# replaced at the same path with another file of equal size.
# ------------------------------------------------------------

$Completed = @{}

if (Test-Path -LiteralPath $HashFile -PathType Leaf) {

    Write-Host "Loading previously completed hashes..." -ForegroundColor Yellow

    $PreviousResults = @(
        Import-Csv `
            -LiteralPath $HashFile `
            -ErrorAction Stop
    )

    foreach ($PreviousResult in $PreviousResults) {

        $PreviousPath = [string]$PreviousResult.FullPath
        $PreviousHash = [string]$PreviousResult.SHA256

        [int64]$PreviousSize = 0

        $ValidPreviousSize = [System.Int64]::TryParse(
            [string]$PreviousResult.SizeBytes,
            [ref]$PreviousSize
        )

        $ValidPreviousHash = (
            $PreviousHash -match "^[A-Fa-f0-9]{64}$"
        )

        if (
            (-not [System.String]::IsNullOrWhiteSpace($PreviousPath)) -and
            $ValidPreviousSize -and
            $ValidPreviousHash
        ) {

            $PreviousModified =
                [string]$PreviousResult.CurrentModified

            if (
                -not [System.String]::IsNullOrWhiteSpace(
                    $PreviousModified
                )
            ) {

                $ResumeKey = Get-ResumeKey `
                    -FilePath $PreviousPath `
                    -SizeBytes $PreviousSize `
                    -Modified $PreviousModified

                $Completed[$ResumeKey] =
                    $PreviousHash.ToUpperInvariant()
            }
        }
    }

    Write-Host (
        "Reusable hash records : {0:N0}" -f
        $Completed.Count
    )
}
else {
    Write-Host "No previous hash results found."
    Write-Host "A new result file will be created."
}

Write-Host ""


# ------------------------------------------------------------
# Run counters
# ------------------------------------------------------------

$Position     = 0
$SuccessCount = 0
$SkippedCount = 0
$FailureCount = 0

[decimal]$HashedBytes = 0

$PassStarted = Get-Date


# ------------------------------------------------------------
# Hash candidates
# ------------------------------------------------------------

foreach ($Candidate in $ValidatedCandidates) {

    $Position++

    $Path              = [string]$Candidate.FullPath
    $Name              = [string]$Candidate.Name
    $Extension         = [string]$Candidate.Extension
    $ExpectedSize      = [int64]$Candidate.SizeBytes
    $InventoryModified = [string]$Candidate.Modified

    Write-Host ""
    Write-Host "------------------------------------------------------------"

    Write-Host (
        "[{0}/{1}] {2}" -f
        $Position,
        $ValidatedCandidates.Count,
        $Name
    ) -ForegroundColor Yellow

    Write-Host $Path

    Write-Host (
        "Expected size: {0:N0} bytes" -f
        $ExpectedSize
    )


    # --------------------------------------------------------
    # Verify that the source path is currently accessible
    # --------------------------------------------------------

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {

        $FailureCount++

        Write-HashError `
            -ErrorFile $ErrorFile `
            -Stage "Test-Path" `
            -FilePath $Path `
            -ExpectedSize $ExpectedSize `
            -Message "Source file is not currently accessible." `
            -Position $Position `
            -Total $ValidatedCandidates.Count

        Write-Host "ERROR: Source file is not accessible." `
            -ForegroundColor Red

        continue
    }


    # --------------------------------------------------------
    # Verify current metadata
    # --------------------------------------------------------

    try {
        $CurrentFile = Get-Item `
            -LiteralPath $Path `
            -Force `
            -ErrorAction Stop
    }
    catch {

        $FailureCount++

        Write-HashError `
            -ErrorFile $ErrorFile `
            -Stage "Get-Item" `
            -FilePath $Path `
            -ExpectedSize $ExpectedSize `
            -Message $_.Exception.Message `
            -Position $Position `
            -Total $ValidatedCandidates.Count

        Write-Host "ERROR: File metadata could not be read." `
            -ForegroundColor Red

        continue
    }

    $CurrentSize = [int64]$CurrentFile.Length

    if ($CurrentSize -ne $ExpectedSize) {

        $FailureCount++

        Write-HashError `
            -ErrorFile $ErrorFile `
            -Stage "SizeValidation" `
            -FilePath $Path `
            -ExpectedSize $ExpectedSize `
            -Message (
                "Current size is {0} bytes; expected {1} bytes." -f
                $CurrentSize,
                $ExpectedSize
            ) `
            -Position $Position `
            -Total $ValidatedCandidates.Count

        Write-Host (
            "ERROR: Size changed. Current: {0:N0}; expected: {1:N0} bytes." -f
            $CurrentSize,
            $ExpectedSize
        ) -ForegroundColor Red

        continue
    }

    $CurrentModified =
        $CurrentFile.LastWriteTime.ToString("o")


    # --------------------------------------------------------
    # Resume only after the current path, size, and modification
    # timestamp have been validated.
    # --------------------------------------------------------

    $ResumeKey = Get-ResumeKey `
        -FilePath $Path `
        -SizeBytes $ExpectedSize `
        -Modified $CurrentModified

    if ($Completed.ContainsKey($ResumeKey)) {

        $SkippedCount++

        Write-Host (
            "SKIP: Valid SHA-256 already exists for this path, size, and timestamp."
        ) -ForegroundColor DarkGray

        continue
    }


    # --------------------------------------------------------
    # Calculate SHA-256
    # --------------------------------------------------------

    $HashStarted = Get-Date

    try {
        $HashResult = Get-FileHash `
            -LiteralPath $Path `
            -Algorithm SHA256 `
            -ErrorAction Stop
    }
    catch {

        $FailureCount++

        Write-HashError `
            -ErrorFile $ErrorFile `
            -Stage "Get-FileHash" `
            -FilePath $Path `
            -ExpectedSize $ExpectedSize `
            -Message $_.Exception.Message `
            -Position $Position `
            -Total $ValidatedCandidates.Count

        Write-Host "ERROR during SHA-256 calculation:" `
            -ForegroundColor Red

        Write-Host $_.Exception.Message `
            -ForegroundColor Red

        continue
    }

    $HashCompleted = Get-Date
    $SHA256 = ([string]$HashResult.Hash).ToUpperInvariant()

    if ($SHA256 -notmatch "^[A-F0-9]{64}$") {

        $FailureCount++

        Write-HashError `
            -ErrorFile $ErrorFile `
            -Stage "HashValidation" `
            -FilePath $Path `
            -ExpectedSize $ExpectedSize `
            -Message "Get-FileHash returned an invalid SHA-256 value." `
            -Position $Position `
            -Total $ValidatedCandidates.Count `
            -SHA256 $SHA256

        Write-Host "ERROR: Invalid SHA-256 value returned." `
            -ForegroundColor Red

        continue
    }


    # --------------------------------------------------------
    # Build result record
    # --------------------------------------------------------

    $OutputRecord = [PSCustomObject]@{
        FullPath          = $Path
        Name              = $Name
        Extension         = $Extension
        SizeBytes         = $ExpectedSize
        InventoryModified = $InventoryModified
        CurrentModified   = $CurrentModified
        SHA256            = $SHA256
        HashStarted       = $HashStarted.ToString("o")
        HashCompleted     = $HashCompleted.ToString("o")
    }


    # --------------------------------------------------------
    # Save result immediately
    # --------------------------------------------------------

    try {

        if (Test-Path -LiteralPath $HashFile -PathType Leaf) {

            $OutputRecord |
                Export-Csv `
                    -LiteralPath $HashFile `
                    -NoTypeInformation `
                    -Append `
                    -Encoding UTF8 `
                    -ErrorAction Stop
        }
        else {

            $OutputRecord |
                Export-Csv `
                    -LiteralPath $HashFile `
                    -NoTypeInformation `
                    -Encoding UTF8 `
                    -ErrorAction Stop
        }
    }
    catch {

        $FailureCount++

        Write-HashError `
            -ErrorFile $ErrorFile `
            -Stage "SaveHashResult" `
            -FilePath $Path `
            -ExpectedSize $ExpectedSize `
            -Message $_.Exception.Message `
            -Position $Position `
            -Total $ValidatedCandidates.Count `
            -SHA256 $SHA256

        Write-Host "CRITICAL: Hash succeeded but CSV save failed." `
            -ForegroundColor Red

        Write-Host "The SHA-256 value was written to the error log." `
            -ForegroundColor Red

        continue
    }


    # --------------------------------------------------------
    # Mark complete ONLY after successful persistence
    # --------------------------------------------------------

    $Completed[$ResumeKey] = $SHA256

    $SuccessCount++
    $HashedBytes += [decimal]$ExpectedSize

    $HashDuration =
        $HashCompleted - $HashStarted

    Write-Host (
        "SHA-256 SAVED: {0}" -f
        $SHA256
    ) -ForegroundColor Green

    Write-Host (
        "Hash time: {0}" -f
        $HashDuration
    )
}


# ------------------------------------------------------------
# Final statistics
# ------------------------------------------------------------

$PassCompleted = Get-Date
$PassDuration  = $PassCompleted - $PassStarted

[decimal]$HashedGB = 0

if ($HashedBytes -gt 0) {
    $HashedGB = $HashedBytes / 1GB
}

$TotalCompleted = $Completed.Count


# ------------------------------------------------------------
# Summary
# ------------------------------------------------------------

$Summary = @"
SHA-256 Candidate Hashing
=========================

Candidate file:
$ResolvedCandidateFile

Candidate records:
$($ValidatedCandidates.Count)

Candidate data:
$("{0:N3}" -f $CandidateGB) GB

Previously completed and skipped:
$SkippedCount

New hashes saved:
$SuccessCount

Failures:
$FailureCount

Total reusable hash records:
$TotalCompleted

Data hashed during this run:
$("{0:N3}" -f $HashedGB) GB

Run started:
$PassStarted

Run completed:
$PassCompleted

Run duration:
$PassDuration

IMPORTANT
=========

Source files were treated as read-only.

No source files were deleted, moved, renamed, or modified.

Resume validation uses:
- FullPath
- SizeBytes
- CurrentModified timestamp

Each successful SHA-256 result was written immediately to:
$HashFile

Error log:
$ErrorFile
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

Write-Host " HASHING PASS FINISHED" `
    -ForegroundColor Green

Write-Host "============================================================" `
    -ForegroundColor Green

Write-Host ""

Write-Host (
    "Candidates        : {0:N0}" -f
    $ValidatedCandidates.Count
)

Write-Host (
    "New hashes saved  : {0:N0}" -f
    $SuccessCount
)

Write-Host (
    "Already completed : {0:N0}" -f
    $SkippedCount
)

Write-Host (
    "Failures          : {0:N0}" -f
    $FailureCount
)

Write-Host (
    "Data hashed       : {0:N3} GB" -f
    $HashedGB
)

Write-Host (
    "Run duration      : {0}" -f
    $PassDuration
)

Write-Host ""
Write-Host "Results:"
Write-Host $HashFile

Write-Host ""
Write-Host "Summary:"
Write-Host $SummaryFile

if (Test-Path -LiteralPath $ErrorFile -PathType Leaf) {
    Write-Host ""
    Write-Host "Error log:"
    Write-Host $ErrorFile
}

Write-Host ""
Write-Host "NO SOURCE FILES WERE MODIFIED OR DELETED." `
    -ForegroundColor Green
