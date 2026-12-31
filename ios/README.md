# KawaNav for iPhone (work in progress)

A port of KawaNav to iOS, with a CarPlay screen. It talks to the dash with the same protocol as the
Android app ([docs/PROTOCOL.md](../docs/PROTOCOL.md)); the bytes on the wire are checked against the
same frames in both apps' tests.

> **State:** builds with Xcode and runs in the simulator (the [iOS workflow](../.github/workflows/ios.yml)
> checks both, and the core's tests, on every push to `main`). On a Z900 (2026) the dash showed the
> iPhone's arrow, distance and phone battery at a standstill (2026-12-30); a whole ride is still untested.

## What is there

| Part | Where | State |
|---|---|---|
| Dash protocol: turn frame, status icons, read requests, connect sequence | `KawaNavCore` | ported, with the Android tests' frames |
| Dash test (Settings → Dash test; hidden in the App Store's copy): symbols, arrows, texts and raw bytes by hand, with a log to share (`DashLab`, `LogFile`) | `KawaNavCore`, `KawaNav/UI` | tried on a Z900 2026: arrows, voice and recording icons show, texts and notices do not |
| Frame decoders: 0x03, 0x1A, 0x20, 0x40, 0x41, 0x45, 0x4A | `KawaNavCore` | ported; 0x4B, 0x1B, 0x1D, 0x1E, 0x47, 0x48 not yet |
| Request queue (gap, timeout, three tries) | `KawaNavCore` | ported |
| What the dash shows (`DashArbiter`) | `KawaNavCore` | navigation, bends |
| Route → arrows, position → distance (`RouteGuide`) | `KawaNavCore` | new for iOS |
| Bluetooth link, waits for the ignition, also in the background | `KawaNav/Bike` | written, untested |
| Navigation on the offline map or with Apple Maps' directions, spoken with the best voice on the iPhone or one you choose, new route when you leave it, a stop for petrol on the way | `KawaNav/Nav` | runs in the simulator, not ridden |
| Rides recorded by themselves: start, fuel stop, end, dropped link (`AutoRide`), list, track, GPX | `KawaNavCore`, `KawaNav/Rides` | new for iOS, rules tested, not ridden |
| Home, Bike, Navigation, Rides, Settings (English, German) | `KawaNav/UI` | runs in the simulator |
| Track display: engine speed with shift light, gear, speed, lean, highest values | `KawaNav/UI/TrackView.swift` | new for iOS, runs in the simulator |
| Routes from GPX files (Kurviger, Calimoto…), ridden exactly as they are (`GpxFile`, `LineRoute`) | `KawaNavCore`, `KawaNav/Nav` | new for iOS, not ridden |
| Round trips: start, length, winding or quick roads, direction, shape; places they have to pass; trips to a place with a detour of so many km (`RoundTrip`, `TripStops`) | `KawaNavCore`, `KawaNav/Nav` | new for iOS on the offline map or over Apple's directions, not ridden |
| Google Maps links: a route's places read from a shared link, copied or through "Share → KawaNav", a route shared as one (`GoogleRoute`) | `KawaNavCore`, `KawaNav/Nav`, `KawaNavShare` | rules tested; the share extension is left out of the unsigned IPA |
| Saved routes: rename, turn round, move, take out and add points on the map (`RouteEdit`), cut away pieces that go out and back, share as GPX, delete | `KawaNav/UI/RouteEditor.swift` | new for iOS |
| Offline maps: a region from Geofabrik (OpenStreetMap PBF) loaded and turned into a road network on the phone (`MapImporter`, `RouteGraph`) | `KawaNavCore/Offline`, `KawaNav/Nav/OfflineMaps.swift` | ported from the Android app in a more compact form, tested with real regions |
| Router on it: quick, winding, very winding, round trips, maneuvers with the dash's arrows (`Router`, `OfflineDirections`) | `KawaNavCore/Offline` | ported, not ridden |
| KawaNav's own map, drawn on the phone from the offline maps: black and green (or light), winding roads green, unpaved ones dashed, the rider a dot (`MapSheet`, `MapPainter`) | `KawaNavCore/Offline`, `KawaNav/Map` | new for iOS |
| Search without a network: towns, streets, passes, petrol, food, workshops…, for the start, stops and destination; a point held on the map; the way home (`MapSearch`) | `KawaNavCore/Offline`, `KawaNav/Nav/NavEngine+Search.swift` | new for iOS, tested with real regions; no house numbers |
| Speed, its limit and the next one in time to ease off (`LimitAhead`), on the phone and on CarPlay | `KawaNavCore/Offline/RoadReport.swift` | rule tested, not ridden |
| What waits on the road (`RoadReport`) and when it is said (`RoadAlerts`): bends, gravel, level crossings, bumps, cattle grids, fords, animals, falling rocks, speed limits, petrol stations and the bike's range | `KawaNavCore/Offline`, `KawaNav/Nav/NavEngine+Road.swift` | bends as on Android, the rest new for iOS, not ridden |
| Just ride: all that without a destination | `KawaNav/Nav/NavEngine+Road.swift` | ported in part, not ridden |
| CarPlay: map, route, next maneuver, imported routes, recent places, search, petrol stations | `KawaNav/CarPlay` | runs on a CarPlay display |
| CarPlay dashboard: the map beside music and calendar (`CarDashboardSceneDelegate`) | `KawaNav/CarPlay` | not tried on a CarPlay display |

Not ported: charts of the rides, the diary (refuels, battery, maintenance), settings on the
bike, call and mail icons, and seven of the nine languages. Speed cameras are left out on purpose: using such a warning while riding is forbidden in Germany
(§ 23 (1c) StVO), also when it calls them something else.

## What iOS cannot do

- **Google Maps' directions.** On Android KawaNav reads Google Maps' navigation notification. iOS
  gives an app no way to read another app's notifications, so the route has to be KawaNav's own.
  Here it comes from the offline map, or where there is none from Apple Maps' directions service (MapKit).
- **Arrows from the service.** MapKit gives each step a path and a sentence, but no maneuver type.
  The arrow is read from the sentence (`ManeuverText`, nine languages, tested with Apple's own
  sentences from real routes); where it names no maneuver, the change of course decides. Each sentence
  belongs to the end of its step's path.
- **Another navigation app's arrows.** The same goes for Kurviger and the like. Their routes can be
  opened as a GPX file instead (share → KawaNav, or Navigation → Import → GPX file). Apple's directions are
  asked piece by piece for the turns on that line and count only where Apple would ride the same road;
  elsewhere the line's abrupt bends give the arrows. With its turns known, the route needs no network.
- **Winding roads from the service.** Apple's directions have no such option. Without an offline map a round
  trip is asked for in several versions, without motorways, and the one with the most bends is taken
  (`RoundTrip`). With one the router knows bends, surface and road class of every road.
- **The dash as a CarPlay screen.** The Kawasaki TFT is not a CarPlay display and takes only an
  arrow and a distance. The CarPlay part is for a CarPlay screen next to it (a car's, or a CarPlay
  display made for motorcycles).

- **The speed limit on the dash.** The turn frame has room for an arrow and a distance, nothing else.

MapKit needs the network and sends the search and, without an offline map, the position and the destination
to Apple. With an offline map the app works without it: map, search and routes are then the phone's own. The app asks before the first search (`NavEngine.consent`) and says so under Settings → Privacy, in line
with the rule that KawaNav sends nothing off the phone unless the rider asks for it. The maps
are loaded from download.geofabrik.de only after a tap where it says so.

## Offline maps

`MapImporter` reads the PBF file on several threads and writes one file per region that `RouteGraph` maps into memory:
junctions, roads with their length, bends, surface, limit and hazard, and the places on them. It keeps the road points of the
region in memory while it reads, up to twice the size of the download. So `MapCatalog` offers a country by its states and
these by their districts, and only the smallest parts are loaded; a region without parts that the phone's memory is too
small for cannot be ticked. Any number of maps is loaded one after the other, and all of them are joined where they share
OpenStreetMap junctions: Germany is 27 maps, 4.9 GB to download and some 0.7 GB on the phone.

A second look at the file writes the region's sheet (`MapSheetBuilder` → `MapSheet`): woods, water, built-up areas, railways and
simplified main roads for the map, and the names to search for. `MapPainter` says what a tile shows, in which colours; the app
draws it (`MapTiles`) over MapKit's own map, which then loads nothing. Maps loaded by an earlier version have no sheet: the app offers to load them
again. `swift run -c release --package-path ios/KawaNavCore kawamap <extract.osm.pbf> <name>` writes both files on a computer.
The sea has no colour of its own yet, only the coast.

The list of regions, `KawaNav/Resources/MapRegions.json`, comes with the app: names, borders (simplified) and the size of each
download when the list was made, shown as approximate. `python3 ios/scripts/map-regions.py` writes it anew from Geofabrik's
index, which has no sizes and is too large to read on a phone each time.

## Build

Needs a Mac with Xcode 16 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```
swift test --package-path ios/KawaNavCore   # the core's tests (macOS or Linux)
cd ios && xcodegen generate                 # writes KawaNav.xcodeproj from project.yml
open KawaNav.xcodeproj
```

In Xcode, pick your team under Signing & Capabilities, and change the bundle identifier to one of
your own. Bluetooth does not work in the simulator: the link to the bike needs an iPhone.

### CarPlay

A navigation app on CarPlay needs the entitlement `com.apple.developer.carplay-maps`. Apple grants
it on request (developer.apple.com/contact/carplay; texts for the form are in
[CARPLAY_REQUEST.md](CARPLAY_REQUEST.md)); until then the app does not install on a phone
with the entitlement in place. Once Apple has assigned it to your account:

1. developer.apple.com → Certificates, Identifiers & Profiles → Identifiers: create an App ID with a
   bundle identifier of your own, enable the CarPlay navigation capability on it and save. Apple allows
   no other CarPlay entitlement in the same app, so leave CarPlay audio and video off for this App ID.
2. Create a provisioning profile for that App ID (an older one does not hold the entitlement).
3. Put the bundle identifier (`APP_BUNDLE_ID`) and your team (`DEVELOPMENT_TEAM`) into `project.yml`, run
   `xcodegen generate` and build with that profile.

The unsigned IPA of the `ios-preview` release carries no entitlement: signed with a sideloading tool it
runs on the phone, but not on CarPlay.

CarPlay is a purchase, paid once (`CarPlayPass`, product `<bundle identifier>.carplay`), wherever the App Store
sells it. A build whose bundle identifier has no such product in the App Store has CarPlay open.

What KawaNav draws on the CarPlay map fits itself to the free part of the screen (`CarSize`; 400 × 240 points on many
motorcycle displays) and can be made smaller or larger in the settings. The panels are CarPlay's own.

By Apple's terms the CarPlay window shows a map and nothing else: no values of the bike, no media. The speed and its limit stand
at the lower edge of the map (`CarSpeedView`), from the phone's GPS; whether Apple's review sees that as part of the map is not known yet. The
turns are handed over as `CPManeuver`, so that a car can show them in its instrument cluster too.

 To run on a phone without it, remove the `entitlements` block from
`project.yml`. The CarPlay simulator (Xcode → I/O → External Displays → CarPlay) works without
Apple's approval.

### TestFlight

The `TestFlight` workflow signs the app for a developer account, with CarPlay, and uploads it to App Store
Connect; no Mac of your own is needed. It wants, besides the App ID with the CarPlay capability (above), for "Share → KawaNav" the app
group `group.<bundle identifier>` and a second App ID `<bundle identifier>.share`, both App IDs with the
capability App Groups and this group:

1. An app in App Store Connect (Apps → + → New App) with that bundle identifier.
2. An API key: App Store Connect → Users and Access → Integrations → App Store Connect API, role *Admin*
   (Apple signs in the cloud for no other role). The `.p8` file can be downloaded once.
3. In the GitHub repository, Settings → Secrets and variables → Actions:
   variables `APPLE_TEAM_ID` and `APP_BUNDLE_ID`, secrets `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY`
   (the whole text of the `.p8` file).

Every push to `main` that touches `ios/` is then uploaded; Actions → TestFlight → Run workflow does it at any
time. Until the five values are set the workflow only builds. Create an internal testing group in App Store
Connect with yourself in it: its builds need no review by Apple.

### Xcode Cloud

A second way to TestFlight, not in use yet: for when GitHub's Macs lack an Xcode that Apple asks for. Apple's
builds run `ios/ci_scripts/ci_post_clone.sh`, which writes the project; the GitHub workflow runs the same script.
To set it up, once, on a Mac with Xcode:

1. Clone the repository and write the project:
   `BUNDLE_ID=<bundle identifier> TEAM_ID=<team> ios/ci_scripts/ci_post_clone.sh`, then open `ios/KawaNav.xcodeproj`.
2. Sign in to Xcode with the developer account, then Integrate → Create Workflow, and allow access to the repository.
3. In the workflow: the environment variable `BUNDLE_ID`; the action Archive, iOS, for TestFlight (internal testing);
   the start condition by hand, as long as GitHub builds too.
4. App Store Connect → the app → Xcode Cloud → Settings → Build Number: a number well above the last TestFlight
   build, such as 1000. Apple takes each number once, and GitHub's go on counting from 100.
5. Once its build has arrived in TestFlight, start it by itself on changes to `main`, and take `push` out of
   `.github/workflows/ios-testflight.yml`.

### The App Store page

`ios/store` holds the page: texts, pictures (`kawanav-N.jpg`), price, age rating and the purchase. The workflow
"App Store texts" puts them into App Store Connect at each change and after each TestFlight build, and leaves alone
what was written there by hand. It submits nothing. The pictures are made with `ios/scripts/store-pictures.js` from the
screenshots in the folder `store/` of the branch `screenshots-ios`. By hand remain: the contact for the review with a video of the
app and a motorcycle's dash (Apple asks for one, filmed, of apps for special hardware), the
privacy questions, the rights to the content, the agreement for paid apps, and sending the version in.

### Distribution

KawaNav is under the GNU GPL v3. The App Store's terms add restrictions the GPL does not allow, so
publishing there needs the agreement of everyone who holds copyright in the code. Building it for
your own phone is not affected.

## Looking at the app without a bike

Started with the launch arguments `-demo YES`, the app shows sample values instead of a bike and sends
nothing (but with `-demoNav gpx` or `ride`, which asks Apple for a real route); `-tab 2 -demoMaps list` (or a country, `germany`) opens the offline maps; `-tab 0`…`4` opens it on that tab, `-tab 1 -track YES` with the track display. The `iOS` workflow uses both to take a screenshot of each
tab on a simulator in both themes, uploads them as the artifact `ios-screenshots` and, for a push to
`main`, puts them on the branch `screenshots-ios` (the Android ones are on `screenshots-android`).
