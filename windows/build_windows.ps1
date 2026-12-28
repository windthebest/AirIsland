$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectFile = Join-Path $ScriptDir "AirIsland\AirIsland.csproj"
$OutputDir = Join-Path $ScriptDir "dist\win-x64"

Write-Host "Building AirIsland for Windows 10/11 (x64)..." -ForegroundColor Cyan

dotnet publish $ProjectFile `
    -c Release `
    -r win-x64 `
    --self-contained true `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:EnableCompressionInSingleFile=true `
    -o $OutputDir

$ExePath = Join-Path $OutputDir "AirIsland.exe"
if (Test-Path $ExePath) {
    $SizeMB = [Math]::Round((Get-Item $ExePath).Length / 1MB, 1)
    Write-Host "Built standalone executable: $ExePath ($SizeMB MB)" -ForegroundColor Green
} else {
    throw "Build completed but AirIsland.exe was not found in $OutputDir"
}
