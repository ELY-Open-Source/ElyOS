// Waiting by polling: check a condition at an interval until it holds, and fail once a deadline passes.

/**
 * Calls check() until it returns a truthy value and returns that value. Fails with an error naming `what`
 * and carrying the last value or error once timeoutMs has passed, also when the value only arrives after the
 * deadline, and at once with signal.reason when signal is aborted. intervalMs separates the end of one check
 * from the start of the next.
 */
export async function pollUntil(check, { timeoutMs, intervalMs, what, signal, now = Date.now, delay = defaultDelay }) {
  const start = now();
  const deadline = start + timeoutMs;
  const timeout = (detail) => new Error(`timed out after ${timeoutMs} ms waiting for ${what}; ${detail}`);
  let last;
  for (;;) {
    signal?.throwIfAborted();
    try {
      const value = await check();
      last = { value };
    } catch (error) {
      last = { error };
    }
    signal?.throwIfAborted();
    const learned = now();
    if (!last.error && last.value) {
      if (learned > deadline) throw timeout(`last result: ${JSON.stringify(last.value)}, learned at ${learned - start} ms`);
      return last.value;
    }
    if (learned >= deadline) {
      throw timeout(last.error ? `last error: ${last.error.message}` : `last result: ${JSON.stringify(last.value)}`);
    }
    await delay(intervalMs);
  }
}

function defaultDelay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
