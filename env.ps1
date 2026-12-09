<#
.SYNOPSIS
    Creates two portable VS Code development environments for CAN-TWAI-lab.

.DESCRIPTION
    Everything is installed into .\portable next to this script; nothing is
    installed system-wide and no registry / user PATH changes are made.

      portable\
        _downloads\            downloaded archives (safe to delete afterwards)
        vscode-esp32\          portable VS Code (C/C++, ESP-IDF extensions)
        vscode-stm32\          portable VS Code (C/C++, CMake Tools extensions)
        tools\cmake\           CMake
        tools\ninja\           Ninja
        tools\arm-gnu-toolchain\  Arm GNU Toolchain (arm-none-eabi-gcc)
        tools\python\          Python for ESP-IDF (Espressif idf-python build)
        tools\git\             MinGit
        esp-idf\               ESP-IDF source (IDF_PATH)
        espressif\             ESP-IDF tools + Python venv (IDF_TOOLS_PATH)

    Afterwards it generates two launchers next to this script:
      esp32.bat  -> opens twai_node_esp32 in vscode-esp32 with the ESP-IDF environment
      stm32.bat  -> opens can_node_stm32  in vscode-stm32 with cmake/ninja/arm-none-eabi on PATH

    The script is idempotent: re-running it skips everything that is already
    installed. Delete a folder under .\portable to force it to be reinstalled.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # Invoke-WebRequest is very slow with a progress bar in PS 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# --------------------------------------------------------------------------
# Versions / download locations
# --------------------------------------------------------------------------
$CMakeVersion  = '4.5.1'
$NinjaVersion  = '1.13.2'
$ArmGccVersion = '15.2.rel1'
$PythonVersion = '3.11.2'          # Espressif's portable Python build used by their own installer
$MinGitTag     = 'v2.56.1.windows.2'
$MinGitVersion = '2.56.1.2'
$IdfVersion    = 'v6.1.1'
# Toolchains are installed for all targets (the project itself targets esp32c6): the
# ESP-IDF VS Code extension only accepts a setup when every tool that tools.json marks
# "install: always" is present, including the Xtensa and ULP toolchains.
$IdfTargets    = 'all'

$Urls = @{
    VSCode = 'https://update.code.visualstudio.com/latest/win32-x64-archive/stable'
    CMake  = "https://github.com/Kitware/CMake/releases/download/v$CMakeVersion/cmake-$CMakeVersion-windows-x86_64.zip"
    Ninja  = "https://github.com/ninja-build/ninja/releases/download/v$NinjaVersion/ninja-win.zip"
    ArmGcc = "https://developer.arm.com/-/media/Files/downloads/gnu/$ArmGccVersion/binrel/arm-gnu-toolchain-$ArmGccVersion-mingw-w64-x86_64-arm-none-eabi.zip"
    Python = "https://dl.espressif.com/dl/idf-python/idf-python-$PythonVersion-embed-win64.zip"
    MinGit = "https://github.com/git-for-windows/git/releases/download/$MinGitTag/MinGit-$MinGitVersion-64-bit.zip"
    EspIdf = 'https://github.com/espressif/esp-idf.git'
}

$Esp32Extensions = @('ms-vscode.cpptools', 'espressif.esp-idf-extension')
$Stm32Extensions = @('ms-vscode.cpptools', 'ms-vscode.cmake-tools')

# --------------------------------------------------------------------------
# Paths
# --------------------------------------------------------------------------
$Root         = $PSScriptRoot
$Portable     = Join-Path $Root 'portable'
$Downloads    = Join-Path $Portable '_downloads'
$ToolsDir     = Join-Path $Portable 'tools'
$CMakeDir     = Join-Path $ToolsDir 'cmake'
$NinjaDir     = Join-Path $ToolsDir 'ninja'
$ArmGccDir    = Join-Path $ToolsDir 'arm-gnu-toolchain'
$PythonDir    = Join-Path $ToolsDir 'python'
$GitDir       = Join-Path $ToolsDir 'git'
$IdfPath      = Join-Path $Portable 'esp-idf'
$IdfToolsPath = Join-Path $Portable 'espressif'
$VSCodeEsp32  = Join-Path $Portable 'vscode-esp32'
$VSCodeStm32  = Join-Path $Portable 'vscode-stm32'

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
function Write-Step([string]$Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Invoke-Native {
    # Runs a native command and throws if it returns a non-zero exit code.
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$Arguments = @())
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed (exit code $LASTEXITCODE): $FilePath $($Arguments -join ' ')"
    }
}

