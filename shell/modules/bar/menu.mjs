// The multi-level menu's geometry (docs/design.md 2.10): where a child menu flies out and its safe triangle.

// Whether `point` is in the triangle from `apex` to the child menu's near side, the segment at x from top to bottom; its edges count as in.
export function inSafeTriangle(point, apex, side) {
    const corners = [apex, { x: side.x, y: side.top }, { x: side.x, y: side.bottom }];
    const signs = corners.map((from, i) => {
        const to = corners[(i + 1) % 3];
        return Math.sign((to.x - from.x) * (point.y - from.y) - (to.y - from.y) * (point.x - from.x));
    });
    return !(signs.includes(1) && signs.includes(-1)) && (signs.some((sign) => sign !== 0) || (point.x === apex.x && point.y === apex.y));
}

// The most a child menu beside `parent` takes: the wider of the screen's two sides of the parent, and the screen's height, so it never covers the parent.
export function room(parent, screen) {
    return { width: Math.max(parent.x, screen.width - (parent.x + parent.width)), height: screen.height };
}

// A child menu of `size`, within room(parent, screen), beside the `parent` menu with its top at `top`: on the side `toRight` asks for, on the other where the screen ends first; moved up to end at the screen's bottom.
export function flyout(parent, top, size, screen, toRight) {
    // Compared with room()'s own terms, so a child exactly at its cap is not lost to rounding.
    const right = size.width <= screen.width - (parent.x + parent.width) && (toRight || size.width > parent.x);
    return {
        x: right ? parent.x + parent.width : parent.x - size.width,
        y: Math.max(0, Math.min(top, screen.height - size.height)),
        right: right,
    };
}

// The child menu's side facing its parent, for the safe triangle.
export function nearSide(child, right) {
    return { x: right ? child.x : child.x + child.width, top: child.y, bottom: child.y + child.height };
}

// The close delay (docs/design.md 2.10): when the pointer left the open entry, its child menus and the triangle, 0 while it is on them; only leaving them (`was` on, `inside` off) starts the time, so a child menu opened by a key under a pointer elsewhere has none.
export function leftSince(left, was, inside, now) {
    return inside ? 0 : was ? now : left;
}

// Whether the child menu closes at `now`: the pointer has been off for `delay` since it left.
export function closes(left, now, delay) {
    return left > 0 && now - left >= delay;
}
