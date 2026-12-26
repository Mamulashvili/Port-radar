<img src="assets/logo.png" width="112" alt="Port Radar logo">

# Port Radar

A live board of your local sites, on the macOS desktop. Each card shows the real page, and turns into the error when the site breaks.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/board-dark.png">
  <img src="assets/board-light.png" alt="Six cards: four running sites with previews, one stopped, and one showing a build error with its file and line">
</picture>

## Install

With [Homebrew](https://brew.sh):

    brew install --cask mamulashvili/tap/port-radar

Or by hand:

1. Download the zip from the [latest release](https://github.com/Mamulashvili/Port-radar/releases/latest) and open it.
2. Drag **Port Radar** to Applications and open it.

Needs macOS 14 or later, on Apple silicon or Intel. The app has no Dock icon: look for the radar icon in the menu bar.

## What it does

- Finds dev servers every 2 seconds, or every 6 while windows cover the board, and names them by project and git branch.
- Finds apps in Docker containers too.
- Shows a sharp preview of each page, retaken whenever your code changes.
- Shows Vite and Next.js errors with the file and line. **Open file** opens your editor there.
- Shows "Error 500" for any other server whose home page fails.
- **Stop** asks the whole server to quit, including `npm run dev`. If it refuses, you choose whether to force it.
- **Start** runs a stopped site's command again. Output goes to `~/Library/Logs/PortRadar`.
- Drag the board anywhere. Right-click a card to preview a different page, hide it, or open its log.

## Docker

Any running container that publishes a port gets a card, with the same previews and Vite or Next.js errors. It is tested with Docker Desktop. OrbStack, Colima and Rancher Desktop use the same local socket and should work, but have not been tried.

- **Name and branch** come from the folder shared with the container, or else from its Compose project.
- **Previews update when you edit code** if the container shares your folder. Otherwise it runs a copy, and changes only when you rebuild it.
- **Stop** and **Start** act on that one container. Docker gives it 10 seconds to quit, then ends it.
- **Open log** shows the container's last 1,000 lines.
- **Databases and queues**, such as Postgres and Redis, are listed in the menu under other ports.
- A container removed with `docker compose down` leaves the board, and returns when you start it again.

Port Radar talks to Docker only while one of its ports is open: when a port changes, and otherwise every 15 seconds.

## Good to know

- Taking a preview loads the page like a browser tab does, so page scripts run. Cookies are not kept, and the page cannot navigate off this Mac.
- Previews are signed out, so a site behind a login shows its sign-in page.
- Start commands are saved in `~/Library/Application Support/PortRadar/sites.json`, readable only by you.
- Nothing is sent anywhere.
- It is not in the Mac App Store. Apps there must run in Apple's sandbox, which hides every other process, so Port Radar would find nothing.

## Performance

Previews are photos, not live pages. One hidden browser takes them in turn when source files change, then closes. While nothing changes, no page is open.

| Real sites, idle | Memory | CPU of one core |
|---|---|---|
| Live previews (first version) | 1,009 to 1,307 MB | 8 to 38% |
| Photos (now) | 45 to 65 MB | 0.6 to 1.8% |

Taking a photo opens the page for a few seconds. With three real sites photographed in a row, memory peaked near 500 MB and was back to 50 MB about 15 seconds after launch. Heavier pages cost more. In a 50-second test of constant edits to a small site, the app's own memory did not grow.

Measure it yourself while the app runs: `scripts/measure.sh`

## Code

- `Sources/PortRadarCore`: scanning, project names, stop and start, error parsing. No UI.
- `Sources/PortRadar`: the board, previews and menu.
- `swift test` runs the engine tests.
- `scripts/bundle.sh` builds `dist/Port Radar.app` for your own Mac. Needs Xcode.
- `scripts/release.sh <version>` builds a signed and notarized download.
- `scripts/icon.sh` rebuilds the app icon from `assets/logo.svg`.

## License

Free to use, change and share under the [MIT License](LICENSE).
