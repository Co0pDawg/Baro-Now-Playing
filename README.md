# Now Playing

A client-side Barotrauma mod that slides in a small card whenever the main music track changes, showing the song title and which soundtrack or mod it came from.

> **Status:** Built and verified with offline tests and engine metadata checks; a first run in game worked. **Not yet tested in multiplayer**.

## What it does

- Watches the game's main background music track (slots 2 to 6, such as biome noise loops and intensity layers, are ignored).
- Slides a compact HUD card in from the nearest side edge when a new song starts, holds it for a few seconds, and slides it back out.
- Waits at the start of a round until one song has played for about 11 seconds, because the game may start a few songs before it settles.
- Works in the multiplayer lobby, in a round (also while paused) and in the editors, and never takes a mouse click.
- **Not in the main menu or on loading screens:** Lua For Barotrauma does not run mods in the main menu, and the game does not update its HUD while loading.
- Formats track names cleanly from the music file name (strips extensions, replaces underscores with spaces, removes leading `Layer <n> - ` prefixes) and shows **Barotrauma soundtrack** for vanilla tracks or the mod's package name for modded music.
- Hides automatically and pauses its timer whenever the HUD is disabled (`GUI.DisableHUD`).

## Install

1. Subscribe to and enable **Lua For Barotrauma** (LuaCs).
2. Copy (or link) the `NowPlaying` folder into `<Barotrauma install>\LocalMods\NowPlaying`.
3. In Barotrauma, open **Settings → Mods**, enable **Lua For Barotrauma** and **Now Playing**, and apply.

## Settings

In **Settings → Mods → Now Playing** (read live while playing):

| Setting | Values | Default |
|---|---|---|
| Card corner (`Corner`) | `TopRight`, `TopLeft`, `BottomLeft`, `BottomRight` | `TopRight` |
| Display seconds (`Seconds`) | `2` to `30` | `5` |
| Always show (`AlwaysShow`) | On / off | Off |

## Requirements

- Barotrauma **1.15.41.0**.
- **Lua For Barotrauma** (LuaCs), enabled.
- **Client-side only:** runs only on your client and changes nothing on the server. In multiplayer, LuaCs loads client mods listed by the server (not yet tested in multiplayer).

## Troubleshooting

Open the console with **F3**. On the first song shown, the mod prints one line: `[Now Playing] <title> (<source>)`. If the mod cannot reach the game's music or HUD when it loads, it says so and stays off. If updating the card fails 10 times in a row, it logs the error, hides the card and logs that it is off. Either way it stays off until Lua is reloaded (`cl_reloadlua`).

## Testing

See `TESTING.md` for the offline verification commands and the in-game checklist.

## License

MIT, see `LICENSE`.
