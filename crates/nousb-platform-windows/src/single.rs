use nousb_core::{HostBootPlan, NoUsbError};
use sha2::{Digest, Sha256};
use std::{
    fs::{File, OpenOptions},
    io::{Read, Seek, Write},
    os::windows::{fs::OpenOptionsExt, io::AsRawHandle},
    path::Path,
    process::Command,
};
use NoUsbError::UnsafeExecution as fail;
fn script(apply: Option<(&str, &Path)>) -> Result<String, NoUsbError> {
    let mut cmd = Command::new(r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe");
    use std::os::windows::process::CommandExt;
    cmd.creation_flags(0x08000000);
    cmd.args([
        "-NoProfile",
        "-NonInteractive",
        "-Command",
        include_str!("single.ps1"),
    ])
    .env_remove("REVX_LAYOUT")
    .env_remove("REVX_BACKUP");
    if let Some((id, path)) = apply {
        cmd.env("REVX_LAYOUT", id)
            .env("REVX_BACKUP", path.join("layout.json"));
    }
    let out = cmd.output()?;
    if !out.status.success() {
        return Err(fail(String::from_utf8_lossy(&out.stderr).into_owned()));
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
}
fn phrase(id: &str) -> String {
    format!("SHRINK C BY 8 GIB {:X}", Sha256::digest(id.as_bytes()))[..26].to_string()
}
pub fn preview(mut p: HostBootPlan) -> Result<HostBootPlan, String> {
    let id = script(None).map_err(|e| e.to_string())?;
    if !p.ram_copy
        || !p.esp_kernel
        || p.iso_verification != nousb_core::IsoVerification::Pinned
        || p.iso_size_bytes > 8 << 30
        || p.iso_size_bytes % 512 != 0
        || id.split('|').count() != 6
    {
        p.blockers
            .push("Requires pinned Ubuntu desktop media, ESP boot and full RAM copy".into());
    }
    p.confirmation_phrase = format!("{} AND {}", phrase(&id), p.confirmation_phrase);
    p.ubuntu_partition = Some(id);
    p.grub_config = p.grub_config.replace(
        &format!("iso-scan/filename={}", p.grub_iso_path),
        "live-media=/dev/disk/by-partuuid/REVX_PARTUUID",
    );
    p.warnings.insert(0,"Back up first and keep your BitLocker recovery key. Shrinking C: permanently creates an 8 GiB installer partition. Cleanup leaves it in place.".into());
    p.warnings
        .retain(|w| !w.contains("Casper reads the ISO from NTFS"));
    p.files.retain(|f| f.location != "staging");
    p.steps
        .retain(|s| !s.starts_with("Copy the ISO to") && !s.contains("undo every completed step"));
    p.steps.insert(3,"Shrink C: by 8 GiB and write the verified Ubuntu image directly into a new GPT partition instead of staging files on C:.".into());
    Ok(p)
}
fn guid(s: &str) -> Option<Vec<u8>> {
    let hex = s.trim_matches(['{', '}']).replace('-', "");
    if hex.len() != 32 || !hex.is_ascii() {
        return None;
    }
    let mut b = (0..32)
        .step_by(2)
        .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).ok())
        .collect::<Option<Vec<_>>>()?;
    b[..4].reverse();
    b[4..6].reverse();
    b[6..8].reverse();
    Some(b)
}
fn check(file: &File, start: u64, n: u32, id: &str) -> bool {
    use std::ffi::c_void;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn DeviceIoControl(
            h: *mut c_void,
            code: u32,
            input: *const u8,
            len: u32,
            out: *mut u8,
            size: u32,
            used: *mut u32,
            over: *mut c_void,
        ) -> i32;
    }
    let mut info = [0u8; 144];
    let mut used = 0;
    // SAFETY: synchronous partition query with no input, a live handle and a
    // writable PARTITION_INFORMATION_EX buffer bounded by its actual size.
    let ok = unsafe {
        DeviceIoControl(
            file.as_raw_handle(),
            0x70048,
            std::ptr::null(),
            0,
            info.as_mut_ptr(),
            144,
            &mut used,
            std::ptr::null_mut(),
        )
    };
    ok != 0
        && used >= 64
        && info[..4] == 1u32.to_le_bytes()
        && info[8..16] == start.to_le_bytes()
        && info[16..24] == (8u64 << 30).to_le_bytes()
        && info[24..28] == n.to_le_bytes()
        && guid("0fc63daf-8483-4772-8e79-3d69d8477de4").as_deref() == Some(&info[32..48])
        && guid(id).as_deref() == Some(&info[48..64])
}
pub(crate) fn stage(p: &HostBootPlan, backup: &Path) -> Result<String, NoUsbError> {
    let invalid = || fail("Dedicated Ubuntu partition identity mismatch".into());
    let id = p.ubuntu_partition.as_deref().ok_or_else(invalid)?;
    if !p.confirmation_phrase.starts_with(&phrase(id))
        || p.iso_size_bytes > 8 << 30
        || !p.grub_config.contains("REVX_PARTUUID")
    {
        return Err(invalid());
    }
    let mut src = File::open(&p.iso_path)?;
    let result = script(Some((id, backup)))?;
    let fields = result.split('|').collect::<Vec<_>>();
    let [disk, num, start, g] = fields.as_slice() else {
        return Err(invalid());
    };
    let d = disk.parse::<u32>().map_err(|_| invalid())?;
    let n = num.parse::<u32>().map_err(|_| invalid())?;
    let offset = start.parse::<u64>().map_err(|_| invalid())?;
    if n == 0 || offset == 0 {
        return Err(invalid());
    }
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .share_mode(3)
        .open(format!(r"\\?\GLOBALROOT\Device\Harddisk{d}\Partition{n}"))?;
    if !check(&file, offset, n, g) {
        return Err(invalid());
    }
    #[repr(align(4096))]
    struct Buffer([u8; 65536]);
    let mut buf = Buffer([0; 65536]);
    let mut hash = Sha256::new();
    for write in [true, false] {
        let mut remaining = p.iso_size_bytes;
        while remaining > 0 {
            let chunk = &mut buf.0[..remaining.min(65536) as usize];
            if write {
                src.read_exact(chunk)?;
                file.write_all(chunk)?;
            } else {
                file.read_exact(chunk)?;
                hash.update(&*chunk);
            }
            remaining -= chunk.len() as u64;
        }
        if write {
            file.sync_all()?;
            file.rewind()?;
        }
    }
    if format!("{:x}", hash.finalize()) != p.iso_sha256 {
        return Err(fail("Ubuntu partition verification failed".into()));
    }
    Ok(g.trim_matches(['{', '}']).to_ascii_lowercase())
}
