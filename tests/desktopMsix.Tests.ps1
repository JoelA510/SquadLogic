# Run against the retained installed payload on a Windows SDK machine.
param([Parameter(Mandatory)][string]$BundleDirectory)
$ErrorActionPreference = 'Stop'
$builder = Join-Path $PSScriptRoot '../scripts/desktop/build-msix.ps1'
$work = New-Item -ItemType Directory -Path (Join-Path $env:TEMP "squadlogic-msix-$([guid]::NewGuid())")
$identity = Join-Path $work 'test.json'
$fields = @{
    Name = 'Example.SquadLogic'
    Publisher = 'CN=11111111-2222-3333-4444-555555555555'
    PublisherDisplayName = 'Example & Test'
}
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
$hash = (Get-FileHash -LiteralPath (Join-Path $BundleDirectory 'candidate-squadlogic.exe')).Hash
$params = @{
    BundleDirectory = $BundleDirectory
    IdentityFile = $identity
    ExpectedSha256 = $hash
    OutputDirectory = Join-Path $work 'output'
    TestPackage = $true
}

function Assert-PackageRejected([string]$Message) {
    try { & $builder @params }
    catch {
        if (!$_.Exception.Message.Contains($Message)) { throw }
        return
    }
    throw "Expected a rejection for $Message."
}

$params.ExpectedSha256 = ('0' * 64)
Assert-PackageRejected 'digest mismatch'
$params.ExpectedSha256 = $hash
$changed = New-Item -ItemType Directory -Path (Join-Path $work 'changed')
Copy-Item -LiteralPath (Join-Path $BundleDirectory 'receipt.json') -Destination $changed.FullName
[IO.File]::WriteAllBytes((Join-Path $changed 'candidate-squadlogic.exe'), [byte[]]@(1))
$params.BundleDirectory = $changed.FullName
Assert-PackageRejected 'digest mismatch'
$params.BundleDirectory = $BundleDirectory
if ((Get-Content (Join-Path $BundleDirectory 'receipt.json') -Raw | ConvertFrom-Json).configuration -eq 'offline-smoke') {
    $params.TestPackage = $false
    Assert-PackageRejected 'Expected an offline build'
    $params.TestPackage = $true
}
$fields.Name = '../wrong'
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
Assert-PackageRejected 'Invalid Store identity'
$fields.Name = 'Example.SquadLogic'
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
$result = & $builder @params
if ($result.Name -cne $fields.Name -or $result.Publisher -cne $fields.Publisher -or
    $result.PublisherDisplayName -cne $fields.PublisherDisplayName -or $result.ExecutableSha256 -ne $hash -or
    $result.Version -ne "$((Get-Content "$PSScriptRoot/../package.json" -Raw | ConvertFrom-Json).version).0" -or
    (Get-FileHash -LiteralPath $result.Path).Hash -ne $result.PackageSha256) {
    throw 'Unpacked identity, version or digest mismatch.'
}
Assert-PackageRejected 'already exists'
Write-Host 'MSIX pack, extraction, identity, digest, invalid input and overwrite checks passed.'
