//! ely-skill: the two steps of a Skill run that `ely-agent` starts in the unit `ely-skill-<run>.service` (TASKS.md D61). `proxy <xdg-dbus-proxy> <socket> <bwrap> <arguments>...` starts a D-Bus proxy that only reaches `org.elyos.Ely`, waits until it listens on `socket`, then becomes bubblewrap; `confine <started> <read> <write> <execute> <program> <arguments>...`, inside bubblewrap, opens the file `started`, limits itself with Landlock to the paths of the JSON arrays `read`, `write` and `execute`, denies the system calls of `DENIED` and new namespaces with seccomp, writes a byte to `started`, then becomes the Skill's program.

use landlock::{
    ABI, Access, AccessFs, Ruleset, RulesetAttr, RulesetCreatedAttr, RulesetStatus,
    path_beneath_rules,
};
use nix::fcntl::{FcntlArg, FdFlag, fcntl};
use seccompiler::{
    BpfProgram, SeccompAction, SeccompCmpArgLen, SeccompCmpOp, SeccompCondition, SeccompFilter,
    SeccompRule, TargetArch,
};
use std::collections::BTreeMap;
use std::fs::OpenOptions;
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::process::{Command, ExitCode, Stdio};

/// What a Skill may not call: mounts, other processes' memory, kernel modules and images, BPF, perf, keys, new namespaces, swap and reboot (TASKS.md D61).
const DENIED: &[libc::c_long] = &[
    libc::SYS_mount,
    libc::SYS_umount2,
    libc::SYS_pivot_root,
    libc::SYS_open_tree,
    libc::SYS_move_mount,
    libc::SYS_fsopen,
    libc::SYS_fsconfig,
    libc::SYS_fsmount,
    libc::SYS_fspick,
    libc::SYS_mount_setattr,
    libc::SYS_ptrace,
    libc::SYS_process_vm_readv,
    libc::SYS_process_vm_writev,
    libc::SYS_init_module,
    libc::SYS_finit_module,
    libc::SYS_delete_module,
    libc::SYS_kexec_load,
    libc::SYS_kexec_file_load,
    libc::SYS_bpf,
    libc::SYS_perf_event_open,
    libc::SYS_keyctl,
    libc::SYS_add_key,
    libc::SYS_request_key,
    libc::SYS_unshare,
    libc::SYS_setns,
    libc::SYS_swapon,
    libc::SYS_swapoff,
    libc::SYS_reboot,
    libc::SYS_open_by_handle_at,
    libc::SYS_userfaultfd,
];

/// The `clone` flags that make a new namespace.
const NAMESPACES: &[libc::c_int] = &[
    libc::CLONE_NEWNS,
    libc::CLONE_NEWCGROUP,
    libc::CLONE_NEWUTS,
    libc::CLONE_NEWIPC,
    libc::CLONE_NEWUSER,
    libc::CLONE_NEWPID,
    libc::CLONE_NEWNET,
];

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let failure = match arguments.split_first() {
        Some((step, rest)) if step == "proxy" => proxy(rest),
        Some((step, rest)) if step == "confine" => confine(rest),
        _ => "usage: ely-skill proxy <xdg-dbus-proxy> <socket> <bwrap> <arguments>... | confine <started> <read> <write> <execute> <program> <arguments>...".to_owned(),
    };
    eprintln!("ely-skill: {failure}");
    ExitCode::from(125)
}

/// Starts the proxy and becomes bubblewrap; returns only why it could not.
fn proxy(arguments: &[String]) -> String {
    let [proxy, socket, bwrap, rest @ ..] = arguments else {
        return "proxy needs <xdg-dbus-proxy> <socket> <bwrap>".to_owned();
    };
    let (mut ready, told) = match std::io::pipe() {
        Ok(pipe) => pipe,
        Err(e) => return format!("creating the proxy's pipe: {e}"),
    };
    // xdg-dbus-proxy writes a byte on fd 1 once it listens, and stops when the other end closes: bubblewrap and the Skill keep it open.
    let started = Command::new(proxy)
        .args([
            "--fd=1",
            "unix:path=/run/dbus/system_bus_socket",
            socket,
            "--filter",
            "--talk=org.elyos.Ely",
        ])
        .stdin(Stdio::null())
        .stdout(told)
        .spawn();
    if let Err(e) = started {
        return format!("starting {proxy}: {e}");
    }
    let mut byte = [0u8; 1];
    match ready.read(&mut byte) {
        Ok(1) => {}
        Ok(_) => return format!("{proxy} ended before it listened on {socket}"),
        Err(e) => return format!("waiting for {proxy}: {e}"),
    }
    if let Err(e) = fcntl(&ready, FcntlArg::F_SETFD(FdFlag::empty())) {
        return format!("keeping the proxy's pipe open in bubblewrap: {e}");
    }
    let e = Command::new(bwrap).args(rest).exec();
    format!("running {bwrap}: {e}")
}

