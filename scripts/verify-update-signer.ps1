param(
    [Parameter(Mandatory)][string]$Apk,
    [Parameter(Mandatory)][string]$Tool
)
$ErrorActionPreference = 'Stop'
$absoluteApk = (Resolve-Path $Apk).Path
$verification = & $Tool verify --print-certs --min-sdk-version 24 $absoluteApk
if ($LASTEXITCODE -ne 0) { throw 'Android rechazó la firma de la APK.' }

# Fingerprint verified against the delivered MU KABRA V19 and V20 APKs.
$expected = '77982be5d7e5785c5036bd229eaf3c68788d6ad4482bc02d3c009a2e82189205'
$certificate = $verification | Select-String '^Signer #1 certificate SHA-256 digest: ([0-9a-fA-F]+)$'
if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or !$certificate -or
    $certificate.Matches[0].Groups[1].Value -ine $expected) {
    throw 'La APK no coincide con el certificado de la instalación anterior.'
}
Write-Host 'APK firmada con el certificado esperado para actualizar.'
