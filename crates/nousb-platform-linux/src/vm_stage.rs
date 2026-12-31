//! Opt-in QEMU rehearsal only. No arbitrary device argument or host fallback.
use nousb_core::{CommandRunner, HostBootFacts, HostBootPlan, SystemCommandRunner};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Seek, SeekFrom, Write},
    os::unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt},
    path::Path,
};

const DISK: &str = "/dev/disk/by-id/ata-QEMU_HARDDISK_REVXBLANK12";
const BYTES: u64 = 12 * 1024 * 1024 * 1024;
pub const ROOT: &str = "/run/revx-blank12";
const FORMAT_PREFIX: &str = "FORMAT REVXBLANK12 AND ";
const BOOT: &str = "BOOT ONCE INTO windows-11";

pub fn is_preparation(plan: &HostBootPlan) -> bool {
    plan.staging_volume_root == Path::new(ROOT)
        && plan.profile_id == "windows-11"
        && plan.confirmation_phrase.strip_prefix(FORMAT_PREFIX) == Some(BOOT)
}

fn checked_boot_phrase(phrase: &str) -> Result<&str, String> {
    phrase
        .strip_prefix(FORMAT_PREFIX)
        .filter(|s| *s == BOOT)
        .ok_or_else(|| "VM disk preparation requires the exact format and boot confirmation".into())
}
const IMAGE: &str = "/run/revx-blank12/blank.img";

fn run(cmd: &str, args: &[&str]) -> Result<String, String> {
    SystemCommandRunner
        .run_checked(cmd, args)
        .map_err(|e| e.to_string())
}
fn identity() -> Result<u64, String> {
    let meta = fs::metadata(DISK).map_err(|e| e.to_string())?;
    let info = run("lsblk", &["-nrbo", "TYPE,SIZE,RO,SERIAL", DISK])?;
    if !meta.file_type().is_block_device()
        || info
            .split_whitespace()
            .ne(["disk", "12884901888", "0", "REVXBLANK12"])
        || run("lsblk", &["-ndo", "MODEL", DISK])?.trim() != "QEMU HARDDISK"
        || run("blockdev", &["--getss", DISK])?.trim() != "512"
    {
        return Err("Expected only the unpartitioned 12 GiB QEMU disk REVXBLANK12".into());
    }
    Ok(meta.rdev())
}

pub fn preview(
    iso: &Path,
    sha: Option<&str>,
    facts: &HostBootFacts,
) -> Result<HostBootPlan, String> {
    identity()?;
    let mut plan =
        nousb_core::preview_new_windows_stage(iso, sha, facts).map_err(|e| e.to_string())?;
    plan.staging_volume_root = ROOT.into();
    plan.confirmation_phrase = format!("{FORMAT_PREFIX}{}", plan.confirmation_phrase);
    plan.steps.insert(0,"Verify every byte of the 12 GiB QEMU disk REVXBLANK12 is zero, then create a GPT and FAT32 partition. Cleanup leaves this partition in place.".into());
    plan.warnings.insert(0,"VM test only. This will format the new virtual disk REVXBLANK12. Any nonzero data cancels preparation.".into());
    if plan.iso_size_bytes > BYTES - 1024 * 1024 * 1024 || Path::new(ROOT).exists() {
        plan.blockers
            .push("The VM staging path must be unused and the ISO at most 11 GiB".into());
    }
    for program in [
        "wimlib-imagex",
        "parted",
        "partprobe",
        "mount",
        "umount",
        "udevadm",
        "mkfs.fat",
    ] {
        if SystemCommandRunner.run(program, &["--version"]).is_err() {
            plan.blockers.push(format!("Missing VM tool {program}"));
        }
    }
    Ok(plan)
}

fn verify_zero(reader: &mut impl Read, bytes: u64) -> std::io::Result<()> {
    let mut chunk = vec![0; 1024 * 1024];
    let zeros = chunk.clone();
    let mut remaining = bytes;
    while remaining > 0 {
        let n = remaining.min(chunk.len() as u64) as usize;
        reader.read_exact(&mut chunk[..n])?;
        if chunk[..n] != zeros[..n] {
            return Err(std::io::Error::other(
                "VM disk contains data. Refusing to format it.",
            ));
        }
        remaining -= n as u64;
    }
    Ok(())
}

