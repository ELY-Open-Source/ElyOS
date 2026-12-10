// Progress of a cubic bezier easing [x1, y1, x2, y2] at time fraction x, as Qt's Easing.BezierSpline draws it: 0 before the start, 1 from the end on.
export function bezier([x1, y1, x2, y2], x) {
    if (x <= 0)
        return 0;
    if (x >= 1)
        return 1;
    const at = (a, b, u) => 3 * (1 - u) ** 2 * u * a + 3 * (1 - u) * u * u * b + u ** 3;
    let lo = 0;
    let hi = 1;
    for (let i = 0; i < 40; i++) {
        const mid = (lo + hi) / 2;
        if (at(x1, x2, mid) < x)
            lo = mid;
        else
            hi = mid;
    }
    return at(y1, y2, (lo + hi) / 2);
}

// Where an edge moving from `from` to `to` is t ms after it starts: `curve` over `ms`, then with a rebound {nudge, ms, curve} past `to` by nudge in the first half and back in the second (docs/design.md 1.8 rule 1); done once it rests at `to`.
export function edgeAt({ from, to, curve, ms, rebound }, t) {
    if (t < ms)
        return { edge: from + (to - from) * bezier(curve, t / ms), done: false };
    if (!rebound || t >= ms + rebound.ms)
        return { edge: to, done: true };
    const half = rebound.ms / 2;
    const u = t - ms;
    const out = u < half ? bezier(rebound.curve, u / half) : 1 - bezier(rebound.curve, (u - half) / half);
    return { edge: to + Math.sign(to - from) * rebound.nudge * out, done: false };
}

// Where the popout's edges are t ms after they start, each path as edgeAt's: its sides between bounds.left and bounds.right with the right one never left of the left one, its bottom edge no deeper than bounds.reach; an edge whose overshoot would pass a bound stops there (docs/design.md section 7).
export function drawerAt(paths, t, bounds) {
    const at = (name) => edgeAt(paths[name], t);
    const edges = { reach: Math.min(bounds.reach, at("reach").edge) };
    if (paths.left) {
        edges.left = Math.max(bounds.left, Math.min(bounds.right, at("left").edge));
        edges.right = Math.max(edges.left, Math.min(bounds.right, at("right").edge));
    }
    return { edges: edges, done: Object.keys(paths).every((name) => at(name).done) };
}