function Get-Download {
    # Downloads $Url into the downloads folder (once) and returns the local path.
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$FileName)
    New-Item -ItemType Directory -Force -Path $Downloads | Out-Null
    $target = Join-Path $Downloads $FileName
    if (Test-Path $target) {
        Write-Host "    already downloaded: $FileName"
        return $target
    }
    $partial = "$target.part"
    if (Test-Path $partial) { Remove-Item -Force $partial }
    Write-Host "    downloading $Url"
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        & $curl.Source -L --fail --retry 3 --progress-bar -o $partial $Url
        if ($LASTEXITCODE -ne 0) { throw "Download failed: $Url" }
    } else {
        Invoke-WebRequest -Uri $Url -OutFile $partial -UseBasicParsing
    }
    Move-Item -Force $partial $target
    return $target
}

function Expand-ZipTo {
    # Extracts $Zip into $Destination. If the archive has a single top-level
    # folder, that folder is stripped so $Destination holds its contents directly.
    # Entries are written straight to their final location: moving freshly
    # extracted directories afterwards fails with "Access denied" while
    # antivirus is still scanning the new files.
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Destination)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path $Destination) { Remove-Item -Recurse -Force $Destination }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    Write-Host "    extracting $(Split-Path $Zip -Leaf)"
    $archive = [System.IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $names = @($archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
        $prefix = ''
        $top = $names[0].Split('/')[0]
        if ($names[0].Contains('/') -and -not ($names | Where-Object { -not $_.StartsWith("$top/") })) {
            $prefix = "$top/"
        }
        foreach ($entry in $archive.Entries) {
            $relative = $entry.FullName.Replace('\', '/').Substring($prefix.Length)
            if (-not $relative) { continue }
            $target = Join-Path $Destination $relative.Replace('/', '\')
            if ($relative.EndsWith('/')) {
                [void][System.IO.Directory]::CreateDirectory($target)
            } else {
                [void][System.IO.Directory]::CreateDirectory((Split-Path $target -Parent))
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
            }
        }
    } finally {
        $archive.Dispose()
    }
}

function Install-ZipTool {
    # Downloads and extracts a zip-packaged tool unless $CheckFile already exists.
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$FileName,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$CheckFile
    )
    Write-Step $Name
    # The marker is written only after a complete extraction, so an interrupted
    # run is redone on the next invocation.
    $marker = Join-Path $Destination '.portable-installed'
    if ((Test-Path $marker) -and (Test-Path $CheckFile)) {
        Write-Host "    already installed: $Destination"
        return
    }
    $zip = Get-Download -Url $Url -FileName $FileName
    Expand-ZipTo -Zip $zip -Destination $Destination
    if (-not (Test-Path $CheckFile)) { throw "$Name installation looks incomplete: $CheckFile not found" }
    Set-Content -Path $marker -Value $Url -Encoding ASCII
}

function Install-VSCodeExtensions {
    param([Parameter(Mandatory)][string]$VSCodeDir, [Parameter(Mandatory)][string[]]$Extensions)
    $codeCli = Join-Path $VSCodeDir 'bin\code.cmd'
    # (no stderr redirection on native commands: with ErrorActionPreference=Stop,
    #  Windows PowerShell 5.1 turns redirected stderr lines into terminating errors)
    $installed = @(& $codeCli --list-extensions)
    foreach ($ext in $Extensions) {
        if ($installed -contains $ext) {
            Write-Host "    extension already installed: $ext"
        } else {
            Invoke-Native $codeCli @('--install-extension', $ext)
        }
    }
}

function Write-Launcher {
    # Writes a .bat file with CRLF line endings and ASCII encoding (what cmd.exe expects).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Lines)
    [System.IO.File]::WriteAllText($Path, (($Lines -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
    Write-Host "    wrote $Path"
}

# --------------------------------------------------------------------------
# Pre-flight checks
# --------------------------------------------------------------------------
Write-Step "Setting up portable environments in $Portable"
if ($Root -match '\s') {
    throw "The path '$Root' contains spaces. ESP-IDF does not support that; move the repository to a path without spaces."
}
foreach ($project in 'twai_node_esp32', 'can_node_stm32') {
    if (-not (Test-Path (Join-Path $Root $project))) {
        Write-Warning "Project folder '$project' not found next to env.ps1; its launcher will open an empty window."
    }
}
New-Item -ItemType Directory -Force -Path $Portable, $ToolsDir | Out-Null

# --------------------------------------------------------------------------
# VS Code (two independent portable copies)
# --------------------------------------------------------------------------
foreach ($vscodeDir in $VSCodeEsp32, $VSCodeStm32) {
    Install-ZipTool -Name "VS Code ($(Split-Path $vscodeDir -Leaf))" -Url $Urls.VSCode -FileName 'vscode-win32-x64.zip' `
                    -Destination $vscodeDir -CheckFile (Join-Path $vscodeDir 'Code.exe')
    # A 'data' folder next to Code.exe switches VS Code into portable mode
    # (settings, extensions and caches all live inside it).
    New-Item -ItemType Directory -Force -Path (Join-Path $vscodeDir 'data') | Out-Null
}

# --------------------------------------------------------------------------
# Shared tools
# --------------------------------------------------------------------------
Install-ZipTool -Name "CMake $CMakeVersion" -Url $Urls.CMake -FileName "cmake-$CMakeVersion-windows-x86_64.zip" `
                -Destination $CMakeDir -CheckFile (Join-Path $CMakeDir 'bin\cmake.exe')

Install-ZipTool -Name "Ninja $NinjaVersion" -Url $Urls.Ninja -FileName "ninja-$NinjaVersion-win.zip" `
                -Destination $NinjaDir -CheckFile (Join-Path $NinjaDir 'ninja.exe')

Install-ZipTool -Name "Arm GNU Toolchain $ArmGccVersion" -Url $Urls.ArmGcc `
                -FileName "arm-gnu-toolchain-$ArmGccVersion-mingw-w64-x86_64-arm-none-eabi.zip" `
                -Destination $ArmGccDir -CheckFile (Join-Path $ArmGccDir 'bin\arm-none-eabi-gcc.exe')

Install-ZipTool -Name "Python $PythonVersion (idf-python)" -Url $Urls.Python -FileName "idf-python-$PythonVersion-embed-win64.zip" `
                -Destination $PythonDir -CheckFile (Join-Path $PythonDir 'python.exe')

Install-ZipTool -Name "MinGit $MinGitVersion" -Url $Urls.MinGit -FileName "MinGit-$MinGitVersion-64-bit.zip" `
                -Destination $GitDir -CheckFile (Join-Path $GitDir 'cmd\git.exe')

$PythonExe = Join-Path $PythonDir 'python.exe'
$GitExe    = Join-Path $GitDir 'cmd\git.exe'

# --------------------------------------------------------------------------
# ESP-IDF
# --------------------------------------------------------------------------
# Only portable tools for the rest of this script (no system Python / Git).
$env:PATH           = "$PythonDir;$PythonDir\Scripts;$GitDir\cmd;$CMakeDir\bin;$NinjaDir;$env:PATH"
$env:IDF_PATH       = $IdfPath
$env:IDF_TOOLS_PATH = $IdfToolsPath
Remove-Item Env:IDF_PYTHON_ENV_PATH -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONPATH          -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONHOME          -ErrorAction SilentlyContinue
Remove-Item Env:MSYSTEM             -ErrorAction SilentlyContinue   # set when started from Git Bash; ESP-IDF refuses to run under it

Write-Step "ESP-IDF $IdfVersion source"
if ((Test-Path $IdfPath) -and -not (Test-Path (Join-Path $IdfPath 'tools\idf.py'))) {
    Write-Host '    removing incomplete ESP-IDF checkout'
    Remove-Item -Recurse -Force $IdfPath
}
if (-not (Test-Path $IdfPath)) {
    Invoke-Native $GitExe @('-c', 'core.longpaths=true', 'clone', '--branch', $IdfVersion, '--depth', '1',
                            '--recursive', '--shallow-submodules', $Urls.EspIdf, $IdfPath)
} else {
    Write-Host "    already cloned: $IdfPath"
    # Make sure submodules are complete in case a previous run was interrupted.
    Invoke-Native $GitExe @('-C', $IdfPath, '-c', 'core.longpaths=true', 'submodule', 'update', '--init', '--recursive', '--depth', '1')
}

Write-Step "ESP-IDF tools (targets: $IdfTargets) -> $IdfToolsPath"
$idfTools = Join-Path $IdfPath 'tools\idf_tools.py'
Invoke-Native $PythonExe @($idfTools, '--idf-path', $IdfPath, 'install', "--targets=$IdfTargets")

Write-Step 'ESP-IDF Python virtual environment'
Invoke-Native $PythonExe @($idfTools, '--idf-path', $IdfPath, 'install-python-env')

# --------------------------------------------------------------------------
# VS Code extensions
# --------------------------------------------------------------------------
Write-Step 'VS Code extensions (ESP32)'
Install-VSCodeExtensions -VSCodeDir $VSCodeEsp32 -Extensions $Esp32Extensions

Write-Step 'VS Code extensions (STM32)'
Install-VSCodeExtensions -VSCodeDir $VSCodeStm32 -Extensions $Stm32Extensions

# --------------------------------------------------------------------------
# Launchers
# --------------------------------------------------------------------------
# Paths are relative to the .bat location (%~dp0) so the launchers keep working
# if the whole folder is moved (except the ESP-IDF Python venv, which stores
# absolute paths: re-run setup.bat after moving the folder).
Write-Step 'Launchers'

Write-Launcher -Path (Join-Path $Root 'esp32.bat') -Lines @(
    '@echo off'
    'rem Generated by env.ps1 - opens twai_node_esp32 in the portable ESP32 VS Code.'
    'setlocal'
    'set "ROOT=%~dp0"'
    'set "ROOT=%ROOT:~0,-1%"'
    'set "PORTABLE=%ROOT%\portable"'
    'if not exist "%PORTABLE%\vscode-esp32\Code.exe" ('
    '    echo Portable environment not found. Run setup.bat first.'
    '    pause'
    '    exit /b 1'
    ')'
    'set "IDF_PATH=%PORTABLE%\esp-idf"'
    'set "IDF_TOOLS_PATH=%PORTABLE%\espressif"'
    'set "IDF_PYTHON_ENV_PATH="'
    'set "PATH=%PORTABLE%\tools\python;%PORTABLE%\tools\python\Scripts;%PORTABLE%\tools\git\cmd;%PORTABLE%\tools\cmake\bin;%PORTABLE%\tools\ninja;%PATH%"'
    'rem Adds idf.py, the ESP toolchains and the ESP-IDF Python venv to PATH.'
    'call "%IDF_PATH%\export.bat"'
    'if not defined IDF_PYTHON_ENV_PATH ('
    '    echo.'
    '    echo ESP-IDF environment activation failed. Re-run setup.bat.'
    '    pause'
    '    exit /b 1'
    ')'
    'start "" "%PORTABLE%\vscode-esp32\Code.exe" "%ROOT%\twai_node_esp32"'
)

Write-Launcher -Path (Join-Path $Root 'stm32.bat') -Lines @(
    '@echo off'
    'rem Generated by env.ps1 - opens can_node_stm32 in the portable STM32 VS Code.'
    'setlocal'
    'set "ROOT=%~dp0"'
    'set "ROOT=%ROOT:~0,-1%"'
    'set "PORTABLE=%ROOT%\portable"'
    'if not exist "%PORTABLE%\vscode-stm32\Code.exe" ('
    '    echo Portable environment not found. Run setup.bat first.'
    '    pause'
    '    exit /b 1'
    ')'
    'set "PATH=%PORTABLE%\tools\cmake\bin;%PORTABLE%\tools\ninja;%PORTABLE%\tools\arm-gnu-toolchain\bin;%PATH%"'
    'start "" "%PORTABLE%\vscode-stm32\Code.exe" "%ROOT%\can_node_stm32"'
)

# --------------------------------------------------------------------------
# Sanity check
# --------------------------------------------------------------------------
Write-Step 'Installed tool versions'
$checks = [ordered]@{
    'cmake'             = @((Join-Path $CMakeDir 'bin\cmake.exe'), '--version')
    'ninja'             = @((Join-Path $NinjaDir 'ninja.exe'), '--version')
    'arm-none-eabi-gcc' = @((Join-Path $ArmGccDir 'bin\arm-none-eabi-gcc.exe'), '--version')
    'python'            = @($PythonExe, '--version')
    'git'               = @($GitExe, '--version')
}
foreach ($name in $checks.Keys) {
    $exe, $arg = $checks[$name]
    $first = (& $exe $arg | Select-Object -First 1)
    Write-Host ('    {0,-18} {1}' -f $name, $first)
}
Write-Host ('    {0,-18} {1}' -f 'esp-idf', $IdfVersion)

Write-Host ''
Write-Host 'Done. Use esp32.bat or stm32.bat to open the environments.' -ForegroundColor Green
