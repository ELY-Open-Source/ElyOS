// Apart from nix.mjs, whose import of paths.mjs asks git, so that the side of tools/preview.mjs in WSL can use it.
/** Directories that must never reach the Nix store; git must not track anything under them. */
export const KEPT_OUT = [".cindy-worktrees", ".env", ".vm", ".cache"];
