# Pluginsert for Pro Tools

**Put plug-ins and sends on your Pro Tools tracks with one click or one tap.**

Pluginsert is a Mac app that turns your plug-ins into pads. Select tracks in Pro Tools, press a pad, and the plug-in is on all of them. No more digging through insert menus.

Use it the way that suits you:

* **On the computer.** A window next to Pro Tools, or on top of it, with search, pads and shortcuts.
* **On an iPad.** The same pads on a touch screen, plus transport, markers and tempo.
* **Both together.** They share the same pads, so a change on one shows up on the other.

![The Pluginsert window on the Mac](docs/mac.png)

**Using Pluginsert?** I'd love to hear from you. Say hi, ask a question or report a problem at [shafriryuval@gmail.com](mailto:shafriryuval@gmail.com?subject=Pluginsert).

**Contents:** [What it does](#what-it-does) · [Install](#install) · [First steps](#first-steps) · [Plug-ins](#plug-ins) · [Sends and auxes](#sends-and-auxes) · [Organize your pads](#organize-your-pads) · [iPad](#ipad) · [Transport panel and Sidecar](#transport-panel-and-sidecar) · [Shortcuts](#shortcuts) · [Troubleshooting](#troubleshooting) · [Good to know](#good-to-know) · [Build it yourself](#build-it-yourself)

## What it does

* **Inserts a plug-in** on every selected track, in the first free slot or the slot you choose.
* **Finds any installed plug-in** as you type part of its name or its maker.
* **Makes the pads for you** by scanning your plug-ins. Choose all of them, or only the ones you use most.
* **Sorts them by type:** Dynamics, EQ, Reverb, Delay, Saturation and more, one click each.
* **Adds sends** to your aux tracks. The SENDS page can fill itself when you open a session.
* **Creates a stereo aux** and routes the selected tracks to it in one step.
* **Asks before replacing** a plug-in, and can **undo** its last insert.
* **Controls the session from the iPad:** play, record, markers, timeline, click, tempo and meter.

## Install

**You need** a Mac with macOS 13 or later (Apple Silicon or Intel) and Pro Tools. Pluginsert was tested with Pro Tools 26.4 and 26.11. An iPad is optional.

1. Download **Pluginsert-macOS.zip** from the [latest release](../../releases/latest) and unzip it.
2. Drag **Pluginsert.app** into **Applications**.
3. Open it. The app isn't notarized by Apple, so macOS blocks it the first time. Go to System Settings › Privacy & Security and click **Open Anyway**. On older versions of macOS you can also right-click the app and choose **Open**.
4. In System Settings › Privacy & Security › **Accessibility**, switch Pluginsert on. This is how it works Pro Tools' menus for you, and nothing can be inserted without it.

**Updating from an older version?** Quit Pluginsert and replace the app in Applications. Then remove the old Pluginsert entry from the Accessibility list, add the new app and switch it on. Your pads are kept.

### Set up Pro Tools

Pluginsert uses what is visible in the Mix or Edit window, so show these there (View › Mix/Edit Window Views):

| To use | Show |
| --- | --- |
| Plug-ins | Inserts A–E, and F–J for the last five slots |
| Sends | Sends A–E, and F–J for the last five slots |
| New Aux | I/O |
| Track selection | The Tracks list at the left of the window |
| Tempo, meter and markers | The Tempo, Meter and Markers rulers in the Edit window |

## First steps

1. **Make your pads.** The first time Pluginsert opens, it lists your installed plug-ins. Untick the ones you don't want and click **Make Pads**. To do this later, click **Scan Plug-ins**.
2. **Select one or more tracks** in Pro Tools.
3. **Click a type,** such as EQ, and then a pad. The plug-in goes into the first free insert of every selected track.

That's all you need. The rest of this page is for when you want more.

## Plug-ins

### Choose the slot

Click a letter from **A to J** first, and the next plug-in goes into that insert. After that, Pluginsert goes back to the first free slot. Click the letter again to cancel.

### Search

Type part of a name or a maker, such as `la2a`, `pro-q` or `fabfilter`. Your own pads come first, then every other installed plug-in, even one without a pad.

* **Arrow keys** choose, **Return** inserts and **Esc** clears.
* **Start with a slot letter** to choose the insert too: `b pro-q` and Return puts Pro-Q 3 in insert B.
* **Drag a result onto a pad** to keep it there. On the iPad, hold it first, then drag.
* **⌃⌥⌘P** brings Pluginsert forward from any app, ready for you to type.

### Replace and Undo

If the slot you chose already has a plug-in, Pluginsert asks first: **Replace** or **Keep**.

**Undo** takes out the last plug-in Pluginsert inserted, on every track it went to. It goes one step back. If you just added an empty page with **+**, Undo removes that page first.

> **Before you use Replace or Undo:** both clear Pro Tools' own undo history. That is how Pro Tools behaves when a plug-in is removed. Undo also can't bring back a plug-in that was replaced.

### Scan Plug-ins

The scan window lists the AAX plug-ins in Pro Tools' plug-in folder, by maker.

* **All** ticks everything. **Most Used** ticks only what it finds in sessions you saved in the last 6 months and in Pro Tools' logs.
* **Color code by** gives the pads a color for each **Type** or each **Manufacturer**.
* Types come from Pro Tools itself, so open Pro Tools once on a new Mac before you scan.
* Waves plug-ins are listed only if they were used in those sessions or logs. You can still add one by hand: click an empty pad on one of your own pages and type its name.

> **Make Pads starts clean.** It clears all your pages, including your own, pinned and starred pads. Only SENDS stays. Cancel changes nothing. To keep a page, use **Tools › Save This Page…** first.

### UAD and plug-in windows

* **Tools › Prefer UAD Native (UADx) Plug-ins** makes UAD pads insert the native version when there is one, and the DSP version when there isn't.
* **Tools › Close Plug-in Window After Insert** keeps the screen tidy.

## Sends and auxes

### The SENDS page

Every pad here is an aux track. Select tracks, press the pad, and they get a send to that aux in the first free send, or in the slot you chose. It works on mono and stereo tracks.

There are three ways to fill the page:

* **By itself.** Color an aux track **purple** in Pro Tools and it appears on the SENDS page. When the session closes, the page empties.
* **Scan Sends** lists all the aux tracks in the session. Tick the ones you want and click **Make Page**. This replaces the send pads that were there.
* **Tools › Add Selected Aux Tracks to SENDS Page** adds the ones selected in Pro Tools.

You can save a SENDS page in the session folder and load it later, both from the **Tools** menu. The palette button beside SENDS changes its color, using Pro Tools' own Color Palette.

### New Aux

Select tracks, click **New Aux** (**+ Aux** on the iPad) and type a name. Pluginsert creates a stereo aux track and routes the outputs of the selected tracks to it. Pro Tools can't undo a new track or a changed output.

If Pluginsert can't set the New Tracks window by itself, it asks you to set it to 1 Stereo Aux Input and press Create. Pro Tools remembers that for next time.

## Organize your pads

* **Move:** drag a pad to another spot. The pads after it move along.
* **Pin:** right-click › **Pin to Top** keeps a pad first.
* **Star:** right-click › **Star** also puts it on a **★ Starred** page.
* **Edit:** right-click › **Edit…** changes the plug-in, name or color. Pluginsert completes the name as you type.
* **Delete:** hold a pad down, then click **Delete Pad**.
* **Your own pages:** click **+** for a new page, for example Vocals or Drums. Double-click its tab to rename it. **−** removes the page.
* **Save and load pages:** right-click a page tab, or use the **Tools** menu.
* **Many pads at once:** **Tools › Edit All Pads…** lists every pad, with find and replace.

On the iPad, hold a pad and drag to move it. Hold it and let go to pin, star or delete it. Editing and scanning plug-ins are done on the Mac.

**Keep on top** keeps the window above Pro Tools.

## iPad

![Pluginsert on the iPad](docs/ipad.png)

The iPad doesn't need an app from the App Store. The Mac makes the page and the iPad opens it in Safari, so **Pluginsert must be running on the Mac**.

### Connect

1. Put the iPad and the Mac on the same network.
2. In Pluginsert on the Mac, click **iPad** and scan the QR code with the iPad's camera.
3. In Safari, choose Share › **Add to Home Screen**. Pluginsert now opens full screen with its own icon and reconnects by itself.

The dot beside the logo is green when the iPad is connected to the Mac, and red when it isn't. A phone works too, with fewer pads across.

> The QR code contains a private key. Anyone on your network who has that link can control Pluginsert, so don't share it.

### Pads

The iPad has the same search, types, SENDS, Undo and slots A–J as the Mac. Swipe left or right to move between types and pages.

### Transport

* **Play, stop, record,** start and end. Hold rewind or fast-forward to keep moving.
* **Timeline:** see where you are and drag to move through the session.
* **Markers** appear as pads. Tap one to jump to it.
* **Click** on or off.
* **Tempo and meter:** press − or +, tap the beat on **TAP**, or type a value and press **Set**. The change goes in at the playhead.

For the timeline, set Pro Tools' main counter to Bars|Beats or Min:Sec.

## Transport panel and Sidecar

**Transport › Show Transport Panel** opens a small floating panel on the Mac with transport buttons, markers, click, tempo and meter. Here, tempo and meter are set at the start of the session. The panel shows only while Pro Tools or Pluginsert is in front.

If you use the iPad as a second Mac screen with Sidecar, choose **Transport › Arrange on iPad (Sidecar)**. The Edit window fills the iPad and the panel sits under it. Tap with an Apple Pencil, because Sidecar doesn't click with a finger.

## Shortcuts

| Shortcut | What it does |
| --- | --- |
| ⌃⌥⌘P | Bring Pluginsert forward from any app and search |
| ⌘F | Search |
| ⇧⌘A | New stereo aux from the selected tracks |
| ⇧⌘E | Scan Sends |
| ⇧⌘P | Edit All Pads |
| ⇧⌘T | Show the Transport Panel |
| ⇧⌘I | Arrange on iPad (Sidecar) |

Except for ⌃⌥⌘P, these work when Pluginsert is in front.

## Troubleshooting

**Nothing is inserted.** Check that Pluginsert is on in System Settings › Privacy & Security › Accessibility. If it is already on, remove it from the list, add it again and choose **Tools › Restart Pluginsert**.

**"No inserts showing" or "No sends showing".** Show them in the Mix or Edit window, as in [Set up Pro Tools](#set-up-pro-tools).

**"A menu is open in Pro Tools".** Close the menu and try again.

**The iPad can't connect.** Click **iPad**, then **Test on this Mac**. If the page opens there, the problem is the network:
* Both devices must be on the same network. Some guest and office networks don't let devices reach each other.
* In System Settings › Network › Firewall › Options, allow incoming connections for Pluginsert.
* In Privacy & Security › Local Network, switch Pluginsert on.

**The SENDS page stays empty.** Only purple aux tracks are added by themselves. Color them in Pro Tools, or click **Scan Sends**.

**Something else.** Click **Show log** to see what happened. **Tools › Save Diagnostics for Support** makes a file you can [email me](mailto:shafriryuval@gmail.com?subject=Pluginsert). It contains text from your Pro Tools windows, such as track names.

## Good to know

* **Pluginsert works Pro Tools for you.** It opens the same menus you would, so Pro Tools comes to the front while it works. Wait for it to finish before you click.
* **It stays on your network.** There is no account and nothing is sent over the internet. macOS may ask to let Pluginsert read some folders. It uses them to find your plug-ins and sessions.
* **Your pads** are saved in `~/Library/Application Support/Pluginsert/`, with automatic backups in the `Backups` folder there.

## Build it yourself

You need macOS 13 or later and Xcode or the Command Line Tools.

```bash
NO_INSTALL=1 bash scripts/build-app.sh
```

The app is made in `build/`. Without `NO_INSTALL=1`, the script also replaces the copy in Applications, resets its Accessibility permission and opens it. macOS asks for that permission again after every build.

## License

MIT, see [LICENSE](LICENSE). Pro Tools is a trademark of Avid Technology. Pluginsert is not affiliated with Avid. Plug-in names belong to their owners.

<details>
<summary>Icon credit</summary>

The plug in the logo is based on "plugs-connected" from [Phosphor Icons](https://github.com/phosphor-icons/core), MIT License,
Copyright (c) 2023 Phosphor Icons. Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software
is furnished to do so, subject to the following conditions: The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
</details>
