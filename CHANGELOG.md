# Changelog

User-facing changes per App Store version. The store's "What's New" text lives in
`loci/fastlane/metadata/en-US/release_notes.txt`; App Store Connect shows it from
the second version on (fastlane skips it for the first).

## Unreleased

### Profile
- About credits GeoNames, whose town and country names the server now uses

## 1.5

### Lugarly
- Loci is now Lugarly: new name, icon, logo, launch screen and mascot. Bundle ids, the `loci://` scheme and server headers keep the old name
- `lugarly.com` links open in the app; `lociai.fyi` links still do
- The app's calendar in Apple Calendar is renamed with it, not duplicated
- The 3D mascot is off until the new character has a model

### Older saves and invites
- Opening an older save turns it into a trip, so its stops can be ticked; with no trip to show, the save opens as before
- An invite to a finished trip shows its Finished stamp

### Trips
- Trip progress (once switched on at the server): see how much of a trip you have seen, pick up where you left off with a walk over what is left, mark places you had already been to, and get a Finished stamp; a walk started from a trip's Overview now keeps its ticks
- "Mark them seen" asks first when it would finish the trip

### Settings
- Connect your AI assistant: a message to send an assistant that can add Loci itself, with Copy and "Send setup to my computer"; the key goes only into the assistant's secure prompt
- A key made from Connect your AI assistant is shown with the message to send and no setup prompt, so the key itself is never offered for pasting into a chat
- Settings row "MCP and agents" is now "Connect your AI assistant", and the screen opens with "What can it do?": three example questions and "Learn more", which opens the web guide

## 1.4

### Trips
- Trips open on the day: a map with the route, ticks, drag to reorder, and a start you choose (#130)
- Walk a trip day from its ticks; Loci asks "Done?" on arrival and never ticks by itself (#131)
- Lock a stop, Best order, and hold the map to add a point (#133)
- Fix my day: Running late, Raining, This is closed and Cut one re-plan the rest of today, with Undo (#135)
- Trip day map: "Food & sights" shows the other places your search found; add one where it costs the least walking, or start the day at a hotel
- Add to trip shows how much walking a place adds to each day, and puts it in the best spot
- AI trip edits: add places by chat, with Undo, Search instead and highlighted stops; edits show in Recents

## 1.0 (resubmitted 2026-10-20)

The 1.0 first submitted on 2026-10-01 (`9e22368`) was pulled from review and
replaced with a build of `main` that has everything below.

### Trips
- Trip Plan section: dates, a hotel per city, flight searches, Ask the planner (#73)
- Companion on a trip day: Discover opens on today, optional "Saved places nearby", Siri intents (#89)
- Trip journal with notes and photos per day; opt-in visit logging (#90)
- Trip recap story player with save-image and share-link (#82, #84, #88)
- Year in review cards, held back on the server until `RECAP_YEAR_UNLOCK_DATE` (#86)

### Taste
- Places I've been, "I've been here", remove a visit (#80, #81)
- "Not for me" on recommended places (#81)
- Match chip with "Why it fits you", "How was it?" ranking, top-10 lists (#87)
- Import places into a list from a shared link (#91)

### Friends
- Leaderboard, progress, streaks, find friends by phone and contacts (#55, #69)
- Invite from Profile; invite links don't expire; the inviter carries through sign-up (#75)
- Facebook friend finding, hidden until the Meta app is live (#71, #72)

### Boards
- Today's destination pinned above the feed; AI-generated posts carry a badge (#83)

### Under the hood
- Privacy manifest declares phone number and contacts (#70)
- ContactsUI weak-linked for Apple-silicon Macs, ITMS-90863 (#79)
- SwiftLint build phase, Periphery scan, SwiftUI review fixes (#77, #78)
- swift-algorithms (#85)
