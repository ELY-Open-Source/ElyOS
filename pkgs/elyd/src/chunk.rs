//! The size of the chunks elyd embeds one by one (docs/elyd.md section 3); `elyd` and `ely-agent` both build this file.

/// The most characters in one chunk: llama.cpp embeds an input within one batch of 512 tokens.
pub const CHUNK: usize = 400;
