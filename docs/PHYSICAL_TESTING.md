# Physical Testing

This guide covers testing NoUSB's host one-shot boot on real hardware. Read all of it before arming anything.

## What it does

`nousb boot arm` makes the computer boot an official Linux live installer **once**, without a USB stick:

1. It re-verifies the pinned ISO (exact size and SHA-256) and backs up the firmware boot entries (and the BCD store on Windows) to `.nousb/host-boot/<plan>/backup/`.
2. It copies the ISO to `<staging volume>/NoUSB/<token>/` and verifies the copy.
3. It copies the ISO's own signed `BOOTX64.EFI` (shim), `grubx64.efi`, and `mmx64.efi` to `\EFI\NoUSB\` on the EFI System Partition, and writes a generated `grub.cfg`. That configuration loop-mounts the ISO and boots its kernel with `iso-scan/filename=` (plus `toram` or `rd.live.ram=1` when RAM allows). Ubuntu images also get `\.disk\info` and `\boot\grub\grub.cfg` on the ESP, because Ubuntu's image GRUB looks for its configuration there. When `toram` is enabled for a Casper image, RevX also writes a small (~1.8 KiB) uncompressed **unsigned** SVR4 `070701` cpio initramfs overlay (`\EFI\NoUSB\casper-detach.cpio`) overriding `scripts/casper-bottom/05mountpoints` so that when `TORAM=Yes`, `PERSISTENT` is empty, and `/root/cdrom` is on `tmpfs`, it detaches loop devices backed by `/isodevice/*` and unmounts `/isodevice` (falling back to moving `/isodevice` to `/root/isodevice` if `umount` fails) before `run-init` hides `/isodevice`. Existing files are never overwritten.
4. It creates a firmware entry named `NoUSB One-Shot Installer` **outside** the persistent boot order and selects it for the next boot only. Windows uses `bcdedit /set {fwbootmgr} bootsequence`. Linux uses `efibootmgr --create-only` followed by `--bootnext`.
5. It checks that the persistent boot order is unchanged and that the one-shot selector reads back correctly. If any step fails, it undoes every completed step.

Firmware consumes the one-shot selector at the next boot, so every boot after that returns to the current OS. `nousb boot cleanup` deletes the entry, the ESP files, and the ISO copy. Each transaction step is recorded in `.nousb/host-boot/state.json` and in the operation journal.

The default and standard boot-enabled builds leave partition layouts, filesystems, encryption settings, persistent boot order and Secure Boot keys alone. The optional QEMU test feature described below can initialize a designated blank virtual disk. The official installer handles OS installation and disk selection after boot.

## Experimental one-disk desktop builds

The desktop feature `single-disk` enables resizing on supported PCs. It is off in default and standard boot-enabled releases. Build with `pnpm tauri build --features single-disk` in `apps/desktop`. This path changes partition sizes permanently and can lose data if interrupted. Use a restorable backup, keep recovery keys available, and test on a disposable machine first.

In the elevated app, open **Boot once**, choose the target and ISO, leave the staging override empty, and review the plan. Type the displayed phrase including the resize amount, disk identifier and restart suffix when shown. Press **Prepare and restart**. Keep power connected throughout preparation and shutdown. The installer still asks for license acceptance, installation destination and other choices. Never erase the Windows installer partition while Setup is using it.

| Direction | Automatic preparation and limits |
| --- | --- |
| Windows 11 to Ubuntu Desktop 24.04 | The ordinary path uses readable storage when available. For an encrypted NTFS C: on one healthy GPT disk, the app waits up to 30 minutes for ongoing encryption, checks Windows shrink limits, then releases 8 GiB and verifies the pinned image on the new partition. Requires 16 GiB free after obtaining the ISO, at least 32 GiB left on C:, 512-byte logical sectors, enough RAM for the live image and sufficient EFI space for the kernel, initramfs and reserve. Does not suspend BitLocker. |
| Ubuntu to Windows 11 | One fixed GPT disk, 512-byte logical sectors, EFI partition 1 and aligned plain ext4 root partition 2 with 4 KiB blocks. Requires at least 40 GiB total on root and 24 GiB available after obtaining the ISO. The app builds a FAT32 image, splits the WIM when needed and verifies it. A temporary shutdown environment checks and shrinks unmounted root by 10 GiB, then creates and verifies partition 3 before requesting a single UEFI boot. LVM and encrypted roots are unsupported. |

