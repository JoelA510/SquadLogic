# The Windows 11 runner is Arm. Build the x64 app on the same disposable machine
# that installs it. No unsigned executable or signing key leaves this job.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'JoelA510/SquadLogic' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:RUNNER_ARCH -ne 'ARM64' -or !$env:RUNNER_TEMP) {
    throw 'Requires a disposable GitHub-hosted Windows 11 Arm runner.'
}
$bundle = (New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/probe").FullName
$shims = New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/squadlogic-corepack"
corepack.cmd enable --install-directory $shims.FullName npm
$env:PATH = "$($shims.FullName);$env:PATH"
$project = Get-Content package.json -Raw | ConvertFrom-Json
if ("npm@$(npm.cmd --version)" -cne $project.packageManager) { throw 'Unexpected npm version.' }
npm.cmd ci

# The Arm image can supply MSYS Perl, which cannot build the MSVC SQLCipher provider.
# Use the same portable Windows Perl verified for the direct build, scoped to this VM.
$url = 'https://github.com/StrawberryPerl/Perl-Dist-Strawberry/releases/download/SP_54231_64bit/strawberry-perl-5.42.3.1-64bit-portable.zip'
$zip = "$env:RUNNER_TEMP/perl.zip"
curl.exe --fail --location --output $zip $url
if ((Get-FileHash $zip).Hash -ne '6a081a811781c30aca51dbc036afd93092af91e3297901f02c17043795a10690') {
    throw 'Unexpected Windows Perl download.'
}
$perl = New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/strawberry"
tar.exe -xf $zip -C $perl.FullName
$env:OPENSSL_SRC_PERL = Join-Path $perl.FullName 'perl/bin/perl.exe'
& $env:OPENSSL_SRC_PERL -MLocale::Maketext::Simple -e 'exit($^O eq q(MSWin32) ? 0 : 1)'

$commit = git rev-parse HEAD
$env:SQUADLOGIC_DESKTOP_REVISION = $commit.Substring(0, 8)
$options = node --input-type=module -e @'
import { desktopBuildOptions } from './scripts/desktop/build.mjs';
import pkg from './package.json' with { type: 'json' };
console.log(JSON.stringify(desktopBuildOptions(['--offline-smoke'], {}, pkg.version, process.env.SQUADLOGIC_DESKTOP_REVISION)));
'@ | ConvertFrom-Json -AsHashtable
foreach ($item in $options.clientEnv.GetEnumerator()) {
    [Environment]::SetEnvironmentVariable($item.Key, $item.Value, 'Process')
}
$env:TAURI_CONFIG = $options.config | ConvertTo-Json -Depth 10 -Compress
$env:SQUADLOGIC_DESKTOP_VERSION = $project.version
npm.cmd run frontend:build
node scripts/desktop/check-assets.mjs
$target = 'x86_64-pc-windows-msvc'
$exe = Join-Path $bundle 'candidate-squadlogic.exe'
Push-Location src-tauri
try {
    rustup target add $target
    cargo build --release --locked --target $target --features tauri/custom-protocol
    Copy-Item -LiteralPath "target/$target/release/squadlogic.exe" -Destination $exe
} finally { Pop-Location }
@{
    configuration = 'isolated-smoke'; installedSmoke = 'pending'; commit = $commit
    tools = @{ architecture = 'x64' }
    candidate = @{ squadlogic = @{ version = $project.version; sha256 = (Get-FileHash $exe).Hash } }
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath "$bundle/receipt.json" -Encoding utf8
