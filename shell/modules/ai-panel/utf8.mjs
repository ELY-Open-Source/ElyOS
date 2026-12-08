// Bytes to text in Qt's JavaScript, which has no TextDecoder; shared by the ai-panel (chat.mjs) and the greeter (greeter/shared.nix).

/** One character per byte. A loop, as Qt's engine reads a typed array given to Function.prototype.apply as zeros. */
export function latin1(bytes) {
  let text = "";
  for (let i = 0; i < bytes.length; i++) text += String.fromCharCode(bytes[i]);
  return text;
}

/** bytes as UTF-8, strictly, or null when they are not UTF-8. decodeURIComponent rejects every malformed sequence but an encoded surrogate (ED A0-BF), checked first. */
export function utf8(bytes) {
  for (let i = 0; i + 1 < bytes.length; i++) if (bytes[i] === 0xed && bytes[i + 1] >= 0xa0) return null;
  try {
    return decodeURIComponent(escape(latin1(bytes)));
  } catch (error) {
    if (error instanceof URIError) return null;
    throw error;
  }
}