Use trusted media. The Windows ISO digest is optional and should be checked against Microsoft's published value. Ubuntu needs systemd, Python 3, busybox, wimtools, dosfstools, efibootmgr, fdisk, util-linux and e2fsprogs. The local Ubuntu package declares these dependencies.

**Recovery limits** — Boot cleanup cannot undo a resize. The Windows path saves a layout inventory with the boot backups. Ubuntu retains `/var/lib/revx-single` with the original and planned maps, firmware inventory and staging image. The partition and an inactive firmware entry can remain after the one-shot boot. Returning to Ubuntu after exiting Setup does not automatically enable another resize. If the offline step fails, check the actual filesystem size and partition map before recovery. Never restore a partition map blindly.

The packaged Windows ZIP and Ubuntu DEB completed both installer handoffs on the same 64 GiB QEMU disk under Secure Boot. Windows 11 Enterprise Evaluation was replaced by Ubuntu Desktop 24.04.4 and then installed again from that Ubuntu desktop. Each handoff required one typed confirmation after elevation and ISO selection. No separate installer disk, firmware selection or manual host partition setup was used.

The installers still required interaction. VM automation selected the install destinations, handled the license and account screens and acknowledged the Ubuntu media-removal prompt. Windows Setup treated ext4 as unknown. On this disposable VM we removed the Ubuntu partitions inside Setup and selected the resulting unallocated space while preserving REVXSETUP. Windows first-run setup resumed after a VM interruption and used the local test-account answer file with Sysprep. The 10 GiB staging volume remained visible as D: after installation. Never assume another machine uses the same partition numbers or drive letters.

The tested packages predate the merge with main and follow-up fixes, including the Casper noprompt option. The follow-up builds were compiled and unit-tested separately. Physical hardware, active BitLocker protection, unattended installation and recovery from power loss during a resize remain unverified.

## Support matrix

| Host | Target | Status |
| --- | --- | --- |
| Windows 10/11, UEFI, unencrypted staging volume | Ubuntu 24.04.4 Desktop/Server (casper) | Secure Boot with NTFS tested through the Ubuntu Desktop live session in QEMU. Physical testing still needed. |
| Windows 10/11, UEFI | Fedora 44 (dracut) | Blocked on NTFS (dracut cannot loop-mount from NTFS); use a FAT32 (ISO under 4 GiB) or ext4 staging volume with `--staging-root` |
| Linux, UEFI, ext4/btrfs/xfs root without LUKS | Ubuntu 24.04.4, Fedora 44 | Implemented. The full `nousb boot arm` → one boot → return → `cleanup` cycle passes in disposable VMs from Ubuntu, Fedora, and Debian (see below). Needs `efibootmgr` installed; the plan blocks without it |
| Windows or Linux, UEFI | Your own Linux live ISO (`custom`) | Supports casper (Ubuntu family), dracut (Fedora family), and compatible NixOS media. |
| Windows 11, UEFI, FAT32 staging, Secure Boot disabled | NixOS 26.11 graphical (`custom`) | Verified on the same disposable VM as the Nobara-to-Windows test. The Windows desktop stages the ISO, writes an initramfs mount override, and selects the ISO's GRUB loader through the one-time firmware entry. |
| BitLocker- or LUKS-encrypted staging volume | any | Blocked: GRUB cannot read it. Use another unencrypted volume with `--staging-root` |
| Legacy BIOS / CSM | any | Blocked |
| Linux, UEFI, empty FAT32 staging partition on a separate disk | Windows 11 | The boot-enabled desktop staged the Windows 11 25H2 ISO and reached Setup through UEFI BootNext in a Nobara VM. Requires an existing staging partition, `efibootmgr`, Linux UDF support, and `wimlib-imagex`. Physical firmware and Secure Boot enforcement still need testing. |
| macOS | any | Out of scope |

The Boot Once view lists readiness checks for the selected installer and staging volume.

### Ubuntu Desktop with Secure Boot and NTFS

The boot-enabled Windows desktop checks the system volume first. If that plan fails, it checks other fixed drives for an eligible Casper staging volume. Review the selected volume before typing the confirmation. A manual choice overrides discovery. Encrypted drives remain blocked.

