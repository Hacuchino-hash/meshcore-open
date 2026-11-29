# Prizm Observer

The Prizm observer turns your phone and its connected MeshCore radio into a mobile observer for [NodakMesh Prizm](https://mqtt.nodakmesh.org). While you drive or walk, the app sends what your radio hears, tagged with your phone's GPS position, and Prizm builds coverage and noise-floor maps of North Dakota and Minnesota from it.

It is offered only in North Dakota and Minnesota (see [NodakMesh hub](nodakmesh-hub.md#prizm-only-in-north-dakota-and-minnesota)); someone already signed in keeps it when travelling. Open it from **Settings → Prizm observer**. While it is switched on, a tower icon next to the radio indicators in the app bar shows its state: filled while uploading, outlined with a dot while paused. Tap it to open the observer.

## Getting started

1. **Sign in with Discord.** The app opens the NodakMesh sign-in in a browser tab and comes back on its own. It never sees your Discord password; Prizm gives it a sign-in token that lasts 180 days and is kept in the phone's secure storage.
2. **Claim your radio.** Connect the radio, tap **Claim this radio** and say what kind of node it is (handheld, vehicle, home or portable). Prizm sends a short message and the radio signs it with its own key, which proves the radio is yours. If someone else claimed it before, the app says who and asks before taking it over.
3. **Turn on Share my location.** The app explains why it needs your precise location, then Android asks. Approximate location is not enough: Prizm only keeps positions accurate to 50 m.

Uploading then runs whenever the claimed radio is connected, also with the screen off: the radio's notification keeps the app running and lets it read GPS.

## What is shared

| Data | When |
|---|---|
| Each packet your radio hears, its SNR and RSSI, when it was heard, and where the phone was (position, accuracy, altitude, speed, heading) | While uploading |
| The whole packet, for public traffic: adverts, traces, paths, acks, control packets, and the Public and `#hashtag` channels you share | While uploading |
| Only the routing header (header, region codes, path) for direct messages, logins, requests and every other channel. Never the content | While uploading |
| Your radio's noise floor, airtime, packet counters, uptime and battery voltage, with the phone's position | Every 5 minutes |
| Your radio's name, model, firmware version and radio settings | When you claim it, change its type, or its model or firmware changes |

Never shared: message text, private channel keys, the radio's Bluetooth PIN, its private key, or anything heard while uploading is paused.

**Who sees it:** your own trail is visible only to you, on [My coverage](https://mqtt.nodakmesh.org/#/rx-coverage?mine=1) after signing in there with Discord. The coverage hex map built from everyone's data is public.

## When uploads pause

The status card lists every reason uploads are paused, with a button where the app can fix it:

| Reason | What to do |
|---|---|
| Not signed in, or the sign-in expired | Sign in again |
| No radio connected, or the radio isn't claimed | Connect it; claim it |
| Sharing is off | Turn on **Share my location** |
| Location permission off, approximate only, or the phone's location off | **Allow location** or **Open settings** |
| Waiting for a GPS fix, or the fix isn't accurate enough (worse than 50 m, or older than 10 s) | Wait for a clear view of the sky. After 10 minutes without a fix the status says so |
| Outside North Dakota and Minnesota | Nothing to do. Packets heard outside are dropped, not kept for later |
| Inside a privacy zone | Nothing to do. Packets heard there are dropped |

Packets heard while uploading but without an internet connection wait on the phone (up to 7 days and 50,000 packets) and are sent, oldest first, when the connection is back. They keep the time they were heard.

## Privacy controls

- **Privacy zones**: circles (150 m to 1 km) around places such as home or work. Nothing your radio hears inside a zone is uploaded, neither the packet nor your position. A fix whose accuracy circle touches a zone counts as inside. Add one from your current location or by picking a spot on the map.
- **Channels shared in full**: Public and `#hashtag` channels on your radio. Switch one off to send only its routing header.
- **Stop claiming this radio**: Prizm stops accepting data from it. What it already sent stays until you delete it.
- **Delete my uploaded data**: Prizm deletes everything your claimed radios uploaded within about a minute. Your sign-in and claims stay.
- **Sign out**: revokes the token. Uploads stop.

## Limitations

- Android only for now. iOS needs an associated-domains entitlement for the sign-in link and background location handling that are not set up.
- The radio only forwards packets it heard while the app is connected, and not packets longer than the 172-byte frame limit.
- If the app starts the radio's background service while it is in the background (an automatic reconnect), Android may withhold GPS until you open the app once.
- Records still waiting for their next GPS fix (at most a few seconds) are lost if the app is closed.

## Repeaters

Repeater owners can claim their repeaters on Prizm from the repeater's admin screen and share its board and firmware; see [NodakMesh hub](nodakmesh-hub.md#repeaters-and-rooms).

## For contributors

The server contract is `docs/prizm-app-contract.md` in the Prizm server repository; where this page and the contract disagree, the contract wins.

| Part | Code |
|---|---|
| Node signing (`CMD_SIGN_START/DATA/FINISH`) | `MeshCoreConnector.signWithNode`, see [BLE protocol](ble-protocol.md#signing-with-the-nodes-key) |
| Packet parsing, the directly-heard node, full or meta records, channel allow list | `lib/services/prizm/prizm_packet.dart` |
| ND/MN fence (`assets/prizm/nd-mn.json`, a copy of the server's file, same math and 2 km buffer), privacy zones | `lib/services/prizm/prizm_geo.dart` |
| Fix buffer, interpolation, sampling rate, upload gate | `lib/services/prizm/prizm_position.dart` |
| Record, batch and RF sample JSON | `lib/services/prizm/prizm_wire.dart` |
| PKCE sign-in, claim message check, broker token | `lib/services/prizm/prizm_auth.dart` |
| HTTP endpoints (also the hub's repeater claims, profiles and public stats) | `lib/services/prizm/prizm_api_client.dart` |
| ND/MN availability gate | `lib/services/prizm/prizm_availability.dart` |
| MQTT 3.1.1 over WebSocket (publish only, QoS 1) | `lib/services/prizm/prizm_mqtt.dart` |
| Persistent queue (SQLite; memory on the web) | `lib/services/prizm/prizm_upload_queue*.dart` |
| Everything wired together | `lib/services/prizm/prizm_observer_service.dart` |
| Screens | `lib/screens/prizm_observer_screen.dart`, `lib/screens/prizm_privacy_screens.dart`, `lib/widgets/prizm_observer_status.dart` |
| Sign-in App Link | `android/app/src/main/kotlin/.../PrizmCallbackActivity.kt` and its intent filter in `AndroidManifest.xml` |

How it works:

- **Capture.** Every `PUSH_CODE_LOG_RX_DATA` (0x88) frame is parsed. Public-by-design traffic becomes a `full` record. GRP_TXT/GRP_DATA is full only when its channel hash and 2-byte MAC match a shared channel's key (nothing is decrypted); everything else becomes a `meta` record with only the header, transport codes, path-length byte and path.
- **Directly heard node** (shown as "Heard directly"; the server derives coverage the same way): the last hop of a FLOOD path with 2-byte or longer hashes, the key of a 0-hop advert, or the key of a 0-hop node-discover reply. DIRECT packets and 1-byte hashes name nobody.
- **Position.** Fixes come every second while moving and every 5 s once still for 30 s (5 s keeps fixes within the server's 10 s age limit). A packet waits up to 3 s for the next fix so its position can be interpolated between the fixes either side (under 5 s apart); otherwise it takes the nearest fix and its age.
- **Gate**, in order: sharing switch, a fix at all, the server's GPS limits (accuracy 50 m, age 10 s, not 0,0), the ND/MN fence, privacy zones. A record that fails is not queued.
- **Upload.** Records go straight into the SQLite queue, then out in batches of 200 (the server reads up to 500) to `meshcore/client/<pk>/packets` every 15 s or every 50 records, and are deleted only after the broker's PUBACK. RF samples go to `/rf` every 5 minutes and are never queued; fields the firmware doesn't report are left out, and a sample without `uptime_secs` is not sent.
- **Broker.** `wss://mqtt.nodakmesh.org/` (from `/api/config/observer-join`), subprotocol `mqtt`, clean session, keepalive 60 s, client id `nodakmesh-app-<first 16 hex of the key>`. Username `v1_<PK>`; the password is a 24-hour token the radio signs, re-signed on a reconnect within 2 hours of expiry. A refused login waits 5 minutes; other failures back off from 2 s to 1 minute.
- **Device updates.** Once claimed, a changed model or firmware (`model|version|build`, remembered per node in preferences) is sent again with `PUT /api/prizm/app/node`, once per change per app run.
- **Claim.** `claim/start` returns the message; the app checks it is exactly `prizm-claim:v1:<this pk>:<digits>:<this nonce>` before the radio signs it, so a faulty server can't get the radio to sign anything else. A 409 keeps the nonce, so take-over resends the same signature with `takeOver: true`.
- **Android.** The radio's foreground service gets the `location` type when the user is signed in, sharing is on and precise location is granted (Android 14 refuses the type without the permission), and is restarted with it when that changes while the app is in front. No background location permission is requested.

### App Link setup

`assetlinks.json` on `mqtt.nodakmesh.org` must list the app's package name and signing certificate SHA-256 (the server's `prizmApp.packageName` and `prizmApp.certSha256`, set by `deploy/prizm/enable-prizm-app.sh`). Without it the sign-in still finishes in the browser, but Android won't hand the callback back to the app. Check it with `adb shell pm get-app-links <package>`.
