# Multitini One

Owning an Appletini-series card isn't just having the most comprehensive Apple II card upgrade in existence. It's also about having a Zynq-7020 based custom computer that's exceptionally suited to recreate retro hardware!

Enter `Multitini`, the second firmware for the Appletini ONE. You can switch between Appletini and Multitini in seconds directly from the card's configuration menu.

Load a tape on a ZX Spectrum. Boot an Amiga into Workbench. Pick up a second controller for a game of Mega Drive hockey. You can do all three on the same Appletini ONE card.

Multitini runs the card as a standalone computer. You can use it without an Apple II host. Choose a machine from the menu, and the card configures its hardware for that machine. Each machine configuration is called a **core**, and your SD card holds the cores and your software.

## Pick a machine

| Machine | What you can do |
| --- | --- |
| Commodore 64 | Load a program from a `.d64` disk with **Mount & Run**. Choose PAL or NTSC. Try **CPU turbo** or a 16 MB RAM expansion. |
| Amiga | Boot Workbench from a hard disk image or swap `.adf` floppies. Choose an A600 ECS, an A1200 AGA, or an A1200 AGA with a 68040. |
| Apple IIgs | Boot System 6 from a SmartPort disk. Mount up to eight hard disk images. Choose stock speed or a ZipGS accelerator setting up to 100.2 MHz. Connect via Uthernet II and print ImageWriter II pages to the SD card. |
| Atari 8-bit | Run an `.xex` program or boot a read-only `.atr` disk on an NTSC 800XL. Choose the Compy Shop model for 320 KiB of RAM. |
| ZX Spectrum | Load `.tap` or `.tzx` tapes on a 48K or 128K Spectrum. Use the original tape speed for custom loaders. |
| Game Boy and Game Boy Color | Play `.gb` and `.gbc` cartridges on your display. Games with battery-backed RAM can keep their saves on the SD card. |
| Nintendo Entertainment System | Load a compatible NTSC `.nes` cartridge. Connect a second controller for two-player games. |
| Sega Genesis / Mega Drive | Choose PAL or NTSC. Play cartridge games with three-button or six-button controls. |
| Vectrex | Play a vector game with its color overlay, or run a Vectrex32 BASIC program. |

## What you need

- An Appletini ONE card set up for standalone power with the 5 V jumper on, or inside an Apple II host (but the Apple II will need to be turned on to give the card the ok to boot).
- A display that accepts the card’s HDMI video output.
- A USB keyboard. Connect it to the USB1 host port. Use a USB hub to add a mouse or controllers.
- An SD card and a computer that can copy files to it.
- Your own games, programs, and operating system disks. Some machines also need a system ROM. For example, an Amiga needs the Kickstart ROM for the model you select. See the [Kickstart file guide](sd/multitini/cores/amiga/roms/readme.txt).

## Install Multitini 0.9.2

Golden Boot is the card’s startup and recovery program. These steps assume your card has Golden Boot with multiboot support. If you need to check or update Golden Boot, see the [multiboot guide](docs/MULTIBOOT.md).

1. Back up the files on your SD card, including your saved games.
2. Download [Multitini-092.zip](https://github.com/hasseily/multitini-one/releases/download/M0.9.2/Multitini-092.zip). The installer contains `FIRMWARE-MULTITINI.BIN` and an `sd` folder.
3. Extract the ZIP on your computer.
4. Copy the **contents** of `sd` to the top level of the SD card. Merge the `multitini` folders and replace the packaged files. Keep your own ROMs, media, saves, and settings. For the IIgs, update `core.cfg`, `apple-iigs-native.bin`, and `roms/hdd.rom` together with the firmware.
5. Check that `FIRMWARE-MULTITINI.BIN` and the `multitini` folder are side by side on the card.
6. Open the folder for your machine under `multitini/cores/`. Follow its `roms` instructions if the machine needs system ROMs.
7. Copy your game or disk images into that machine’s `media` folder. For example, a Game Boy Color cartridge goes in `multitini/cores/gbc/media/`.
8. Eject the SD card from your computer. Insert it into the Appletini ONE with the power off.
9. Turn on the card. Golden Boot installs Multitini. After a successful update, it renames the firmware file to `FIRMWARE-MULTITINI.OK`.
10. If the card starts in Appletini, open **Boot Settings**. Select **Switch to Multitini**.

**Optional Golden Boot update.** The [release](https://github.com/hasseily/multitini-one/releases/tag/M0.9.2) includes Golden Boot B2.0.8 separately. To update from Multitini, copy `BOOT.BIN` to the SD card root. Open **F12 → About → Update Golden Boot...** and follow the prompts. Keep power connected until the update finishes.

## Adjust the IIgs display

Start the Apple IIgs core and open **F12 → Options**. Choose **Default border** to set the color for the next IIgs startup. **System** follows the IIgs Control Panel. Turn on **Fill screen** to extend the border into the margins without stretching the picture.

Under **F12 → Effects → Persistence**, try **Light**, **Medium**, or **Strong** to adjust how long the trails behind moving text and graphics remain visible.

## Set up IIgs networking and printing

Start the Apple IIgs core and open **F12 → Options**. Both options start off and can be used together.

- **Uthernet II** uses slot 1. Select slot 1 in your IIgs Uthernet II driver.
- **ImageWriter II** saves PNG pages in `/printouts` on the SD card. In the IIgs Control Panel, set slot 1 to **Printer** for the GS/OS printer port or **Your Card** for the print-only Super Serial Card. Restart the IIgs after changing the slot setting.

Pages finish after five seconds of inactivity. Use **Finish page** to save immediately and **Printouts** to preview pages. See the [slot 1 test](docs/APPLE_IIGS_HARDWARE_TEST.md#slot-1-test-on-gs925) for a short Applesoft example.

## Play your first cartridge

Try a Game Boy game first if you have a `.gb` or `.gbc` file. Start at the Multitini standby screen with the cartridge file on your SD card.

1. Press **F12** to open the menu.
2. On **Cores**, use the arrow keys to select the Game Boy Color core. Press **Enter** to start the core.
3. Press **Tab** to open **Media**. Select **Cartridge**. Press **Enter** to see your cartridge files.
4. Select your cartridge file. Press **Enter** to load it.
5. Press **F12** to close the menu and play.

To switch machines, open **Cores** again. Use **Left** or **Right** to choose a model if the machine has more than one. The **Media** tab shows the drives and cartridges for the machine you select.

## Make it yours

**Set up a controller.** Open **Controls → Controllers** while your core is running. Select a controller. Assign its buttons. Choose **Save changes**. Each controller has its own settings for each core. A second player can use a different layout. You can also assign keyboard keys to game controls.

**Use the menu from the couch.** Press **Home** on a controller that has a recognized Home button. You can also hold **Select** and **Start** together for half a second. Use the shoulder buttons to change tabs.

**Save the high score screen.** Press **Print Screen** to capture the game with its video effects. Press **Shift + Print Screen** to include the border and any open menu. Look in the `screenshots` folder on the SD card for the PNG files.

**Add another game.** Save your work first. Connect your computer to USB0. Select **System → USB SD card** to copy files with the card still in the Appletini. Eject the card on your computer when you finish. Multitini restarts the core when local access resumes. See the [USB file transfer guide](docs/USB_SD_MOUNT.md).

For more options, see [controller setup](docs/USB_INPUT.md), [video settings](docs/VIDEO_SETTINGS.md), and [Vectrex overlays](docs/VECTREX_OVERLAYS.md). For source licenses and credits, see the [license guide](licenses/README.md).
