# KawaNav for iPhone (work in progress)

A port of KawaNav to iOS, with a CarPlay screen. It talks to the dash with the same protocol as the
Android app ([docs/PROTOCOL.md](../docs/PROTOCOL.md)); the bytes on the wire are checked against the
same frames in both apps' tests.

> **State:** builds with Xcode and runs in the simulator (the [iOS workflow](../.github/workflows/ios.yml)
> checks both, and the core's tests, on every push to `main`). Not tried on a bike yet: the Bluetooth
> link, the arrows on the dash and CarPlay are untested.

## What is there

| Part | Where | State |
|---|---|---|
| Dash protocol: turn frame, status icons, read requests, connect sequence | `KawaNavCore` | ported, with the Android tests' frames |
| Frame decoders: 0x03, 0x1A, 0x20, 0x40, 0x41, 0x45, 0x4A | `KawaNavCore` | ported; 0x4B, 0x1B, 0x1D, 0x1E, 0x47, 0x48 not yet |
| Request queue (gap, timeout, three tries) | `KawaNavCore` | ported |
| What the dash shows (`DashArbiter`) | `KawaNavCore` | navigation only |
| Route → arrows, position → distance (`RouteGuide`) | `KawaNavCore` | new for iOS |
| Bluetooth link, waits for the ignition, also in the background | `KawaNav/Bike` | written, untested |
| Navigation with Apple Maps' directions, spoken, new route when you leave it | `KawaNav/Nav` | runs in the simulator, not ridden |
| Rides recorded by themselves: start, fuel stop, end, dropped link (`AutoRide`), list, track, GPX | `KawaNavCore`, `KawaNav/Rides` | new for iOS, rules tested, not ridden |
| Home, Bike, Navigation, Rides, Settings (English, German) | `KawaNav/UI` | runs in the simulator |
| Track display: engine speed with shift light, gear, speed, lean, highest values | `KawaNav/UI/TrackView.swift` | new for iOS, runs in the simulator |
| Routes from GPX files (Kurviger, Calimoto…), ridden exactly as they are (`GpxFile`, `LineRoute`) | `KawaNavCore`, `KawaNav/Nav` | new for iOS, not ridden |
| Round trips: start, length, winding or quick roads, direction, shape (`RoundTrip`) | `KawaNavCore`, `KawaNav/Nav` | new for iOS over Apple's directions, not ridden |
| Saved routes: rename, turn round, move, take out and add points on the map (`RouteEdit`), cut away pieces that go out and back, share as GPX, delete | `KawaNav/UI/RouteEditor.swift` | new for iOS |
| Gravel on a route, from OpenStreetMap, off until switched on (`Surface`) | `KawaNavCore`, `KawaNav/Nav/SurfaceCheck.swift` | new for iOS |
| CarPlay: map, route, next maneuver, imported routes, recent places, search, petrol stations, the bike's range and values | `KawaNav/CarPlay` | not tried on a CarPlay display |

Not ported: KawaNav's own offline maps and router (curvy routes), free ride (upcoming
curves), charts of the rides, the diary (refuels, battery, maintenance), settings on the
bike, speed cameras, call and mail icons, and seven of the nine languages.

## What iOS cannot do

- **Google Maps' directions.** On Android KawaNav reads Google Maps' navigation notification. iOS
  gives an app no way to read another app's notifications, so the route has to be KawaNav's own.
  Here it comes from Apple Maps' directions service (MapKit).
- **Arrows from the service.** MapKit gives each step a path and a sentence, but no maneuver type.
  The arrow is read from the sentence (`ManeuverText`, nine languages, tested with Apple's own
  sentences from real routes); where it names no maneuver, the change of course decides. Each sentence
  belongs to the end of its step's path.
- **Another navigation app's arrows.** The same goes for Kurviger and the like. Their routes can be
  opened as a GPX file instead (share → KawaNav, or Navigation → Import GPX). Apple's directions are
  asked piece by piece for the turns on that line and count only where Apple would ride the same road;
  elsewhere the line's abrupt bends give the arrows. With its turns known, the route needs no network.
- **Winding roads from the service.** Apple's directions have no such option. A round trip is asked for in
  several versions, without motorways, and the ones with the most bends are taken (`RoundTrip`); that is
  less choosy than a planner that knows the roads, such as KawaNav for Android or Kurviger.
- **The dash as a CarPlay screen.** The Kawasaki TFT is not a CarPlay display and takes only an
  arrow and a distance. The CarPlay part is for a CarPlay screen next to it (a car's, or a CarPlay
  display made for motorcycles).

MapKit needs the network and sends the search, the position and the destination to Apple. The app
asks before the first search (`NavEngine.consent`) and says so under Settings → Privacy, in line
with the rule that KawaNav sends nothing off the phone unless the rider asks for it. The gravel check
(`SurfaceCheck`) sends the route to overpass-api.de and is off until switched on where it says so.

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
with the entitlement in place. To run on a phone without it, remove the `entitlements` block from
`project.yml`. The CarPlay simulator (Xcode → I/O → External Displays → CarPlay) works without
Apple's approval.

### Distribution

KawaNav is under the GNU GPL v3. The App Store's terms add restrictions the GPL does not allow, so
publishing there needs the agreement of everyone who holds copyright in the code. Building it for
your own phone is not affected.

## Looking at the app without a bike

Started with the launch arguments `-demo YES`, the app shows sample values instead of a bike and sends
nothing (but with `-demoNav gpx` or `ride`, which asks Apple for a real route); `-tab 0`…`4` opens it on that tab, `-tab 1 -track YES` with the track display. The `iOS` workflow uses both to take a screenshot of each
tab on a simulator in both themes, uploads them as the artifact `ios-screenshots` and, for a push to
`main`, puts them on the branch `screenshots-ios` (the Android ones are on `screenshots-android`).
