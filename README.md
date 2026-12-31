<div align="center">

<img src="docs/icon.png" width="104" alt="Pluginsert icon">

# Pluginsert for Pro Tools

**Put plug-ins and sends on your Pro Tools tracks with one click or one tap.**

Select tracks in Pro Tools, press a pad, and the plug-in is on all of them.<br>
Use it on your Mac, on an iPad, or both together.

**[Download for Mac](https://github.com/shafriryuval-code/Pluginsert-for-ProTools/releases/latest/download/Pluginsert-macOS.zip)**

<sub>Free and open source. macOS 13 or later, Apple Silicon and Intel.</sub>

<img src="docs/mac.png" width="760" alt="The Pluginsert window on the Mac">

</div>

## What it does

* **Plug-in pads:** choose from your installed plug-ins and get a pad for each, sorted by type: EQ, Dynamics, Reverb and more.
* **Search:** type part of a name and press Return. `b pro-q` puts Pro-Q 3 in insert B.
* **Sends:** color an aux track purple in Pro Tools and it gets a pad. Press it to add a send to that aux on the selected tracks.
* **New Aux:** creates a stereo aux and routes the selected tracks to it.
* **Replace:** asks first if the insert you chose is already in use.
* **Undo:** removes the last plug-in you added with Pluginsert. This clears Pro Tools' own undo history.
* **iPad:** the same pads, plus transport, markers, click and tempo.
* **Colors:** turquoise or Pro Tools purple, in **Tools › Colours**.

## Install

You need macOS 13 or later and Pro Tools (tested with 26.4 and 26.11).

1. [Download Pluginsert](https://github.com/shafriryuval-code/Pluginsert-for-ProTools/releases/latest/download/Pluginsert-macOS.zip), unzip it and drag it to **Applications**.
2. Open it. macOS says "Pluginsert.app" Not Opened. Click **Done**, not Move to Trash.
3. Go to System Settings › Privacy & Security, scroll down and click **Open Anyway**.
4. In Privacy & Security › **Accessibility**, switch Pluginsert on.

**Updating from an older version?** In the Accessibility list, remove the old Pluginsert with **−**, then add the new one with **+**. Switching it off and on is not enough.

## Use

1. Click **Scan Plug-ins**, choose your plug-ins and click **Make Pads**. This replaces any pads you already have, except sends.
2. In Pro Tools, show the inserts and sends in the Mix or Edit window.
3. Select tracks and press a pad. To choose the insert, click a letter from A to J first.

## Connect the iPad

The iPad needs no app from the App Store. It opens a page that comes from your Mac, so keep Pluginsert open on the Mac.

1. Connect the iPad to the same Wi-Fi network as the Mac. The Mac can also be on a cable to the same router.
2. In Pluginsert on the Mac, click **iPad**. A QR code appears.
3. Open the iPad's Camera, point it at the code and tap the link that appears. The Pluginsert page opens in Safari. If it doesn't, type the address shown under the code into Safari.
4. In Safari, tap Share, then **Add to Home Screen**.
5. Next time, open Pluginsert on the Mac and tap its icon on the iPad. It connects by itself.

<div align="center">
<img src="docs/ipad.png" width="600" alt="Pluginsert on the iPad">
</div>

* **Connected?** The dot beside the logo is green. Red means the iPad can't reach the Mac.
* **Both together:** choose a type or page on one and the other follows. Search and the iPad's Transport tab stay separate.
* **Transport tab:** play, record, markers, click, tempo and meter.
* **Keep the link private.** Anyone on your network who has it can control Pluginsert.

## Something wrong?

<details>
<summary>Nothing is inserted</summary>

In System Settings › Privacy & Security › Accessibility, remove Pluginsert, add it again and switch it on. Then choose **Tools › Restart Pluginsert**.

</details>

<details>
<summary>It says no inserts or sends are showing</summary>

Show them in the Mix or Edit window, from Pro Tools' View menu.

</details>

<details>
<summary>The iPad doesn't connect</summary>

Click **iPad** on the Mac, then **Test on this Mac**. If the page opens there, the problem is the network:

* Both must be on the same network. Guest and office networks often block this.
* In System Settings › Network › Firewall › Options, allow incoming connections for Pluginsert.
* In Privacy & Security › Local Network, switch Pluginsert on.

</details>

<details>
<summary>The SENDS page is empty</summary>

Only purple aux tracks are added by themselves. Click **Scan Sends** to choose others.

</details>

## Contact

Questions, problems or just to say hi: [shafriryuval@gmail.com](mailto:shafriryuval@gmail.com?subject=Pluginsert)

## License

MIT, see [LICENSE](LICENSE). Not affiliated with Avid. Pro Tools is a trademark of Avid Technology.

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
