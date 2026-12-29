# Build a per-user x64 MSI from a clean Windows release. No installation or
# publication is performed. Run with PowerShell 7 and the .NET 9 SDK or newer.
[CmdletBinding()]
param(
    [string]$ReleaseDir = (Join-Path $PSScriptRoot '..\build\windows\x64\runner\Release'),
    [string]$Destination = (Join-Path $PSScriptRoot '..\build\installer'),
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version = '1.0.0'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..").Path
$source = (Resolve-Path -LiteralPath $ReleaseDir).Path.TrimEnd('\')
$outDir = [IO.Path]::GetFullPath($Destination)
if ($outDir -eq $source -or $outDir.StartsWith($source + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose an output folder separate from the release.'
}
$work = Join-Path $outDir 'obj'
$null = New-Item -ItemType Directory -Force -Path $work
$msi = Join-Path $outDir 'Mana-Reader-Windows-x64.msi'
$wix = Join-Path $work 'wix.exe'
$versionPin = '4.0.6'
$exe = 'mana_reader.exe'
$files = [ordered]@{}
foreach ($item in Get-ChildItem -LiteralPath $source -Recurse -File | Sort-Object FullName) {
    $rel = $item.FullName.Substring($source.Length + 1)
    if ($rel -notmatch '^(data\\|mana_reader\.exe$|mana_ocr\.exe$|native_assets\.json$|[\w.-]+\.dll$)' -or
        $rel -match '(?i)(\\tester\\|\.(cb[zrt7]|epub|zip|rar|7z|tar|pdf|mobi|pdb|pfx|pem|key|jks|p12|log|env)$)') {
        throw "Unexpected file in the release. Check $rel and build in a clean checkout."
    }
    $files[$rel] = $item.FullName
}
foreach ($required in @($exe,'mana_ocr.exe','flutter_windows.dll','pdfium.dll','data\app.so','data\icudtl.dat',
    'data\webp\cwebp.exe','data\ocr\tesseract50.dll','data\flutter_assets\assets\manaserver.png')) {
    if (!$files.Contains($required)) { throw "Missing $required. Build the Windows release first." }
}

# Include the redistributable runtime locally for PCs without Visual Studio.
$vswhere = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$crt = Get-ChildItem -Directory -Path "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" |
    Sort-Object -Property { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
if (!$crt) { throw 'Install the Visual Studio x64 C++ redistributable components.' }
foreach ($dll in Get-ChildItem -LiteralPath $crt.FullName -File -Filter '*.dll') {
    $files[$dll.Name] = $dll.FullName
}
$files['LICENSE'] = "$root\LICENSE"

Push-Location -LiteralPath $work
try {
    if (!(Test-Path -LiteralPath $wix)) {
        dotnet tool install wix --tool-path . --version $versionPin --allow-roll-forward
        if ($LASTEXITCODE) { throw 'WiX installation failed.' }
    }
    if (!(Test-Path -LiteralPath ".wix\extensions\WixToolset.UI.wixext\$versionPin")) {
        & $wix extension add "WixToolset.UI.wixext/$versionPin"
        if ($LASTEXITCODE) { throw 'WiX UI extension installation failed.' }
    }
    # Use the bundled Mana Server artwork for its own desktop shortcut.
    Add-Type -AssemblyName System.Drawing
    $logo = [Drawing.Image]::FromFile($files['data\flutter_assets\assets\manaserver.png'])
    $icon = [IO.BinaryWriter]::new([IO.File]::Create("$work\ManaServer.ico"))
    try {
        $sizes = @(16, 32, 48, 64, 128, 256)
        $icon.Write([byte[]]@(0,0,1,0,$sizes.Count,0))
        $offset = 6 + 16 * $sizes.Count
        foreach ($side in $sizes) {
            $image = [Drawing.Bitmap]::new($logo, $side, $side)
            $stream = [IO.MemoryStream]::new()
            try {
                $image.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
                $dim = $side % 256
                $icon.Write([byte[]]@($dim,$dim,0,0,1,0,32,0))
                $icon.Write([int]$stream.Length)
                $icon.Write([int]$offset)
                $next = $icon.BaseStream.Position
                $icon.BaseStream.Position = $offset
                $icon.Write($stream.ToArray())
                $offset += $stream.Length
                $icon.BaseStream.Position = $next
            } finally { $image.Dispose(); $stream.Dispose() }
        }
    } finally { $icon.Dispose(); $logo.Dispose() }

    $license = (Get-Content -LiteralPath "$root\LICENSE" -Raw) -replace '\r?\n', '\par '
    [IO.File]::WriteAllText("$work\License.rtf", "{\rtf1\ansi\fs18 $license}")
    $lines = @('<Include xmlns="http://wixtoolset.org/schemas/v4/wxs">')
    $directories = @{}
    foreach ($relative in $files.Keys) {
        $id = if ($relative -eq $exe) { 'ReaderExe' } else { 'F_' + ($relative -replace '[^a-zA-Z0-9_]', '_') }
        $path = [Security.SecurityElement]::Escape($files[$relative])
        $folder = [IO.Path]::GetDirectoryName($relative)
        $sub = if ($folder) { 'Subdirectory="{0}"' -f $folder } else { '' }
        # Stable component IDs across upgrades. Per-user key paths are in
        # HKCU, so WiX cannot derive component GUIDs from the installed files.
        $key = [Text.Encoding]::UTF8.GetBytes('InfernalInsights.ManaReader/' + $relative.ToLowerInvariant())
        $guid = [guid]::new([byte[]]([Security.Cryptography.SHA256]::HashData($key)[0..15]))
        $lines += '<Component Id="C_{0}" Guid="{1}" {2}>' -f $id,$guid,$sub
        $lines += '<File Id="{0}" Source="{1}"/>' -f $id,$path
        $lines += '<RegistryValue Root="HKCU" Key="Software\Infernal Insights\Mana Reader\Installer" Name="{0}" Type="integer" Value="1" KeyPath="yes"/>' -f $id
        if ($folder -and !$directories[$folder]) {
            $lines += '<RemoveFolder Id="Remove_{0}" On="uninstall"/>' -f $id
            $directories[$folder] = $true
        }
        $lines += '</Component>'
    }
    $lines += '</Include>'
    [IO.File]::WriteAllLines("$work\Payload.wxi", [string[]]$lines)
    & $wix build "$root\windows\installer\ManaReader.wxs" -arch x64 -ext WixToolset.UI.wixext -i $work -d "Version=$Version" -d "ReaderIcon=$root\windows\runner\resources\app_icon.ico" -o $msi
    if ($LASTEXITCODE) { throw 'Could not build the installer.' }
    $hash = (Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $([IO.Path]::GetFileName($msi))" | Set-Content -LiteralPath "$msi.sha256" -Encoding ascii
    Get-Item -LiteralPath $msi
} finally {
    Pop-Location
}
