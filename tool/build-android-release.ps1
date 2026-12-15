[CmdletBinding()]
param(
    [switch] $CreateUploadKey,
    [string] $DesktopUrl
)

$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Use this signing helper on Windows.' }

$repository = Split-Path -Parent $PSScriptRoot
$android = Join-Path $repository 'android'
$keyDirectory = Join-Path $env:LOCALAPPDATA 'Mana Reader\Signing'
$keyFile = Join-Path $keyDirectory 'android-upload.p12'
$passwordFile = Join-Path $keyDirectory 'android-upload.dpapi'
$keyAlias = 'mana-reader-upload'
$keytool = Join-Path $env:JAVA_HOME 'bin\keytool.exe'

if (!(Test-Path -LiteralPath $keytool -PathType Leaf)) {
    throw 'Point JAVA_HOME at a JDK 17 installation.'
}

if ($DesktopUrl) {
    $desktopUri = $null
    if (![Uri]::TryCreate($DesktopUrl, [UriKind]::Absolute, [ref]$desktopUri) -or
        $desktopUri.Scheme -ne 'https' -or $desktopUri.UserInfo) {
        throw 'DesktopUrl must be a public HTTPS URL.'
    }
}

$hasKey = Test-Path -LiteralPath $keyFile -PathType Leaf
$hasPassword = Test-Path -LiteralPath $passwordFile -PathType Leaf
if ($hasKey -ne $hasPassword) {
    throw 'The upload key and its encrypted password must be restored together.'
}
if (!$hasKey -and !$CreateUploadKey) {
    throw 'Restore your upload key or run this script with -CreateUploadKey for the first release.'
}

$signingNames = @(
    'MANA_ANDROID_KEYSTORE',
    'MANA_ANDROID_KEY_ALIAS',
    'MANA_ANDROID_STORE_PASSWORD',
    'MANA_ANDROID_KEY_PASSWORD',
    'MANA_ANDROID_PREVIEW'
)
$previousEnvironment = @{}
foreach ($name in $signingNames) {
    $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

try {
    if (!$hasKey) {
        [void](New-Item -ItemType Directory -Force -Path $keyDirectory)
        $randomBytes = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
        $uploadPassword = [Convert]::ToBase64String($randomBytes)
        [Array]::Clear($randomBytes)
        $env:MANA_ANDROID_STORE_PASSWORD = $uploadPassword
        $protected = ConvertTo-SecureString -String $uploadPassword -AsPlainText -Force
        $protected | ConvertFrom-SecureString | Set-Content -LiteralPath $passwordFile -NoNewline
        try {
            & $keytool -genkeypair -keystore $keyFile -storetype PKCS12 -storepass:env MANA_ANDROID_STORE_PASSWORD -alias $keyAlias -keyalg RSA -keysize 3072 -validity 10000 -dname 'CN=Mana Reader Android Upload,O=Infernal Insights'
            if ($LASTEXITCODE -ne 0) { throw 'Android upload key creation failed. Check the signing directory before retrying.' }
        } catch {
            if (!(Test-Path -LiteralPath $keyFile)) {
                Remove-Item -LiteralPath $passwordFile
            }
            throw
        }
    } else {
        $protected = Get-Content -LiteralPath $passwordFile -Raw | ConvertTo-SecureString
        $uploadPassword = [Net.NetworkCredential]::new('', $protected).Password
    }
    $env:MANA_ANDROID_KEYSTORE = $keyFile
    $env:MANA_ANDROID_KEY_ALIAS = $keyAlias
    $env:MANA_ANDROID_STORE_PASSWORD = $uploadPassword
    $env:MANA_ANDROID_KEY_PASSWORD = $uploadPassword
    [Environment]::SetEnvironmentVariable('MANA_ANDROID_PREVIEW', $null, 'Process')

    $dartDefines = @('MANA_STORE_BUILD=true')
    if ($DesktopUrl) { $dartDefines += "DESKTOP_URL=$DesktopUrl" }
    $encoded = ($dartDefines | ForEach-Object {
        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_))
    }) -join ','

    Push-Location -LiteralPath $repository
    try {
        & flutter pub get
        if ($LASTEXITCODE -ne 0) { throw 'Flutter dependency resolution failed.' }
    } finally {
        Pop-Location
    }

    if (!(Test-Path -LiteralPath (Join-Path $android 'gradlew.bat') -PathType Leaf)) {
        Push-Location -LiteralPath $repository
        try {
            $flutterDefines = $dartDefines | ForEach-Object { "--dart-define=$_" }
            & flutter build appbundle --release --no-pub @flutterDefines
            if ($LASTEXITCODE -ne 0) { throw 'Flutter could not build the initial Android bundle.' }
        } finally {
            Pop-Location
        }
    }

    Push-Location -LiteralPath $android
    try {
        & .\gradlew.bat --no-daemon ":app:bundleRelease" ":app:assembleRelease" "-Pdart-defines=$encoded"
        if ($LASTEXITCODE -ne 0) { throw 'The Android release build failed.' }
    } finally {
        Pop-Location
    }

    $output = Join-Path $repository 'build\app\outputs'
    Get-Item -LiteralPath (Join-Path $output 'bundle\release\app-release.aab'), (Join-Path $output 'flutter-apk\app-release.apk') |
        Select-Object FullName, Length
} finally {
    foreach ($name in $signingNames) {
        [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], 'Process')
    }
}
