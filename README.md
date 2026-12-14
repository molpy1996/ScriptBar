# ScriptBar

A macOS menu bar app to see and control my scheduled scripts: every LaunchAgent labeled `com.victor.*` in `~/Library/LaunchAgents`.

- Status dot, schedule and last exit code for each script, with an on/off switch
- On hover: run now, open the log (in Console), show in Finder, archive
- **Off** moves the plist to `~/Library/LaunchAgents/disabled/`; **Archive** (2 clicks) stops it and moves it to `archived/`, where it can be restored or deleted for good (2 clicks, the script file is always kept)
- **Add script…** writes `com.victor.<name>.plist` for a `.sh`, `.py` or `.js` file (logs in `<script dir>/logs/`)
- Open at login: turned on at first launch, then the checkbox decides (an existing choice is never overridden).

## Trust boundary

ScriptBar manages only regular plist files in its own LaunchAgents folders whose filename matches their `com.victor.*` label. Use LaunchAgents and scripts you trust: enabling a job allows macOS to run its configured program as your user. This app is not a script sandbox and does not defend against another process already acting as the same user. Run Now neither enables a disabled job nor restarts a running job. An existing configuration is not replaced when a move or creation collides.

## Build

Needs only the Command Line Tools (no Xcode):

```sh
./build.sh   # compiles with swiftc, installs ~/Applications/ScriptBar.app and quits the running copy
open ~/Applications/ScriptBar.app
```

Debug: `SCRIPTBAR_SNAPSHOT=/tmp/menu.png build/ScriptBar.app/Contents/MacOS/ScriptBar` renders the menu to a PNG and quits.

## Offline policy checks

Run on macOS with Command Line Tools. This compiles only the file policy and a temporary-directory test; it does not install the app or call `launchctl`.

```sh
tmp=$(mktemp -d)
swiftc -parse-as-library Sources/ScriptBar/Agent.swift test/PolicyTests.swift -o "$tmp/policy-tests" && "$tmp/policy-tests"
```
