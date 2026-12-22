@echo off
rem Dubbelklicka for att installera eller uppdatera AutoFlow som backup. Windows fragar om administratorsbehorighet.
powershell -NoProfile -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoExit -NoProfile -ExecutionPolicy Bypass -File """%~dp0installera.ps1""" -Roll Backup'"
