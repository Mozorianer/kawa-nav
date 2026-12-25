# Request for the CarPlay navigation entitlement

Texts to copy into Apple's form at <https://developer.apple.com/contact/carplay/>. The form's fields change
now and then; the sections below cover what such a request has to explain. Fill in the parts in
[brackets]. Ask for one category only: **Navigation**.

## Before sending it

- [ ] Register your own bundle identifier in the developer account and set it in `ios/project.yml`
      (`PRODUCT_BUNDLE_IDENTIFIER`). The entitlement is tied to the account and used with that app.
- [ ] Ride with the app on an iPhone at least once, so that every statement below is true.
- [ ] Settle the licence, if the app is to be on the App Store: KawaNav is under the GPL v3, and its
      copyright holders (see the main README) have to agree to a release there. State the plan honestly in the form.
- [ ] Have a privacy policy at a public address, and pictures of the app.

## App name

KawaNav

## Category

Navigation (turn-by-turn). Entitlement: `com.apple.developer.carplay-maps`

## Short description

KawaNav is a turn-by-turn navigation app for motorcyclists. It plans routes and round trips, on the phone with offline
OpenStreetMap data or with MapKit, warns of hazards on the road ahead, follows routes
imported as GPX files from motorcycle route planners, speaks the directions, and sends the next turn to the
instrument panel of compatible motorcycles over Bluetooth LE.

## What the app does on CarPlay

KawaNav uses the CarPlay framework's navigation templates (`CPMapTemplate`, `CPNavigationSession`,
`CPListTemplate`, `CPSearchTemplate`):

- The map with the rider's position and the active route. The base view draws the map only.
- Turn-by-turn guidance with a maneuver symbol, the instruction, the distance to the next turn and the
  remaining distance and time.
- Destinations: recent places, imported GPX routes and a search, followed by a trip preview.
- Round trips from the current position, and guidance without a destination (road ahead only).
- Navigation alerts for sharp bends and road hazards (gravel, level crossings, falling rocks).
- Petrol stations nearby as a stop on the way, offered when the vehicle reports low fuel.
- Buttons for centring, zooming and panning the map.
- A list with the vehicle values that matter for the trip: range, coolant temperature, battery, odometer.

Everything needed for a ride can be done on the CarPlay screen. The iPhone is needed once, at first start,
for the permissions and to agree to the use of Apple's map services.

## Why it needs CarPlay

Motorcyclists increasingly ride with CarPlay displays on the handlebar, while the phone stays in a pocket.
Without CarPlay the rider would have to operate the phone. CarPlay offers large, glove-friendly
controls, and guidance that stays in view.

The routes riders want are often not the fastest ones. They plan winding roads in a planner and export them as GPX.
KawaNav guides along exactly that line and leads back to it after a detour.

## Map data and routing

Map display and search: MapKit (`MKMapView`, `MKLocalSearch`). Routes: the app's own router on OpenStreetMap data the rider
has loaded for offline use (© OpenStreetMap contributors), else `MKDirections`.

## Audio

Spoken directions with `AVSpeechSynthesizer`. The audio session uses the `voicePrompt` mode, lowers other audio
for the length of a prompt and is deactivated afterwards. Prompts can be switched off. The app plays no other audio.

## Background modes

- `location`: guidance and recording of the ride while the phone is locked
- `bluetooth-central`: connection to the motorcycle's instrument panel
- `audio`: spoken directions

## Privacy

No account, no advertising, no analytics, no server of our own. Rides, routes and vehicle data stay on the
iPhone. Searches, positions and routes go to Apple's map services only after the rider has agreed to it.

## Distribution

[For example: first for my own devices and a TestFlight group; App Store release planned for … / open source at
https://github.com/…]

## Affiliation

KawaNav is an independent project, not affiliated with or endorsed by Kawasaki.
