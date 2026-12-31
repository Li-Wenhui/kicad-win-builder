<#
.SYNOPSIS
    Local end-to-end helper for the KiCad 10.0.x Windows build.

.DESCRIPTION
    Wraps the official build.ps1 stages with the local configuration:
      * reuses F:\KiCAD-Source, D:\vcpkg, the local libraries and templates
      * derives the package version from `git describe` and keeps the Windows
        version resources in sync with the configured KiCad release
      * restores the offline en/zh help files after PreparePackage (the
        official pipeline does not package documentation)
      * copies the finished installer to F:\KiCAD-Packaging

    Prerequisites:
      * build-configs\<BuildConfigName>.json (default kicad-10.0.10-local)
      * .build\package-docs\help containing the en/zh help tree
#>
[CmdletBinding()]
param(
    [ValidateSet('Build', 'Prepare', 'Package', 'All')]
    [string]$Stage = 'All',

    [string]$BuildConfigName = 'kicad-10.0.10-local',

    [switch]$SkipDocsCopy
)

$ErrorActionPreference = 'Stop'

$builderRoot = $PSScriptRoot
$builder = Join-Path $builderRoot 'build.ps1'
$buildName = 'x64-windows-Release'
$outRoot = Join-Path $builderRoot ".out\$buildName"
$docsBackup = Join-Path $builderRoot '.build\package-docs\help'
$docsTarget = Join-Path $outRoot 'share\doc\kicad\help'
$packagingDir = 'F:\KiCAD-Packaging'
$logDir = Join-Path $builderRoot '.build\logs'
$configPath = Join-Path $builderRoot "build-configs\$BuildConfigName.json"

if (-not (Test-Path -LiteralPath $configPath)) { throw "Missing build config: $configPath" }
if (-not (Test-Path -LiteralPath $builder)) { throw "Missing builder script: $builder" }
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }

$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json

function Invoke-BuilderStage {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][hashtable]$Arguments
    )

    $log = Join-Path $logDir ("local-{0}-{1}.log" -f $Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Write-Host "=== $Name (log: $log) ===" -ForegroundColor Cyan
    # & $builder @Arguments *>&1 | Tee-Object -FilePath $log
    & {
        $ErrorActionPreference = 'Continue'
        & $builder @Arguments *>&1 | Tee-Object -FilePath $log
    }

    if ($LASTEXITCODE -ne 0) {
        throw "build.ps1 -$Name failed with exit code $LASTEXITCODE"
    }
}

function Reset-Staging {
    # build.ps1 deletes the staging root recursively at the start of
    # PreparePackage. Large deletes on the F: HDD are very slow (and can be
    # blocked by safe-delete guards), so move the old tree aside instead and
    # hand build.ps1 a brand new empty directory.
    if (-not (Test-Path -LiteralPath $outRoot)) {
        New-Item -ItemType Directory -Path $outRoot -Force | Out-Null
        return
    }

    $items = @(Get-ChildItem -LiteralPath $outRoot -Force -ErrorAction SilentlyContinue)
    if ($items.Count -eq 0) {
        return
    }

    $stale = Join-Path (Split-Path -Parent $outRoot) (
        "stale-" + (Split-Path -Leaf $outRoot) + "-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    try {
        [System.IO.Directory]::Move($outRoot, $stale)
        Write-Host "Moved previous staging to $stale (remove it manually when convenient)" -ForegroundColor Yellow
    } catch {
        # A directory handle (e.g. antivirus) may block the move; build.ps1 will
        # still clear the staging contents file-by-file before preparing.
        Write-Warning "Could not move previous staging aside: $($_.Exception.Message)"
        return
    }
    New-Item -ItemType Directory -Path $outRoot -Force | Out-Null
}

function Restore-OfflineDocs {
    if ($SkipDocsCopy) {
        Write-Host 'Skipping offline docs copy (-SkipDocsCopy)'
        return
    }
    if (-not (Test-Path -LiteralPath $docsBackup)) {
        throw "Offline docs backup not found: $docsBackup"
    }

    $docParent = Split-Path -Parent $docsTarget
    if (-not (Test-Path -LiteralPath $docParent)) {
        New-Item -ItemType Directory -Path $docParent -Force | Out-Null
    }
    if (Test-Path -LiteralPath $docsTarget) {
        Remove-Item -LiteralPath $docsTarget -Recurse -Force
    }

    $null = robocopy $docsBackup $docsTarget /E /NFL /NDL /NJH /NJS /NP
    if ($LASTEXITCODE -ge 8) {
        throw "robocopy failed to restore offline docs (exit code $LASTEXITCODE)"
    }

    $count = (Get-ChildItem -LiteralPath $docsTarget -Recurse -File).Count
    Write-Host "Restored offline docs: $count files -> $docsTarget" -ForegroundColor Green

    # AUTHORS.txt is referenced by install.nsi but is not produced by cmake --install
    $authors = Join-Path (Split-Path -Parent $builderRoot) 'KiCAD-Source\AUTHORS.txt'
    if (Test-Path -LiteralPath $authors) {
        Copy-Item -LiteralPath $authors -Destination (Join-Path $outRoot 'AUTHORS.txt') -Force
    }
}

function Copy-Installer {
    $prefix = $config.output_prefix
    if (-not $prefix) { $prefix = 'kicad-' }

    $installer = Get-ChildItem -LiteralPath $outRoot -Filter "$prefix*-x86_64.exe" -File |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $installer) {
        throw "Installer not found in $outRoot"
    }

    if (-not (Test-Path -LiteralPath $packagingDir)) {
        New-Item -ItemType Directory -Path $packagingDir -Force | Out-Null
    }

    $null = robocopy $outRoot $packagingDir $installer.Name /NFL /NDL /NJH /NJS /NP
    if ($LASTEXITCODE -ge 8) {
        throw "Failed to copy installer to $packagingDir"
    }

    $dest = Join-Path $packagingDir $installer.Name
    Write-Host "Installer delivered: $dest ($($installer.Length) bytes)" -ForegroundColor Green
}

$common = @{
    Arch = 'x64'
    BuildType = 'Release'
    BuildConfigName = $BuildConfigName
}

if ($Stage -in @('Build', 'All')) {
    Invoke-BuilderStage -Name 'Build' -Arguments ($common + @{ Build = $true })
}

if ($Stage -in @('Prepare', 'All')) {
    Reset-Staging
    Invoke-BuilderStage -Name 'PreparePackage' -Arguments ($common + @{ PreparePackage = $true })
    Restore-OfflineDocs
}

if ($Stage -in @('Package', 'All')) {
    if (-not (Test-Path -LiteralPath $docsTarget) -and -not $SkipDocsCopy) {
        Write-Host 'Offline docs missing from staging; restoring before packaging' -ForegroundColor Yellow
        Restore-OfflineDocs
    }

    Invoke-BuilderStage -Name 'Package' -Arguments ($common + @{ Package = $true; Prepare = $false })
    Copy-Installer
}
