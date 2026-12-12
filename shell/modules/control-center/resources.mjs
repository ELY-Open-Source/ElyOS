// The control center's resource readings (docs/design.md section 10) from /proc/stat, /proc/meminfo and `df -P`; text that does not have what is read is an error.

// The aggregate cpu line's busy and total jiffies; guest time is already in user and nice.
export function cpuSample(stat) {
  const line = stat.split("\n").find((row) => row.startsWith("cpu "));
  if (line === undefined) throw new Error("no aggregate cpu line in /proc/stat");
  const fields = line.trim().split(/\s+/).slice(1, 9).map(Number);
  if (fields.length < 8 || fields.some((field) => !Number.isFinite(field)))
    throw new Error(`unreadable cpu line in /proc/stat: ${line}`);
  const total = fields.reduce((sum, field) => sum + field, 0);
  return { busy: total - fields[3] - fields[4], total };
}

// The busy share between two samples in percent.
export function cpuPercent(previous, next) {
  const total = next.total - previous.total;
  if (!(total > 0)) throw new Error(`cpu samples ${JSON.stringify(previous)} and ${JSON.stringify(next)} do not advance`);
  return Math.max(0, Math.min(100, ((next.busy - previous.busy) / total) * 100));
}

// The share of memory not available to new programs, in percent.
export function memoryPercent(meminfo) {
  const field = (name) => {
    const match = meminfo.match(new RegExp(`^${name}:\\s+(\\d+) kB$`, "m"));
    if (match === null) throw new Error(`no ${name} in /proc/meminfo`);
    return Number(match[1]);
  };
  const total = field("MemTotal");
  if (!(total > 0)) throw new Error(`MemTotal ${total} is not positive`);
  return ((total - field("MemAvailable")) / total) * 100;
}

// The used share of the file system in `df -P` output, as df counts it: used over used and available.
export function storagePercent(df) {
  const rows = df.trim().split("\n");
  if (rows.length !== 2) throw new Error(`df -P printed ${rows.length} lines: ${df}`);
  const [, , used, available] = rows[1].trim().split(/\s+/).map(Number);
  if (!Number.isFinite(used) || !Number.isFinite(available) || !(used + available > 0))
    throw new Error(`unreadable df -P line: ${rows[1]}`);
  return (used / (used + available)) * 100;
}
