[CmdletBinding()]
param(
    [string]$SwiftRuntimeDirectory,
    [string]$VisualCppRuntimeDirectory,
    [string]$InnoSetupCompiler
)

$ErrorActionPreference = 'Stop'

function Find-VisualCppRuntime {
    if ($env:VCToolsRedistDir) {
        $configured = Join-Path $env:VCToolsRedistDir 'x64\Microsoft.VC143.CRT'
        if (Test-Path -LiteralPath $configured -PathType Container) { return $configured }
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) { return }
    $installation = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -ne 0 -or -not $installation) { return }
    $runtimeVersions = Join-Path $installation 'VC\Redist\MSVC'
    if (-not (Test-Path -LiteralPath $runtimeVersions -PathType Container)) { return }
    $versionDirectories = Get-ChildItem -LiteralPath $runtimeVersions -Directory |
        Where-Object { $_.Name -match '^\d+(\.\d+){1,3}$' } |
        Sort-Object { [version]$_.Name } -Descending
    foreach ($directory in $versionDirectories) {
        $candidate = Join-Path $directory.FullName 'x64\Microsoft.VC143.CRT'
        if (Test-Path -LiteralPath $candidate -PathType Container) { return $candidate }
    }
}

$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location $projectRoot
try {
    $swiftVersionOutput = swift --version
    if ($LASTEXITCODE -ne 0) { throw 'Could not identify the Swift toolchain.' }
    $version = [regex]::Match(($swiftVersionOutput -join "`n"), 'Swift version (\d+\.\d+(?:\.\d+)?)')
    if (-not $version.Success) { throw 'Could not determine the Swift runtime version.' }
    if (($swiftVersionOutput -join "`n") -notmatch 'Target: x86_64-.*-windows') {
        throw 'Packaging requires an x64 Windows Swift toolchain.'
    }
    if (-not $SwiftRuntimeDirectory) {
        $SwiftRuntimeDirectory = Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes\$($version.Groups[1].Value)\usr\bin"
    }
    if (-not (Test-Path (Join-Path $SwiftRuntimeDirectory 'swiftCore.dll') -PathType Leaf)) {
        throw 'Cannot find swiftCore.dll. Pass -SwiftRuntimeDirectory for the runtime matching the active toolchain.'
    }
    if (-not $VisualCppRuntimeDirectory) {
        $VisualCppRuntimeDirectory = Find-VisualCppRuntime
    }
    if (-not $VisualCppRuntimeDirectory -or
        -not (Test-Path -LiteralPath (Join-Path $VisualCppRuntimeDirectory 'vcruntime140.dll') -PathType Leaf)) {
        throw 'Cannot find the x64 Visual C++ redistributable DLLs. Pass -VisualCppRuntimeDirectory for the x64 Microsoft.VC143.CRT directory.'
    }

    swift build --configuration release --product LumenWindows
    if ($LASTEXITCODE -ne 0) { throw 'LumenWindows release build failed.' }
    $binDirectory = swift build --configuration release --show-bin-path
    if ($LASTEXITCODE -ne 0) { throw 'Could not determine the build output directory.' }

    $distDirectory = Join-Path $projectRoot 'dist'
    New-Item -ItemType Directory -Path $distDirectory -Force | Out-Null
    $staging = Join-Path ([IO.Path]::GetTempPath()) "LumenRest-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $staging | Out-Null
    try {
        Copy-Item -LiteralPath (Join-Path $binDirectory 'LumenWindows.exe') -Destination (Join-Path $staging 'LumenRest.exe')
        Get-ChildItem -LiteralPath $SwiftRuntimeDirectory -Filter '*.dll' -File |
            Copy-Item -Destination $staging
        Get-ChildItem -LiteralPath $VisualCppRuntimeDirectory -Filter '*.dll' -File |
            Copy-Item -Destination $staging
        $archive = Join-Path $distDirectory 'LumenRest-windows-x64.zip'
        Compress-Archive -Path (Join-Path $staging '*') -DestinationPath $archive -Force
        Get-Item -LiteralPath $archive
        if ($InnoSetupCompiler) {
            [xml]$bundleInfo = Get-Content -LiteralPath 'packaging/Info.plist' -Raw
            $versionKey = $bundleInfo.SelectSingleNode("/plist/dict/key[.='CFBundleShortVersionString']")
            $appVersion = $versionKey.SelectSingleNode('following-sibling::*[1]').InnerText
            & $InnoSetupCompiler "/DPayloadDirectory=$staging" "/DAppVersion=$appVersion" "/O$distDirectory" 'packaging/LumenRest.iss'
            if ($LASTEXITCODE -ne 0) { throw 'Windows installer build failed.' }
            Get-Item -LiteralPath (Join-Path $distDirectory 'LumenRest-windows-x64-setup.exe')
        }
    } finally {
        Remove-Item -LiteralPath $staging -Recurse -Force
    }
} finally {
    Pop-Location
}
