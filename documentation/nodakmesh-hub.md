# NodakMesh Hub

The **NodakMesh** tab (the fourth button in the bottom bar, with the NodakMesh logo; labelled **Hub** on phones too narrow for the full name) brings the community into the app: the network at a glance, your nodes on [Prizm](https://mqtt.nodakmesh.org), a set-up checklist for your radio, and links to [nodakmesh.org](https://nodakmesh.org). Repeater and contact screens gain hardware detection, **Share to Prizm**, **Claim on Prizm** and **View on Prizm**.

## Prizm only in North Dakota and Minnesota

Prizm maps North Dakota and Minnesota, so everything Prizm (the observer and its Settings entry, the app bar indicator, the hub's Network and Your nodes sections, Claim, Share and View on Prizm) shows only there. NodakMesh links, the set-up checklist and hardware detection show everywhere.

- The app decides from the phone's location (approximate is enough) against the same ND/MN outline and 2 km buffer the observer uses. Without the phone's location it uses the connected radio's advert position.
- It never asks for location on its own. When neither is known, the hub shows one card ("Prizm is NodakMesh's network map for North Dakota and Minnesota") with **Check my location**, which asks then.
- The decision is remembered, so screens don't flicker, and checked again at most every 4 hours (on app start and when the hub opens; pull to refresh forces it).
- If you're signed in to Prizm and travel out of state, the observer and your account screens stay; uploads pause outside the fence as before.

## Network

Live numbers from Prizm's public API: repeaters heard in the last 7 days, fixed observers that reported in the last hour, and phones running the Prizm observer now. They're cached on the phone, so the hub shows the last numbers offline with "Offline. Numbers from 2h ago". They refresh when older than 5 minutes; pull down to refresh now. **Prizm Map** opens the dashboard.

## Your nodes

Signed in to Prizm, the hub lists the radio you claimed for the observer and the repeaters you maintain, each with when Prizm last heard it and its last battery reading. Tap one to open its Prizm page. Signed out, it offers the same Discord sign-in as the observer.

A repeater is called **Down** only after Prizm hasn't heard it for 72 hours. Before that the row says "Last heard 1d ago" and nothing more: repeaters often go quiet for a day or two, and a false "down" costs trust. Your own radio is never called down.

## Set up for NodakMesh

A checklist read from the connected radio right now. Nothing changes until you tap an item's button:

| Item | Done when | Button |
|---|---|---|
| US Radio Preset | 910.525 MHz, 62.5 kHz, SF7, CR 4/5 (MeshCore's USA/Canada preset) | **Use preset** sets those four; TX power stays |
| #nodakmesh Channel | A channel slot holds the `#nodakmesh` hashtag key (any slot name) | **Join** adds it in the first free slot |
| Flood Advert | You sent one from the checklist, or Prizm heard this radio in the last 7 days | **Send** sends one flood advert |
| Prizm Observer | Sharing is on and the radio is claimed (ND/MN only) | **Open** opens the observer |

After connecting a radio that's on another preset or lacks `#nodakmesh`, the Channels screen shows a **Set up for NodakMesh?** card that opens the checklist. Closing it hides it for that radio for good; it also disappears once the radio is set up.

## Links

Getting Started, Device Guide, Firmware Releases, Events and Discord on nodakmesh.org, and Prizm (ND/MN). They open in the browser.

## Repeaters and rooms

When you're logged in to a repeater or room as admin, its screen shows **Hardware** and **Firmware**:

- The app runs `board` and `ver` once per app run per repeater and keeps the answers, so they show at once next time. **Read again** asks again.
- `board` prints the board's name ("Heltec V3"); `ver` prints `<version> (Build: <date>)`, which the app keeps as printed.

On Prizm (ND/MN):

- **Share to Prizm** sends the hardware and firmware to the repeater's Prizm profile. It needs the Prizm sign-in, and you must maintain the repeater. When you do, the app also sends them by itself whenever what it read differs from the profile. Only `hardware`, `firmware` and `source` are sent; antenna, height, power and notes are never touched.
- **Claim on Prizm** (when you don't maintain it yet) proves you run the repeater, with a progress sheet:
  1. Prizm hands out a code such as `PZ7K3Q`.
  2. The app reads the name (`get name`, or the advert name on firmware without it) and saves it on the phone.
  3. `set name <first 16 bytes of the name> PZ7K3Q`. A repeater with a location sends only the first 23 bytes of its name in adverts, so 16 bytes, a space and the code always reach Prizm. Characters the firmware refuses (`[ ] \ : , ? *`) are dropped.
  4. One flood `advert`.
  5. Every 15 seconds, for up to 5 minutes (or the code's lifetime if shorter), the app asks Prizm whether an observer heard it.
  6. The original name goes back with `set name` and one more `advert`: on success, failure, timeout and cancel alike.
  7. On success, the hardware is shared.

  The sheet explains why the name changes for a moment, starts only when you tap **Claim**, and can't be swiped away while the name is changed; **Cancel** puts the name back first. If the app is closed mid-claim, the saved name goes back the next time you open that repeater as admin. If the repeater doesn't confirm the old name, a card on the repeater screen offers **Put the name back**.

  After a timeout the code stays open on Prizm for 24 hours, so an observer that uploads late can still complete the claim; trying again reuses the code. Cancelling withdraws it.

- **View on Prizm** opens `https://mqtt.nodakmesh.org/#/nodes/<KEY>`. It's also in the node sheet on the map and in a chat's contact info.

## Your companion radio

Settings shows the radio's model and firmware under its name. When the radio is claimed for the Prizm observer and its model or firmware changes (a firmware update, or the key moved to new hardware), the app quietly sends the new device info to Prizm once.

## For contributors

| Part | Code |
|---|---|
| Prizm calls (claims, profiles, network stats, node status) | `lib/services/prizm/prizm_api_client.dart`, through `PrizmObserverService.authed` (one client, one sign-in, a 401 signs out) |
| ND/MN gate | `lib/services/prizm/prizm_availability.dart` (`PrizmAvailability.visible(context)`; `account: true` for the observer screens) |
| Hub state, checklist actions, hardware cache | `lib/services/nodakmesh/nodakmesh_hub_service.dart` |
| Checklist detection | `lib/services/nodakmesh/nodakmesh_setup.dart` |
| 72-hour rule | `lib/services/nodakmesh/prizm_heard.dart` |
| `board` / `ver` parsing and cache | `lib/services/nodakmesh/repeater_hardware.dart` |
| Claim state machine, name trimming, pending restores | `lib/services/nodakmesh/repeater_claim_flow.dart` |
| Repeater CLI for the hub (reply prefixes from 0xC0) | `lib/services/nodakmesh/repeater_cli_session.dart` |
| Screens and widgets | `lib/screens/nodakmesh_hub_screen.dart`, `lib/widgets/nodakmesh_setup_checklist.dart`, `lib/widgets/repeater_prizm_section.dart`, `lib/widgets/repeater_claim_sheet.dart`, `lib/widgets/nodakmesh_logo_icon.dart` |

Server endpoints (contract: `docs/prizm-app-contract.md` in the Prizm repository, "Repeaters from the app"):

| Use | Request |
|---|---|
| Network | `GET /api/stats` (`counts.repeaters`: last 7 days), `GET /api/observers` (`last_seen` within an hour), `GET /api/prizm/mobile-observers` (`online`) |
| Node | `GET /api/nodes/<pk>` (`last_heard`, else `last_seen`), `GET /api/nodes/<pk>/battery?days=7` (`latest_mv`) |
| Claim | `POST`, `GET`, `DELETE /api/prizm/app/repeaters/<pk>/claim`; success is `status: "verified"`, 404 means no claim. `DELETE` also ends maintainership, so the app calls it only after checking the claim is still waiting |
| Profile | `GET /api/prizm/app/repeaters/<pk>/profile` (`canEdit`); `PUT` with only the fields to change (`putRepeaterProfile`), each at most 60 characters |
| Maintained repeaters | `GET /api/prizm/me` → `user.maintains` |
| Antennas (client only, for the antenna picker) | `GET /api/prizm/antennas/catalog` (public; store the catalog `name`), `GET`/`PUT /api/prizm/app/node/<pk>/profile` (`antenna`, `gainDbi`, `heightFt`, `changedOn`; missing fields kept), and `putRepeaterProfile` with the same fields for repeaters |

Name limits come from the firmware: `node_name[32]` in `CommonCLI.h`, `isValidName` and `set name` in `CommonCLI.cpp`.
