# ScriptBar

A macOS menu bar app to see and control my scheduled scripts: every LaunchAgent labeled `com.victor.*` in `~/Library/LaunchAgents`.

- Status dot, schedule and last exit code for each script, with an on/off switch
- On hover: run now, open the log (in Console), show in Finder, archive
- **Off** moves the plist to `~/Library/LaunchAgents/disabled/`; **Archive** (2 clicks) stops it and moves it to `archived/`, where it can be restored or deleted for good (2 clicks, the script file is always kept)
- **Add script…** writes `com.victor.<name>.plist` for a `.sh`, `.py` or `.js` file (logs in `<script dir>/logs/`)
- Open at login, on by default

## Build

Needs only the Command Line Tools (no Xcode):

```sh
./build.sh   # compiles with swiftc, installs ~/Applications/ScriptBar.app and quits the running copy
open ~/Applications/ScriptBar.app
```

Debug: `SCRIPTBAR_SNAPSHOT=/tmp/menu.png build/ScriptBar.app/Contents/MacOS/ScriptBar` renders the menu to a PNG and quits.
