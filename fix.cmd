@echo off
rem Claude Ready Windows - install what is missing and upgrade the rest.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ClaudeReady.ps1" -Fix %*
