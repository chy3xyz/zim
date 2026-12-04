# Flutter UI / Design System (zimapp)

Status: **implemented** (Flutter 3.35.7, Material 3). This document is the
reference for tokens, shared components, motion, accessibility and the screen
polish pass.

- App: `ui/zimapp`
- Design tokens: `ui/zimapp/lib/theme/app_tokens.dart`
- Material 3 themes: `ui/zimapp/lib/theme/app_theme.dart`
- Motion helpers: `ui/zimapp/lib/theme/app_motion.dart`
- Shared components: `ui/zimapp/lib/widgets/` (barrel: `design_system.dart`)
- Legacy facade kept: `ui/zimapp/lib/core/theme/app_themes.dart` → `AppTheme`

No new pub dependencies were added. Shimmer, skeletons, badges, page
transitions, press feedback and haptics are implemented with Flutter
built-ins.

---

## 1. Tokens

All values live in `AppColors`, `AppGradients`, `AppSpacing`, `AppRadii`,
`AppShadows`, `AppTypography`, `AppDurations`, `AppCurves`.

### Colour

| Token | Value | Use |
| --- | --- | --- |
| `AppColors.brand` | `#0089FF` | Brand accents, icons, focus |
| `AppColors.brandStrong` | `#0068E6` | Text/icons on light surfaces |
| `AppColors.brandDeep` | `#004FC4` | Pressed/deep accents |
| `AppColors.accent` | `#6A5CFF` | Secondary gradient stop |
| `AppColors.success` | `#12B76A` | Read receipts, success |
| `AppColors.warning` | `#F79009` | Warning |
| `AppColors.danger` | `#F04438` | Destructive actions |
| `AppColors.unread` | `#E02B20` | Unread badges (white text ≥ 4.5:1) |
| `background` / dark | `#F5F7FB` / `#0E1116` | Page background |
| `surface` / dark | `#FFFFFF` / `#191D24` | Cards, sheets, nav |
| `textPrimary` | `#0C1C33` / `#F2F5FA` | Titles/body |
| `textSecondary` | `#5D6B82` / `#B4BDCC` | Previews/subtitles |
| `textTertiary` | `#8E9AB0` / `#8792A6` | Timestamps/hints |
| `border` | `#E6EAF2` / `#2E3542` | Hairlines/cards |

Gradients:

- `AppGradients.brand` — `#0A6FD8 → #0050A0`; primary buttons, pinned bar.
  Both stops keep white 16sp labels at **≥ 4.5:1**.
- `AppGradients.brandVivid` — `#0C84ED → #5A4AE0`; brand mark / group fallback.
- `AppGradients.aurora` / `surfaceGlow` — decorative only (never body text).
- `AppGradients.danger`, `AppGradients.online` — semantic.

Avatar initials choose **dark or white foreground from luminance**
(`_seedColor.computeLuminance() > 0.36`), so orange/teal avatars are readable.

### Spacing (4pt scale)

`xxs 4 · xs 8 · sm 12 · md 16 · lg 24 · xl 32 · xxl 48`

Helpers: `AppSpacing.gapXs…gapXl`, `AppSpacing.page`, `AppSpacing.card`.

### Radii

`xs 6 · sm 8 · md 12 · lg 16 · xl 24 · pill 999`

Chat bubbles use `AppRadii.bubble(isOutgoing)` / the shared
`borderRadius(isISend)` helper: 18px corners with a 5px "tail" corner next to
the sender avatar.

### Elevation / shadow

- `AppShadows.card` — tinted, low-contrast (18px blur, 6px offset).
- `AppShadows.floating` — sheets/popovers.
- `AppShadows.brand` — primary CTA glow.
- `AppShadows.darkCard` — dark-mode equivalent.

### Typography

`display 34 · headline 24 · title 20 · subtitle 16 · body 15 · bodySmall 13 ·
caption 12 · overline 11 · button 16`

The `TextTheme` in both themes maps onto these scales; existing
`openim_common` `Styles.ts_*` getters still work. No font is bundled (system
font). Sizes are logical pixels and scale with the OS text scale.

### Motion

| Token | Value |
| --- | --- |
| `instant` | 90ms |
| `fast` | 140ms |
| `base` | 200ms |
| `slow` | 280ms |
| `page` | 240ms |
| `stagger` | 32ms per item (max 8) |
| `splash` | 900ms |

Curves: `standard = easeOutCubic`, `emphasized = easeOutQuint`,
`exit = easeInCubic`, `spring = easeOutBack`.

---

## 2. Themes (Material 3)

`AppTheme.light` / `AppTheme.dark` build `ThemeData(useMaterial3: true)` from a
brand-seeded `ColorScheme` with explicit surface/text/outline overrides. Stock
Material widgets are themed consistently:

