// A slider's value in whole percent, the precision its value text shows (docs/design.md section 10).
// The percent at x along a track of the given width; outside the track it is 0 or 100.
export function percentAt(x, width) {
    if (!(width > 0))
        throw new Error(`track width ${width} is not positive`);
    return Math.max(0, Math.min(100, Math.round(x / width * 100)));
}

// One keyboard or wheel step from percent: ±5%, clamped to 0–100.
export function step(percent, direction) {
    return Math.max(0, Math.min(100, Math.round(percent) + direction * 5));
}
