# Pluginsert for Pro Tools

**Your go-to plug-ins and sends, one tap away.**

Select tracks in Pro Tools, tap a pad, and the plug-in or send lands on every selected track, in the
first free slot or the slot you pick. No digging through insert menus, no repeating it track by track.

Made by a mix engineer for real sessions:

* **Plug-in pads:** pages of your favourite plug-ins, coloured and arranged the way you work.
* **Send pads:** your aux tracks become pads, so a send is routed in one tap.
* **New aux in one step:** route the selected tracks to a new stereo aux.
* **iPad remote:** the same pads on an iPad over Wi-Fi, plus transport, click, tempo, meter and marker pads.
* **Works where you work:** the Mix or Edit window, and Sidecar on the iPad.

## Download and install

1. Download **Pluginsert-macOS.zip** from the [latest release](../../releases/latest) and unzip it.
   It runs on Apple Silicon and Intel Macs with macOS 13 or later.
2. Drag **Pluginsert.app** into **Applications**.
3. The app isn't notarized by Apple, so the first time, **right-click it › Open › Open**.
   If macOS still blocks it, go to System Settings › Privacy & Security and click **Open Anyway**.
4. Turn Pluginsert on in System Settings › Privacy & Security › **Accessibility**.
   Pluginsert drives Pro Tools through this permission.
5. Open Pro Tools. Pluginsert works with Pro Tools' Mix and Edit windows (tested with Pro Tools 26.4 and 26.11).

Your pads are saved in `~/Library/Application Support/Pluginsert/config.json`.

## Features

* **Tap a plug-in:** it goes into the **first free insert** of the tracks selected in
  Pro Tools.
* **Tap a slot (A–J) first:** the next plug-in goes into that slot instead. The choice
  then resets to "first free".
* **Pages** hold 64 plug-ins each. Double-click a page tab, or right-click it, to
  rename it.
* **Side panel** (status, iPad QR code, channel ticks, options) can be hidden with the
  sidebar button or ⌥⌘S.
* **Send pads:** a pad can also be a *send*. Tapping it routes the first free send
  (or the chosen slot) of the selected tracks to that bus. **Tools › Make Sends Page
  from Aux Tracks** reads the aux tracks from the Mix or Edit window and opens a list to
  tick which become send pads, labelled with each aux's input bus. Purple aux tracks are
  pre-ticked if Pluginsert has Screen Recording permission (optional; without it all are
  ticked). Sends work on mono and stereo tracks. Running it again
  replaces the "SENDS" page. **Tools › Clear All Send Pads…** empties every send
  pad in Pluginsert. Right-click a page tab › **Clear Page…** empties one page. Pro Tools
  is not touched by either.
* **New stereo aux from selected tracks:** the **New Aux** button (or **Tools › New Stereo
  Aux from Selected Tracks**, ⇧⌘A) asks for a name, then creates a stereo
  aux track via Track › New… and routes the outputs of the tracks selected in Pro Tools to it.
  Needs the I/O row showing. Pluginsert only reads the New Tracks window (driving it
  can crash Pro Tools); the name is typed in with the keyboard. Set it to 1 new Stereo Aux
  Input and press Create once by hand; Pro Tools remembers that, so afterwards it's automatic.
