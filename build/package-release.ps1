#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^v?\d+\.\d+\.\d+$')][string]$Tag,
    [string]$AppDirectory = "$PSScriptRoot\..\dist",
    [string]$PresetsDirectory = "$PSScriptRoot\..\presets-out",
    [string]$OutputDirectory = "$PSScriptRoot\..",
    [string]$NexusAppDirectory
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..").Path
$output = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$app = (Resolve-Path -LiteralPath $AppDirectory).Path
$presets = (Resolve-Path -LiteralPath $PresetsDirectory).Path
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.IO.Compression

function Write-Package($path, $folders, $files) {
    $archive = [IO.Compression.ZipArchive]::new([IO.File]::Create($path), [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $folders.Keys) {
            $source = $folders[$name]
            foreach ($file in Get-ChildItem -LiteralPath $source -File -Recurse) {
                $entry = $name + '/' + $file.FullName.Substring($source.Length + 1).Replace('\', '/')
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $entry)
            }
        }
        foreach ($name in $files.Keys) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $files[$name], $name)
        }
    }
    finally { $archive.Dispose() }
}

function Write-FullPackage($source, $suffix) {
    $bundle = Join-Path $source 'key-enhancement-runtime'
    $gameRuntime = Join-Path $bundle 'runtime\platform\steam'
    $files = @{
        'PBZKeyForge.exe' = Join-Path $source 'PBZKeyForge.exe'
        'PBZKeyForge-cli.exe' = Join-Path $source 'PBZKeyForge-cli.exe'
        'README.md' = Join-Path $root 'README.md'
        'LICENSE' = Join-Path $root 'LICENSE'
        'THIRD-PARTY-NOTICES.md' = Join-Path $root 'THIRD-PARTY-NOTICES.md'
        'key-enhancement-runtime/files.txt' = Join-Path $bundle 'files.txt'
        'key-enhancement-runtime/release.json' = Join-Path $bundle 'release.json'
    }
    foreach ($name in Get-Content -LiteralPath $files['key-enhancement-runtime/files.txt']) {
        $files["key-enhancement-runtime/runtime/platform/steam/$name"] = Join-Path $gameRuntime $name
    }
    Write-Package (Join-Path $output "PBZKeyForge-$Tag-$suffix.zip") @{
        'docs' = Join-Path $source 'docs'
        'presets' = $presets
    } $files
}

Write-FullPackage $app 'portable'
if ($NexusAppDirectory) {
    Write-FullPackage (Resolve-Path -LiteralPath $NexusAppDirectory).Path 'nexus'
}
$presetFiles = @{ 'README.md' = Join-Path $root 'README.md'; 'PRESETS.md' = Join-Path $presets 'PRESETS.md' }
foreach ($file in Get-ChildItem -LiteralPath $presets -Filter '*.sav' -File) {
    $presetFiles[$file.Name] = $file.FullName
}
Write-Package (Join-Path $output "PBZKeyForge-$Tag-presets-only.zip") @{} $presetFiles
