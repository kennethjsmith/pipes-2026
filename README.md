# Pipes 2026

A modern take on the classic 3D Pipes screensaver for macOS, built with SceneKit: swept bends, glowing pipe
heads with real lights, slow hue drift, clear-coat materials, bloom, depth of field and an orbiting camera.
Also here: the pipes icon and the Dock "Screen Saver" button that starts the screensaver.

![snapshot](snaps/snap1.png)

## What's here
| Path | What it is |
|---|---|
| `Pipes.swift` | The screensaver (`Pipes2026View`, a `ScreenSaverView`) |
| `Pipes 2026.saver/Contents/Info.plist` | The bundle's plist. The built binary goes in `Contents/MacOS/` (not in git) |
| `main.swift` | `PipesPreview`, a windowed preview. `--snap <dir> <secs...>` saves snapshots, like the ones in `snaps/` |
| `icon/` | The pipes icon: `icon.svg` source, the `render` tool, and the finished `Pipes.icns` |
| `dock-app/` | The two files inside `~/Applications/Screen Saver.app`, the Dock button |

Design notes: keep the classic Pipes look, with a bit of 2026 polish but nothing over the top. Watch that pipe
layouts (in the icon especially) never form a swastika shape. That happened once.

## Build and install the screensaver
Needs macOS and the Xcode command line tools (`xcode-select --install`) for `swiftc`.
```sh
swiftc -O -parse-as-library -emit-library -module-name Pipes2026 Pipes.swift \
  -framework ScreenSaver -framework SceneKit -o "Pipes 2026.saver/Contents/MacOS/Pipes2026"
codesign -f -s - "Pipes 2026.saver"
ditto "Pipes 2026.saver" ~/Library/Screen\ Savers/"Pipes 2026.saver"
```
Then pick it in System Settings → Screen Saver. If the old version keeps showing, `killall legacyScreenSaver`.

## Preview in a window
```sh
swiftc -O main.swift Pipes.swift -framework ScreenSaver -framework SceneKit -o PipesPreview
./PipesPreview                      # or: ./PipesPreview --snap snaps 3 8 15
```

## Rebuild the icon
```sh
cd icon
swiftc -O render.swift -o render    # usage: render <in.svg> <out.png> <size>
mkdir -p Pipes.iconset
for s in 16 32 128 256 512; do
  ./render icon.svg Pipes.iconset/icon_${s}x${s}.png $s
  ./render icon.svg Pipes.iconset/icon_${s}x${s}@2x.png $((s*2))
done
iconutil -c icns Pipes.iconset -o Pipes.icns
```

## Rebuild the Dock button
`Screen Saver.app` is a tiny wrapper that runs `open -b com.apple.ScreenSaver.Engine`, so it starts whichever
screensaver the account has picked.
```sh
A=~/Applications/"Screen Saver.app"/Contents
mkdir -p "$A/MacOS" "$A/Resources"
cp dock-app/Info.plist "$A/"; cp dock-app/screensaver "$A/MacOS/"; chmod +x "$A/MacOS/screensaver"
cp icon/Pipes.icns "$A/Resources/AppIcon.icns"
codesign -f -s - ~/Applications/"Screen Saver.app"
```
Drag it to the Dock. To give every account on the Mac the same button, copy it into `/Applications` instead.

## License
MIT, see [LICENSE](LICENSE).
