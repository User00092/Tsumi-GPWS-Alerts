@echo off
rem Starts the hidden GPWS sound listener used by the Tsumi GPWS script (see gpws_listener.ps1).
rem It closes on its own when GTA exits, or with "Stop Sound Listener" in the menu.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0gpws_listener.ps1"
