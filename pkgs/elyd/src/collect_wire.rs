//! What `ely-collect` and elyd agree on (docs/elyd.md section 1).

/// Where `ely-collect` connects to elyd; systemd makes the folder, 0700 and elyd's.
pub const SOCKET: &str = "/run/elyd/collect.sock";

/// `CLOCK_MONOTONIC` in nanoseconds: when a fanotify group was made, and when `/ely` was last wiped.
pub fn clock() -> Result<i64, String> {
    let now = nix::time::clock_gettime(nix::time::ClockId::CLOCK_MONOTONIC)
        .map_err(|e| format!("reading CLOCK_MONOTONIC: {e}"))?;
    Ok(now.tv_sec() * 1_000_000_000 + now.tv_nsec())
}
