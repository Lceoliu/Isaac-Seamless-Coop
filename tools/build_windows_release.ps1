param([string]$OutDir = 'dist')
$ErrorActionPreference = 'Stop'
$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Set-Location (Split-Path $PSScriptRoot)
$paths = @()
foreach ($edition in 'repentance', 'repentance_plus') {
    $b = "out/windows-$edition"
    & cmake -S . -B $b -G Ninja '-DCMAKE_TOOLCHAIN_FILE=cmake/mingw-x86.cmake' '-DCMAKE_BUILD_TYPE=Release' '-DISAAC_LAN_BUILD_ENGINE=ON' "-DISAAC_LAN_BACKEND=$edition" '-DBUILD_TESTING=OFF'
    if ($LASTEXITCODE) {
        exit $LASTEXITCODE
    }
    & cmake --build $b --parallel 4 --target isaac_lan_probe isaac_lan_loader isaac_lan_check
    if ($LASTEXITCODE) {
        exit $LASTEXITCODE
    }
    $paths += '--build', $b
}
& python netfix/tools/package.py @paths --output $OutDir
if ($LASTEXITCODE) {
    exit $LASTEXITCODE
}
$name = ((Get-Content -Encoding UTF8 netfix/PRODUCT | Select-String '^package = (.+)$').Matches.Groups[1].Value)
$stem = "$name-v$((Get-Content -Encoding UTF8 VERSION).Trim())-windows-x86"
& python tools/build_setup.py (Join-Path $OutDir "$stem.zip")
exit $LASTEXITCODE
