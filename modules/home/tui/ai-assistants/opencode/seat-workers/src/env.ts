// The Rex pane's block, for a plugin whose process may not have it.
//
// The native client runs its TypeScript plugins in a JS host that starts with a
// fixed environment allowlist: OPENCODE_*, XDG_*, TERM* and PATH cross, while
// REX_BLOCK, ZELLIJ_* and HERDR_* do not. The wrapper exports the pane's block
// as OPENCODE_REX_BLOCK for that host. Without the wrapper the client's own
// environment still carries REX_BLOCK, and the host's parent is the client, so
// /proc has it. The TypeScript client runs plugins in-process and keeps the
// plain REX_BLOCK path. Each plugin carries its own copy: the JS host confines
// a plugin's imports to its own directory.
import { readFileSync } from "node:fs"

export function rexBlock(): string {
  const direct = process.env.OPENCODE_REX_BLOCK || process.env.REX_BLOCK
  if (direct) return direct
  try {
    for (const entry of readFileSync(`/proc/${process.ppid}/environ`, "utf8").split("\0")) {
      if (entry.startsWith("REX_BLOCK=")) return entry.slice("REX_BLOCK=".length)
    }
  } catch {
    // No /proc, or the parent is another user: outside a Rex pane.
  }
  return ""
}
