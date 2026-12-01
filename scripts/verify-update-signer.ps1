param(
    [Parameter(Mandatory)][string]$Apk,
    [Parameter(Mandatory)][string]$Tool
)
$ErrorActionPreference = 'Stop'
$absoluteApk = (Resolve-Path $Apk).Path
$verification = & $Tool verify --print-certs --min-sdk-version 24 $absoluteApk
if ($LASTEXITCODE -ne 0) { throw 'Android rechazó la firma de la APK.' }

# The public SHA-256 identifies the delivered APK signer. Configure it from
# the actual previous installer since CI/debug APKs can use a different key.
$expected = ($env:KABRA_UPDATE_CERT_SHA256 ?? '').Replace(':', '').Trim()
$certificate = $verification | Select-String '^Signer #1 certificate SHA-256 digest: ([0-9a-fA-F]+)$'
if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or !$certificate -or
    $certificate.Matches[0].Groups[1].Value -ine $expected) {
    throw 'La APK no coincide con el certificado de la instalación anterior.'
}
Write-Host 'APK firmada con el certificado esperado para actualizar.'
