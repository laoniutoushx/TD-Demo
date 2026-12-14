param(
    [Parameter(Mandatory)]
    [string]$Godot,
    [int]$Jobs = 6,
    [switch]$Stage
)

$ErrorActionPreference = 'Stop'
$systemDotnet = Join-Path $env:ProgramFiles 'dotnet'
if ((Test-Path "$systemDotnet/shared/Microsoft.NETCore.App/10.0.*") -and
    (-not $env:DOTNET_ROOT -or -not (Test-Path "$env:DOTNET_ROOT/shared/Microsoft.NETCore.App/10.0.*"))) {
    $env:DOTNET_ROOT = $systemDotnet
}
$project = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
$godotExecutable = (Resolve-Path -LiteralPath $Godot).Path
$tools = Join-Path $project '.godot/native-flight-tools'
$outputDirectory = Join-Path $project '.godot/native-flight'
if ($Stage) { $outputDirectory = Join-Path $project '.godot/native-flight-stage' }
$bindings = Join-Path $tools 'godot-cpp-10.0.0-rc2'
$compilerDirectory = Join-Path $tools 'msys64/ucrt64/bin'
$scons = Join-Path $tools 'venv/Scripts/scons.exe'

foreach ($required in @($bindings, (Join-Path $compilerDirectory 'g++.exe'), $scons)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Missing native-flight build dependency: $required"
    }
}

New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
Push-Location $tools
try {
    & $godotExecutable --headless --log-file (Join-Path $tools "api-dump.log") --dump-extension-api
    if ($LASTEXITCODE -ne 0) {
        throw "Godot API export failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$previousPath = $env:PATH
$previousBindings = $env:TD_GODOT_CPP
$previousApi = $env:TD_GODOT_API
$previousLibrary = $env:TD_NATIVE_FLIGHT_LIBRARY
try {
    $env:PATH = "$compilerDirectory;$previousPath"
    $env:TD_GODOT_CPP = $bindings
    $env:TD_GODOT_API = Join-Path $tools 'extension_api.json'
    $env:TD_NATIVE_FLIGHT_LIBRARY = Join-Path $outputDirectory 'flight_step'
    $buildArguments = @(
        '-C', $PSScriptRoot, 'platform=windows', 'arch=x86_64', 'target=template_release',
        'use_mingw=yes', 'build_profile=build_profile.json', "custom_api_file=$env:TD_GODOT_API", "-j$Jobs"
    )
    & $scons @buildArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Native flight build failed with exit code $LASTEXITCODE"
    }
} finally {
    $env:PATH = $previousPath
    $env:TD_GODOT_CPP = $previousBindings
    $env:TD_GODOT_API = $previousApi
    $env:TD_NATIVE_FLIGHT_LIBRARY = $previousLibrary
}

Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'flight_step.gdextension.in') -Destination (Join-Path $outputDirectory 'flight_step.gdextension')
if ($Stage) {
    $descriptor = Join-Path $outputDirectory 'flight_step.gdextension'
    (Get-Content -LiteralPath $descriptor -Raw).Replace('native-flight/', 'native-flight-stage/') | Set-Content -LiteralPath $descriptor -Encoding utf8
}
Get-FileHash -LiteralPath (Join-Path $outputDirectory 'flight_step.dll')
