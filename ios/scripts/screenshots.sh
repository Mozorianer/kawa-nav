#!/bin/bash
# Takes the app's screenshots on a simulator, from the build in build/, into screenshots/. With "true" the ones
# for the App Store, in each of its languages, into screenshots/store/<language>/.
set -eo pipefail
store=$1
# simctl hangs now and then on these runners: no single call may take the whole job
within() { perl -e 'alarm shift; exec @ARGV' "$@"; }
app=build/Build/Products/Debug-iphonesimulator/KawaNav.app
id=io.github.darthbob.kawanav
# the App Store wants the pictures of the largest iPhone; they are drawn smaller there on the others
kind=$([ "$store" = true ] && echo 'iPhone 1[67] Pro Max \(' || echo 'iPhone 1[67] Pro \(')
sim=$(xcrun simctl list devices available | grep -m1 -E "$kind" | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
xcrun simctl status_bar "$sim" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl install "$sim" "$app"
xcrun simctl privacy "$sim" grant location "$id"
xcrun simctl location "$sim" set 47.6560,11.3650

# an offline map of the Alps' edge, made here as the app makes it on the phone: the pictures show KawaNav's own map
# and its search. Without it they show Apple's
region=oberbayern
if curl -sfL --retry 3 -m 600 -o "$region.osm.pbf" "https://download.geofabrik.de/europe/germany/bayern/$region-latest.osm.pbf" &&
   swift build -c release --package-path ios/KawaNavCore --product kawamap &&
   "$(swift build -c release --package-path ios/KawaNavCore --show-bin-path)/kawamap" "$region.osm.pbf" "$region"; then
  ls -l "$region".*
  maps="$(xcrun simctl get_app_container "$sim" "$id" data)/Library/Application Support/Maps"
  mkdir -p "$maps"
  mv "$region.graph" "$region.sheet" "$maps/"
else
  echo "::warning::no offline map for the pictures"
fi
rm -f "$region.osm.pbf"

# an app that crashed shows the home screen: say so, and where
crashes() {
  local report
  sleep 5
  for report in $(ls -t ~/Library/Logs/DiagnosticReports/KawaNav*.ips 2>/dev/null); do
    echo "::error::the app crashed: $(basename "$report")"
    tail -n +2 "$report" | python3 -c 'import json, sys
r = json.load(sys.stdin)
print(r.get("exception"), r.get("asi"))
t = r["threads"][r.get("faultingThread", 0)]
for f in t["frames"][:25]: print("  ", f.get("symbol"), f.get("sourceFile"), f.get("sourceLine"))' || true
  done
}

# shot <file> <seconds to wait> <language> <arguments of the app>
shot() {
  local file=$1 wait=$2 language=$3
  shift 3
  mkdir -p "$(dirname "screenshots/$file")"
  echo "$file"
  within 60 xcrun simctl launch --terminate-running-process "$sim" "$id" -demo YES -mapConsent YES "$@" \
    -AppleLanguages "($language)" -AppleLocale "$([ "$language" = de ] && echo de_DE || echo en_GB)" || echo "::warning::$file did not start"
  sleep "$wait"
  within 60 xcrun simctl io "$sim" screenshot "screenshots/$file.png" || echo "::warning::no picture of $file"
}

if [ "$store" = true ]; then
  xcrun simctl ui "$sim" appearance dark
  # the first start also loads Apple's map
  shot store/warmup 40 de -tab 2
  rm -f screenshots/store/warmup.png
  for l in de en; do
    price=$([ $l = de ] && echo '9,99 €' || echo '€9.99')
    shot store/$l/trip 90 $l -tab 2 -demoNav trip
    shot store/$l/go 60 $l -tab 2 -demoNav go -demoTo 'Sylvensteinsee,47.5807,11.5461'
    shot store/$l/limit 45 $l -tab 2 -demoNav limit -demoTo 'Sylvensteinsee,47.5807,11.5461'
    shot store/$l/search 15 $l -tab 2 -demoSearch 'Kochel'
    shot store/$l/nearby 15 $l -tab 2 -nearby YES
    shot store/$l/plan 15 $l -tab 2 -roundTrip YES -demoTrip round -tripKind round
    shot store/$l/home 12 $l -tab 0
    shot store/$l/bike 12 $l -tab 1
    shot store/$l/ride 25 $l -tab 4 -ride YES
    shot store/$l/maps 25 $l -tab 2 -demoMaps germany
    shot store/$l/carplay 12 $l -tab 3 -carPlayOnSale YES -carPlayOwned NO -demoPrice "$price"
    shot store/$l/support 12 $l -tab 3 -settingsEnd YES -demoSupportPrice "$([ $l = de ] && echo '1,99 €' || echo '€1.99')"
  done
  crashes
  exit
fi

# everything in the dark theme, in the light one what matters most: the slow Macs take a minute a picture
for theme in dark light; do
  xcrun simctl ui "$sim" appearance $theme
  shot home-$theme 20 de -tab 0
  shot trip-$theme 90 de -tab 2 -demoNav trip
  shot limit-$theme 60 de -tab 2 -demoNav limit -demoTo 'Sylvensteinsee,47.5807,11.5461'
  shot search-$theme 20 de -tab 2 -demoSearch Kochel
  shot nearby-$theme 20 de -tab 2 -nearby YES
  shot roundtrip-$theme 20 de -tab 2 -roundTrip YES
  if [ $theme = light ]; then break; fi
  shot bike-$theme 20 de -tab 1
  shot navigation-$theme 20 de -tab 2
  shot settings-$theme 20 de -tab 3
  shot rides-$theme 20 de -tab 4
  shot ride-$theme 20 de -tab 4 -ride YES
  shot track-$theme 20 de -tab 1 -track YES
  shot gpx-$theme 60 de -tab 2 -demoNav gpx
  shot follow-$theme 60 de -tab 2 -demoNav ride
  shot edit-$theme 20 de -tab 2 -editRoute YES
  shot maps-$theme 45 de -tab 2 -demoMaps list
  shot country-$theme 45 de -tab 2 -demoMaps germany
  shot stops-$theme 20 de -tab 2 -roundTrip YES -demoTrip round -tripKind round
  shot there-$theme 20 de -tab 2 -roundTrip YES -demoTrip there -tripKind there
  shot throughstops-$theme 60 de -tab 2 -demoNav stops
done
crashes
