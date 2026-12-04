#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Test-sign + cài Sounds Phone Cam từ artifact.
#>
$ErrorActionPreference = "Stop"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-IsAdmin)) { throw "Cần Administrator." }

$Here = $PSScriptRoot
if (-not $Here) { $Here = (Get-Location).Path }
$Inf = Join-Path $Here "SoundsPhoneCam.inf"
$Sys = Join-Path $Here "SoundsPhoneCam.sys"
$Cat = Join-Path $Here "SoundsPhoneCam.cat"
$HwId = "ROOT\SoundsPhoneCam"
$CertSubject = "CN=SoundsPhone Test"

if (-not (Test-Path $Sys)) { throw "Thiếu SoundsPhoneCam.sys" }
if (-not (Test-Path $Inf)) { throw "Thiếu SoundsPhoneCam.inf" }

$ts = bcdedit /enum "{current}" | Select-String "testsigning\s+Yes"
if (-not $ts) {
    bcdedit /set testsigning on | Out-Host
    Write-Host "Đã bật testsigning — khởi động lại rồi chạy lại script."
    exit 2
}
Write-Host "testsigning: đang bật"

function Write-Utf8NoBom([string]$Path, [string]$Value) {
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($Path, $Value, $utf8)
}

function Find-KitTool([string]$Name) {
    $root = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
    if (-not (Test-Path $root)) { return $null }
    $hit = Get-ChildItem $root -Recurse -Filter $Name -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\' } |
        Sort-Object FullName -Descending | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    return (Get-ChildItem $root -Recurse -Filter $Name -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1)?.FullName
}

# Chuẩn hóa INF
$infText = Get-Content $Inf -Raw
$bak = "$Inf.orig"
if (-not (Test-Path $bak)) { Copy-Item $Inf $bak -Force }
$infText = $infText -replace '(?ms)^\[SignatureAttributes\][^\[]*', ''
$infText = $infText -replace '(?m)^Catalog[Ff]ile\s*=\s*.+$', 'CatalogFile = SoundsPhoneCam.cat'
if ($infText -notmatch '(?m)^CatalogFile\s*=') {
    $infText = $infText -replace '(?m)^(\[Version\]\s*\r?\n)', "`$1CatalogFile = SoundsPhoneCam.cat`r`n"
}
# Bỏ SourceDisksFiles thiếu
foreach ($m in [regex]::Matches($infText, '(?m)^([A-Za-z0-9_\-\.]+)=1\s*$')) {
    $fname = $m.Groups[1].Value
    if (-not (Test-Path (Join-Path $Here $fname))) {
        Write-Host "Thiếu $fname — gỡ khỏi INF"
        $esc = [regex]::Escape($fname)
        $infText = $infText -replace "(?im)^$esc=1\s*\r?\n", ''
        $infText = $infText -replace "(?im)^$esc\s*\r?\n", ''
        $infText = $infText -replace ",\s*$esc", ''
        $infText = $infText -replace "$esc,", ''
    }
}
Write-Utf8NoBom $Inf $infText

$signTool = Find-KitTool "signtool.exe"
$makeCat = Find-KitTool "makecat.exe"
if (-not $signTool -or -not $makeCat) { throw "Cần Windows SDK (signtool/makecat)." }

$cert = Get-ChildItem Cert:\LocalMachine\My -CodeSigningCert -ErrorAction SilentlyContinue |
    Where-Object { $_.Subject -eq $CertSubject -and $_.NotAfter -gt (Get-Date) } |
    Select-Object -First 1
if (-not $cert) {
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $CertSubject `
        -CertStoreLocation Cert:\LocalMachine\My -KeyExportPolicy Exportable -KeySpec Signature `
        -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(5)
    $tmp = Join-Path $env:TEMP "SoundsPhoneCamTest.cer"
    Export-Certificate -Cert $cert -FilePath $tmp -Force | Out-Null
    Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
    Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\LocalMachine\TrustedPublisher | Out-Null
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
}
Write-Host "Cert: $($cert.Thumbprint)"

& $signTool sign /fd SHA256 /sm /s My /sha1 $cert.Thumbprint /v $Sys
if ($LASTEXITCODE -ne 0) { throw "Ký sys thất bại" }

