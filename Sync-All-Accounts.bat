@echo off
chcp 65001 >nul
title Sync Claude sessions between all accounts
echo Sharing Claude Code sessions between every account on this PC (no sign-in switching needed)...
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0sync-claude-sessions.ps1" -AllAccounts -OneClick
echo.
pause
