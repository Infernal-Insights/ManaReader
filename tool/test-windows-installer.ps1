# Verify the built MSI without registering shortcuts or changing this PC's defaults.
[CmdletBinding()]
param([string]$Package = (Join-Path $PSScriptRoot '..\build\installer\Mana-Reader-Windows-x64.msi'))
$ErrorActionPreference = 'Stop'
$path = (Resolve-Path -LiteralPath $Package).Path
$installer = New-Object -ComObject WindowsInstaller.Installer
$db = $installer.OpenDatabase($path, 0)

function Get-MsiRecords([string]$Query) {
    $view = $db.OpenView($Query)
    $null = $view.Execute()
    try {
        while ($row = $view.Fetch()) { $row }
    } finally { $null = $view.Close() }
}

$commands = @{}
$associations = @{}
$candidates = @{}
foreach ($row in Get-MsiRecords 'SELECT `Key`, `Name`, `Value`, `Root` FROM `Registry`') {
    $key = $row.StringData(1)
    $name = $row.StringData(2)
    $value = $row.StringData(3)
    if ($row.IntegerData(4) -ne 1 -or "$key $name" -match '(?i)UserChoice|\.(zip|rar|7z|tar)\b') {
        throw "Unexpected registry entry $key $name."
    }
    if ($key -like '*\shell\open\command') {
        if ($value -cne '"[#ReaderExe]" "%1"') { throw "Invalid open command $value." }
        $commands[$key] = $value
    }
    if ($key -like '*\Capabilities\FileAssociations') { $associations[$name] = $value }
    if ($key -like '*\OpenWithProgids') { $candidates[$key] = $name }
}
foreach ($ext in 'cbz','cbr','cb7','cbt','epub','mobi','azw','azw3','fb2','djvu','djv','umd') {
    if ($associations[".$ext"] -ne "ManaReader.$ext" -or
        $candidates["Software\Classes\.$ext\OpenWithProgids"] -ne "ManaReader.$ext" -or
        !$commands["Software\Classes\ManaReader.$ext\shell\open\command"]) {
        throw "Missing registration for .$ext."
    }
}
$links = @{}
foreach ($row in Get-MsiRecords 'SELECT `Directory_`, `Name`, `Target`, `Arguments`, `WkDir` FROM `Shortcut`') {
    $name = ($row.StringData(2) -split '\|')[-1]
    if ($row.StringData(3) -ne '[#ReaderExe]' -or $row.StringData(5) -ne 'INSTALLFOLDER') {
        throw "Invalid shortcut target for $name."
    }
    $links[$row.StringData(1) + '/' + $name] = $row.StringData(4)
}
foreach ($directory in 'DesktopFolder','ProgramMenuFolder') {
    if ($links["$directory/Mana Reader"] -ne '' -or $links["$directory/Mana Server"] -ne '--manaserver') {
        throw "Missing or invalid shortcuts in $directory."
    }
}
$files = foreach ($row in Get-MsiRecords 'SELECT `FileName` FROM `File`') {
    ($row.StringData(1) -split '\|')[-1]
}
foreach ($file in 'mana_reader.exe','mana_ocr.exe','app.so','flutter_windows.dll','pdfium.dll','msvcp140.dll','vcruntime140.dll') {
    if ($files -notcontains $file) { throw "Missing $file." }
}
if ($files -match '\.(cb[zrt7]|epub|zip|7z|tar|rar|pdf|mobi|pdb|pfx|pem|key|jks|p12|log|env)$') {
    throw 'Unexpected document or development file in the installer.'
}
Write-Output "Verified $($files.Count) installer files, $($links.Count) shortcuts and $($associations.Count) file associations."
