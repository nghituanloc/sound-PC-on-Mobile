#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Bật ghi PCM render trên driver đang cài (workaround cho bản CI cũ).
  Đặt DoNotCreateDataFiles=0 rồi khởi động lại thiết bị.
#>
$ErrorActionPreference = "Stop"
$svc = "sysvad_componentizedaudiosample"
$paramPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc\Parameters"

if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$svc")) {
    throw "Chưa thấy service $svc — driver chưa cài?"
}

New-Item -Path $paramPath -Force | Out-Null
New-ItemProperty -Path $paramPath -Name "DoNotCreateDataFiles" -PropertyType DWord -Value 0 -Force | Out-Null
Write-Host "Đã đặt DoNotCreateDataFiles=0"

# Restart thiết bị ROOT MEDIA
$devs = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.InstanceId -like "ROOT\MEDIA\*" -or $_.InstanceId -like "ROOT\SoundsPhone*"
}
foreach ($d in $devs) {
    Write-Host "Restart $($d.InstanceId) ($($d.FriendlyName))"
    try {
        Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 400
        Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
    } catch {
        Write-Host "  Không restart được: $($_.Exception.Message)"
    }
}

pnputil /restart-device /deviceid "ROOT\SoundsPhone" 2>&1 | Out-Host
Write-Host ""
Write-Host "Xong. Chọn Speakers (Sounds Phone) làm output, phát nhạc, mở lại Sounds Host."
