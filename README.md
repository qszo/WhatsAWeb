# Linked Chat (WhatsApp linked-device client for iOS 4 – 15)

A small Node server that links to your WhatsApp account as a **linked device**
(QR code or pairing code), plus a plain-ES5 web page you open in Safari on the
iPhone/iPad/iPod. The heavy lifting happens on the server, so the old device
only needs to render basic HTML and make XHR requests.

```
iOS Safari (iOS 4-15)  <--HTTP/JSON-->  this server (Node 18+)  <--WhatsApp multi-device-->  WhatsApp
```

> **Heads up:** this uses the unofficial Baileys library. WhatsApp's Terms of
> Service don't allow unofficial clients and the linked account can be
> restricted or banned. Use it for personal experiments, ideally with a
> secondary number, and not for anything you depend on.

## Run it

Requires Node.js 20 or newer on a computer/server that stays on (a PC, Raspberry Pi, VPS...).

> Want it as a self-contained iPhone/iPad app with no separate server? See `ios-app/README-IOS.md`.
> That includes a GitHub Actions workflow (`.github/workflows/build-deb.yml`) that builds `.deb` packages
> for jailbroken devices, rootful and rootless.

```bash
npm install
APP_PASSWORD='choose-a-strong-password' npm start
```

The console prints the address to open on your iOS device, e.g. `http://192.168.1.20:3000/`.

| Variable | Default | Meaning |
|---|---|---|
| `APP_PASSWORD` | random, printed at start | Password the web page asks for. **Set your own.** |
| `PORT` | `3000` | HTTP port |
| `HOST` | `0.0.0.0` | Interface to listen on (`127.0.0.1` to keep it local) |
| `AUTH_DIR` | `./auth_state` | Where the WhatsApp login session is stored. Treat it like a password. |

## Link your account

1. Open the page in Safari on the iOS device and sign in with the password.
2. **QR code:** on a phone that has WhatsApp, go to *Settings → Linked devices → Link a device* and scan the code shown on the page.
3. **Same device:** you can't scan a QR code shown on the phone you're holding. Use *Get code* on the page instead: enter your number with country code, then in WhatsApp choose *Linked devices → Link a device → Link with phone number instead* and type the 8-character code.

After linking, the session is saved in `auth_state/` and survives restarts.

## About old iOS versions

* The page is ES5 only and avoids features missing on old Safari (no `fetch`, flexbox, `position: fixed`, arrow functions, CSS variables). The QR code is rendered on the server as a PNG, so the device doesn't need a QR library.
* **HTTPS caveat:** iOS 4 – 8 or so can't talk to modern HTTPS sites (they only speak old TLS versions and lack current root certificates). For those devices, use plain HTTP on your home network or over a VPN, and don't expose the port to the internet. Newer iOS versions can sit behind an HTTPS reverse proxy (Caddy, nginx) if you want remote access.
* The password is sent in a request header on every call, which is another reason to keep plain-HTTP use inside a trusted network.
* This was syntax-checked as ES5 and the API was smoke-tested, but it hasn't been run on real iOS 4 – 15 hardware. If something misbehaves on a specific iOS version, tell me the version and what you see.

## What it does and doesn't do

Works: link by QR or pairing code, chat list, text messages in and out (individual and group chats), start a chat by phone number, unread counts, log out/unlink.

Not included: sending or viewing photos/videos/voice notes (they show as `[Photo]`, `[Voice message]`, etc.), read receipts, typing indicators, push notifications (the page polls every few seconds while open), and message history beyond what WhatsApp syncs on link plus what arrives while the server is running. Chats and messages are held in memory and are cleared when the server restarts.

## Files

* `server.js` – WhatsApp connection + JSON API (`/api/status`, `/api/pair`, `/api/chats`, `/api/messages`, `/api/send`, `/api/logout`)
* `public/index.html` – the whole client (HTML, CSS, ES5 JavaScript)
