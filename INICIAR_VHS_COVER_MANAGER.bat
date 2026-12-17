@echo off
setlocal
title VHS COVER MANAGER 2.2
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0VHS_COVER_MANAGER.ps1" %*
if errorlevel 1 (
  echo.
  echo Se produjo un error al iniciar VHS COVER MANAGER.
  pause
)