With Secure Boot enabled or unknown, RevX copies the kernel and initramfs from the ISO into its own EFI directory. The EFI partition needs their combined size plus 64 MiB free. GRUB reads those files directly and Casper locates the ISO on NTFS. RevX refuses exFAT staging because loader support is unverified.

In a disposable QEMU run, Ubuntu GRUB reported an unknown filesystem when reading NTFS with the saved Windows Secure Boot variables. With the new boot path, the Windows desktop selected a separate NTFS volume automatically because the system drive was BitLocker-encrypted. One confirmation staged the ISO and restarted into Ubuntu 24.04.4 Desktop. The installed system subsequently cold booted from ext4 with Secure Boot enabled. Physical machines still need testing.

### QEMU return trip to Windows

The ordinary Linux build requires an existing empty FAT32 data partition on a separate disk. Windows Setup hides EFI system partitions. A hidden installer disk can produce a missing-driver prompt even when the controller is supported. RevX checks for GPT Microsoft Basic Data or MBR FAT32 before staging.

The Linux desktop feature `vm-blank-staging` is exclusively for disposable QEMU tests. It enables real boot changes and adds a separate confirmation for creating a GPT and FAT32 filesystem on a 12 GiB QEMU SATA disk with serial `REVXBLANK12`. The app checks the device identity, holds it exclusively and reads every byte before writing. Nonzero data blocks preparation. It mounts the new volume and reruns the Windows Setup planner before copying files. Cleanup leaves the partition layout in place.

The test used Ubuntu Noble's wimlib tools bundled with the app. Selecting the Windows 11 ISO and typing `FORMAT REVXBLANK12 AND BOOT ONCE INTO windows-11 AND RESTART` triggered preparation, WIM splitting, verification and a one-time firmware boot. Neither test required boot menu input. App launch still requires OS elevation, and the installer has its own interactive steps.

## Where the ISO comes from

| Source | Command | What arming enforces |
| --- | --- | --- |
| Download by NoUSB | `nousb image download <profile>` (desktop: "Download and verify" in the Boot once view) | Pinned size and SHA-256 |
| A copy of a pinned image you already have | `nousb boot plan <profile> --iso <path>` | The same pinned size and SHA-256; any other file is refused |
| Your own Linux live ISO | `nousb boot plan custom --iso <path> --sha256 <hex from the vendor>` | The SHA-256 you supplied. Without `--sha256` the plan warns that the origin is unverified, and arming only proves that the staged copy equals your file |

`nousb image status <profile>` shows whether the pinned image is present, partly downloaded, or absent. Casper and dracut custom ISOs need `/EFI/BOOT/BOOTX64.EFI` and `grubx64.efi`. Supported NixOS ISOs use their own `BOOTX64.EFI` and require an unencrypted FAT32 staging volume plus an ESP without an existing `EFI/BOOT/grub.cfg`. The NixOS path requires Secure Boot disabled and leaves firmware security settings as configured.

## Read-only check on a Windows host

On 2026-11-14 the default and `real-windows-boot` builds were run read-only on a physical Windows 11 PC (build 26300, UEFI, NTFS system volume, 200 MiB ESP); nothing was armed. Findings:

- `HKLM\SYSTEM\CurrentControlSet\Control\PEFirmwareType` does not exist on that build, so the plan reported "UEFI firmware was not detected" on a UEFI machine. Firmware type now falls back to `%firmware_type%` and `GetFirmwareType`.
- Without elevation, BitLocker state cannot be read (`Get-BitLockerVolume` and `manage-bde` both need Administrator), so an unelevated plan lists "encryption state unknown" as a blocker. Run the plan in an elevated terminal for the real answer.

## Disposable-VM evidence for Linux hosts

`scripts/vm/linux_host_boot_rehearsal.py` runs the real `real-linux-boot` binary inside a disposable KVM + OVMF guest. The guest is an official cloud image on a throwaway qcow2 overlay with a private copy of the OVMF variable store. No host disk, ESP, or firmware variable is attached. Each run:

