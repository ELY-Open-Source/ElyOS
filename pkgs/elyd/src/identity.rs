//! A caller's application ID, read from its process's systemd unit (docs/elyd.md section 2).

/// The ID of callers whose unit names no application; it has no scopes.
pub const UNKNOWN: &str = "unknown";

/// The application ID for the process whose `/proc/<pid>/cgroup` reads `cgroup`, or `None` when its unit names none.
pub fn app_id(cgroup: &str) -> Option<String> {
    let path = cgroup.lines().find_map(|line| line.strip_prefix("0::"))?;
    let unit = path.rsplit('/').next()?;
    if let Some(service @ ("ely-shell" | "ely-agent" | "ely-evolve")) =
        unit.strip_suffix(".service")
    {
        return Some(service.to_owned());
    }
    let (escaped, random) = unit
        .strip_prefix("app-ely-")?
        .strip_suffix(".service")?
        .rsplit_once('-')?;
    if random.len() != 8
        || !random
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return None;
    }
    let id = unescape(escaped)?;
    (!id.is_empty() && !id.chars().any(char::is_control) && escape(&id) == escaped).then_some(id)
}

/// The Skill run whose unit `ely-skill-<run>.service` holds the process whose `/proc/<pid>/cgroup` reads `cgroup` (TASKS.md D61), or `None` when it is in no such unit.
pub fn run_id(cgroup: &str) -> Option<String> {
    let path = cgroup.lines().find_map(|line| line.strip_prefix("0::"))?;
    let run = path
        .rsplit('/')
        .next()?
        .strip_prefix("ely-skill-")?
        .strip_suffix(".service")?;
    (run.len() == 32 && run.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')))
        .then(|| run.to_owned())
}

/// `systemd-escape` of an application ID, as the launcher writes it: ASCII letters, digits, `:`, `_` and a non-leading `.` stay, every other byte becomes `\xNN`.
fn escape(id: &str) -> String {
    id.bytes()
        .enumerate()
        .map(|(i, b)| {
            if b.is_ascii_alphanumeric() || b == b':' || b == b'_' || (b == b'.' && i > 0) {
                char::from(b).to_string()
            } else {
                format!("\\x{b:02x}")
            }
        })
        .collect()
}

/// Decodes `\xNN` escapes; `app_id` keeps only the result whose `escape` gives `escaped` back.
fn unescape(escaped: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(escaped.len());
    let mut rest = escaped.as_bytes();
    while let Some((&first, tail)) = rest.split_first() {
        if first == b'\\' {
            let hex = std::str::from_utf8(tail.get(..3)?.strip_prefix(b"x")?).ok()?;
            bytes.push(u8::from_str_radix(hex, 16).ok()?);
            rest = &tail[3..];
        } else if first.is_ascii_alphanumeric() || matches!(first, b':' | b'_' | b'.') {
            bytes.push(first);
            rest = tail;
        } else {
            return None;
        }
    }
    String::from_utf8(bytes).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn cgroup(unit: &str) -> String {
        format!("0::/user.slice/user-1000.slice/user@1000.service/app.slice/{unit}\n")
    }

    proptest! {
        #[test]
        fn a_launched_app_unit_gives_its_id(id in "\\PC{1,40}", random in any::<u32>()) {
            prop_assert_eq!(app_id(&cgroup(&format!("app-ely-{}-{random:08x}.service", escape(&id)))), Some(id));
        }

        #[test]
        fn a_unit_without_the_launcher_prefix_gives_none(unit in "[a-z0-9.@-]{1,40}") {
            prop_assume!(!unit.starts_with("app-ely-") && !["ely-shell.service", "ely-agent.service", "ely-evolve.service"].contains(&unit.as_str()));
            prop_assert_eq!(app_id(&cgroup(&unit)), None);
        }
    }

    #[test]
    fn the_shell_agent_and_evolve_services_have_fixed_ids() {
        for id in ["ely-shell", "ely-agent", "ely-evolve"] {
            assert_eq!(
                app_id(&cgroup(&format!("{id}.service"))).as_deref(),
                Some(id)
            );
        }
    }

    #[test]
    fn only_a_skill_run_unit_gives_its_run() {
        let run = "0123456789abcdef0123456789abcdef";
        assert_eq!(
            run_id(&cgroup(&format!("ely-skill-{run}.service"))).as_deref(),
            Some(run)
        );
        assert_eq!(app_id(&cgroup(&format!("ely-skill-{run}.service"))), None);
        for unit in [
            "ely-skill-0123.service",
            "ely-skill-0123456789ABCDEF0123456789abcdef.service",
            "ely-skill-0123456789abcdef0123456789abcdef.scope",
            "app-ely-foo-0000001a.service",
            "ely-agent.service",
        ] {
            assert_eq!(run_id(&cgroup(unit)), None, "{unit}");
        }
    }

    #[test]
    fn malformed_units_give_none() {
        for unit in [
            "app-ely-foo.service",
            "app-ely-foo-.service",
            "app-ely-foo-1a.service",
            "app-ely-foo-0000001A.service",
            "app-ely-foo-00000001a.service",
            "app-ely-foo-0000001z.service",
            "app-ely-foo-bar-0000001a.service",
            "app-ely-\\x2-0000001a.service",
            "app-ely--0000001a.service",
            "app-ely-\\xff-0000001a.service",
            "app-ely-foo-0000001a.scope",
            "app-ely-.foo-0000001a.service",
            "app-ely-\\x00-0000001a.service",
            "app-ely-a\\x0a-0000001a.service",
            "app-ely-\\x41-0000001a.service",
            "app-ely-a\\x2D-0000001a.service",
            "session-2.scope",
        ] {
            assert_eq!(app_id(&cgroup(unit)), None, "{unit}");
        }
        assert_eq!(
            app_id(&cgroup("app-ely-foo-0000001a.service")).as_deref(),
            Some("foo")
        );
        assert_eq!(
            app_id("1:name=systemd:/app-ely-foo-0000001a.service\n"),
            None
        );
    }
}
