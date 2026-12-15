# Linked Chat as a native iPhone/iPad app (everything on the device)

This Xcode project runs the whole thing inside the app: it embeds Node.js for iOS
([nodejs-mobile](https://github.com/nodejs-mobile/nodejs-mobile)), starts the same
`server.js` on `127.0.0.1` inside the app, and shows the chat page in a full-screen
web view. No separate server or computer is needed once the app is installed.

```
Linked Chat.app
 ├─ Node.js (NodeMobile.xcframework) running server.js + Baileys on 127.0.0.1:38210
 └─ WKWebView showing the chat page from that local server
```

## Quickest route: let GitHub build the .deb (jailbroken devices)

`.github/workflows/build-deb.yml` builds the app on a GitHub macOS machine, so you don't need Xcode
set up locally. It produces **two** packages:

| File | Install on |
|---|---|
| `com.example.linkedchat_<version>_iphoneos-arm.deb` (rootful) | checkra1n, unc0ver, Taurine, Odyssey and other rootful jailbreaks |
| `com.example.linkedchat_<version>_iphoneos-arm64.deb` (rootless) | Dopamine, palera1n rootless and other rootless jailbreaks |

**1. Put the project on GitHub.** The folder that contains `server.js`, `ios-app/` and `.github/` must be the
root of the repository.

```bash
cd wa-oldios
git init -b main && git add . && git commit -m "Linked Chat"
git remote add origin https://github.com/YOUR-NAME/linked-chat.git
git push -u origin main
```

**2. Run the workflow.** On GitHub: *Actions → Build .deb → Run workflow*. You can set the version and
the bundle identifier (also the package name; use something unique to you). It takes roughly 10–20 minutes.
When it finishes, open the run and download the **LinkedChat-debs** artifact (a zip containing both `.deb` files).

To publish a proper release instead, push a tag: `git tag v1.0.0 && git push origin v1.0.0`. The `.deb`
files are then attached to a GitHub release automatically.

**3. Install on the device.** Copy the right `.deb` to the device (AirDrop is not needed: Safari download,
Filza, or `scp`). Open it in Filza and tap *Install*, or open it with Sileo/Zebra, or over SSH run
`dpkg -i file.deb` (rootless: `/var/jb/usr/bin/dpkg -i file.deb`). The package runs `uicache` so the icon
appears; if it doesn't, respring.

**Install from a Sileo/Zebra/Cydia repo (updates included).** Each successful run also publishes the packages
as an APT repository on the `gh-pages` branch. Turn it on once: *Settings → Pages → Build and deployment →
Deploy from a branch → `gh-pages` / `/ (root)`*. Then open `https://<your-user>.github.io/<repo>/` on the
device and tap the button for your jailbreak, or add the URL by hand:

* rootless: `https://<your-user>.github.io/<repo>/rootless/`
* rootful: `https://<your-user>.github.io/<repo>/rootful/`

The repo only holds the latest version; older ones stay on the GitHub release page.

Notes:

* The app is **fake-signed with `ldid`**, not signed with an Apple certificate. That works on jailbroken
  devices only; it won't install through normal sideloading or the App Store.
* Public repositories get free macOS build minutes. On a private repo with a free GitHub plan, macOS
  minutes count 10x against the monthly allowance, which a few builds can still fit inside.
* If the build fails, the run uploads an **xcodebuild-log** artifact with the full compiler output.
  The Swift/Objective-C++ code has never been compiled, so the first run may need a small fix.

## Which devices can run it

| | Supported |
|---|---|
| iOS version | **13.0 and newer** (13, 14, 15 and later) |
| Hardware | 64-bit (arm64) iPhone/iPad, i.e. iPhone 6s / iPad 5th gen and newer |
| iOS 4 – 12, or 32-bit devices | **Not possible as an on-device app.** The Node.js build for iOS only exists for iOS 13+, and Xcode on macOS Monterey can't target anything that old anyway. For those devices, run the server version (`../README.md`) on your Mac and open it in Safari on the old device. |

## What you need on the Mac (your Monterey hackintosh)

* **Xcode**: 14.2 if you are on macOS 12.5 or newer, otherwise 13.4.1. Either can build for iOS 13–15.
* **Node.js** (`brew install node`), only used to prepare the bundle.
* **XcodeGen** (`brew install xcodegen`) to generate the `.xcodeproj` from `project.yml`.
* An **Apple ID** added in Xcode (Settings → Accounts). A free one works, but apps signed that way expire after 7 days and must be re-installed from Xcode.

## Build and install

```bash
cd ios-app
./scripts/prepare.sh        # bundles server + node_modules, downloads NodeMobile.xcframework
xcodegen generate           # creates LinkedChat.xcodeproj
open LinkedChat.xcodeproj
```

In Xcode:

1. Select the **LinkedChat** target → **Signing & Capabilities**: choose your Team and change the bundle identifier (`com.example.linkedchat`) to something unique, e.g. `com.yourname.linkedchat`.
2. Plug in the iPhone/iPad, select it as the run destination, press **Run**.
3. First launch with a free Apple ID: on the device go to *Settings → General → VPN & Device Management*, trust your developer profile, then open the app again.

The first launch takes a few seconds while Node starts ("Starting…").

## Linking your WhatsApp account

The page offers two ways, same as the server version:

* **QR code:** scan it from *another* phone that has WhatsApp (Settings → Linked devices → Link a device). A phone can't scan its own screen.
* **Pairing code:** if WhatsApp is on the same device that runs this app, choose *Get code*, enter your number with country code, then in WhatsApp go to Linked devices → Link a device → *Link with phone number instead* and type the 8-character code.

The login is stored inside the app's sandbox (Application Support/wa-auth) and survives restarts. *Log out* on the chats screen unlinks it.

## How it works and what to expect

* A new random password is generated every time the app launches and passed to the local server, so no sign-in screen appears and other apps on the device can't use the server.
* iOS **suspends apps in the background**, which pauses Node and drops the WhatsApp connection. When you come back to the app it reconnects automatically. There are no push notifications, so use the real WhatsApp app if you need to be reachable at all times.
* Text messages only (media shows as `[Photo]`, `[Voice message]`, etc.). Chat history is kept in memory and cleared when the app is closed or terminated.
* The unofficial Baileys library breaks WhatsApp's terms of service. The linked account can be restricted or banned, so a secondary number is safer.

## Status: what has and hasn't been verified

Checked while preparing this:

* The bundled server runs on **Node 18.20** (the version inside NodeMobile) and starts, serves the page and answers the API.
* `prepare.sh` runs end to end, the NodeMobile download URL works, and the framework contains the `node_start(argc, argv)` function and the iOS 13 minimum that `NodeRunner.mm` and `project.yml` assume.

**Not** verified: the Swift/Objective-C++ code was never compiled (there's no Xcode where this was written) and it hasn't been run on a device. NodeMobile was built with a newer SDK than Xcode 14.2 ships, so you might see linker warnings. If the build or launch fails, send me the Xcode error text or the app's behavior and I'll fix it.
