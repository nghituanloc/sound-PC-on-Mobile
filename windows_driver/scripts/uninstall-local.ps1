#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Gỡ sạch driver Sounds Phone (thiết bị ROOT + endpoint ảo + gói oem*.inf).
#>
$ErrorActionPreference = "Continue"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdmin)) {
    throw "Cần chạy PowerShell với quyền Administrator."
}

Write-Host "=== Gỡ Sounds Phone ==="

# 1) Disable + remove PnP devices
$patterns = @(
    'ROOT\MEDIA\*',
    'ROOT\SoundsPhone*',
    'ROOT\sysvad*',
    'ROOT\Sysvad*'
)
$devs = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $id = $_.InstanceId
    foreach ($p in $patterns) {
        if ($id -like $p) { return $true }
    }
    if ($_.FriendlyName -eq 'Sounds Phone' -and $_.Class -eq 'MEDIA') { return $true }
    return $false
}

foreach ($d in $devs) {
    Write-Host "Gỡ thiết bị: $($d.InstanceId) [$($d.Status)] $($d.FriendlyName)"
    try { Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    Start-Sleep -Milliseconds 200
    try { Remove-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    pnputil /remove-device "$($d.InstanceId)" 2>&1 | Out-Host
}

# Audio endpoints còn sót (SWD\MMDEVAPI) thường biến mất khi gỡ ROOT; cố ẩn/remove nếu còn
$eps = Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue | Where-Object {
    $_.FriendlyName -match 'Sounds Phone'
}
foreach ($e in $eps) {
    Write-Host "Gỡ endpoint: $($e.FriendlyName)"
    try { Disable-PnpDevice -InstanceId $e.InstanceId -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    try { Remove-PnpDevice -InstanceId $e.InstanceId -Confirm:$false -ErrorAction SilentlyContinue } catch {}
}

# 2) Xóa driver package khỏi Driver Store
$deleted = 0
$enum = pnputil /enum-drivers 2>&1 | Out-String
$blocks = $enum -split '(?=Published Name:)'
foreach ($b in $blocks) {
    if ($b -notmatch 'Published Name:\s+(\S+)') { continue }
    $pub = $Matches[1]
    $isOurs = ($b -match 'componentizedaudiosample\.inf') -or
              ($b -match 'SoundsPhone\.inf') -or
              ($b -match 'Provider Name:\s+Sounds\b') -or
              ($b -match 'Signer Name:\s+SoundsPhone')
    if (-not $isOurs) { continue }
    Write-Host "Xóa gói driver: $pub"
    pnputil /delete-driver $pub /uninstall /force 2>&1 | Out-Host
    $deleted++
}

# 3) Khong sc delete khi driver con load — de Windows don sau reboot
# (sc delete khi dang RUNNING → 0x430 marked for deletion, cai lai that bai)
$svcRunning = $false
foreach ($svc in @('sysvad_componentizedaudiosample', 'SoundsPhone')) {
    $q = sc.exe query $svc 2>&1 | Out-String
    if ($q -match 'RUNNING') { $svcRunning = $true }
}

Write-Host ""
Write-Host "Da xu ly $($devs.Count) thiet bi ROOT/MEDIA, $deleted goi oem."
if ($svcRunning) {
    Write-Host "Service driver van con trong bo nho. Hay KHOI DONG LAI may truoc khi cai lai."
} else {
    Write-Host "Co the cai lai ngay: install-local.ps1"
}
