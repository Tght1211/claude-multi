@echo off
rem ccm.cmd — run the PowerShell CLI from cmd.exe (use/unuse/reload need PowerShell, see init.ps1)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ccm.ps1" %*
