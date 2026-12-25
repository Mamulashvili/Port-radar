<img src="assets/logo.png" width="112" alt="Port Radar logo">

# Port Radar

A live board of your local sites, on the macOS desktop. Each card shows the real page, and turns into the error when the site breaks.

## Run it

    scripts/bundle.sh
    open "dist/Port Radar.app"

Needs macOS 14 or later, and Xcode to build. The app has no Dock icon: look for the cards icon in the menu bar.

## What it does

- Finds dev servers every 2 seconds and names them by project and git branch.
- Shows a sharp preview of each page, retaken whenever your code changes.
- Shows Vite and Next.js errors with the file and line. **Open file** opens your editor there.
- Shows "Error 500" for any other server whose home page fails.
- **Stop** asks the whole server to quit, including `npm run dev`. If it refuses, you choose whether to force it.
- **Start** runs a stopped site's command again. Output goes to `~/Library/Logs/PortRadar`.
- Drag the board anywhere. Right-click a card to preview a different page, hide it, or open its log.

## Good to know

- Taking a preview loads the page like a browser tab does, so page scripts run. Cookies are not kept, and the page cannot navigate off this Mac.
- Previews are signed out, so a site behind a login shows its sign-in page.
- Start commands are saved in `~/Library/Application Support/PortRadar/sites.json`, readable only by you.
- Nothing is sent anywhere.
- It cannot run in the App Sandbox, so it cannot be sold in the Mac App Store. Sharing a build needs a Developer ID and notarization.

## Performance

Previews are photos, not live pages. One hidden browser takes them in turn when source files change, then closes. While nothing changes, no page is open.

| Two real Next.js sites, idle | Memory | CPU of one core |
|---|---|---|
| Live previews (first version) | 1,009 to 1,307 MB | 8 to 38% |
| Photos (now) | 30 MB | under 2% |

Measure it yourself while the app runs: `scripts/measure.sh`

## Code

- `Sources/PortRadarCore`: scanning, project names, stop and start, error parsing. No UI.
- `Sources/PortRadar`: the board, previews and menu.
- `swift test` runs the engine tests.
- `scripts/icon.sh` rebuilds the app icon from `assets/logo.svg`.
