# Lugarly for iPhone

Architecture is in `docs/ios/ARCHITECTURE.md`, what comes next in `docs/ios/ROADMAP.md`, and open UI/UX work in `docs/BACKLOG.md`.

<!-- ui-rules:shared -->

## UI/UX rules

These rules override default template patterns and win over this repo's `DESIGN.md`, except where a rule allows the repo's own choice. Prefer calm, restrained, utility-first interfaces over decorative chrome.

- **Tokens only:** Use semantic design tokens for color, spacing and type. NEVER hardcode hex values, arbitrary paddings or unapproved font weights in components.
- **No starter-kit look:** Do NOT default to purple-pink/blue gradients, Inter/Roboto/Manrope/DM Sans unless configured by this repo, or one corner radius on every element. Define distinct surface, border and interactive radii.
- **Stop boxing everything:** NEVER nest bordered boxes inside bordered cards. Use whitespace, typography and hairline dividers first. Keep thick single-sided colored borders for real alerts and callouts.
- **Cut badge and icon noise:** No decorative tinted pills, static "LIVE" dots, or "NEW"/"BETA"/"AI" chips on headings. No icons in translucent tinted squares on every row or card. No emojis in headings, nav labels or buttons.
- **Typography discipline:** Use sentence case for headings, buttons and tabs. NEVER add tiny all-caps eyebrow labels above headings, monospace fonts on non-developer labels, or bold sans headlines with one italic serif accent word.
- **Tight, specific copy:** Use concrete verbs on buttons ("Save invoice", "Delete account"), never "Submit" or "Continue". No subtitles under obvious nav items, no paragraphs explaining self-evident charts or tables, no strings of `·` separators.
- **No gratuitous gamification:** No confetti, streak shaming, points or celebratory banners unless explicitly requested.
- **Contrast:** At least 4.5:1 for normal text and 3:1 for large text, icons and control borders, in every theme the app has.

Before finishing UI work:

- Confirm no new hardcoded colors, arbitrary spacing or mixed-era APIs.
- Confirm empty, loading, error, offline (mobile) and long-text states exist.
- Confirm icon-only controls have accessibility labels and targets meet the platform minimum.
- Report which states and breakpoints you could not verify visually.

<!-- /ui-rules:shared -->

<!-- ui-rules:ios -->

## iOS UI rules

- **Native navigation:** Use a tab bar (3–5 destinations) and `NavigationStack`. NEVER put a web-style top-left logo on every screen, hide primary routes in a hamburger menu, or show tutorial tooltips on first tap.
- **Platform fidelity:** Use bottom sheets for mid-flow choices, not top-anchored web modals. Never swallow or block the swipe-back gesture.
- **Safe areas and gestures:** Respect the status bar, notch and home indicator insets on every scroll container and sticky bar. Inset horizontal carousels and sliders, or yield at the edges, so they do not hijack swipe-back.
- **Ergonomics and targets:** Minimum hit region **44×44 pt**; the drawn icon may be smaller. Keep primary actions in the lower thumb zone. Never put a destructive action where the thumb rests, or a primary action in an unreachable top corner.
- **Dynamic Type:** Use Dynamic Type styles, never fixed heights that clip text at 200% size. Use lazy containers for long lists, not `ForEach` in a plain stack over unbounded arrays. Verify the keyboard never covers the focused input or the submit button.
- **Glass restraint:** Liquid Glass ONLY on the topmost navigation and control layers (tab bars, toolbars, sheets), never on content cards and never glass over glass. Wrap grouped custom glass controls in `GlassEffectContainer`.
- **True dark mode:** Do NOT invert the light palette. Use stepped dark gray surfaces, not pure `#000` everywhere, and lower accent saturation.
- **Offline states:** Never answer a dropped connection with a generic "Something went wrong". Show an offline indicator, keep cached content, and offer an explicit retry.
- **Single framework era:** Match the repo's API generation. NEVER mix `NavigationView` with `NavigationStack`, or `ObservableObject` with `@Observable`.

<!-- /ui-rules:ios -->