* **Markers:** Previous / Next marker buttons on the iPad Transport tab and the transport
  panel (they send Pro Tools' keypad "." then "−" / "+").
* **Transport panel** on the Mac shows only while Pluginsert or Pro Tools is in front.
* **UAD native:** **Tools › Prefer UAD Native (UADx) Plug-ins** makes UAD pads (e.g.
  "UAD UA 1176 Rev A") insert the native UADx version ("UADx 1176 Rev A Compressor")
  instead of the DSP one. If there's no native version, the DSP one is used.
* **iPad as an app:** open the iPad page in Safari, then Share › **Add to Home Screen**.
  It opens full screen with its own icon and reconnects by itself (it switches to the
  Mac's `.local` name, so a new IP address doesn't break it). Swipe left/right on the
  pads to change page. **＋ Aux** makes a new stereo aux from the selected tracks.
* **Transport:** the iPad Transport tab and the Mac transport window have the
  transport buttons (with Record), **click on/off** (keypad 7), **tempo (BPM) and meter**
  with a Set button (puts a tempo/meter change at the start of the session through Pro
  Tools' own dialogs), previous/next marker and a **Markers** menu (read from Pro Tools'
  Memory Locations; ↻ / Reload Markers re-reads them).
* **SENDS page:** **Tools › Add Selected Aux Tracks to SENDS Page** (⇧⌘E) adds the aux
  tracks selected in Pro Tools. **Save SENDS Page to Session Folder…** / **Load SENDS
  Page…** keep a SENDS page with each Pro Tools session.
* **Edit All Pads…** (⇧⌘P): every pad on every page in one list — rename, edit menu
  paths, and set colour / kind / clear for all ticked pads, plus find & replace.
* **Mix or Edit window:** Pluginsert works in whichever one is in front. Show the
  Inserts and Sends views in that window (View › Mix/Edit Window Views).
* Plug-ins and sends go onto the **tracks selected in Pro Tools**. The **iPad** button
  in the header shows the QR code, and the options are in the **Tools** menu.

## iPad Transport tab

The last tab on the iPad is **Transport**. It has large buttons:

* ⏮ start, ⏪ rewind (hold), ▶︎■ play/stop, ⏩ fast-forward (hold), ⏭ end and ● record.
* Scroll back / on, zoom out / in, Loop, Undo and Save.

The buttons send Pro Tools' standard shortcuts: Space, F12, Return, Option-Return,
keypad 1/2, ⇧⌘L, ⌘Z, ⌘S, ⌘[ and ⌘].

## Sidecar (iPad as a Mac screen)

1. Start Sidecar: Control Centre › Screen Mirroring › your iPad.
2. In Pluginsert choose **Transport › Arrange on iPad (Sidecar)** (⇧⌘I). The Pro Tools
   Edit window fills the iPad screen, with the **Transport panel** docked underneath:
   transport buttons, page picker, pads and insert slots.
3. The panel never takes focus away from Pro Tools. **Transport › Show Transport Panel**
   (⇧⌘T) opens it anywhere.

In Sidecar, tap with an **Apple Pencil** (finger taps don't click, but two-finger
swipes scroll).

## Build

```bash
bash scripts/build-app.sh
```

Requires macOS 13+ and Xcode or the Command Line Tools. The script also installs the build into
/Applications and opens it (set `NO_INSTALL=1` to only build).

## First run

1. **Accessibility:** System Settings › Privacy & Security › Accessibility. Add
   `build/Pluginsert.app` and switch it on. Remove any old entry first. You have to do
   this again after every rebuild.
2. **Pro Tools:** open the Mix window (⌘=) with the inserts showing (View › Mix Window
   Views › Inserts A–E, and F–J for slots F–J). Keep the Tracks list visible on the left
   of the Mix window, because Pluginsert reads the track selection from it.
3. **iPad:** put it on the same Wi-Fi as the Mac, then click **iPad** in the header and
   scan the QR code. In Safari, use Share › Add to Home Screen to get a full-screen app.

## Pads

Right-click a pad › **Edit…**. Type the plug-in's name as Pro Tools shows it, without
"(mono)", for example `UAD UA 1176 Rev A` or `SSL 4K G`. File-style names such as
`uaudio_ua_1176_rev_a` also work.

Settings live in `~/Library/Application Support/Pluginsert/config.json`. On first launch,
Pluginsert picks up the pads saved by PadInsert.

## Troubleshooting

The **Tools** menu has *Dump Pro Tools UI Tree* and *Probe Insert Menu*. They write
diagnostic files into the settings folder.


## License

MIT, see [LICENSE](LICENSE). Pro Tools is a trademark of Avid Technology; Pluginsert is not
affiliated with Avid.
