# The build image has developer runtimes that a clean end-user PC may lack.
# Inspect actual PE imports independently of whether the binary opens on this image.
param([Parameter(Mandatory)][string]$Binary)
$ErrorActionPreference = 'Stop'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Cannot locate MSVC to inspect the Windows payload.' }
$version = (Get-Content -LiteralPath (Join-Path $vs 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt') -Raw).Trim()
$dumpbin = Join-Path $vs "VC/Tools/MSVC/$version/bin/Hostx64/x64/dumpbin.exe"
$image = & $dumpbin /nologo /dependents $Binary
if ($LASTEXITCODE -ne 0) { throw 'Unable to read native Windows imports.' }
$libraries = @($image | ForEach-Object {
    if ($_ -match '^\s+([A-Za-z0-9_.-]+\.dll)\s*$') { $Matches[1].ToLowerInvariant() }
} | Sort-Object -Unique)
if (!$libraries.Count -or $libraries -notcontains 'kernel32.dll') { throw 'The native dependency check found no Windows import table.' }
$system = @('advapi32.dll','bcrypt.dll','bcryptprimitives.dll','combase.dll','comctl32.dll','comdlg32.dll','crypt32.dll',
    'dwmapi.dll','gdi32.dll','imm32.dll','kernel32.dll','ntdll.dll','ole32.dll','oleaut32.dll',
    'secur32.dll','shell32.dll','shlwapi.dll','user32.dll','winhttp.dll','ws2_32.dll')
$unknown = @($libraries | Where-Object { $_ -notin $system -and $_ -notlike 'api-ms-win-*.dll' -and $_ -notlike 'ext-ms-win-*.dll' })
if ($unknown.Count) { throw ("Native payload requires a library outside the verified Windows system imports: " + ($unknown -join ', ')) }
$libraries
