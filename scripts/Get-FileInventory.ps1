<#
.SYNOPSIS
    Creates a read-only metadata inventory of files beneath a source directory.

.DESCRIPTION
    Recursively enumerates files beneath SourcePath and writes file metadata
    to a CSV inventory.

    The source dataset is treated as read-only. The script does not move,
    rename, modify, hash, or delete source files.

    Inventory records are written incrementally rather than retained entirely
    in memory, making the script suitable for large file collections.

.PARAMETER SourcePath
    Root directory to inventory.

.PARAMETER OutputDirectory
    Directory in which the inventory, summary, and optional error log
    will be written.

.EXAMPLE
    .\Get-FileInventory.ps1 `
        -SourcePath "X:\CloudDrive" `
        -OutputDirectory "C:\DedupAudit"

.NOTES
    This script is part of the pcloud-safe-deduplication project.

    The workflow was derived from a real-world deduplication project involving
    more than 650,000 files. Environment-specific paths and operational data
    have been removed from this public version.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$SourcePath,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Resolve and validate the source path before creating output files.
if (-not (Test-Path -LiteralPath $SourcePath -PathType Container)) {
    throw "Source directory does not exist or is not accessible: $SourcePath"
}

$ResolvedSourcePath = (Resolve-Path -LiteralPath $SourcePath).Path

# Prevent generated inventory files from being written inside the source tree.
$FullOutputPath = [System.IO.Path]::GetFullPath($OutputDirectory)
$SourcePrefix = $ResolvedSourcePath.TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
) + [System.IO.Path]::DirectorySeparatorChar

$OutputPrefix = $FullOutputPath.TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
) + [System.IO.Path]::DirectorySeparatorChar

if ($OutputPrefix.StartsWith(
        $SourcePrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
    throw "OutputDirectory must not be located inside SourcePath."
}

# Create the output directory only after validation succeeds.
New-Item `
    -ItemType Directory `
    -Path $FullOutputPath `
    -Force |
    Out-Null

$InventoryFile = Join-Path $FullOutputPath "file-inventory.csv"
$ErrorFile     = Join-Path $FullOutputPath "inventory-errors.log"
$SummaryFile   = Join-Path $FullOutputPath "inventory-summary.txt"

Write-Host ""
Write-Host "============================================" -ForegroundColor Cyan
Write-Host " FILE INVENTORY - READ ONLY" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Source : $ResolvedSourcePath"
Write-Host "Output : $InventoryFile"
Write-Host ""
Write-Host "Scanning file metadata only."
Write-Host "Source files will not be modified, moved, hashed, or deleted."
Write-Host ""

$StartTime  = Get-Date
$Count      = [int64]0
$TotalBytes = [int64]0
$ScanErrors = @()

# Remove a previous error log so stale errors are not mistaken for
# errors from the current run.
if (Test-Path -LiteralPath $ErrorFile) {
    Remove-Item -LiteralPath $ErrorFile -Force
}

# Create the CSV header.
$Header = '"FullPath","Directory","Name","Extension","SizeBytes","SizeMB","Created","Modified"'

Set-Content `
    -LiteralPath $InventoryFile `
    -Value $Header `
    -Encoding UTF8

try {
    Get-ChildItem `
        -LiteralPath $ResolvedSourcePath `
        -File `
        -Recurse `
        -Force `
        -ErrorAction SilentlyContinue `
        -ErrorVariable ScanErrors |
    ForEach-Object {

        $Count++
        $TotalBytes += $_.Length

        $Record = [PSCustomObject]@{
            FullPath  = $_.FullName
            Directory = $_.DirectoryName
            Name      = $_.Name
            Extension = $_.Extension
            SizeBytes = [int64]$_.Length
            SizeMB    = [System.Math]::Round($_.Length / 1MB, 3)
            Created   = $_.CreationTime
            Modified  = $_.LastWriteTime
        }

        $Record |
            ConvertTo-Csv -NoTypeInformation |
            Select-Object -Skip 1 |
            Add-Content `
                -LiteralPath $InventoryFile `
                -Encoding UTF8

        if (($Count % 1000) -eq 0) {
            $CurrentGB = [System.Math]::Round($TotalBytes / 1GB, 2)

            Write-Host (
                "Scanned: {0:N0} files | {1:N2} GB" -f
                $Count,
                $CurrentGB
            ) -ForegroundColor Gray
        }
    }
}
catch {
    $_ |
        Out-String |
        Add-Content `
            -LiteralPath $ErrorFile `
            -Encoding UTF8
}

# Save non-fatal enumeration errors separately.
if ($ScanErrors.Count -gt 0) {
    $ScanErrors |
        Out-String |
        Add-Content `
            -LiteralPath $ErrorFile `
            -Encoding UTF8
}

$EndTime  = Get-Date
$Duration = $EndTime - $StartTime
$TotalGB  = [System.Math]::Round($TotalBytes / 1GB, 2)

$Summary = @"
File Inventory Summary
======================

Source:       $ResolvedSourcePath
Files:        $Count
Total size:   $TotalGB GB

Started:      $StartTime
Finished:     $EndTime
Duration:     $Duration

Inventory:
$InventoryFile

Error log:
$ErrorFile

IMPORTANT:
This was a metadata-only inventory.
No source files were modified, moved, hashed, or deleted.
"@

Set-Content `
    -LiteralPath $SummaryFile `
    -Value $Summary `
    -Encoding UTF8

Write-Host ""
Write-Host "============================================" -ForegroundColor Green
Write-Host " INVENTORY COMPLETE" -ForegroundColor Green
Write-Host "============================================" -ForegroundColor Green
Write-Host ""
Write-Host ("Files : {0:N0}" -f $Count)
Write-Host ("Size  : {0:N2} GB" -f $TotalGB)
Write-Host "Time  : $Duration"
Write-Host ""
Write-Host "Inventory : $InventoryFile"
Write-Host "Summary   : $SummaryFile"

if (Test-Path -LiteralPath $ErrorFile) {
    Write-Host "Errors    : $ErrorFile" -ForegroundColor Yellow
}
else {
    Write-Host "Errors    : None"
}

Write-Host ""
Write-Host "NO source files were modified." -ForegroundColor Green
