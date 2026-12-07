// The brightness row's writes (docs/design.md section 10): one logind call runs at a time, and only the latest write waits for it.
// A write is { device, level }: the backlight it was asked for and its absolute level there, so it never reaches another backlight.

export const idle = Object.freeze({ running: null, waiting: null });

// A write was asked for. start is the write to run now, or null when it waits for the running one.
export function request(queue, write) {
    if (queue.running === null)
        return { queue: { running: write, waiting: null }, start: write };
    return { queue: { running: queue.running, waiting: write }, start: null };
}

// The running call ended; started is false when its command could not start, which ends the queue there.
// device is the backlight in use now: a waiting write for another one is dropped, and so is one equal to the write that just ran.
export function settle(queue, device, started) {
    if (queue.running === null)
        throw new Error("brightness: settling with nothing running");
    const { running, waiting } = queue;
    const next = started && waiting !== null && waiting.device === device && !(waiting.device === running.device && waiting.level === running.level) ? waiting : null;
    return { queue: next === null ? idle : { running: next, waiting: null }, start: next };
}
