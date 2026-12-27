# aimbot

Universal aimbot add-on for the `kirty65/gui-library` glass UI. Separate repo from the GUI library — this repo only holds the aimbot.

## Load

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/aimbot/main/aimbot.lua"))()
```

`aimbot.lua` fetches the library from `https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua` (read-only load), opens an **Aimbot** window and builds the tab.

## How it works

No game-specific offsets. Reads live characters, Humanoids and the active Camera every frame, so respawns, team changes and new players are picked up without a reset.

- **Activation** — `Hold key` (default, key `MB2` / right mouse), `Toggle key`, or `Always` while enabled. Click the key chip on the Enable row, press a key (or MB2), Backspace clears, Escape cancels.
- **Target mode** — `FOV`: nearest target to the crosshair inside the FOV radius (circle drawn at screen center). `Distance`: nearest target in front of the camera within max distance, ignoring the FOV radius. Targets behind the camera are skipped in both modes.
- **Target part** — `Head`, `Body` (`UpperTorso` / `Torso` / `LowerTorso`), or `HumanoidRootPart`. Falls back through root / primary part / first BasePart when a rig is missing the named part. Dead Humanoids are skipped.
- **Aim method** — `Camera CFrame` aims by lerping the camera onto the target part from the current camera position; applied with `BindToRenderStep` at `RenderPriority.Camera + 1`, so it lands after the game camera update (works in camera-driven and shift-lock third-person games, first-person shooters). `Mouse move` calls `mousemoverel` toward the target for cursor-driven games when the executor exposes it (falls back to no-op with a notify if missing).
- **Smoothness** — 1 = snap, higher = slower glide. Frame-rate independent (`alpha = clamp(dt * 60 / smooth)`).
- **Team check** — same signature system as the ESP: `Player.Team` object, team attributes on Player / Character (`Team`, `TeamId`, `TeamName`, `TeamColor`, `TeamColorName`, `Side`, `Faction`, `Allegiance`), team `ValueBase` objects under Player / Character or one Folder/Configuration (`leaderstats`), and non-default `Player.TeamColor`. Cached for 0.5 s.
- **Target NPCs** — tracks up to the nearest 24 non-player Humanoid NPCs via bounded BFS (400 nodes, every 2 s).
- **Wall check** — optional `workspace:Raycast` from camera to target with all player characters and tracked NPCs excluded from the filter; a hit (world geometry) skips that target. Off by default.
- **FOV circle** — `Drawing.new("Circle")` when available, otherwise a ScreenGui circle frame fallback. Visible while the aimbot is enabled; toggle under Show FOV circle.

## Perf

- Target parts resolved live per candidate; no per-frame allocations beyond the candidate loop.
- Team signatures cached 0.5 s per player.
- NPC scan throttled (2 s) with instance budget and nearest cap.
- FOV circle uses dirty-checked Position / Radius / Visible writes.
- Render callback unbound and all connections / drawings / fallback GUI cleaned up on `Library:Unload()`.
