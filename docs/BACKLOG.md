# Lugarly for iPhone: backlog

UI/UX work that is not done. Everything else is in `docs/ios/ROADMAP.md`. IDs are stable: never renumber. Move a finished item to a **Done** section at the end, with its pull request.

## UI/UX audit (2027-01-02)

Measured against the UI rules in this repo's agent files (`e0655921` on `main`). Code was read and public pages and stored screenshots were looked at; nothing was run on a phone. Order: what blocks use or access first, then what people see, then tokens. Where a rule and `DESIGN.md` disagreed, the rule won and `DESIGN.md` was changed, so until an item here is done the code is behind the document.

| Rule | iPhone |
| --- | --- |
| Tokens only | partly |
| No starter-kit look | pass |
| Stop boxing everything | not checked |
| Cut badge and icon noise | partly |
| Typography discipline | **no** |
| Tight, specific copy | partly |
| No gratuitous gamification | partly |
| Contrast | pass |
| Native navigation | pass |
| Platform fidelity | pass |
| Safe areas and gestures | not checked |
| Ergonomics and targets | partly |
| Dynamic Type | partly |
| Glass restraint | pass |
| True dark mode | partly |
| Offline states | **no** |
| Single framework era | pass |

**Not verified visually:**

- Every screen: the repo has no screenshot goldens and no simulator was run
- Dynamic Type at 200% and accessibility sizes
- Dark appearance rendering and contrast on device
- Safe-area insets, keyboard overlap and swipe-back on carousels
- Small devices (iPhone SE width) and iPad layouts

### UIX-201 · Replace the generic "Something went wrong" alert with an offline state and a retry · L

Nearly every screen reports a failed load through one shared alert titled "Something went wrong" with only an OK button; a dropped connection gets the same alert with the system error text, no offline indicator and no retry. Only trips and the live day keep cached content and say they are offline. Read: SettingsView (ErrorAlert), SavedView, TripJournalView, BoardsHomeView. Rule: Offline states. Severity: visible.

**Evidence:** `loci/loci/Features/Settings/UI/SettingsView.swift:65`, `loci/loci/Features/Settings/UI/SettingsView.swift:86`, `loci/loci/Features/Journal/UI/TripJournalView.swift:20`, `loci/loci/Features/Saved/UI/SavedView.swift:102`. 90 matches: `git grep -nP '\.errorAlert\(' -- loci/loci`.

**Done when:** With the network off, each tab shows an offline indicator and a retry action instead of an alert, content already loaded stays on screen, and no alert title reads "Something went wrong".

### UIX-202 · Replace the mono all-caps labels and section titles with sentence-case text styles · L

The shared `lociCoordStyle` modifier sets Space Mono, upper case and 1.2 tracking, and it is used for eyebrows above titles, section headings and status lines across the app (sizes 9-11 pt). Rule: Typography discipline. Severity: visible.

**Evidence:** `loci/loci/Core/Theme/LociTheme.swift:194`, `loci/loci/Features/Packs/UI/PacksView.swift:79`, `loci/loci/Features/Trips/UI/TripPlanSection.swift:33`, `loci/loci/Features/Discover/UI/ForecastRow.swift:97`, `loci/loci/Features/Trips/UI/TripHero.swift:20`. 110 matches: `git grep -nP 'lociCoordStyle\(' -- loci/loci ':!loci/loci/Core/Theme'`.

**Done when:** `lociCoordStyle` no longer applies `.textCase(.uppercase)`, headings and labels use DM Sans styles, and Space Mono remains only on coordinates, stop numbers and codes.

### UIX-203 · Turn the streak reminder off by default and reword it without the threat of a reset · S

A local notification is scheduled for Sunday evening unless the user has switched it off, titled "Keep your N-week streak" and warning that the streak will reset. That is pressure to keep a streak, switched on without asking. Rule: No gratuitous gamification. Severity: visible.

**Evidence:** `loci/loci/Features/Progress/Services/PointsFeedback.swift:170`, `loci/loci/Features/Progress/Services/PointsFeedback.swift:180`, `loci/loci/Features/Progress/Services/PointsFeedback.swift:181`.