- App bar: transparent surface, no elevation, centred title, correct status
  bar icon brightness.
- Bottom navigation: surface, brand selected, tertiary unselected.
- Inputs: filled `surfaceContainerHighest`, 12px radius, 1.6px brand focus
  ring, no floating label.
- Buttons: 48px min height, 12px radius, brand fill, 44px text buttons.
- Cards: 16px radius, border + soft card shadow, no surface tint.
- Dialogs: 24px radius, 28px inset, title/content typography.
- Bottom sheets: 24px top radius, drag handle, surface colour.
- Snackbars: floating, dark surface, 12px radius.
- Chips, switches, checkboxes, radios, sliders, progress, tooltips, popup
  menus, tab bars, list tiles, dividers all mapped to the tokens.
- Route motion: GetX routes use `Get.customTransition = AppPageTransition`
  (short fade + 3.5% horizontal/1.2% vertical slide);
  `AppPageTransitionsBuilder` is the Material-route fallback for
  Android/Windows/Linux, while iOS/macOS keep the Cupertino slide for native
  edge-swipe behaviour. **Instant** when `MediaQuery.disableAnimations` is
  true.
- Theme changes animate through Material's built-in `AnimatedTheme` (200ms).

Contrast notes:

- Primary/legacy buttons use a deep brand gradient so white labels meet AA.
- Chat outgoing bubbles use the same deep gradient; incoming bubbles are
  surface-coloured with a hairline border (readable in both themes).
- Muted/unread/time text uses `onSurfaceVariant` or
  `brandStrong`/`brandSoft` instead of raw brand blue on light surfaces.
- Chat timestamps switch to `#C3CBD8` on dark and `#4A5A73` on light.
- Badge text is white on `#E02B20`.

---

## 3. Shared components (`lib/widgets/`)

| Component | Purpose / API |
| --- | --- |
| `AppAvatar` | Gradient initials or network image, deterministic palette, optional `presence` dot (`AppPresence.online/away/busy/offline`), `isGroup` glyph, optional `heroTag`, semantics, `cacheWidth` decode hints. |
| `AppAvatarStack` | Overlapping group/member preview with `+N` overflow chip. |
| `AppPrimaryButton` | Gradient CTA, loading spinner, optional icon, press-scale + haptic, grows with text scale (min 48). |
| `AppSecondaryButton` | Tonal brand action, 48px min. |
| `AppTextButton` | Low-emphasis action, 44px tap target. |
| `AppIconButton` | Circular surface icon action with optional notification dot. |
| `AppTextField` | Label + hint + inline error/helper (`AnimatedSwitcher`), focus ring, obscure toggle, 52px min height. |
| `AppSearchField` | Pill search with animated clear button (read-only mode for the home search entry). |
| `AppCard` | Surface card with token radius/border/shadow, optional tap + haptic. |
| `AppListTile` | 56px row, tinted icon tile, subtitle, badge, chevron, destructive variant. |
| `AppSectionHeader` | Uppercase overline section label + trailing action. |
| `AppEmptyState` / `AppErrorState` | Gradient medallion, title, message, optional action / retry. |
| `AppSkeleton` / `AppSkeletonBox` / `AppSkeletonLine` / `AppSkeletonList` | One shimmer controller per list, list-row skeleton, static under reduce motion. |
| `AppBadge` | Animated unread counter (99+ cap, dot mode, grey when muted), hides at 0. |
| `AppConversationTile` | Presentational conversation row: avatar, title/time, preview (`previewWidget` keeps `MatchTextView` @-highlights), unread, muted bell, pin ribbon, typing indicator, stagger entrance, combined semantics. |
| `AppTypingIndicator` | Three bouncing dots, static when animations are disabled. |
| `AppSheet` / `AppSheetAction` / `showAppSheet` | 24px top-radius sheet with title/subtitle and icon action rows; used by the chat call picker. |
| `AppFeedback.show` | Floating semantic snackbar (success/info/warning/error) with optional action. |
| `AppConfirmDialog.show` | Material 3 confirm dialog returning `Future<bool>`; destructive style + haptic. |
| `AppBrandBackdrop` / `AppBrandMark` | Drifting aurora glows (single 14s controller) + gradient brand mark. |
| Motion: `AppFadeSlide`, `AppPressScale`, `AppAnimatedSwitcher` | Staggered entrance, press scale, state-swap fade/scale. |

Everything is `Theme`-driven (no `ScreenUtil` dependency in new components),
so the widgets are reusable and testable.

---

## 4. Screens touched

- **Splash** (`pages/splash/splash_view.dart`) — aurora backdrop, glass logo
  card, brand wordmark, 950ms fade/translate/scale entrance (instant under
  reduce motion).
