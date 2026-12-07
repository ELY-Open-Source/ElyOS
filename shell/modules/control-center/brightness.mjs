// The brightness row's writes (docs/design.md section 10): one set-brightness.sh call runs at a time, and only the latest percent waits for it.
// A write is a percent only: set-brightness.sh finds the backlight and its maximum when it runs, so a write never depends on what the shell last read.

export const idle = Object.freeze({ running: null, waiting: null });

// A write of percent was asked for. start is the percent to run now, or null when it waits for the running call.
export function request(queue, percent) {
    if (queue.running === null)
        return { queue: { running: percent, waiting: null }, start: percent };
    return { queue: { running: queue.running, waiting: percent }, start: null };
}

// The running call ended; started is false when its command could not start, which ends the queue there.
// A waiting percent runs even when it equals the one that just ran: the backlight it lands on may have changed since.
export function settle(queue, started) {
    if (queue.running === null)
        throw new Error("brightness: settling with nothing running");
    const start = started && queue.waiting !== null ? queue.waiting : null;
    return { queue: start === null ? idle : { running: start, waiting: null }, start };
}
