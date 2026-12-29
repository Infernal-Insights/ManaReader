# Creates a local, unsigned x64 MSIX for packaging checks. No registration,
# certificate generation, installation, or publication occurs.
[CmdletBinding()]
param(
    [string]$ReleaseDir = (Join-Path $PSScriptRoot '..\build\windows\x64\runner\Release'),
    [string]$Destination = (Join-Path $PSScriptRoot '..\build\msix'),
    [ValidatePattern('^\d+\.\d+\.\d+\.0$')][string]$Version = '1.0.12.0',
    [ValidatePattern('^[A-Za-z0-9.-]{3,50}$')][string]$Identity = 'ManaReader.DesktopPreview',
    [string]$Publisher = 'CN=Mana Reader Preview',
    [string]$PublisherDisplayName = 'Mana Reader'
)

$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath $ReleaseDir).Path.TrimEnd('\')
$assets = Join-Path $source 'data\flutter_assets\assets'
$logo = Join-Path $assets 'manareader.png'
foreach ($file in @('mana_reader.exe','mana_ocr.exe','flutter_windows.dll','data\app.so','pdfium.dll','data\webp\cwebp.exe','data\flutter_assets\assets\manareader.png')) {
    if (!(Test-Path -LiteralPath (Join-Path $source $file) -PathType Leaf)) {
        throw "Missing $file. Build the Windows release first."
    }
}

$kit = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots').KitsRoot10
$makeAppx = Get-ChildItem -Path (Join-Path $kit 'bin\*\x64\makeappx.exe') |
    Sort-Object -Property @{Expression = { [version]$_.Directory.Parent.Name }; Descending = $true} |
    Select-Object -First 1
if (!$makeAppx) { throw 'Windows SDK MakeAppx.exe is required.' }
$target = [System.IO.Path]::GetFullPath($Destination)
if ($target -eq $source -or $target.StartsWith($source + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Use an output directory outside the build being packaged.'
}
$null = New-Item -ItemType Directory -Path $target -Force
$package = Join-Path $target "$Identity-$Version-x64.msix"
if (Test-Path -LiteralPath $package) { throw "Package already exists at $package." }
$manifest = Join-Path $target "$Identity-$Version.xml"
$mapping = Join-Path $target "$Identity-$Version.map"
$pub = [Security.SecurityElement]::Escape($Publisher)
$display = [Security.SecurityElement]::Escape($PublisherDisplayName)
$xml = @"
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
 xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
 xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
 IgnorableNamespaces="uap rescap">
 <Identity Name="$Identity" Publisher="$pub" Version="$Version" ProcessorArchitecture="x64" />
 <Properties>
  <DisplayName>Mana Reader</DisplayName>
  <PublisherDisplayName>$display</PublisherDisplayName>
  <Logo>Assets\StoreLogo.png</Logo>
 </Properties>
 <Dependencies>
  <TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.19041.0" MaxVersionTested="10.0.26100.0" />
  <PackageDependency Name="Microsoft.VCLibs.140.00.UWPDesktop" MinVersion="14.0.30704.0" Publisher="CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US" />
 </Dependencies>
 <Resources><Resource Language="en-US" /></Resources>
 <Applications>
  <Application Id="ManaReader" Executable="app\mana_reader.exe" EntryPoint="Windows.FullTrustApplication">
   <uap:VisualElements DisplayName="Mana Reader" Description="Read offline and manage your library with Mana Server."
    BackgroundColor="transparent" Square150x150Logo="Assets\Square150x150Logo.png" Square44x44Logo="Assets\Square44x44Logo.png" />
  </Application>
 </Applications>
 <Capabilities><rescap:Capability Name="runFullTrust"/></Capabilities>
</Package>
"@
[IO.File]::WriteAllText($manifest, $xml, [Text.UTF8Encoding]::new($false))
$entries = @('[Files]', ('"{0}" "AppxManifest.xml"' -f $manifest))
foreach ($asset in @('StoreLogo', 'Square150x150Logo','Square44x44Logo')) {
    $entries += '"{0}" "Assets\{1}.png"' -f $logo,$asset
}
$entries += Get-ChildItem -LiteralPath $source -Recurse -File | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($source.Length + 1)
    if ($rel -match '(?i)(\.pdb|\.pfx|\.pem|\.key|\.jks|\.p12|\.log|\.env)$') {
        throw "Unexpected development file in Windows release. Check $rel."
    }
    '"{0}" "app\{1}"' -f $_.FullName,$rel
}
[IO.File]::WriteAllLines($mapping, [string[]]$entries, [Text.UTF8Encoding]::new($true))
& $makeAppx.FullName pack /f $mapping /p $package /h SHA256 /no
if ($LASTEXITCODE) { throw 'MakeAppx could not validate the package.' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($package)
try {
    $paths = $zip.Entries.FullName -replace '\\','/'
    foreach ($file in @('AppxBlockMap.xml','AppxManifest.xml','app/mana_reader.exe','app/mana_ocr.exe','app/data/app.so')) {
        if ($paths -notcontains $file) { throw "Missing package entry $file" }
    }
} finally { $zip.Dispose() }
Get-FileHash -LiteralPath $package -Algorithm SHA256
