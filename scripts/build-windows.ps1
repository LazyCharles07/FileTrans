param(
    [ValidateSet('check', 'test', 'windows')]
    [string]$Target = 'windows'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

function Invoke-BuildTool([string]$Tool) {
    & $Tool @args
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed ($LASTEXITCODE)" }
}

foreach ($tool in 'flutter', 'dart', 'cargo', 'rustc', 'cargo-expand', 'flutter_rust_bridge_codegen') {
    Get-Command $tool -ErrorAction Stop | Out-Null
}
if ($Target -eq 'check') {
    Invoke-BuildTool flutter doctor -v
    return
}

$work = Join-Path $root (".tools\windows-check-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null
Push-Location (Join-Path $root 'app')
try {
    # After flutter clean or a dependency change an existing runner may
    # request privileged symlinks. Flutter writes the plugin list first.
    $pubOutput = flutter pub get 2>&1
    if ($LASTEXITCODE -ne 0 -and
        !(($pubOutput -match 'Building with plugins requires symlink support') -and
          (Test-Path -LiteralPath '.flutter-plugins-dependencies'))) {
        $pubOutput | Out-Host
        throw 'flutter pub get failed'
    }
    if (!(Test-Path -LiteralPath 'windows')) {
        Invoke-BuildTool flutter create --no-pub --platforms=windows --org org.filetrans --project-name filetrans "$work\filetrans"
        Copy-Item -LiteralPath "$work\filetrans\windows" -Destination . -Recurse
    }
    foreach ($source in 'main.cpp', 'Runner.rc') {
        $path = "$root\app\windows\runner\$source"
        $content = [IO.File]::ReadAllText($path).Replace('"filetrans"', '"FileTrans"')
        [IO.File]::WriteAllText($path, $content)
    }
    Copy-Item -LiteralPath "$PSScriptRoot\filetrans.ico" -Destination 'windows\runner\resources\app_icon.ico' -Force

    # Flutter recognizes directory junctions as links. They work without
    # elevated privileges or changing the machine's Developer Mode setting.
    $links = 'windows\flutter\ephemeral\.plugin_symlinks'
    New-Item -ItemType Directory -Force -Path $links | Out-Null
    $plugins = (Get-Content -LiteralPath '.flutter-plugins-dependencies' -Raw -Encoding UTF8 | ConvertFrom-Json).plugins.windows
    foreach ($plugin in $plugins) {
        $link = Join-Path $links $plugin.name
        if (!(Test-Path -LiteralPath $link)) {
            New-Item -ItemType Junction -Path $link -Target $plugin.path | Out-Null
        }
    }
    # The first pub get can precede the runner. Generate its registrant
    # now that the native project and all plugin links exist.
    Invoke-BuildTool flutter pub get --offline

    Invoke-BuildTool flutter_rust_bridge_codegen generate
    Invoke-BuildTool cargo test --locked --manifest-path ..\core\Cargo.toml
    Invoke-BuildTool flutter analyze --no-pub --no-fatal-infos
    Invoke-BuildTool flutter test --no-pub
    if ($Target -eq 'test') { return }

    Invoke-BuildTool cargo build --locked --manifest-path ..\core\Cargo.toml --features bridge --release
    Invoke-BuildTool flutter build windows --release --no-pub
    $bundle = "$root\app\build\windows\x64\runner\Release"
    $targetDir = (cargo metadata --locked --manifest-path ..\core\Cargo.toml --no-deps --format-version 1 | ConvertFrom-Json).target_directory
    Copy-Item -LiteralPath "$targetDir\release\filetrans_core.dll" -Destination $bundle -Force
    foreach ($file in 'filetrans.exe', 'flutter_windows.dll', 'filetrans_core.dll', 'data\app.so') {
        if (!(Test-Path -LiteralPath "$bundle\$file")) { throw "Missing $file" }
    }
    Invoke-BuildTool dart --packages=.dart_tool/package_config.json tool/check_bridge.dart "$bundle\filetrans_core.dll" "$work\db"
    New-Item -ItemType Directory -Path "$root\dist" -Force | Out-Null
    $zip = "$root\dist\FileTrans-windows-x86_64.zip"
    Compress-Archive -Path "$bundle\*" -DestinationPath $zip -Force
    Write-Host "Built $zip"
} finally {
    Pop-Location
    if ((Resolve-Path -LiteralPath $work).Path -eq $work -and
        (Split-Path -Parent $work) -eq "$root\.tools") {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
