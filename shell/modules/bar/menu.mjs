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

// A child menu of `size` beside the `parent` menu with its top at `top`: on the side `toRight` asks for, on the other where the screen ends first, at the screen's left edge where neither fits; moved up to end at the screen's bottom.
export function flyout(parent, top, size, screen, toRight) {
    const fitsRight = parent.x + parent.width + size.width <= screen.width;
    const right = fitsRight && (toRight || parent.x < size.width);
    return {
        x: right ? parent.x + parent.width : Math.max(0, parent.x - size.width),
        y: Math.max(0, Math.min(top, screen.height - size.height)),
        right: right,
    };
}

// The child menu's side facing its parent, for the safe triangle.
export function nearSide(child, right) {
    return { x: right ? child.x : child.x + child.width, top: child.y, bottom: child.y + child.height };
}
