// The step of one wheel event: 1 for up, -1 for down, 0 for none. Qt Wayland ends a touchpad scroll with a zero-delta event, which is no step.
export function wheelStep(angleY, pixelY) {
    const delta = angleY !== 0 ? angleY : pixelY;
    if (delta > 0)
        return 1;
    if (delta < 0)
        return -1;
    return 0;
}
