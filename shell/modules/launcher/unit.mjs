// The app unit names elyd reads application IDs from; their grammar is docs/elyd.md section 2.

/** systemd-escape of id's UTF-8 bytes: ASCII letters, digits, ":", "_" and a non-leading "." stay, every other byte becomes \xNN. */
export function systemdEscape(id) {
  const encoded = encodeURIComponent(id);
  let escaped = "";
  for (let i = 0; i < encoded.length; i++) {
    let byte = encoded.charCodeAt(i);
    if (encoded[i] === "%") {
      byte = parseInt(encoded.substr(i + 1, 2), 16);
      i += 2;
    }
    const c = String.fromCharCode(byte);
    escaped += /[A-Za-z0-9:_]/.test(c) || (c === "." && escaped !== "") ? c : `\\x${byte.toString(16).padStart(2, "0")}`;
  }
  return escaped;
}

/** The unit name for id with suffix, a 32-bit integer, or "" when the name would pass systemd's 255 bytes; which of the two depends on id only. */
export function appUnit(id, suffix) {
  const unit = `app-ely-${systemdEscape(id)}-${suffix.toString(16).padStart(8, "0")}.service`;
  return unit.length <= 255 ? unit : "";
}
