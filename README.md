# USB Gaming Bridge 0.2 — iOS 26

A native iPhone relay replacing the Python script in the earlier
iPhone_USB_Gaming_All_In_One package. It exposes SOCKS5 CONNECT and
SagerNet UDP-over-TCP v1 on **127.0.0.1:1082** (optional 1083). It
does not expose an unauthenticated proxy on cellular or Wi-Fi interfaces.

**Experimental:** this version removes the relay session countdown. The relay
continues until Stop session, an unexpected error, or iOS suspends/terminates
the app. It checks whether a *finite, user-initiated*
iOS 26 continuous background task keeps the USB relay available while the
app is not visible. The system can deny or expire this task. It is not an
always-on VPN, and does not require Network Extension entitlements. It has
no jailbreak code, silent audio keepalive, private APIs or location tracking.
No claims about carrier billing, game compatibility or unlimited background
execution are made.

## Generate the unsigned IPA on GitHub (no Windows internet or Mac needed)

1. Create a new PRIVATE GitHub repository, initialize it with a README.
2. Upload the contents of this folder, including the hidden **.github**
   folder. If uploading through the website, make sure the workflow is
   at exactly `.github/workflows/build.yml`, not inside another folder.
3. Open Actions → Build USB Gaming Bridge IPA → Run workflow.
   A push to the main branch also triggers a build.
4. When the run is green, select its USBGamingBridge-IPA artifact.
   Download and extract that artifact ZIP in Files on the iPhone.
5. Inside it, find `USBGamingBridge-v0.2-unsigned.ipa`.

The macOS 26 runner includes Xcode with the iOS 26 SDK. The workflow
runs native relay tests first, then builds an arm64 executable using the
official iPhone SDK, creates an app bundle and packages it as an unsigned
IPA. It does not require signing certificates in GitHub or your Apple ID.
An unsigned IPA must be signed before installing. Repository visibility,
Actions quotas and GitHub permissions are under your control.

You can also run `bash build.sh` on a Mac with Xcode 26+, or override
the build-time ID with `BUNDLE_ID=com.example.bridge bash build.sh`.

## Install with Signulous

1. Open the Signulous signing dashboard for your registered iPhone.
2. Upload the **unsigned IPA** from the GitHub artifact, not the source
   ZIP and not the artifact ZIP.
3. Sign and install. If the service provides an option to retain the
   bundle identifier, retain **com.usbgaming.bridge**.
4. Follow the service's normal installation instructions. You do not need
   to install a VPN configuration.

If the signing service rewrites the bundle ID without updating
BGTaskSchedulerPermittedIdentifiers to the same prefix, the app will
clearly say background is unavailable; foreground mode still works.
For a fixed signing ID, run the workflow again with that exact bundle_id.
Actual Signulous signing has not been tested here. Paid Signulous is not
a guarantee the service preserves this configuration.

## Connect to the existing Windows package

1. Close a-Shell mini, ProxyDeck and any earlier phone relay. Stop the
   previous Windows tunnel with Ctrl+C.
2. Enable cellular on your iPhone and use the Lightning USB data cable.
   Turn off Wi-Fi and Personal Hotspot for this test. Unlock and trust
   the computer if prompted.
3. Open USB Gaming Bridge, select 1082 and **Start until stopped**.
   This establishes the baseline. Use the same previous Windows package
   (not both a-Shell and this app). Launch START.cmd as before.
4. Run TEST-UDP.cmd. Check the app shows a UDP sent count and UDP replies.
   Try loading a site. If either test fails in foreground, fix that before
   testing the lock screen. Discord and Rust may still fail; UoT is not
   native end-to-end UDP.
5. Stop the Windows launcher, then press Stop session on the phone.
   Select **15 min** for a quick test or up to **8 hr**, then **Start with background test**. Wait until it says
   **Background task active**. If denied, keep the app visible instead.
6. Relaunch START.cmd. Optionally copy Windows-Lock-Test to the PC and
   run LOCK-TEST.cmd after the tunnel starts. It runs a tiny HTTPS
   and STUN check every round for about 2 minutes. Wait for two good
   readings, lock the phone for 60 seconds, then unlock.
7. Compare the readings. If TCP or UDP stops only while locked, the
   background experiment has failed under this phone/signing setup.
   Check whether the app indicates expiration, or whether unlocking
   resumes the same session. Send the status and test output back.
8. Use Stop session to end the relay. It has no automatic stop timer. The
   selected duration applies only to the system background task; when that
   expires, the relay can remain active while the app is foregrounded. Request
   more background time manually if desired. Keep the phone screen awake for
   foreground fallback.

For the alternate **1083** port, change the port in the existing
Windows/Start-Connection.ps1 from
`[OfflineIPhoneUsb]::Start($device, 1082, 1080)`
to `[OfflineIPhoneUsb]::Start($device, 1083, 1080)`.
The local PC port 1080 stays the same.

The listener accepts new connections while active and the Windows
forwarder may reconnect clients. A broken USB cable/trust/session or
OS suspension can still require restarting the PC launcher and relay.

## Validation and technical details

- Portable C relay tests are run on the development machine and by CI:
  TCP full-duplex transfers and half-close, hostname destinations,
  unsupported authentication rejection, IPv4/IPv6 UoT v1 datagrams,
  multiple UDP endpoints, port conflict, stop and reconnect.
- The native iOS UI uses UIKit and BackgroundTasks. The background request reports elapsed progress and ends on expiration;
  the relay listener itself does not have a countdown; it requests immediate execution
  so a denied background task is visible to the user rather than silently
  queued. Foreground mode keeps the screen awake while the relay runs.
- The listener is loopback-only. A TCP/UDP relay is not encryption or malware
  protection. Keep the phone paired with a trusted PC. Respect the carrier's
  plan and network policies.
- No Xcode build, Signulous install, USB lock-screen session, or real gaming
  test was performed in the Linux development environment. A green Actions
  build verifies compilation, not whether iOS lets this relay keep running.
- References:
  - https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados
  - https://developer.apple.com/documentation/technotes/tn3120-expected-use-cases-for-network-extension-packet-tunnel-providers
  - https://sing-box.sagernet.org/configuration/shared/udp-over-tcp/
