#Requires -Version 5.1
$ErrorActionPreference = "Stop"
$CamRoot = Split-Path $PSScriptRoot -Parent
$Build = Join-Path $CamRoot "build"
$Repo = Join-Path $Build "Windows-driver-samples"

New-Item -ItemType Directory -Force -Path $Build | Out-Null

if (-not (Test-Path $Repo)) {
    Write-Host "Clone Windows-driver-samples (avstream / virtual camera)..."
    git clone --depth 1 --filter=blob:none --sparse https://github.com/microsoft/Windows-driver-samples.git $Repo
    Push-Location $Repo
    git sparse-checkout set avstream samples
    Pop-Location
}

Copy-Item (Join-Path $CamRoot "include\SoundsPhoneCamShared.h") (Join-Path $Build "SoundsPhoneCamShared.h") -Force
Write-Host "Xong. Mở sample avstream/virtual camera trong: $Repo"
Write-Host "Ghép đọc Local\SoundsPhoneCamFrames và đặt FriendlyName = Sounds Phone Cam."
