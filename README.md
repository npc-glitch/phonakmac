# phonakmac

**Control the streaming/surroundings mix of Phonak hearing aids from your Mac.**

On Android and iOS, the myPhonak app has a slider that sets how much of the room
(the hearing aids' microphones) you hear versus the audio streamed from your phone.
On a Mac there is no such control: macOS only sees the aids as a regular Bluetooth
headset, so you are stuck with whatever mix the aids default to.

phonakmac adds that slider to the Mac, as a small menu bar app and a terminal UI.

> **Unofficial.** Not affiliated with, endorsed by, or supported by Sonova AG or Phonak.
> It talks to the aids over a private protocol that was reverse-engineered from Bluetooth
> traffic. Use at your own risk; see [Safety](#safety).

## What you get

**Phonak Mix — menu bar app.** A hearing-aid icon in the menu bar. Clicking it shows:

- the mix slider, *Surroundings ↔ Media*, in the same 11 steps as myPhonak (middle = 50/50)
- battery level for the left and right aid
- Connect / Disconnect

It has no Dock icon, starts at login, and reconnects to the aids by itself.

**`aidman` — terminal UI.** The same controls in your terminal, driven with vim keys,
with an animated samurai who draws, slashes and sheathes his sword on launch.

```
  aidman · hearing aid mix
              ,
             (")
            /|=|\
           / |=| \
            \|=|==o=======
             / \
            /   \
          _/     \_

  › Mix      Surroundings ━━━━━━━━━━●────────── Media
             5/10 · 50/50

    Battery  L 38% [▮▮▯▯▯]   R 34% [▮▮▯▯▯]

     Disconnect

  h/l adjust · 0/$ ends · M 50/50 · j/k move · enter toggle · s slash · q quit
```

| Key | Action |
|---|---|
| `h` / `l` | one step toward surroundings / media |
| `0` / `$` | all surroundings / all media |
| `M` | back to 50/50 |
| `j` / `k` | move between the slider and the Connect button |
| `Enter` / `Space` | connect or disconnect |
| `s` | replay the samurai |
| `q` | quit (the menu bar app keeps running) |

`aidman` is a remote for the menu bar app (it starts the app if needed), so both always
show the same state and only one program talks to the aids.

## Compatibility

Tested on **one pair of Phonak aids** (model number `067-1500`, Bluetooth LE firmware
1.0.9.0) with macOS 27 on Apple silicon. Builds are universal (Apple silicon + Intel) and
target macOS 14 or later.

Other Phonak models that use the myPhonak app may well use the same protocol, but that is
untested. If yours don't respond, see [Adapting to other aids](#adapting-to-other-aids).

## Install

1. Download `PhonakMix-<version>.zip` from [Releases](../../releases) and unzip it.
2. Move **PhonakMix.app** to `~/Applications` (or `/Applications`).
3. The app is not notarized, so the first launch needs one of:
   - right-click the app → **Open** → **Open**, or
   - `xattr -dr com.apple.quarantine ~/Applications/PhonakMix.app`
4. Allow Bluetooth access when macOS asks.
5. Optional, for the terminal UI:
   ```sh
   ln -s ~/Applications/PhonakMix.app/Contents/MacOS/aidman /opt/homebrew/bin/aidman
   ```
   (any directory on your `PATH` works)

### First connection

- **Turn off Bluetooth on your phone.** While the phone is connected to the aids'
  control channel, the aids don't offer it to the Mac.
- **Accept the pairing request.** The first time the Mac connects to each aid, macOS
  shows a Bluetooth pairing prompt and the aid beeps. Without pairing the aids reject all
  commands. This is a one-time step per aid.
- If one aid doesn't show up, restart it (on/off or out of the charger): the aids
  advertise most reliably right after starting.

## Build from source

Requires the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/npc-glitch/phonakmac.git
cd phonakmac/app
./build.sh           # builds app/build/PhonakMix.app
./build.sh install   # also copies it to ~/Applications, launches it, links `aidman`
```

The samurai lives in `app/cli/samurai.txt`: each frame starts with `@ <milliseconds> <name>`.
Edit it and rebuild.

## How it works

The aids expose a proprietary Bluetooth LE service (`D099CD20-…`) next to the normal audio
connection. Commands are small framed packets with a CRC-32 checksum. Setting the mix is
one command per aid: `4e <seq> b5 00 01 <step> 01`, with step 0 (all surroundings) to 10
(all media). Battery is a readable parameter. Before an aid accepts commands it expects the
same startup exchange the phone app performs, which the app replays from
`app/Resources/init-*.txt`.

Full notes, including the checksum recipe and what's still unknown: [PROTOCOL.md](PROTOCOL.md).

## Adapting to other aids

`tools/` has everything used to decode the protocol:

| Tool | Purpose |
|---|---|
| `tools/ble-probe` | read-only scan: lists nearby devices and dumps the aids' Bluetooth services |
| `tools/btsnoop_att.py` | decodes an Android `btsnoop_hci.log` into readable writes and notifications |
| `tools/extract_init.py` | pulls the app's startup writes per aid out of a decoded log |
| `tools/phonak_proto.py` | packet framing and checksum, with self-test against captured packets |
| `tools/mixtest` | sets the mix once on both aids, holds, and restores 50/50 |

To capture your own traffic: enable **Developer options → Bluetooth HCI snoop log** on an
Android phone, toggle Bluetooth, use the myPhonak app, then pull the log with
`adb bugreport`. **A bug report contains a lot of personal data. Don't publish it.**

## Safety

- phonakmac only sends the commands myPhonak itself sends: its startup sequence, the mix
  setting (limited to 0–10) and a battery read. It does not touch fitting or programs.
- It is still unofficial software controlling a medical device, built from observation
  rather than documentation. If an aid behaves strangely, restart it, and use the official
  app or your audiologist for anything that matters.

## License

MIT, see [LICENSE](LICENSE).
