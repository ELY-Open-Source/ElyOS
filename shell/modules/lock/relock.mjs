// The shell's lock starts (docs/design.md section 5): ely-lock runs as long as the lock screen it started, so at most one runs and a lock asked for meanwhile is already covered.
// An idle timeout that falls while the lock runs changes nothing then; if no input followed it, the session locks again once that lock ends by an unlock.

export const stopped = Object.freeze({ running: false });

// A lock was asked for, over IPC or by the idle timeout. start is whether to run ely-lock now.
export function request(state) {
    if (state.running)
        return { state, start: false };
    return { state: { running: true }, start: true };
}

// ely-lock ended: started is false when it could not start, code is its exit status (0 only once its lock screen confirmed the unlock), idle whether no input came since the idle timeout.
// Only an unlock locks again, so a lock that fails at once is never started over and over.
export function end(state, started, code, idle) {
    if (!state.running)
        throw new Error("lock: ending with no ely-lock running");
    const start = started && code === 0 && idle;
    return { state: { running: start }, start };
}
