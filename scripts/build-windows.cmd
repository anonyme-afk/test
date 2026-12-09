@echo off
REM Builds and tests TermuxCore on Windows.
REM
REM Swift on Windows needs two things that a plain shell does not provide:
REM the MSVC environment (for the linker and the C runtime import libraries)
REM and SDKROOT pointing at the Windows SDK that ships with the toolchain.
REM Without SDKROOT, `swift build` fails with "unable to load standard
REM library for target 'x86_64-unknown-windows-msvc'".

call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul 2>&1
if errorlevel 1 (
    echo [error] Visual Studio 2022 Build Tools with the C++ workload is required.
    exit /b 1
)

set "SWIFT_ROOT=%LOCALAPPDATA%\Programs\Swift"
set "SDKROOT=%SWIFT_ROOT%\Platforms\6.4.3\Windows.platform\Developer\SDKs\Windows.sdk"
set "PATH=%SWIFT_ROOT%\Toolchains\6.4.3+Asserts\usr\bin;%SWIFT_ROOT%\Runtimes\6.4.3\usr\bin;%PATH%"

cd /d "%~dp0.."

if "%~1"=="test" (
    swift test --parallel
) else (
    swift build --build-tests
)
