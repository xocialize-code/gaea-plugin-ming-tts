import GaeaPluginKit
import MingTTSPlugin

// The plugin's worker: MingTTSPlugin's definition over GPP (GaeaPluginKit). `--manifest <path>` writes manifest.json.
await GaeaPluginMain.run(mingTTSPlugin)
