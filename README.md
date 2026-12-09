# Macro Runner

A macOS app that records your keystrokes, mouse clicks, drags, scrolling and pointer movement, and replays them into one specific app. The target app can stay in the background while the macro runs, so you can keep working in something else.

## Build and open

Needs macOS 13 or later and the Xcode Command Line Tools (no full Xcode).

```bash
./build.sh
```

```bash
open dist/MacroRunner.app
```

## First launch: two permissions

macOS will not let any app watch or send input until you allow it. The yellow banner in the window has a button for each:

| Permission | Why |
| --- | --- |
| **Accessibility** | to send keys and clicks to other apps |
| **Input Monitoring** | to record what you type and click |

Both are under System Settings → Privacy & Security. After turning on Input Monitoring, click **Relaunch** in the banner.

The app is signed ad hoc, so macOS ties these permissions to this exact build. If you run `./build.sh` again, remove Macro Runner from both lists (select it, press −) and allow it again.

## Use

1. Pick the app to control under **Target app**.
2. Press **Record** or ⌃⌥R. The target app comes forward; use it as normal.
3. Press ⌃⌥R again to stop. The macro is saved and appears in the sidebar.
4. Press **Play** or ⌃⌥P. Press ⌃⌥P again at any time to stop.

The two shortcuts work from any app. Clicks and typing in Macro Runner's own window are never recorded.

### Playback settings

- **Mode**
  - *In the background* sends input straight to the target app while it stays behind your other windows. Your real pointer does not move and the app you are working in keeps the keyboard.
  - *Bring app to front* activates the target and plays the macro as real system input, then returns you to the app you were in. Playback stops if you switch to another app.
- **Loop until stopped / Repeat** and **Pause between runs** control repetition.
- **Speed** plays faster or slower than recorded.
- **Replay mouse movement** can be turned off to keep only clicks, drags, scrolls and keys.
- **Follow the window if it moved** re-anchors mouse positions to the target window's current position. Positions recorded outside the window (menu bar, Dock) always stay at their screen location.

Select rows in the event list and press Delete to trim a macro. Right-click a macro in the sidebar to duplicate, export or delete it.

## What to expect in background mode

For the length of a run the target app is told it is the active app and its window is made the key window, without being brought forward. That is what lets ordinary clicks, drags, scrolling, typing and shortcuts land in an app you are not looking at. Tested this way: a plain AppKit window and Google Chrome (page clicks, typing into a text box, double and right clicks, scrolling, ⌘T and ⌘W).

- A **hidden** app or a **minimized** window cannot take clicks, so it is shown for the run (without taking focus) and hidden or minimized again afterwards.
- Some commands make an app bring itself forward, such as a new tab in a browser. When that happens Macro Runner hands the front back to the app you were in.
- While a run is in progress the target draws itself as the active window even though it is behind others.
- Apps that read the real pointer position instead of the click they are sent, which some **games** do, will not follow background clicks. For those, switch **Mode** to *Bring app to front*.
- A window on another Space or in full screen may not respond until you are on that Space.

A macro only repeats the input you recorded. It does not look at the screen, so the target app needs to be in the same state as when you recorded.

Background delivery relies on three undocumented parts of macOS event handling (two event fields and `CGEventSetWindowLocation`). If a future macOS removes them, playback falls back to plain process-targeted events, which still carry keystrokes.

## Where things are stored

Macros are JSON files in `~/Library/Application Support/MacroRunner/Macros`. Every recorded key is stored there as plain text, so do not record passwords.

## Development

```bash
swift build -c release
```

```bash
"$(swift build -c release --show-bin-path)/MacroRunner" --self-test
```

`--self-test` checks the recording clean-up, saving and loading, and how playback events are built. `--snapshot out.png` renders the window with a sample macro to an image.

To exercise the playback engine from a terminal, without touching the app bundle or its permissions, build with the `LAB` flag. That adds a `--play` command, which is never compiled into the app:

```bash
swift build -c release --build-path .build-lab -Xswiftc -DLAB
```

```bash
.build-lab/release/MacroRunner --play macro.json --pid 1234 --mode background --repeat 2
```

`Tools/InputProbe/main.swift` is a small window that logs every event it receives, with whether it considered itself active and key at the time. It is the target the engine was tested against.

| File | Role |
| --- | --- |
| `Recorder.swift` | listen-only event tap that captures input |
| `Player.swift` | timing loop that posts events to the target process |
| `BackgroundInput.swift` | makes a background app accept input: activation, key window, window-addressed events |
| `WindowFinder.swift` | finds the target app's window for position anchoring |
| `HotKeys.swift` | the two global shortcuts |
| `AppState.swift` | app state and actions |
| `Views.swift` | the window |
