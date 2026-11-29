# NodakMesh: what this fork changes

NodakMesh is a MeshCore app for the NodakMesh community in North Dakota and Minnesota. It is a fork of [MeshCore Open](https://github.com/zjs81/meshcore-open) by zjs81 and contributors, used under the MIT License. The `LICENSE` file and the upstream copyright notice are unchanged.

The fork changes the app's name, look and identity. Everything else (radio protocol, messaging, maps, settings) is upstream MeshCore Open. Changes are kept small so upstream updates keep merging cleanly.

## Name and identity

- The app is called **NodakMesh** wherever people see its name: the launcher label on Android and iOS, window titles on macOS, Linux and Windows, the web page title and manifest, the Linux desktop entry, Windows notifications, and the in-app title (`appTitle` in every language).
- Messages that tell people to open the app ("Reconnect in NodakMesh", battery-optimization advice) name NodakMesh too.
- The Android application ID and namespace are `org.nodakmesh.app`, so NodakMesh installs next to MeshCore Open instead of replacing it. The Kotlin sources moved to `android/app/src/main/kotlin/org/nodakmesh/app/`.
- Unchanged on purpose: the Dart package name `meshcore_open` (renaming it would touch every import), the iOS and macOS bundle identifiers (they belong to signing), binary names, method-channel names, backup and export file formats, and the strings that refer to upstream services such as the MeshCore Open network map.

## Look and feel

The standard theme follows [nodakmesh.org](https://nodakmesh.org), using the colours from the website's `src/styles/global.css`:

| | Dark (default) | Light |
|---|---|---|
| Background | `#0b0f17` "night prairie" | `#f8fafc` |
| Cards | `#131a26` | `#ffffff` |
| Accent | `#498cf7` with dark text on buttons | `#2257d6` with white text |
| Highlight | wheat gold `#e2b65a` | `#8a5a0a` |
| Text | `#f0f4f8`, secondary `#b4c0d0` | `#0f172a`, secondary `#475569` |

- New installs start in **Dark**. **Settings → App Settings → Appearance** still offers System / Light / Dark.
- The standard theme is listed as **NodakMesh** on the Themes screen. The upstream colours are still there as the **MeshCore** and **MeshCore Light** presets, next to the other built-in and holiday themes.
- Headings (app bar titles and large titles) use **Archivo**; body text stays **Inter**. Archivo is bundled from the Google Fonts repository under the SIL Open Font License (`assets/fonts/Archivo-OFL.txt`).
- Cards stay flat with hairline borders and buttons stay solid. There are no glows, gradients or looping animations.
- The connect screen's empty state shows the website's **section-road grid**: a faint square grid with a wheat-gold node at one crossing (`lib/widgets/section_road_grid.dart`).
- Every text colour in the standard theme keeps at least 4.5:1 contrast in both modes. Incoming sender names in direct chats are adjusted for contrast, so green and amber names stay readable on light bubbles.

## Icons and splash

- Launcher icons come from the NodakMesh logo (the hexagon mesh from nodakmesh.org). Android uses an adaptive icon with the logo inside the safe zone on `#0b0f17`; iOS uses a full-bleed square; macOS, Windows, Linux and web use a rounded tile.
- Source images: `mesh-icon.png` (rounded tile, also used for Linux and in the app), `mesh-icon-square.png` (iOS) and `assets/icons/ic_foreground.png` (Android adaptive foreground). Regenerate with `dart run flutter_launcher_icons`. The web icons in `web/icons/` were written directly from the same artwork.
- The Android and iOS launch screens use the `#0b0f17` background, with the logo on Android.

## About screen

**Settings → About** shows the NodakMesh name and description, links to [nodakmesh.org](https://nodakmesh.org) and the [NodakMesh Discord](https://nodakmesh.org/discord), and the credit "Based on MeshCore Open by zjs81 and contributors (MIT License)", which links to the upstream repository. The upstream source, license and contributor links stay.

## NodakMesh hub

A fourth bottom-bar tab, **NodakMesh**, shows the network on Prizm, your claimed and maintained nodes, a set-up checklist (US preset, `#nodakmesh`, a flood advert, the Prizm observer) and nodakmesh.org links. Repeater screens read the board and firmware and can share them to Prizm or claim the repeater there. Prizm features show only in North Dakota and Minnesota. See [NodakMesh hub](nodakmesh-hub.md).

## Merging from upstream

Most of the fork lives in files upstream rarely touches. When merging, watch these:

- `lib/theme/mesh_theme.dart`: the palette values and the heading font.
- `lib/models/custom_theme.dart` (the two MeshCore presets) and `lib/models/app_settings.dart` (default theme mode `dark`).
- `lib/l10n/*.arb`: `appTitle`, `themes_default`, the notification-reply and battery strings, and the `nodakmesh_*` keys. Regenerate with `flutter gen-l10n`.
- `pubspec.yaml`: the Archivo font entry and the `flutter_launcher_icons` block.
- The hub's small edits to upstream files: the fourth destination in `lib/widgets/quick_switch_bar.dart`; `quickSwitchPage` in `lib/utils/main_navigation.dart`, which the quick-switch handlers in `contacts_screen.dart`, `channels_screen.dart`, `map_screen.dart` and `line_of_sight_map_screen.dart` now call; the set-up card in `channels_screen.dart`; `RepeaterPrizmSection` in `repeater_hub_screen.dart`; View on Prizm in `node_info_sheet.dart` and `chat_screen.dart`'s contact info; model and firmware under the radio name in `settings_screen.dart`; the `prefixStart` option of `RepeaterCommandService`.
- Platform runners: display names in `AndroidManifest.xml`, `Info.plist` files, `MainMenu.xib`, `my_application.cc`, `main.cpp`, `Runner.rc`, `web/`.

## No store banner

Upstream shows a "Need a new node?" banner on the connect screen with an affiliate link that a DNS record controls. NodakMesh removes the banner and the lookup behind it.
