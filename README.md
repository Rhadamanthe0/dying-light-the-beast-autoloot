# Better AutoLoot: Dying Light: The Beast

Source version **1.4.2**. Automatically loot eligible corpses, ground items, inventory weapons, leftover loot bags and supported plant/container mechanisms within **2 metres**, with a **100 ms target interval**. No aiming or interaction key required.

Runs invisibly in the background, checks for the game every **10 seconds**, and stops looting when the game closes.

## Install or update

1. Close the game.
2. Download the setup EXE from [the latest release](https://github.com/Rhadamanthe0/dying-light-the-beast-autoloot/releases/latest) or the mod's Nexus Files tab.
3. Run setup (it takes under a minute), then launch the game.
4. Look for the AutoLoot icon in the notification area, at the bottom right of the taskbar (click **^** if it is hidden). Hover or click it to see whether AutoLoot is running.

**No Python installation or Internet connection is needed during setup.** Everything is included. The download can be deleted afterward.

Installs for your Windows account in `%LOCALAPPDATA%\Programs\Better AutoLoot` by default. You can choose another empty, dedicated folder; keep it outside the game folder. The watcher starts automatically after installation and at Windows sign-in. Updates preserve an existing pause.

## Automatic updates

At Windows sign-in, the watcher checks GitHub for a newer stable release, then checks again every 24 hours while it runs. Internet access is needed for these checks and downloads. A failed check is retried after 5 minutes, then every hour until it succeeds, without interrupting collection.

An update is installed silently after the game closes. The downloaded installer must match a release manifest signed by the mod's pinned update key. Once an update is installed, its downloaded installer is deleted at a later check. Updates preserve a manual pause and the installation folder. Unsupported game updates still require a qualified compatibility profile.

## Status, start with Windows, quit, uninstall

- **Notification-area icon**: shows the status. Its menu has **Resume** (only while paused), **Start with Windows** (tick or untick), **Open log folder** and **Quit**.
- **Start menu → Better AutoLoot** starts it again after **Quit**.
- **Quit** stops looting until you start it again or, if **Start with Windows** is ticked, until the next Windows sign-in. Updates keep your **Start with Windows** choice.
- Uninstall through **Windows Settings → Apps → Better AutoLoot**.

## Compatibility

- Windows 10/11 x64; run the game and mod under the same account and privilege level.
- Supports the exact Steam builds listed below. Unknown game/DLL fingerprints are refused; an update requires a new qualified profile.
- Uses the engine's inventory eligibility checks. Does not swap weapons, unlock containers or perform separate opening steps.
- Collects supported ground weapons without type, rarity or quality filters. Individual pickups marked by the engine as opportunity weapons (such as the tested pitchfork) are left in place.
- Harvests plants using the supported ready-to-take container mechanism; no plant-name list is needed.
- No wall visibility check: nearby loot can pass through thin walls. Pauses, slow frames and large groups can delay the 100 ms target.
- The 100 ms interval remains a target. Startup at Windows sign-in remains unverified. Pause/menu/death behavior and **co-op remain unverified in game**. Multiple-item corpse/container payloads have not been individually qualified for opportunity-weapon exclusion.

| Steam executable | Steam build | In-game evidence |
| --- | --- | --- |
| **1.7.1.0na** | **25361591** | Earlier checks confirmed lavender, chamomile, a common C515 carbine, a military axe and leftover loot bags. An opportunity pitchfork remained untouched. |
| **1.8.1.0na** | **26402545** | Corpses were collected without aiming or pressing an interaction key, including on approach at a measured **1.92255 m**. Retrieving **Poinçonneuse** increased weapon inventory from **7 to 8 of 16** slots. Runtime counters recorded **three emptied loot bags**; the user confirmed pickup and also confirmed automatic collection of ground objects. |

Individual ground-item types and other plant and container mechanisms on 1.8.1 rely on the existing guarded paths and local tests; they have not been separately verified in game on that version. Full-inventory, weapon-swap and opportunity-weapon refusals are retained and covered by local tests. A full-inventory trial was not repeated in game on 1.8.1. Legendary weapons have not been individually verified on either version.

For the next game update, follow the [profile qualification procedure](tools/DIAGNOSTIC.md#qualifying-a-new-game-build).

## Troubleshooting

**Is AutoLoot running?** Hover or click the AutoLoot icon in the notification area (bottom right of the taskbar; click **^** if it is hidden). No icon means it is not running: start it from **Start menu → Better AutoLoot**. The icon shows one of:

| Status | Meaning | What to do |
| --- | --- | --- |
| Waiting for the game | Running; the game is not open | Launch the game |
| Game detected, waiting for a loaded save | The game is open but no save is loaded yet | Load a save and move around for up to 10 seconds |
| Active: looting within 2 m | Looting | Nothing |
| Paused | Looting paused (for example during an update) | Wait for the update to finish; otherwise choose **Resume** in the icon menu |
| Game version not supported (warning icon and notification) | Your game build is not supported by this release (for example a newer patch, or a non-Steam copy) | Wait for a mod update; check the mod page |

Other problems:

- **Setup failed**: the reason is in `evidence\Configure-AutoLoot.log` in the installation folder (`%LOCALAPPDATA%\Programs\Better AutoLoot` by default).
- **Steam library not found**: copy `autoloot.local.example.json` to `autoloot.local.json` in the installation folder and set `game_path` to the game's installation folder (the one containing `ph_ft`).
- **Run the game and AutoLoot under the same Windows account**, without running the game as administrator.
- If a pause or shutdown times out, wait a few seconds before retrying; pending game calls must finish.

<details>
<summary>Building and publishing releases</summary>

From a Windows source checkout with the build dependencies installed:

```powershell
python tools/build_installer.py --stage-only
python tools/build_installer.py --iscc "C:\path\to\ISCC.exe"
```

Both commands stage a fresh embedded runtime and run the native fixture separately for both game profiles. `--stage-only` stops before installer compilation. Neither command installs or starts AutoLoot. Build reports are saved under `.build/reports`; the full build produces `dist/BetterAutoLoot-Setup-1.4.2.exe`. The native fixture runs only at build time and in CI; neither setup nor the mod re-runs or requires it on the player's computer.

The release workflow requires the repository secret `AUTOLOOT_UPDATE_SIGNING_KEY` to sign the update manifest. Keep that private key outside the source tree. Update `VERSION` in `tools/mod_version.py`, commit, and push the matching `vMAJOR.MINOR.PATCH` tag. GitHub builds, tests, signs and publishes the installer automatically, in three separate jobs:

- `build` produces the installer and never receives the signing key.
- `sign` is the only job that receives the key. It runs no build tool and no pip.
- `publish` uploads every file to a draft release, then publishes it.

If a run fails before publication, re-run its failed jobs. Files of a published release are never replaced: publish a higher version instead.

Actions are pinned by commit, and Python packages by SHA256 in `requirements-build.txt`. When you change a package version, update `requirements.txt`, `requirements-build.txt` and `PACKAGES` in `tools/build_installer.py` together.

All workflows run on GitHub-hosted runners (`windows-2025-vs2026` for the Windows jobs, `ubuntu-24.04` for publication).
</details>
