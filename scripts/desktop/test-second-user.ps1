# Runs only inside the Windows hosted runner. The second account uses the same
# tested installers while the first account still has its installation and marker.
[CmdletBinding(DefaultParameterSetName='Prepare')]
param(
    [Parameter(Mandatory, ParameterSetName='Prepare')][string]$BundleDirectory,
    [Parameter(Mandatory, ParameterSetName='Prepare')]$Receipt,
    [Parameter(Mandatory, ParameterSetName='Prepare')][guid]$FirstMarker,
    [Parameter(Mandatory, ParameterSetName='Verify')][string]$Fixture
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
$elevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($PSCmdlet.ParameterSetName -eq 'Verify') {
    $test = Get-Content -Raw -LiteralPath $Fixture | ConvertFrom-Json
    if ($elevated -or $identity.User.Value -ne $test.secondSid -or $test.firstSid -eq $test.secondSid) {
        throw 'The independent acceptance did not start as the intended standard account.'
    }
    # Resolve the signed-in account's known folders even when the launcher inherited
    # environment variables from the runner. Never point an uninstaller at its parent.
    $env:LOCALAPPDATA = [Environment]::GetFolderPath('LocalApplicationData', 'Create')
    $env:APPDATA = [Environment]::GetFolderPath('ApplicationData', 'Create')
    $expectedProfile = (Get-ItemProperty -LiteralPath "HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion/ProfileList/$($identity.User.Value)").ProfileImagePath
    if ($env:USERPROFILE -ne $expectedProfile -or
        !([IO.Path]::GetFullPath($env:LOCALAPPDATA).StartsWith("$expectedProfile\", [StringComparison]::OrdinalIgnoreCase)) -or
        !([IO.Path]::GetFullPath($env:APPDATA).StartsWith("$expectedProfile\", [StringComparison]::OrdinalIgnoreCase)) -or
        $env:LOCALAPPDATA -eq $test.firstLocal -or $env:APPDATA -eq $test.firstRoaming) {
        throw 'The second account did not receive separate Windows profile directories.'
    }
    $env:TEMP = Join-Path $env:LOCALAPPDATA 'Temp'
    $env:TMP = $env:TEMP
    [void][IO.Directory]::CreateDirectory($env:TEMP)
    # A new standard account may never have opened its desktop or Start menu.
    foreach ($folder in @('Programs', 'DesktopDirectory')) {
        if (![Environment]::GetFolderPath($folder, 'Create')) { throw "Missing Windows known folder: $folder." }
    }
    $env:PATH = "$($test.nodeDirectory);$env:PATH"
    $env:SQUADLOGIC_PROFILE_PROOF = "$($test.challenge)/$($identity.User.Value)"
    & (Join-Path $PSScriptRoot 'windows-pilot.ps1') -TestOnly -BundleDirectory (Split-Path $Fixture)
    return
}

if (!$elevated -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'The two-account fixture requires the disposable GitHub-hosted Windows runner.'
}
$name = 'SquadQA' + [guid]::NewGuid().ToString('N').Substring(0,10)
$shared = Join-Path ([Environment]::GetFolderPath('CommonDocuments')) $name
$created = $false
$files = @('predecessor-installer.exe','candidate-installer.exe','predecessor-squadlogic.exe','candidate-squadlogic.exe')
$fixturePath = Join-Path $shared 'fixture.json'
[void](New-Item -ItemType Directory -Path $shared)
try {
    foreach ($file in $files) {
        Copy-Item -LiteralPath (Join-Path $BundleDirectory $file) -Destination (Join-Path $shared $file)
    }
    [IO.File]::WriteAllText((Join-Path $shared 'receipt.json'), ($Receipt | ConvertTo-Json -Depth 6))
    $password = ConvertTo-SecureString ("Aa1!" + [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(36))) -AsPlainText -Force
    $user = New-LocalUser -Name $name -Password $password -Description 'Disposable SquadLogic installer acceptance'
    $created = $true
    $standardUsers = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
    if ($user.SID -notin @(Get-LocalGroupMember -SID $standardUsers | ForEach-Object SID)) {
        Add-LocalGroupMember -SID $standardUsers -Member $user
    }
    $details = @{
        challenge = [guid]::NewGuid().ToString()
        firstSid = $identity.User.Value
        secondSid = $user.SID.Value
        firstLocal = $env:LOCALAPPDATA
        firstRoaming = $env:APPDATA
        nodeDirectory = Split-Path (Get-Command node.exe).Source
    }
    [IO.File]::WriteAllText($fixturePath, ($details | ConvertTo-Json))
    $credential = [PSCredential]::new("$env:COMPUTERNAME\$name", $password)
    $arguments = '-NoLogo -NoProfile -NonInteractive -File "{0}" -Fixture "{1}"' -f $PSCommandPath,$fixturePath
    $out = Join-Path $shared 'stdout.txt'
    $err = Join-Path $shared 'stderr.txt'
    $child = Start-Process -FilePath ([Environment]::ProcessPath) -Credential $credential -LoadUserProfile -UseNewEnvironment -ArgumentList $arguments -WorkingDirectory $shared -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -WindowStyle Hidden
    if (!$child.WaitForExit(480000)) {
        $child.Kill($true)
        throw 'The second-account installer acceptance exceeded eight minutes.'
    }
    $lines = @(Get-Content -LiteralPath $out)
    $lines | Where-Object { !$_.StartsWith('SquadLogic-Profile: ') } | Write-Host
    if ($child.ExitCode -ne 0) {
        Get-Content -LiteralPath $err -Tail 16 | Write-Host
        throw "The standard account's installed acceptance exited with code $($child.ExitCode)."
    }
    & (Join-Path $PSScriptRoot 'confirm-profile-proof.ps1') -Lines $lines -Expected "$($details.challenge)/$($user.SID.Value)" -FirstMarker $FirstMarker -Receipt $Receipt
    Write-Host 'The second Windows account installed, opened and removed its own verified copies.'
} finally {
    if ($created) { Remove-LocalUser -SID $user.SID }
    foreach ($file in ($files + @('receipt.json','fixture.json','stdout.txt','stderr.txt'))) {
        $path = Join-Path $shared $file
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
    }
    Remove-Item -LiteralPath $shared
}
