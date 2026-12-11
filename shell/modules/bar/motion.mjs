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

// Where an edge moving from `from` to `to` is t ms after it starts: `curve` over `ms`, then with a rebound {nudge, ms, curve} past `to` by nudge in the first half and back in the second (docs/design.md 1.8 rule 1); done once it rests at `to`. A path with a `spring` moves as springAt.
export function edgeAt(path, t) {
    if (path.spring)
        return springAt(path, t);
    const { from, to, curve, ms, rebound } = path;
    if (t < ms)
        return { edge: from + (to - from) * bezier(curve, t / ms), done: false };
    if (!rebound || t >= ms + rebound.ms)
        return { edge: to, done: true };
    const half = rebound.ms / 2;
    const u = t - ms;
    const out = u < half ? bezier(rebound.curve, u / half) : 1 - bezier(rebound.curve, (u - half) / half);
    return { edge: to + Math.sign(to - from) * rebound.nudge * out, done: false };
}

// Where the popout's edges are t ms after they start, each path as edgeAt's: its sides between bounds.left and bounds.right (whole pixels) and at least half the smaller of the start and target widths apart, its bottom edge between the bar's (0) and bounds.reach; an edge whose overshoot would pass a bound stops there, its velocity 0 while held (docs/design.md section 7). A `neck` path carries neckAt's neck. Done once every path rests, or on a close once its closing paths do.
export function drawerAt(paths, t, bounds) {
    for (const name of ["left", "right", "reach"])
        if (!Number.isInteger(bounds[name]))
            throw new Error(`drawerAt: bound ${name} ${bounds[name]} is not a whole pixel`);
    const free = {};
    for (const name of Object.keys(paths))
        free[name] = edgeAt(paths[name], t);
    const edges = { reach: Math.max(0, Math.min(bounds.reach, free.reach.edge)) };
    if (paths.left) {
        const least = Math.min(paths.right.from - paths.left.from, paths.right.to - paths.left.to) / 2;
        edges.left = Math.max(bounds.left, Math.min(bounds.right - least, free.left.edge));
        edges.right = Math.max(edges.left + least, Math.min(bounds.right, free.right.edge));
    }
    if (paths.neck)
        edges.neck = free.neck.edge;
    const velocities = {};
    for (const name of Object.keys(edges))
        velocities[name] = edges[name] === free[name].edge ? free[name].velocity : 0;
    const closing = Object.keys(paths).filter((name) => paths[name].closing);
    const ending = closing.length > 0 ? closing : Object.keys(paths);
    return { edges: edges, velocities: velocities, done: ending.every((name) => free[name].done) };
}

// The paths of a motion from the drawer's drawn edges `drawn` {reach, left, right, neck} toward `to`, which names some of them: every edge leaves its drawn place at its velocity in `running` ({paths, velocities}: the running motion and drawerAt's velocities in its last drawn frame; null at rest) toward its `to`, or else its running target or its place. A close closes the reach and neck only (docs/design.md 1.8, retargeting).
export function retarget(drawn, running, to, spring, closing) {
    const paths = {};
    for (const name of ["reach", "left", "right", "neck"])
        paths[name] = {
            from: drawn[name],
            velocity: running === null ? 0 : running.velocities[name],
            to: name in to ? to[name] : running === null ? drawn[name] : running.paths[name].to,
            spring: spring,
            closing: closing && (name === "reach" || name === "neck")
        };
    return paths;
}

// Where an edge on the spring {stiffness (s⁻²), dampingRatio under 1} is t ms after it left `from` at `velocity` px/s: the damped oscillator's closed form about `to`, a whole pixel (docs/design.md 1.8, liquid motion). Done once its envelope is within 0.01 of `to`, or for a closing path the first time it reaches `to`; then it rests at `to`.
export function springAt({ from, to, velocity = 0, spring, closing }, t) {
    if (!Number.isInteger(to))
        throw new Error(`springAt: end ${to} is not a whole pixel`);
    const w = Math.sqrt(spring.stiffness);
    const decay = spring.dampingRatio * w;
    const wd = w * Math.sqrt(1 - spring.dampingRatio ** 2);
    const c1 = from - to;
    const c2 = (velocity + decay * c1) / wd;
    const envelope = Math.hypot(c1, c2);
    let end = envelope <= 0.01 ? 0 : Math.log(100 * envelope) / decay;
    if (closing) {
        let zero = Math.atan2(c2, c1) + Math.PI / 2;
        zero += zero <= 0 ? Math.PI : zero > Math.PI ? -Math.PI : 0;
        end = c1 === 0 ? 0 : Math.min(end, zero / wd);
    }
    const s = Math.max(0, t) / 1000;
    if (s >= end)
        return { edge: to, velocity: 0, done: true };
    const e = Math.exp(-decay * s);
    const cos = Math.cos(wd * s);
    const sin = Math.sin(wd * s);
    return { edge: to + e * (c1 * cos + c2 * sin), velocity: e * ((wd * c2 - decay * c1) * cos - (decay * c2 + wd * c1) * sin), done: false };
}

// The largest edge a path on the spring reaches: sampled each ms until it rests, so it may fall short of the peak by ω² × envelope × (0.5 ms)² / 2, under 0.1 px for an envelope under 1500 px.
export function springPeak(path) {
    let peak = Math.max(path.from, path.to);
    for (let t = 0, at = springAt(path, 0); !at.done; at = springAt(path, ++t))
        peak = Math.max(peak, at.edge);
    return peak;
}

// The corner radii of a surface `span` wide reaching `reach` (0 or more): the concave ones where it meets the bar are `neck` (0 closed, 1 open, on the surface's spring) of `radius`, a narrow neck at first; neither pair is taller than half the reach, the outer ones no wider than half the span (docs/design.md 1.8).
export function neckAt({ reach, span, neck }, radius) {
    return { inner: Math.min(radius * Math.max(0, Math.min(1, neck)), reach / 2), outer: Math.min(radius, reach / 2, span / 2) };
}