/// Confines itself and becomes the program; returns only why it could not.
fn confine(arguments: &[String]) -> String {
    let [started, read, write, execute, program, rest @ ..] = arguments else {
        return "confine needs <started> <read> <write> <execute> <program>".to_owned();
    };
    // Opened before Landlock, which grants no access to it; a byte in it tells ely-agent the sandbox was set up.
    let mut started = match OpenOptions::new().append(true).open(started) {
        Ok(file) => file,
        Err(e) => return format!("opening {started}: {e}"),
    };
    let paths = |json: &str| serde_json::from_str::<Vec<String>>(json);
    let (read, write, execute) = match (paths(read), paths(write), paths(execute)) {
        (Ok(read), Ok(write), Ok(execute)) => (read, write, execute),
        (Err(e), ..) | (_, Err(e), _) | (.., Err(e)) => {
            return format!("the paths are not a JSON string array: {e}");
        }
    };
    if let Err(e) = landlock(&read, &write, &execute) {
        return format!("confining with Landlock: {e}");
    }
    if let Err(e) = seccomp() {
        return format!("confining with seccomp: {e}");
    }
    if let Err(e) = started.write_all(b"1") {
        return format!("marking the sandbox set up: {e}");
    }
    drop(started);
    let e = Command::new(program).args(rest).exec();
    format!("running {program}: {e}")
}

/// Allows reading under `read`, everything but running files under `write`, and running files under `execute`, and nothing else on the filesystem.
fn landlock(read: &[String], write: &[String], execute: &[String]) -> Result<(), String> {
    let abi = ABI::V5;
    let reading = AccessFs::from_read(abi) & !AccessFs::Execute;
    let writing = AccessFs::from_all(abi) & !AccessFs::Execute;
    let status = Ruleset::default()
        .handle_access(AccessFs::from_all(abi))
        .and_then(|ruleset| ruleset.create())
        .and_then(|ruleset| ruleset.add_rules(path_beneath_rules(read, reading)))
        .and_then(|ruleset| ruleset.add_rules(path_beneath_rules(write, writing)))
        .and_then(|ruleset| ruleset.add_rules(path_beneath_rules(execute, AccessFs::Execute)))
        .and_then(|ruleset| ruleset.restrict_self())
        .map_err(|e| e.to_string())?;
    match status.ruleset {
        RulesetStatus::FullyEnforced => Ok(()),
        partly => Err(format!("the kernel enforces the ruleset {partly:?}")),
    }
}

/// Makes every call of `DENIED`, and `clone` with a flag of `NAMESPACES`, fail with `EPERM`; `clone3`, whose flags seccomp cannot read, fails with `ENOSYS` so the C library falls back to `clone`.
fn seccomp() -> Result<(), String> {
    let mut rules: BTreeMap<i64, Vec<SeccompRule>> =
        DENIED.iter().map(|call| (*call, Vec::new())).collect();
    let cloning = NAMESPACES
        .iter()
        .map(|flag| {
            let flag = u64::try_from(*flag).expect("namespace flags are positive");
            SeccompCondition::new(
                0,
                SeccompCmpArgLen::Qword,
                SeccompCmpOp::MaskedEq(flag),
                flag,
            )
            .and_then(|condition| SeccompRule::new(vec![condition]))
        })
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())?;
    rules.insert(libc::SYS_clone, cloning);
    filter(rules, libc::EPERM)?;
    filter(
        BTreeMap::from([(libc::SYS_clone3, Vec::new())]),
        libc::ENOSYS,
    )
}

/// Applies a filter that fails the calls of `rules` with `errno` and allows the rest.
fn filter(rules: BTreeMap<i64, Vec<SeccompRule>>, errno: i32) -> Result<(), String> {
    let arch = TargetArch::try_from(std::env::consts::ARCH).map_err(|e| e.to_string())?;
    let errno = u32::try_from(errno).expect("error numbers are positive");
    let filter = SeccompFilter::new(
        rules,
        SeccompAction::Allow,
        SeccompAction::Errno(errno),
        arch,
    )
    .map_err(|e| e.to_string())?;
    let program: BpfProgram = filter
        .try_into()
        .map_err(|e: seccompiler::BackendError| e.to_string())?;
    seccompiler::apply_filter(&program).map_err(|e| e.to_string())
}
