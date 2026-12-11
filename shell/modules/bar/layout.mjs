// The top bar's horizontal layout (docs/design.md section 7): how the tray folds beside the window title, and where a popout sits under its item.

// `count` tray icons `step` apart, `extra` more for the gap after the last, beside a title that wants `least` of `free`: all of them while the title keeps `least`; else as many as leave it `least` next to the more item, which holds at least one. The title takes what is left, down to 0.
export function fold(free, count, step, extra, least) {
    const width = (items) => (items === 0 ? 0 : items * step + extra);
    if (count === 0 || free - width(count) >= least)
        return { shown: count, title: Math.max(0, free - width(count)) };
    const shown = Math.max(0, Math.min(count - 1, Math.floor((free - least - extra) / step) - 1));
    return { shown: shown, title: Math.max(0, free - width(shown + 1)) };
}

// Whether `spare` still holds the tray beside the temperature: none of its `count` icons, or the more item alone, `step` wide with `extra` after it.
export function keeps(spare, count, step, extra) {
    return spare >= (count === 0 ? 0 : step + extra);
}

// A popout `size` wide centred under `centre`, kept between `low` and `high`; wider than that room, it starts at `low`.
export function centred(centre, size, low, high) {
    return Math.max(low, Math.min(high - size, centre - size / 2));
}
