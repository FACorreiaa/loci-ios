#!/bin/zsh
# Photographs the App Store sample screens on one simulator.
#   capture.sh <simulator udid> <iphone|ipad> <Debug loci.app> <work dir>
# Needs a Debug build: the -designPreview screens exist only there.
# Then run frame.py <work dir>, look at overview.png, and copy out/*.png to
# loci/fastlane/screenshots/en-US (not in git) for `fastlane metadata`.
set -eu
U=$1; P=$2; APP=$3; WORK=$4; B=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" $APP/Info.plist)
xcrun simctl boot $U 2>/dev/null || true; xcrun simctl bootstatus $U >/dev/null 2>&1; xcrun simctl install $U $APP
xcrun simctl ui $U appearance light; xcrun simctl status_bar $U override --time 09:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl privacy $U grant location $B
mkdir -p $WORK/raw; cd $WORK/raw
shot(){ n=$1; w=$2; loc=$3; shift 3; xcrun simctl location $U set $loc; xcrun simctl launch --terminate-running-process $U $B "$@" >/dev/null; sleep $w; xcrun simctl io $U screenshot $P-$n.png >/dev/null 2>&1; }
shot warm 3 41.8902,12.4922 -designPreview compare
shot plan 9 41.8902,12.4922 -designPreview resultsDays
shot results 7 41.8902,12.4922 -designPreview results
shot day 11 41.3870,2.1700 -designPreview liveDay -liveDayVariant storeDay
shot pick 9 41.3870,2.1700 -designPreview liveDay -liveDayVariant storePickUp
shot compare 6 41.1500,-8.6100 -designPreview compare
shot keep 9 38.7100,-9.1370 -designPreview listDetail
xcrun simctl terminate $U $B