1. Reboots once so the baseline `BootCurrent`/`BootOrder` is the steady-state default.
2. Checks that `boot arm` refuses a wrong phrase, then arms with the typed phrase and requires an unchanged `BootOrder` and a set `BootNext`.
3. Reboots. The host requires proof that the live installer is running: the live system's `/proc/cmdline` with `iso-scan/filename=` and a tmpfs `/cdrom`, or an OCR'd installer screen. It records the bytes read from the guest disk, which shows the full ISO was copied to RAM.
4. Resets the VM, the equivalent of rebooting from the live system without installing.
5. In the guest, requires the original `BootCurrent`, an unchanged `BootOrder`, no pending `BootNext`, then a successful `boot cleanup` that leaves no NoUSB firmware entry, ESP file, or staging directory.

```sh
cargo build --release -p nousb --features real-linux-boot --target x86_64-unknown-linux-musl
python3 scripts/vm/linux_host_boot_rehearsal.py --profile ubuntu-24.04-server \
  --nousb target/x86_64-unknown-linux-musl/release/nousb \
  --iso .nousb/artifacts/ubuntu-24.04-server/ubuntu-24.04.4-live-server-amd64.iso \
  --cloud-image ubuntu-24.04-server-cloudimg-amd64.img [--memory 12G] \
  [--secure-boot-vars OVMF_VARS-with-Microsoft-keys.fd]
```

Results on 2026-11-07 (QEMU 11.1.2, KVM, edk2 OVMF 4M, `nousb` built from `main`):

| Current OS (staging filesystem) | Ubuntu 24.04.4 Server | Ubuntu 24.04.4 Desktop | Fedora 44 Workstation |
| --- | --- | --- | --- |
| Ubuntu 24.04 cloud (ext4) | pass | pass | pass |
| Fedora 44 Cloud (btrfs subvolume `/root`) | pass | pass | pass |
| Debian 13 genericcloud (ext4, no `efibootmgr` preinstalled) | pass | pass | pass |

Installer evidence per target: Server showed Subiquity's language screen with the ISO in RAM (`/cdrom` on tmpfs, 3.3 GiB read). Desktop showed "Welcome to Ubuntu" with 6.3 GiB read. Fedora showed "Welcome to Fedora Linux" through dracut `iso-scan` plus `rd.live.ram=1`, with 2.6 GiB read.

Secure Boot: with `OVMF_CODE.secboot.4m.fd` and a variable store holding the Microsoft KEKs, Windows Production PCA 2011, and UEFI CA 2011/2023 (built with `virt-fw-vars --enroll-microsoft --secure-boot`), Ubuntu, Fedora, and Debian → Ubuntu Server passed, and Ubuntu → Fedora 44 passed. The guest kernel reported `Secure boot enabled` and lockdown, and firmware accepted each ISO's own signed shim from `\EFI\NoUSB\` without a MokManager prompt.

Before the `efibootmgr` blocker existed, Debian (no `efibootmgr` preinstalled) planned `Ready: yes`, then `boot arm` failed at its first step and rolled back cleanly. The rehearsal now requires the plan to name the missing tool before installing it.

What this does not prove: firmware other than OVMF, NTFS staging, BitLocker or LUKS hosts, Windows hosts, or installing an OS. Physical testing on real hardware is still required.

Same-disk Casper + `toram` erase test (`casper-detach.cpio`): on 2026-12-22 in a disposable non-Secure-Boot KVM/OVMF VM (7,800 MiB RAM, single 24 GiB `/dev/vda`), Fedora 44 Cloud (Btrfs `/root` on `/dev/vda3`) ran `nousb boot plan` and `nousb boot arm` (`real-linux-boot` release build, unmodified generated `grub.cfg` and `EFI/NoUSB/casper-detach.cpio`, 1,824 bytes, SHA-256 `8ac8e3b177a0e40a0fd0d92f105c4b2367c1b5135e85db0c05cb4a2dd18333d1`). Ubuntu 24.04.4 Server booted via `BootNext`, `casper.log` recorded `NOUSB-DETACH: detaching /dev/loop0` and `NOUSB-DETACH: unmounting /isodevice`, `/sys/fs/btrfs` cleared, and both `/dev/vda` and `/dev/vda3` succeeded on `O_RDONLY|O_EXCL` and `O_RDWR|O_EXCL`. Subiquity autoinstall (`layout: direct` on `/dev/vda`, `wipe: superblock-recursive`) erased `/dev/vda` and installed Ubuntu 24.04.4 LTS onto the same single disk, and a cold boot with only `root.qcow2` and `vars.fd` booted `Ubuntu 24.04.4 LTS` from `/dev/vda2` ext4. Secure Boot ON with the appended unsigned `casper-detach.cpio` overlay, Ubuntu Desktop, and physical firmware remain unproven, so the Casper staging warning and confirmation gate stay conservative.

