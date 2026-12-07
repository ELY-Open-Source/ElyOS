// The brightness row's writes (docs/design.md section 10): one logind call runs at a time, and only the latest write waits for it.
// The backlight in use is { generation, device, maximum }; every change of the device list starts a new generation, and a write belongs to the generation it was asked for in.
// A waiting write keeps its percent; its absolute level is worked out from the backlight in use when its call starts, so it never exceeds that backlight's maximum.

export const idle = Object.freeze({ running: null, waiting: null });

// The absolute level for percent on backlight, within 0 and its maximum.
export function levelOf(percent, backlight) {
    return Math.max(0, Math.min(backlight.maximum, Math.round(percent / 100 * backlight.maximum)));
}

function call(backlight, percent) {
    return { generation: backlight.generation, device: backlight.device, level: levelOf(percent, backlight) };
}

// A write of percent was asked for on backlight. start is the call to run now, or null when it waits for the running one.
export function request(queue, backlight, percent) {
    if (backlight === null)
        throw new Error("brightness: no backlight to write to");
    if (queue.running === null) {
        const start = call(backlight, percent);
        return { queue: { running: start, waiting: null }, start };
    }
    return { queue: { running: queue.running, waiting: { generation: backlight.generation, percent } }, start: null };
}

// The running call ended; started is false when its command could not start, which ends the queue there.
// backlight is the one in use now, null while none is: a waiting write from another generation is dropped, and so is one whose call would equal the one that just ran.
export function settle(queue, backlight, started) {
    if (queue.running === null)
        throw new Error("brightness: settling with nothing running");
    const { running, waiting } = queue;
    const next = started && waiting !== null && backlight !== null && waiting.generation === backlight.generation ? call(backlight, waiting.percent) : null;
    const start = next !== null && !(next.generation === running.generation && next.level === running.level) ? next : null;
    return { queue: start === null ? idle : { running: start, waiting: null }, start };
}