**Done when:** `StreakReminder.isEnabled` is false until the user turns on "Streak reminder" in settings, and the notification text does not mention losing or resetting a streak.

### UIX-204 · Enlarge the comment menu and recap close buttons to 44 pt · S

The comment actions menu has a 28x28 pt label and the recap close button a 36x36 pt frame, both under the 44 pt minimum hit region. Rule: Ergonomics and targets. Severity: visible.

**Evidence:** `loci/loci/Features/Trips/UI/TripCommentsSection.swift:121`, `loci/loci/Features/Recap/UI/RecapStoryView.swift:76`.

**Done when:** Both controls have a hit region of at least `LociTheme.minTapTarget` (44 pt) in the accessibility inspector; the drawn icon may stay small.

### UIX-205 · Write labels in sentence case and name the action on "Confirm" and "Next" · S

A few labels are in title case ("City Packs", "Not Enabled") and two buttons say only "Confirm" and "Next". Rule: Tight, specific copy. Severity: visible.

**Evidence:** `loci/loci/Features/Discover/UI/DiscoverView.swift:217`, `loci/loci/Features/Profile/UI/NotificationSettingsView.swift:69`, `loci/loci/Features/Settings/UI/SecuritySettingsView.swift:91`, `loci/loci/Features/Trips/UI/TodayBand.swift:54`.

**Done when:** These four strings read, for example, "City packs", "Not enabled", "Turn on two-factor" and "Next stop", and a search for `Button("(Confirm|Next|Continue|Submit)"` returns nothing.

### UIX-206 · Decide whether sheet save actions move out of the top corner · OPEN, owner

Sheets put their primary action (Post, Save, Done) in the top trailing toolbar corner through `.confirmationAction`. That is the system convention, but the rule says a primary action must not sit in an unreachable top corner, so it needs an owner verdict. Rule: Ergonomics and targets. Severity: visible.

**Evidence:** `loci/loci/Features/Boards/UI/ComposePostSheet.swift:93`, `loci/loci/Features/Auth/UI/ResetPasswordView.swift:41`. 28 matches: `git grep -nP 'placement: \.confirmationAction' -- loci/loci`.

**Done when:** The owner has recorded a verdict; if the rule stands, form sheets carry their primary button in a bottom bar (`safeAreaInset(edge: .bottom)`) and the count command returns only dismiss-style "Done" buttons.

### UIX-207 · Move hard-coded colours in Globe, Recap and the trip hero into the theme · M

Feature files build colours from hex literals outside `LociTheme.swift`; the trip hero still uses a green gradient from an older palette, and the badge letter on achievements is fixed at 8 pt. Rule: Tokens only. Severity: tokens and consistency.

**Evidence:** `loci/loci/Features/Trips/UI/TripHero.swift:13`, `loci/loci/Features/Globe/UI/GlobeView.swift:94`, `loci/loci/Features/Achievements/UI/AchievementsView.swift:138`. 7 matches: `git grep -nP 'Color\(hex: 0x' -- loci/loci/Features`.

**Done when:** The count command returns 0 outside the recap card palette, and the trip hero uses `Color.lociObsidian` or theme colours.

### UIX-208 · Drop the all-caps "New" pill on achievements · S

Unseen achievements carry a small mono all-caps "NEW" chip on the row. Rule: Cut badge and icon noise. Severity: tokens and consistency.

**Evidence:** `loci/loci/Features/Achievements/UI/AchievementsView.swift:92`.

**Done when:** Unseen achievements are marked without an all-caps chip (for example a dot with an accessibility label, or sentence-case text).

### UIX-209 · Make CI enforce the UI rules · M

The live day has an accessibility audit in `LiveDayUITests`. No other screen has one. Rule: self-check. Severity: tokens and consistency.

**Done when:** the UI tests call `performAccessibilityAudit(for: [.hitRegion, .contrast, .dynamicType])` on the root screen of every tab and pass in CI. Each exception names the element and the reason.

