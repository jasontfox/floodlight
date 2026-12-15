# Floodlight

Floodlight is a native Swift iOS app for managing a Deluge server on your local network. The goal is to cover the everyday and advanced workflows available in Deluge's web clients. Your Deluge server handles torrent transfers. Network access is managed outside the app, including any VPN or Tailscale setup.

Open **Server**, enter your Deluge Web URL and password, and tap **Save & Test**. Floodlight supports HTTP and HTTPS, including a reverse-proxy path. HTTP sends the password without encryption. For a self-signed HTTPS certificate, compare the displayed SHA-256 fingerprint with your server before approving it. The Deluge Web interface must have exactly one configured daemon. The Torrents tab shows the live queue, with filters for downloading, seeding, and paused torrents. It refreshes every three seconds while the tab is visible and the app is active.

## Build and test

Open `Floodlight.xcodeproj` in Xcode, select the shared **Floodlight** scheme, and run it on an iPhone simulator. Floodlight requires iOS 26 or later.

List simulator destinations, then run the tests with a simulator ID from that list.

```sh
xcodebuild -scheme Floodlight -showdestinations
xcodebuild -scheme Floodlight -destination 'platform=iOS Simulator,id=<simulator-id>' \
  -parallel-testing-enabled NO test
```

See the [design reference](DESIGN.md) for the visual treatment and [Contributing](CONTRIBUTING.md) for the development, release, and test workflow.
