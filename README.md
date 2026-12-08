# SpoofMe

Set an iPhone's location from a Mac or Windows PC. No jailbreak.

- **Teleport:** search a place or click the map, then Set location.
- **Travel:** add a start, stops and a destination. Your iPhone moves along real roads at walking, cycling, driving or any custom speed. Pause, resume or stop anytime.
- **Saved places**, live position on the map, and a setup checklist that walks people through Trust and Developer Mode.

It uses the location simulation Apple builds into iOS for developers, through [pymobiledevice3](https://github.com/doronz88/pymobiledevice3).

## Publish downloads (do this once per version)

1. Push this folder to a GitHub repository named `spoofme`.
2. On GitHub: **Releases › Draft a new release**, tag `v1.0.0`, **Publish**.
3. The **Actions** tab builds three files in about 15 minutes and attaches them to the release:
   - `SpoofMe-macOS-AppleSilicon.dmg` (M1 and newer Macs)
   - `SpoofMe-macOS-Intel.dmg`
   - `SpoofMe-Windows-Setup.exe`

Each build runs a self-test that proves the iPhone tools and map were packaged. If a build shows a red ✕, open it and copy the log.

For an update, publish a new release (`v1.0.1`, `v1.1.0`…). The website always links to the latest one.

## Run from source

```bash
pip install -r requirements.txt
python app.py            # native window
python app.py --demo     # try the whole app without an iPhone
python app.py --browser  # open in your browser instead of a window
```

iOS 17 and later need admin rights for the secure connection: the Mac app asks for your password once; on Windows the installer sets SpoofMe to run as administrator.

## What users need

- iPhone on iOS 15 or later, a data cable, and Developer Mode on (the app can make the setting appear).
- Windows: **Apple Devices** from the Microsoft Store (or iTunes) for the iPhone driver.
- Internet for map tiles, place search and road routes.

## Good to know

- Keep SpoofMe open and the iPhone connected to hold the location. Restarting the iPhone returns the real location.
- iOS marks simulated locations. Pokémon GO and some dating or banking apps check for it and may ban accounts.
- The builds aren't signed with paid certificates, so macOS and Windows show a warning the first time. The website explains how to open it. An Apple Developer account ($99/year) and a Windows code-signing certificate remove those warnings.
- pymobiledevice3 changes between releases. Every device command is in `Engine` and `list_devices` in `app.py`. If an update breaks something, pin the last working version in `requirements.txt`.