- **Login** (`pages/login/login_view.dart`) — brand backdrop, animated logo,
  frosted form card, M3 tab bar, gradient CTA with inline disabled state,
  text-scale-aware tab height; all existing login logic untouched.
- **Register / reset** (`widgets/register_page_bg.dart` shared by 6 pages) —
  aurora backdrop, 44px circular back button, consistent 24px gutters.
- **Home / conversations** — theme-aware background, hairline nav bar with
  animated badges, sticky pill search, rounded conversation cards, pinned
  gradient rail, muted bell, unread emphasis, icon-labelled swipe actions
  (pin/read/delete + haptic), skeleton while syncing, empty state,
  pull-to-refresh preserved, staggered first 8 rows, text-scale-aware
  `itemExtent`, `RepaintBoundary` per row.
- **Chat** — typing dots in the app bar, deep-gradient outgoing bubbles with tails and contrast-safe text,
  surface incoming bubbles, pill timestamps, group sender names in secondary
  blue, animated voice waveform/play state, rounded attachment tiles, polished
  long-press menu, `RepaintBoundary` per message, call picker moved to
  `AppSheet`, Hero image transition preserved.
- **Contacts** — section headers, grouped cards, 56px rows with tinted icons,
  badge counts, rounded organization block.
- **Mine** — 20px profile card with shadow, 16px grouped rows.
- **Group setup** — 16px grouped rows/cards.
- **Legacy shared surfaces** — `CustomDialog` / `SimpleConfirmationDialog`
  (22px radius, dark-mode-safe text, 52px buttons) and `BottomSheetView`
  (24px top radius, drag handle, 16px grouped items) restyled centrally, so
  every existing call site benefits without logic changes.
- **Working circle** — 18px card layout with hairline border/shadow, pill
  like/comment menu with animated like icon and haptic.

RTC screens (`lib/pages/rtc/**`, `lib/pages/rtc/incoming/**`) were intentionally
**not touched** (owned by another change set), so they inherit the new theme
and page transitions only.

---

## 5. Motion & haptics rules

1. Use `AppMotion.duration(context, …)` or `AppFadeSlide` so
   `MediaQuery.disableAnimations` is always honoured.
2. Entrances are < 300ms; stagger 32ms/item, cap 8 items.
3. Page transitions: fade + slide, 240ms; no scale/zoom on routes.
4. Haptics only for meaningful actions: primary/secondary CTA, swipe actions,
   like, confirm-destructive, list-tile selection, back button.
5. Avoid infinite animations except brand backdrop, typing dots and voice
   waveform; all stop on dispose and reduce motion.
6. Hero: avatars (`AppAvatar.heroTag`) and chat media (`clientMsgID`).

## 6. Accessibility & performance checklist

- Tap targets ≥ 44px (`kMinTapTarget`) for icon/text buttons, sheets, list
  rows, tabs; legacy `Button` is 48px.
- Semantics labels for avatars (incl. presence), badges ("N unread"),
  conversation rows (title/unread/pinned/muted/time), buttons and fields.
- No fixed-height text: conversation rows use `minHeight`, buttons use
  `minHeight`, login tab height scales with the text scaler.
- `RepaintBoundary` around conversation rows, chat messages, avatars and
  skeletons.
- Network avatars use `cacheWidth` derived from size × devicePixelRatio and a
  gradient fallback while loading/on error.
- Lists disable automatic keep-alives; conversation previews are built lazily.
- `const` constructors used throughout the new components.

## 7. Verification

```bash
cd ui/zimapp
flutter pub get
flutter analyze        # 0 errors
flutter test           # all app tests (incl. 14 new design-system tests)
cd zim_sdk && flutter test   # SDK suite (not modified by this work)
```

New widget tests: `ui/zimapp/test/widgets/design_system_test.dart` covers
avatar/presence, badge caps, primary button tap/loading/disabled, conversation
tile pinned/muted/unread + large text scale, empty state action, text field
error/obscure toggle, reduce-motion entrance, theme tokens/page transitions,
confirm dialog result, skeleton rendering and brand backdrop.

### Known limitations

- Screenshots are not generated headless in this environment; layout was
  validated with throwaway golden probes and widget tests. Visual QA on a
  device/emulator is still recommended for the auth screens (assets + gradient
  glows) and working-circle photo grids.
- `openim_common` and `openim_working_circle` are separate packages; their
  changes are limited to the visual layer (buttons, inputs, chat bubble, voice
  waveform, toolbox, moments card/like menu) with no API/behaviour changes.
- Flutter's stock dialogs/sheets elsewhere gradually inherit the M3 theme, but
  screens not listed above still use their legacy ad-hoc styles.