// Write through the same exclusively held descriptor that passed the zero scan.
// Build the partition table and filesystem on a private sparse regular file.
fn initialize(id: u64) -> std::io::Result<()> {
    let mut disk = OpenOptions::new()
        .read(true)
        .write(true)
        .custom_flags(0o200)
        .open(DISK)?; // Linux O_EXCL
    if disk.metadata()?.rdev() != id || disk.seek(SeekFrom::End(0))? != BYTES {
        return Err(std::io::Error::other("VM disk changed"));
    }
    disk.rewind()?;
    verify_zero(&mut disk, BYTES)?;
    let mut image = File::create_new(IMAGE)?;
    image.set_len(BYTES)?;
    // BootNext points directly at BOOTX64.EFI. An ESP here hides the
    // installation files from WinPE, which then asks for a storage driver.
    run(
        "parted",
        &[
            "-s", IMAGE, "mklabel", "gpt", "mkpart", "REVX", "fat32", "1MiB", "12287MiB", "set",
            "1", "msftdata", "on",
        ],
    )
    .map_err(std::io::Error::other)?;
    run(
        "mkfs.fat",
        &["-F", "32", "--offset=2048", IMAGE, "12580864"],
    )
    .map_err(std::io::Error::other)?;
    let mut chunk = vec![0; 1024 * 1024];
    let zeros = chunk.clone();
    for pos in (0..BYTES).step_by(chunk.len()) {
        image.read_exact(&mut chunk)?;
        if chunk != zeros {
            disk.seek(SeekFrom::Start(pos))?;
            disk.write_all(&chunk)?;
        }
    }
    disk.sync_all()
}

pub fn prepare<'a>(plan: &HostBootPlan, phrase: &'a str) -> Result<&'a str, String> {
    let boot_phrase = checked_boot_phrase(phrase)?;
    if !plan.ready() || !plan.execution_enabled || !is_preparation(plan) {
        return Err("VM preparation preview is unavailable or blocked".into());
    }
    if !plan.iso_sha256.is_empty()
        && nousb_core::sha256_file(&plan.iso_path).map_err(|e| e.to_string())? != plan.iso_sha256
    {
        return Err("Windows ISO digest mismatch before VM disk preparation".into());
    }
    let id = identity()?;
    use std::os::unix::fs::DirBuilderExt;
    fs::DirBuilder::new()
        .mode(0o700)
        .create(ROOT)
        .map_err(|e| e.to_string())?;
    let result = initialize(id);
    if Path::new(IMAGE).exists() {
        fs::remove_file(IMAGE).map_err(|e| e.to_string())?;
    }
    if let Err(e) = result {
        let _ = fs::remove_dir(ROOT);
        return Err(e.to_string());
    }
    run("partprobe", &[DISK])?;
    run("udevadm", &["settle"])?;
    let part = format!("{DISK}-part1");
    if fs::metadata(DISK).map_err(|e| e.to_string())?.rdev() != id || !Path::new(&part).exists() {
        return Err("VM partition missing or device changed".into());
    }
    run(
        "mount",
        &[
            "-t",
            "vfat",
            "-o",
            "nodev,nosuid,noexec,umask=077",
            &part,
            ROOT,
        ],
    )?;
    Ok(boot_phrase)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn requires_both_format_and_boot_intent() {
        for input in [
            BOOT,
            "yes",
            "FORMAT REVXBLANK12",
            "FORMAT OTHER AND BOOT ONCE INTO windows-11",
        ] {
            assert!(checked_boot_phrase(input).is_err());
        }
        assert_eq!(
            checked_boot_phrase("FORMAT REVXBLANK12 AND BOOT ONCE INTO windows-11").as_deref(),
            Ok(BOOT)
        );
    }
    #[test]
    fn rejects_short_or_nonzero_media() {
        assert!(verify_zero(&mut &[0u8; 4][..], 4).is_ok());
        assert!(verify_zero(&mut &[0u8; 3][..], 4).is_err());
        assert!(verify_zero(&mut &[0, 0, 0, 1][..], 4).is_err());
    }
}