## Before you start

- Use a machine whose data is backed up and that you can recover with a USB stick if the worst happens. Physical testing is how unknown firmware quirks are found.
- Know your firmware boot-menu key (often F12, F11, F8, or Esc). It always lets you pick your normal OS.
- On BitLocker systems, have the recovery key ready. NoUSB does not modify Windows Boot Manager, but firmware changes can still trigger a recovery prompt on some machines.
- Keep the project, or at least its `.nousb/` folder, outside OneDrive, Dropbox, or similar sync folders.
- Have at least ISO size + 1 GiB free on the staging volume, and about 64 MiB free on the ESP.
- **Ubuntu / Casper erase-disk tests require a separate, unencrypted staging disk.** This applies to Ubuntu Desktop, Ubuntu Server, and Ubuntu-family custom ISOs. Mount the separate disk and point RevX at its volume root, then select the system disk in the installer and leave the staging disk intact. With about 8 GiB of RAM, Ubuntu 24.04.4 Desktop boots without `toram`, and even with `toram` enabled `casper` can leave `/isodevice` pinned across `run-init` (observed on Ubuntu 24.04.4 Server on Fedora 44 Btrfs in #42 and in an Ubuntu 26.04.1 Desktop VM). Ubuntu's installer can wipe boot and filesystem signatures with `wipefs --all --force` before failing with `EBUSY` (`curtin.util.NotExclusiveError`), leaving the original OS unbootable.
- If the Ubuntu installer fails, copy `/var/log/installer/` (especially `curtin-install.log` and Subiquity logs), `journalctl -b`, `/proc/cmdline`, `lsblk -f`, and `findmnt` to a separate drive before rebooting. Logs from the live session can be lost on reboot.

## Build a real-boot binary

Use the release archive labeled `boot-enabled` for your host OS, or build the opt-in backend locally:

```sh
# Windows (in an elevated terminal later)
cargo build --release -p nousb --features real-windows-boot
# Linux
cargo build --release -p nousb --features real-linux-boot
```

`nousb doctor` reports `real boot adapters: compiled in` for these builds.

Open `nousb-desktop` from the boot-enabled archive, or run `pnpm tauri build --features real-boot` in `apps/desktop`. Start the app elevated to arm. In **Boot once**, download an official image or click **Choose ISO**. Selecting Windows 11 or the custom Linux target opens the file picker. Review the preflight and type its confirmation before clicking **Arm one-shot boot**. Once armed, type the restart confirmation and click **Restart into installer**.

On Linux, mount the staging partition before launching the desktop with administrator rights. On Windows, enter the staging volume's drive letter. To keep the current OS, exit the installer, restart, and use **Clean up** in RevX after returning. To replace the OS, select the system disk inside the installer and leave the staging disk intact.

The packaged Windows desktop stores state under `%LOCALAPPDATA%\NoUSB\.nousb`. If a previous build left a transaction in a different folder, set `NOUSB_PROJECT_DIR` to the parent of that `.nousb` directory before starting the app to access it. Use the same project directory for preview, arm, and cleanup. On Linux the desktop defaults to its working directory.

## v0.1.2 desktop switch verification

The boot-enabled desktop was exercised in a disposable x86-64 QEMU/OVMF VM with a 96 GiB system disk, 10 GiB RAM, and a virtual TPM 2.0. Both installer ISOs came from the Ventoy drive and were verified by SHA-256 after transfer into the guest. No virtual DVD was attached during either switch.

| Started in | ISO tested | Staging | Verified result |
| --- | --- | --- | --- |
| Nobara 44 | `Win11_25H2_EnglishInternational_x64_v2.iso` | 16 GiB FAT32 partition on a separate virtual disk, mounted in Linux | RevX staged Microsoft's boot files and split the install WIM. UEFI selected RevX's one-time entry. Windows 11 Education N 25H2, build 26200.8037, completed setup and cold-booted with the staging disk disconnected. |
| Windows 11 25H2 | `nixos-graphical-26.11.1344.c8885d2a398f-x86_64-linux.iso` | 8 GiB FAT32 partition on a separate virtual disk, exposed as `D:` | RevX verified and staged the ISO. The Windows firmware selector started the NixOS graphical installer. NixOS 26.11 installed and cold-booted into GNOME from the ext4 system partition with the staging disk disconnected. |

Both switches used the desktop's file picker, typed arming confirmation, and **Restart into installer**. The VM firmware enumerated the staging disk without making it the default boot target. Elevation and staging-volume preparation were handled before opening RevX. Secure Boot enforcement and physical laptop firmware remain outside this run.

## Test procedure

```sh
nousb image download ubuntu-24.04-desktop            # ~6.2 GiB, pinned SHA-256
nousb image verify-signature ubuntu-24.04-desktop    # vendor OpenPGP signature chain
nousb boot plan ubuntu-24.04-desktop                 # read-only; lists every blocker
nousb boot plan ubuntu-24.04-desktop --staging-root D:\    # pick another unencrypted volume
```

Continue when the plan says `Ready: yes`. Use the exact phrase shown in the preview and pass the same staging root when arming. For Ubuntu-family media, if RevX cannot verify a separate staging disk, the phrase includes `AND KEEP THE STAGING DISK`. This is for live sessions or installations to another disk. Run these commands in an **elevated** shell (Administrator on Windows, `sudo` on Linux):

```sh
nousb boot arm ubuntu-24.04-desktop "<exact phrase from the plan>"
nousb boot status
```

Reboot. On Windows, use **Restart** rather than Shut down, because Fast Startup hibernates the NTFS volume on shutdown. Expected sequence:

1. Firmware starts `NoUSB One-Shot Installer` (shim, then GRUB). With Secure Boot on, a MokManager prompt is possible but should not be needed for official media.
2. GRUB shows `<profile> - live (NoUSB one-shot)` with a 10-second timeout, plus a "Cancel and reboot" entry.
3. The live system starts. With `toram`, the medium is copied to RAM first, which takes several minutes.
4. Reboot from the live system **without installing**. The machine must return to the original OS.
5. Run `nousb boot cleanup "CLEAN UP NOUSB BOOT"` in an elevated shell, then `nousb boot status`.

## What to record

File a "Physical test report" issue with:

- Machine make, model, and firmware version; Secure Boot on or off; BitLocker or LUKS state.
- Output of `nousb --json boot plan <profile>` and `nousb boot status`.
- `.nousb/host-boot/<plan>/backup/` listings (remove anything you consider private).
- Where the boot stopped, if it stopped: firmware, shim, GRUB prompt, kernel, or "unable to find a medium containing a live file system".
- Whether the next boot returned to the original OS, and whether cleanup left the boot order identical to the backup.

## If something goes wrong

| Symptom | Recovery |
| --- | --- |
| Installer did not start, PC went straight back to the OS | The one-shot selector was consumed or ignored. Run cleanup and report the firmware model |
| GRUB prompt (`grub>`) or a GRUB error | Type `reboot`. Firmware returns to the default OS. Report the error text |
| "Unable to find a medium containing a live file system" | casper could not read the staging volume (likely NTFS). Reboot, run cleanup, and retry with a FAT32 (ISO under 4 GiB) or ext4 `--staging-root` |
| Secure Boot violation | Firmware rejected the loader. Reboot to the default OS and report it. Never disable Secure Boot just for NoUSB |
| PC keeps booting the installer | Pick your OS in the firmware boot menu, then run cleanup. On Windows, `bcdedit /enum firmware` shows the entry, and `bcdedit /delete {id}` removes it |
| Windows will not boot | Boot any recovery media and run `bcdedit /import <backup>\bcd-store.bak`, or use Startup Repair |

## Known physical-test questions

These are the facts the disposable-VM evidence could not settle:

- Whether casper in Ubuntu 24.04.4 can mount an NTFS staging volume from its initramfs (`iso-scan`).
- Whether every firmware honours `bootsequence` / `BootNext` for an entry that is not in `BootOrder`. The VM matrix proved this on OVMF only.
- Whether Windows syncs a `bcdedit /copy {bootmgr}` firmware entry into NVRAM without adding it to `displayorder`. If it does add it, NoUSB removes it immediately and arm verifies the order is unchanged.
- How shim handles the `WINDOWS` load-option blob that Windows writes for BCD-managed firmware entries.
