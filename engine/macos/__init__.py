"""macOS platform layer for the Kaona Speech engine.

The engine (engine/main.py) and its helpers were written for Windows. On a Mac,
`engine/macos/run.py` replaces the Windows-only functions (engine/win32/*, the
M-Audio shield, the Win32 pill helpers) with the implementations of this package,
then starts the unchanged engine. No Windows file is modified.
"""
