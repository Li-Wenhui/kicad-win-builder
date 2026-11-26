#  Copyright (C) 2022 Mark Roszko <mark.roszko@gmail.com>
#  Copyright (C) 2022 KiCad Developers
#
#  This program is free software; you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation; either version 2 of the License, or
#  (at your option) any later version.
#
#  This program is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with this program; if not, write to the Free Software
#  Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston,
#  MA 02110-1301, USA.
#

param(
    [Parameter(Position = 0, Mandatory=$True, ParameterSetName="publish_symstore")]
    [Switch]$PublishSymStore,
    
    [Parameter(Position = 0, Mandatory=$True, ParameterSetName="publish_sentry")]
    [Switch]$PublishSentry,

    [Parameter(Mandatory=$True, ParameterSetName="publish_symstore")]
    [Parameter(Mandatory=$True, ParameterSetName="publish_sentry")]
	[ValidateScript({Test-Path $_})]
    [string]$SourcePath,

    [Parameter(Mandatory=$True, ParameterSetName="publish_symstore")]
	[ValidateScript({Test-Path $_})]
    [string]$SymbolStore,
    
    [Parameter(Mandatory=$False, ParameterSetName="publish_symstore")]
    [string]$SymbolStoreProduct = "kicad",
    
    [Parameter(Mandatory=$False, ParameterSetName="publish_symstore")]
    [Switch]$CleanOldSymbols,
    
    [Parameter(Mandatory=$False, ParameterSetName="publish_sentry")]
    [string]$SentryOrg = "kicad",
    
    [Parameter(Mandatory=$False, ParameterSetName="publish_sentry")]
    [string]$SentryProject = "kicad"
)

Import-Module ./KiBuild -Force

Init-Paths $PSScriptRoot

$symbolTemp = Join-Path -Path $PSScriptRoot -ChildPath "/.build/symbols-temp/"

# build.ps1 -Init installs these tools and owns their versions, so copies of their paths here would go stale.
foreach( $tool in 'vswhere', '7za', 'sentry-cli' ) {
    if( -not (Test-Path "alias:$tool") ) {
        throw "$tool is not available. Run ./build.ps1 -Init in this PowerShell session first."
    }
}

Set-MSVCEnvironment

if( -not (Test-Path alias:symstore) ) {
    $tmp = Join-Path -Path $env:WindowsSdkDir -ChildPath "\Debuggers\x64\symstore.exe"
    Set-Alias symstore $tmp -Option AllScope -Scope Global
}

if( -not (Test-Path alias:agestore) ) {
    $tmp = Join-Path -Path $env:WindowsSdkDir -ChildPath "\Debuggers\x64\agestore.exe"
    Set-Alias agestore $tmp -Option AllScope -Scope Global
}


function script:Get-SymbolSources {
    if( (Get-Item $SourcePath) -isnot [System.IO.DirectoryInfo] ) {
        return $SourcePath
    }

    Write-Host "Provided path is a directory, scanning..." -ForegroundColor Yellow
    $zips = @(Get-ChildItem -Path $SourcePath -Filter *.zip | ForEach-Object { $_.FullName })

    if( $zips.Count -eq 0 ) {
        throw "No symbol zips found in $SourcePath"
    }

    return $zips
}

# Returns the folder holding the symbols from $path, extracting it first when it is a zip.
function script:Step-ExtractSymbolZip {
    param (
        [string]$path
    )

    if( [IO.Path]::GetExtension($path) -ne ".zip" ) {
        return $path
    }

    Write-Host "Deleting symbol-temp" -ForegroundColor Yellow
    Remove-Item $symbolTemp -Recurse -ErrorAction SilentlyContinue

    Write-Host "Extracting $path" -ForegroundColor Yellow
    7za e $path -o"$symbolTemp" * -r | Write-Host

    if( $LASTEXITCODE -ne 0 ) {
        throw "Extracting $path failed with exit code $LASTEXITCODE"
    }

    return $symbolTemp
}

function script:Step-SymStore {
    param (
        [string]$path
    )

    $source = Step-ExtractSymbolZip $path

    # Windows PowerShell turns redirected native stderr into errors, which would abort the capture under a caller's
    # ErrorActionPreference of Stop.
    $ErrorActionPreference = 'Continue'

    Write-Host "Invoking symstore" -ForegroundColor Yellow
    $output = symstore add /r /f $source /t $SymbolStoreProduct /s $SymbolStore /compress 2>&1 | ForEach-Object {
        Write-Host $_
        "$_"
    }

    $exitCode = $LASTEXITCODE
    Remove-Item $symbolTemp -Recurse -ErrorAction SilentlyContinue

    if( $exitCode -ne 0 ) {
        throw "symstore failed with exit code $exitCode"
    }

    # symstore's exit code is not known to cover files it failed to store, so its own error count is checked as well.
    $summary = $output | Select-String -Pattern 'Number of errors = (\d+)' | Select-Object -Last 1

    if( -not $summary ) {
        throw "symstore did not report an error count"
    }

    $errorCount = [int]$summary.Matches[0].Groups[1].Value

    if( $errorCount -gt 0 ) {
        throw "symstore failed to store $errorCount files from $path"
    }
}

function script:Step-SentryStore {
    param (
        [string]$path
    )

    # Note, it is expected the user has SENTRY_AUTH_TOKEN defined
    # with the environment variable with the token

    $source = Step-ExtractSymbolZip $path

    Write-Host "Invoking sentry-cli" -ForegroundColor Yellow
    sentry-cli upload-dif -o $SentryOrg -p $SentryProject $source
    $exitCode = $LASTEXITCODE

    Write-Host "Deleting symbol-temp" -ForegroundColor Yellow
    Remove-Item $symbolTemp -Recurse -ErrorAction SilentlyContinue

    if( $exitCode -ne 0 ) {
        throw "sentry-cli upload-dif failed with exit code $exitCode"
    }
}

if( $PublishSymStore ) {
    foreach( $source in Get-SymbolSources ) {
        Step-SymStore $source
    }

    if( $CleanOldSymbols ) {
        Write-Host "Cleaning old symbols in store" -ForegroundColor Yellow
        agestore $SymbolStore -y -s -days=30
    }
}

if( $PublishSentry ) {
    foreach( $source in Get-SymbolSources ) {
        Step-SentryStore $source
    }

    if( (Get-Item $SourcePath) -is [System.IO.DirectoryInfo] ) {
        $commitHashPath = Join-Path -Path $SourcePath -ChildPath "commit-hash"
        $commitHash = Get-Content -Path $commitHashPath -Encoding ascii

        Write-Host "Setting release commit in Sentry" -ForegroundColor Yellow
        $commit = "KiCad / KiCad Source Code / kicad@$commitHash"
        sentry-cli releases -o $SentryOrg -p $SentryProject set-commits --commit $commit $commitHash

        if( $LASTEXITCODE -ne 0 ) {
            throw "sentry-cli set-commits failed with exit code $LASTEXITCODE"
        }
    }
}
