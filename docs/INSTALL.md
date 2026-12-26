# Installing LightTable on your Mac

This guide is for you if you've never used Terminal, GitHub or Xcode. It takes one step at a time and says what you should see after each one.

At the end you'll have LightTable in your Applications folder, built on your own Mac from the code in this repository.

There is no ready-made download yet, so for now you build it yourself. Early access at [apps.libertine.live](https://apps.libertine.live) is where to hear when there is one.

**LightTable is in alpha. Keep a backup of your photos, and try it on copies first.**

## Before you start

- **Your Mac**: Apple silicon (M1 or later), on macOS 26 or later. To check, open the Apple menu and choose About This Mac.
- **An Apple Account**: only to get Xcode from the App Store. You don't need a paid developer account.
- **Disk space**: have 20 GB to spare. When we measured it, everything together came to about 12 GB: Xcode 4 GB, Rust 1.6 GB, and about 6 GB for LightTable's code, its downloads and the build. The finished app is 0.4 GB.
- **Time**: most of it is waiting. On a Mac with an M4 Pro chip and a fast connection, the first build in Step 8 took three and a half minutes, downloads included. An older Mac will take longer. We haven't timed installing Xcode, Homebrew and Rust.
- **Internet**: for the downloads. After the first build, the engine builds without it.

## Step 1: open Terminal

Terminal is an app already on your Mac where you type an instruction, press Return, and read the answer.

Press Command and Space together, type `Terminal`, and press Return.

**You should see** a window with a line of text ending in `%`. That's Terminal waiting for you.

For the rest of this guide, copy each grey block, paste it into Terminal with Command-V, and press Return. Wait for the line ending in `%` to come back before the next one.

## Step 2: get Xcode

Xcode is Apple's own tool for building Mac apps. Get it from the [App Store](https://apps.apple.com/app/xcode/id497799835). It's large, so this can take a while.

Then open Xcode once. Accept the licence, and let it finish installing what it asks for. The macOS part is all you need. You can close it afterwards.

Check it in Terminal:

```bash
xcodebuild -version
```

**You should see** `Xcode` and a version number, for example:

```
Xcode 27.3
Build version 27C47
```

## Step 3: get Homebrew

[Homebrew](https://brew.sh) installs tools for you from Terminal. First download its installer:

```bash
curl -fsSL -o ~/Downloads/install-homebrew.sh https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh
```

Then run it:

```bash
/bin/bash ~/Downloads/install-homebrew.sh
```

It asks for your Mac password. Nothing appears while you type it; that's normal. Press Return when you've typed it, and Return again when it asks to continue.

When it ends, it lists "Next steps" with some lines to copy. Copy those lines into Terminal and press Return. They tell Terminal where to find Homebrew.

Check it:

```bash
brew --version
```

**You should see** `Homebrew` and a version number.

## Step 4: get XcodeGen

XcodeGen makes the project file that Xcode reads.

```bash
brew install xcodegen
```

Check it:

```bash
xcodegen --version
```

**You should see** `Version:` and a number.

## Step 5: get Rust

LightTable's photo engine is written in a language called Rust. Download its installer, from [rustup.rs](https://rustup.rs):

```bash
curl --proto '=https' --tlsv1.2 -sSf -o ~/Downloads/install-rust.sh https://sh.rustup.rs
```

Then run it:

```bash
sh ~/Downloads/install-rust.sh
```

When it shows a list of choices, press Return for the standard one.

Close the Terminal window and open a new one, so it notices the new tool. Then:

```bash
rustup toolchain install stable
```

**You should see** a line with `stable-aarch64-apple-darwin` in it.

## Step 6: get LightTable's code

You need two repositories (folders of code), side by side in one folder. The Mac app borrows two small parts from the iPhone app, which is why it needs both.

Make the folder:

```bash
mkdir -p ~/LightTable-source
```

Go into it:

```bash
cd ~/LightTable-source
```

Get the Mac app:

```bash
git clone https://github.com/Gradivis/lighttable.git
```

Get the iPhone app's code:

```bash
git clone https://github.com/Gradivis/lighttable-mobile.git
```

Check them:

```bash
ls
```

**You should see** both names: `lighttable` and `lighttable-mobile`.

## Step 7: get the healing model

The neural heal brush uses a model called LaMa (about 217 MB), which is kept [on Hugging Face](https://huggingface.co/mlboydaisuke/LaMa-CoreML) instead of here. It runs on your Mac.

Make the folder it goes in:

```bash
mkdir -p ~/Library/Application\ Support/LightTable/Models/LaMa.mlpackage/Data/com.apple.CoreML/weights
```

Go into that folder:

```bash
cd ~/Library/Application\ Support/LightTable/Models/LaMa.mlpackage
```

Get its three files, one at a time. The last one is the big one:

```bash
curl -fL -o Manifest.json https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/Manifest.json
```

```bash
curl -fL -o Data/com.apple.CoreML/model.mlmodel https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/Data/com.apple.CoreML/model.mlmodel
```

```bash
curl -fL -o Data/com.apple.CoreML/weights/weight.bin https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/main/LaMa.mlpackage/Data/com.apple.CoreML/weights/weight.bin
```

Check that all three arrived whole:

```bash
~/LightTable-source/lighttable/scripts/copy-model.sh --check
```

**You should see** `ok: matches the expected hash`.

## Step 8: build it

Go into the Mac app's folder:

```bash
cd ~/LightTable-source/lighttable
```

Make the project file:

```bash
xcodegen generate
```

**You should see** `Created project at` and a path.

Now build. This is one command, so copy the whole line:

```bash
xcodebuild build -project LightTable.xcodeproj -scheme LightTable -configuration Debug -destination 'platform=macOS' -derivedDataPath ../lighttable-build LT_DEBUG_SIGN_IDENTITY=-
```

A lot of text goes by. It can also sit still for minutes while the engine downloads and builds. Leave the window open and your Mac plugged in.

**You should see**, at the very end, `** BUILD SUCCEEDED **`.

## Step 9: put it in Applications

Open the folder your new app is in:

```bash
open ~/LightTable-source/lighttable-build/Build/Products/Debug
```

**You should see** a Finder window with LightTable in it. Drag LightTable onto Applications in the sidebar.

Then open LightTable from Applications. The first time, it welcomes you and asks where your photos should go. Nothing is made on disk until you press Finish, and you can choose Set Up Later.

You're all set. For something to try first, see [Your first photo](../README.md#your-first-photo).

## If something goes wrong

Find the message you see below. If yours isn't here, or the fix doesn't work, write to [hello@intrepidlibertine.com](mailto:hello@intrepidlibertine.com) and paste in the last twenty lines or so from Terminal.

### `command not found: brew`

Terminal doesn't know where Homebrew is yet. Run this, then try again:

```bash
eval "$(/opt/homebrew/bin/brew shellenv)"
```

If it happens in every new window, go back to Step 3 and copy in the "Next steps" lines.

### `command not found: xcodegen`

XcodeGen isn't installed yet. Go back to Step 4.

### `command not found: rustup`

Close the Terminal window, open a new one and try again. If it still says so, go back to Step 5.

### `xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory '/Library/Developer/CommandLineTools' is a command line tools instance`

Xcode is missing, or your Mac is set to use a smaller set of Apple tools instead. With Xcode in Applications, run this and type your Mac password:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

### `xcodebuild: error: 'LightTable.xcodeproj' does not exist.`

You're in a different folder. Go back to the start of Step 8.

### `No project spec found`

The same: you're in a different folder. Go back to the start of Step 8.

### `Invalid local package "CollageKit"`

The second repository is missing, or isn't beside the first. Do the `lighttable-mobile` part of Step 6, check with `ls`, then go back to Step 8. If you go on to build without it, the message is `xcodebuild: error: Could not resolve package dependencies`, and the fix is the same.

### `error: rustup has no stable toolchain`

Rust is only half installed. Run this, then build again:

```bash
rustup toolchain install stable
```

### `error: LightTable needs the LaMa model for the neural heal brush and cannot build without it.`

The next sentence says which it is. "The model is missing" means it isn't in the folder LightTable looks in. "Not the expected one" means a file didn't arrive whole. For both, do Step 7 again.

### `error: No certificate matching 'Apple Development: info@gradivis.com' found`

The end of the build command is missing, or you pressed Run in Xcode. Copy the whole line from Step 8, including `LT_DEBUG_SIGN_IDENTITY=-`, and run it in Terminal. That part tells your Mac to sign the app for your own use.

### The build is very slow, or your Mac runs short of memory

Building the engine does many things at once. This tells it to do one at a time, which takes longer and needs less memory. Run it, then the build command from Step 8 in the same window:

```bash
export CARGO_BUILD_JOBS=1
```

## Updating

Quit LightTable. Get the newest code for both:

```bash
cd ~/LightTable-source/lighttable && git pull
```

```bash
cd ~/LightTable-source/lighttable-mobile && git pull
```

Then do Steps 8 and 9 again, and choose Replace when Finder asks. Later builds only redo what changed, so they're usually quicker.

If you use client galleries with PINs, macOS may ask again for permission to read them after an update. That's because a copy you build yourself looks new to your Mac every time.

## Removing it

Quit LightTable and drag it from Applications to the Trash.

**Your photos stay where they are.** So do the finals you exported, and the `.xmp` files beside your photos, which hold each photo's main edit.

Some things live in LightTable's own folder instead: your settings, presets and edit history, any extra versions you made of a photo, and its records of photoshoots, clients and licences. Deleting that folder loses them, so export the versions you want to keep first. If you might come back, leave it alone. If you're sure, this shows it in Finder, and you can drag the `LightTable` folder to the Trash:

```bash
open ~/Library/Application\ Support
```

You can also drag the `LightTable-source` folder from your home folder to the Trash. If you don't use Rust for anything else, this removes it too, with the downloads it kept:

```bash
rustup self uninstall
```

## The iPhone app

LightTable Mobile runs in the iPhone simulator on your Mac; [its own page](https://github.com/Gradivis/lighttable-mobile) says how. Putting it on a real iPhone needs your own Apple developer team, and isn't a beginner step yet.

If you write code yourself, [BUILDING.md](BUILDING.md) has the shorter version, with the tests and the extras.