$files = @([IO.Path]::GetFileName($Sys), [IO.Path]::GetFileName($Inf))
$dll = Join-Path $Here "SoundsPhoneCamDMFT.dll"
if (Test-Path $dll) { $files += "SoundsPhoneCamDMFT.dll"; & $signTool sign /fd SHA256 /sm /s My /sha1 $cert.Thumbprint /v $dll }

$cdf = Join-Path $Here "SoundsPhoneCam.cdf"
$lines = @("[CatalogHeader]","Name=SoundsPhoneCam.cat","ResultDir=.","PublicVersion=0x0000001","EncodingType=0x00010001","CATATTR1=0x10010001:OSAttr:2:10.0","","[CatalogFiles]")
$i = 1
foreach ($f in $files) { $lines += "<hash>File$i=$f"; $i++ }
Write-Utf8NoBom $cdf ($lines -join "`r`n")
Push-Location $Here
try {
    if (Test-Path $Cat) { Remove-Item $Cat -Force }
    & $makeCat -v SoundsPhoneCam.cdf
    if (-not (Test-Path $Cat)) { throw "MakeCat thất bại" }
} finally { Pop-Location }
& $signTool sign /fd SHA256 /sm /s My /sha1 $cert.Thumbprint /v $Cat
if ($LASTEXITCODE -ne 0) { throw "Ký cat thất bại" }

Write-Host "pnputil..."
pnputil /add-driver $Inf /install | Out-Host

# Tạo ROOT device
$code = @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class SoundsCamSetup {
  [StructLayout(LayoutKind.Sequential)] public struct SP_DEVINFO_DATA { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid g, IntPtr h);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiDestroyDeviceInfoList(IntPtr s);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiGetINFClass(string inf, out Guid g, StringBuilder n, int sz, IntPtr r);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiCreateDeviceInfo(IntPtr s, string name, ref Guid g, string desc, IntPtr h, int flags, ref SP_DEVINFO_DATA d);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiSetDeviceRegistryProperty(IntPtr s, ref SP_DEVINFO_DATA d, int prop, byte[] buf, int len);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiCallClassInstaller(int fn, IntPtr s, ref SP_DEVINFO_DATA d);
  [DllImport("newdev.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool UpdateDriverForPlugAndPlayDevices(IntPtr h, string id, string inf, uint flags, out bool reboot);
  public static string Run(string inf, string hwid) {
    Guid g; var cn = new StringBuilder(32);
    if (!SetupDiGetINFClass(inf, out g, cn, cn.Capacity, IntPtr.Zero)) return "GetINFClass "+Marshal.GetLastWin32Error();
    IntPtr set = SetupDiCreateDeviceInfoList(ref g, IntPtr.Zero);
    try {
      var d = new SP_DEVINFO_DATA(); d.cbSize = Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
      if (!SetupDiCreateDeviceInfo(set, cn.ToString(), ref g, null, IntPtr.Zero, 1, ref d)) return "CreateDeviceInfo "+Marshal.GetLastWin32Error();
      byte[] buf = Encoding.Unicode.GetBytes(hwid + "\0\0");
      if (!SetupDiSetDeviceRegistryProperty(set, ref d, 1, buf, buf.Length)) return "SetHWID "+Marshal.GetLastWin32Error();
      if (!SetupDiCallClassInstaller(0x19, set, ref d)) return "Register "+Marshal.GetLastWin32Error();
      bool reb; if (!UpdateDriverForPlugAndPlayDevices(IntPtr.Zero, hwid, inf, 1, out reb)) {
        int e = Marshal.GetLastWin32Error(); if (e!=0) return "UpdateDriver 0x"+e.ToString("X8");
      }
      return reb ? "OK_REBOOT" : "OK";
    } finally { SetupDiDestroyDeviceInfoList(set); }
  }
}
"@
if (-not ([System.Management.Automation.PSTypeName]'SoundsCamSetup').Type) {
    Add-Type -TypeDefinition $code -Language CSharp
}
$r = [SoundsCamSetup]::Run((Resolve-Path $Inf).Path, $HwId)
Write-Host "SetupAPI: $r"
Write-Host "Xong. Settings → Bluetooth & devices → Cameras → Sounds Phone Cam"
