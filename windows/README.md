# Exhibit Callout for Windows
The Windows version of Exhibit Callout (Windows 10 or 11, 64-bit). It works offline and makes no network connections.

## Install
Run `Exhibit-Callout-Setup-1.0.0.exe` (installs for your user only, no administrator needed), or unzip
`Exhibit-Callout-1.0.0-Windows.zip` (Extract All) and run `Exhibit Callout.exe`. The app isn't code-signed, so Windows
SmartScreen may warn: More info, then Run anyway.

## In court
1. Connect the TV or projector, press **Windows+P**, choose **Extend** (not Duplicate).
2. Turn on Do Not Disturb in Windows so notifications are held.
3. Open exhibits (Ctrl+O or drag them in). Mark each one admitted (Ctrl+Shift+A): anything not admitted stays black on the jury screen.
4. Ctrl+Shift+J opens the jury display on the second screen.

Keys are the same as on the Mac with Ctrl in place of Command (F1 lists them). Differences: Full screen is F11, thumbnails Ctrl+T,
side by side Ctrl+Alt+J, save step Ctrl+Alt+S, switch exhibits Ctrl+Tab. There is no self-updating and no automatic Do Not Disturb.
Labels, statuses and saved callouts are kept on each computer, not shared between the Mac and the PC.

## Develop
    npm install && node node_modules/electron/install.js
    npm start
    npm test        # drives the real app with synthetic exhibits; output in test-results/
    npm run dist    # builds the Windows installer and zip into dist/ (works on a Mac)
