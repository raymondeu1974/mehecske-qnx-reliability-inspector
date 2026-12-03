@echo off
setlocal
if "%~1"=="" (
    where qcc >nul 2>nul || (
        >&2 echo Use build.cmd "your QNX SDP directory" or run it from an initialized QNX SDP shell.
        exit /b 1
    )
) else (
    if not exist "%~1\qnxsdp-env.bat" (
        >&2 echo The specified directory does not contain qnxsdp-env.bat.
        exit /b 1
    )
    call "%~1\qnxsdp-env.bat" || exit /b 1
    @echo off
)
set "PYTHONDONTWRITEBYTECODE=1"
qcc -Vgcc_ntox86_64 -std=c11 -Wall -Wextra -Werror "%~dp0inspector-v3.c" -o "%~dp0inspector-v3" || exit /b 1
qcc -Vgcc_ntox86_64 -std=c11 -Wall -Wextra -Werror -DINSPECTOR_TEST_FIXTURES "%~dp0inspector-v3.c" -o "%~dp0inspector-v3-fixtures"
exit /b %errorlevel%
