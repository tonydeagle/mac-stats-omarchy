# Mac Stats for Omarchy

See how a Mac is doing from your [Omarchy](https://omarchy.org) bar, or from any phone or computer on your Tailscale network. Handy for a Mac mini running as a headless server.

- **Bar item:** live CPU and memory. Left click shows network, uptime, services and storage. Right click opens the web page.
- **Alerts:** the bar item changes color when a service stops, a drive disconnects or is nearly full, memory runs low, or the Mac can't be reached.
- **Web page:** the same numbers plus 24-hour graphs. Works on phones.

![The Omarchy bar item with its popup open, showing CPU, memory, network, services and storage](preview.png)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/page-dark.png">
  <img src="docs/page-light.png" alt="The web page, showing sample data">
</picture>

## What you need

- A Mac with Apple's command line tools (`xcode-select --install`), which include Python
- Omarchy 4, for the bar item
- [Tailscale](https://tailscale.com) connected on both

There are no other dependencies.

## Set up the Mac

```bash
git clone https://github.com/tonydeagle/mac-stats-omarchy.git
cd mac-stats-omarchy
./server/install.sh
```

It starts at login and prints the address of your stats page. If port 8787 is taken, use `./server/install.sh --port 8790`. If you already ran the installer once, change `port` in the [config file](#choose-services-and-drives) and run it again without `--port`.

## Set up Omarchy

```bash
omarchy plugin add https://github.com/tonydeagle/mac-stats-omarchy.git --enable
omarchy bar set tonydeagle.mac-stats address http://100.x.y.z:8787
```

Use the address the Mac installer printed.

## Choose services and drives

On the Mac, edit `~/Library/Application Support/Mac Stats/config.json`. See [config.example.json](server/config.example.json).

| Setting | What it does |
|---|---|
| `port` | Port for the page |
| `hosts` | Names the page answers to besides the Mac's Tailscale address. The installer fills in its Tailscale names |
| `disks` | A `name` and `path` for each drive |
| `services` with `url` | Running if the address answers |
| `services` with `process` | Running if a program with that name is running |
| `"optional": true` | Shows "Idle" instead of an alert when the service isn't running |

Then apply it:

```bash
launchctl kickstart -k gui/$(id -u)/local.mac-stats
```

## Privacy and security

- The page is served only on the Mac's Tailscale address, not on your home network or the internet.
- It has no password: every device your Tailscale rules let reach the Mac can view it.
- It answers only to the Mac's Tailscale address and the names in `hosts`, and limits how many connections it handles at once and how long each can last.
- The installer and uninstaller stop without changing anything if they find files or a login item that aren't from Mac Stats.
- It is view-only. Nothing on the Mac can be changed from it.
- The bar item asks the Mac for stats every 8 seconds, or every 4 while its popup is open. On Omarchy 4.6 and later it pauses while the bar is hidden, behind a full-screen window or on a locked screen.
- The Mac keeps about 25 hours of CPU, memory and network readings, in the same folder as the config. Nothing is sent anywhere else.

## Update

```bash
git pull && ./server/install.sh                 # on the Mac, in the cloned folder
omarchy plugin update tonydeagle.mac-stats      # on Omarchy
omarchy restart shell                           # on Omarchy, so the bar loads the new version
```

## Remove

```bash
./server/uninstall.sh                           # on the Mac; also deletes its config and history
omarchy plugin remove tonydeagle.mac-stats      # on Omarchy
```

## Tested on

An M6 Mac mini with macOS 27.3 and an Omarchy 4 desktop. It doesn't show temperatures. This is a hobby project, so fixes may take a while.

Built with help from Claude. [MIT license](LICENSE).
