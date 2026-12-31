//! One-disk Ubuntu preparation. The offline worker exists only in tmpfs.
use nousb_core::{HostBootFacts, HostBootPlan};
use std::{path::Path, process::Command};

fn run(iso: &Path, authorization: Option<&str>) -> Result<String, String> {
    let mut cmd = Command::new("/usr/bin/python3");
    cmd.args(["-I", "-c", include_str!("single.py")]).arg(iso);
    if let Some(phrase) = authorization {
        cmd.arg(phrase).arg(include_str!("offline.sh"));
    }
    let output = cmd.output().map_err(|e| e.to_string())?;
    if !output.status.success() {
        return Err(String::from_utf8_lossy(&output.stderr).into_owned());
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim().to_owned())
}

pub fn preview(
    iso: &Path,
    sha: Option<&str>,
    facts: &HostBootFacts,
) -> Result<HostBootPlan, String> {
    let mut plan =
        nousb_core::preview_new_windows_stage(iso, sha, facts).map_err(|e| e.to_string())?;
    if plan.ready() {
        plan.confirmation_phrase = run(iso, None)?;
        plan.warnings
            .retain(|line| !line.contains("separate staging disk"));
        plan.warnings.push("Keep the 10 GiB REVXSETUP partition intact until Windows installation has finished. Selecting another partition for installation can erase it.".into());
        plan.steps=vec!["Build and verify a FAT32 Windows Setup image and save the partition map under /var/lib/revx-single.".into(),"Restart, check and shrink the unmounted ext4 root by 10 GiB, create a matching installer partition and boot it once.".into()];
        plan.warnings.insert(0,"Back up first and stay on AC power. Interrupting a resize can lose data. The smaller root and installer partition persist after the switch.".into());
        plan.recovery=vec!["If preparation stops, boot Ubuntu. Check the filesystem and saved layout before retrying. The new partition is not removed automatically.".into()];
    }
    Ok(plan)
}
pub fn prepare(plan: &HostBootPlan, confirmation: &str) -> Result<String, String> {
    if !plan.ready()
        || !plan.execution_enabled
        || plan.profile_id != "windows-11"
        || confirmation != format!("{} AND RESTART", plan.confirmation_phrase)
    {
        return Err("Requires the full resize and restart confirmation".into());
    }
    if !plan.iso_sha256.is_empty()
        && nousb_core::sha256_file(&plan.iso_path).map_err(|e| e.to_string())? != plan.iso_sha256
    {
        return Err("Windows image hash mismatch".into());
    }
    run(&plan.iso_path, Some(confirmation))?;
    // The desktop bridge expects a JSON HostBootState even if shutdown
    // terminates the webview before it receives this response.
    Ok(format!(
        r#"{{"plan_id":"{}","profile_id":"windows-11","phase":"preparing","entry_id":null,"events":["Offline restart requested"]}}"#,
        nousb_core::escape_json(&plan.id)
    ))
}
