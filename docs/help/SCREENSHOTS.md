# Help page screenshots (PlowR)

`docs/help.html` is made from `PlowR/Help/HelpGuide.json` by `scripts/help_guide.py`: each topic's `shots` list names its screenshots (`file` in `docs/help/`, `alt`). This file lists them so a session on a Mac can take them in one pass. It is excluded from the website (`docs/_config.yml`).

## Retake them: one command

```bash
scripts/help_screenshots.sh
```

It retakes every scripted screenshot by driving the app through the UI tests (`PlowRUITests/HelpScreenshotTests.swift`, one test per screenshot: `test_clients_client_page` takes `clients-client-page`). It boots a simulator of its own ("PlowR Help iPhone 17", an iPhone 17 created the first time), sets light appearance and the 9:41 status bar, grants Location Always, runs the tests there through `scripts/ui_tests.sh` (the sample business, off iCloud, a new store for every screenshot), shrinks each capture into `docs/help/`, and finishes with `python3 scripts/help_guide.py` and `--check`. A full run takes about 9 minutes with a cold build.

- **One section or one screenshot:** `scripts/help_screenshots.sh routes`, or `scripts/help_screenshots.sh routes-schedule-tab` (a file name without `.jpg`). Any file-name prefix works. `--list` shows what is scripted.
- **Before committing,** look at every image it replaced. Each test checks that it reached its screen and that the screen stopped changing, not how it looks.
- It refuses to start while another `xcodebuild` is running, and exits non-zero if a screenshot was not taken (the file is then left as it was, and the failing test is named).
- The launch is off iCloud and WeatherKit (`-PlowRDemoOffline YES`), so Home shows no weather. Dates and a few times on the screens follow the day of the run.
- The site shows the version in `scripts/help_guide_published.json`: retake in the release PR, after the pin moves.
- **A new screenshot:** add a `test_<file name with underscores>` to `HelpScreenshotTests` that ends in `Shots.save("<file-name>")`. The script finds it by name.

**Scripted (21 of the guide's 22):** everything in the list below except the one under "Still manual". Two of them need the app's help, from launch arguments only a Debug build has (`DemoLaunch`):

- `clients-import-preview`: `-PlowRDemoImport YES` makes Choose a CSV File load a made-up client list instead of opening the system's file picker, which a test can't work. Reading the file and the preview are the real thing, and nothing is imported.
- `run-notify-next-client`: `-PlowRDemoCanText YES` tells the route screen the device can text, which a simulator can't, so it offers the text. Send Message is never tapped.

### Still manual

| File | Why |
| --- | --- |
| `help/run-messages-compose.jpg` | a real device only. The sheet is Apple's Messages, not PlowR's, and a simulator can't present it; a mock-up would be a picture of something PlowR doesn't draw |

`help/start-how-will-you-be-using.jpg` is no longer a screen in the app (Client Mode is hidden, so nothing shows the role question) and the guide doesn't use it: the file is left over.

## By hand (fallback)

- **Demo data:** run a Debug build on an iPhone 17 simulator with `-PlowRDemo YES` (a seeded business). Add `-PlowRDemoTab N` to open a tab (0 Home, 1 Clients, 2 Routes, 3 Documents, 4 Schedule), `-PlowRDemoRoute YES` to start the sample route, and `-PlowRDemoPro YES` for PlowR Pro. Use `-PlowRDemoNew YES` for the sign-up and setup screens. Example: `xcrun simctl launch booted Scoops.PlowR -PlowRDemo YES -PlowRDemoTab 2`.
- **Appearance:** Light (the site follows the reader's setting; light screenshots read well on both).
- **Status bar:** `xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3`
- **Capture:** `xcrun simctl io booted screenshot raw-ID.png`
- **Shrink** (keeps the page light): `sips -Z 1300 -s format jpeg -s formatOptions 80 raw-ID.png --out docs/help/ID.jpg`
- **Place it:** add `{ "file": "ID.jpg", "alt": "ALT" }` to the topic's `shots` in `PlowR/Help/HelpGuide.json`, then run `python3 scripts/help_guide.py`. Never edit `docs/help.html` itself: `HelpGuideTests` fails a page that isn't what the JSON makes.
- **Done when** every image loads and `python3 scripts/help_guide.py --check` passes. Check the page at phone width before opening the pull request.
- Show no real names, phone numbers or addresses: demo data only.

## The list


### Getting started

| File | Screen |
| --- | --- |
| `help/start-welcome-to-plowr-setup.jpg` | "Welcome to PlowR" setup |
| `help/start-what-do-you-do.jpg` | "What do you do?" |
| `help/start-home-get-started-card.jpg` | Home, Get Started card |

### Adding clients

| File | Screen |
| --- | --- |
| `help/clients-clients-tab-menu.jpg` | Clients tab, + menu |
| `help/clients-new-client-form.jpg` | "New Client" form |
| `help/clients-client-page.jpg` | client page |
| `help/clients-import-from-spreadsheet.jpg` | "Import from Spreadsheet" |
| `help/clients-import-preview.jpg` | import preview |
| `help/clients-request-link-screen.jpg` | Request Link screen |
| `help/clients-new-lead-from-a-request.jpg` | "New Lead" from a request |

### Building a route with expected services

| File | Screen |
| --- | --- |
| `help/routes-new-route-sheet.jpg` | "New Route" sheet |
| `help/routes-add-stops-client-picker.jpg` | "Add Stops" client picker |
| `help/routes-route-page.jpg` | route page |
| `help/routes-stop-sheet-expected-services.jpg` | Stop sheet, Expected Services |
| `help/routes-only-on-this-route-choice.jpg` | "Only on This Route" choice |
| `help/routes-schedule-tab.jpg` | Schedule tab |
| `help/routes-add-visit-recurrence.jpg` | "Add Visit", Recurrence |

### Running a route and texting clients

| File | Screen |
| --- | --- |
| `help/run-start-route-on-home.jpg` | "Start Route" on Home |
| `help/run-route-screen-current-stop.jpg` | route screen, current stop |
| `help/run-record-services.jpg` | "Record Services" |
| `help/run-notify-next-client.jpg` | "Notify Next Client?" |
| `help/run-messages-compose.jpg` | Messages compose |
