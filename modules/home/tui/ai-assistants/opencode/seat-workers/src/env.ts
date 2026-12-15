// The Rex pane's block, for a plugin whose process may not have it, and the
// jjseat base the owner markers live in.
//
// The client runs its TypeScript plugins in a JS host that starts with a fixed
// environment allowlist: OPENCODE_*, XDG_*, TERM* and PATH cross, while
// REX_BLOCK, ZELLIJ_* and HERDR_* do not. The wrapper exports the pane's block
// as OPENCODE_REX_BLOCK for that host. Without the wrapper the client's own
// environment still carries REX_BLOCK, and the host's parent is the client, so
// /proc has it. The same fallback recovers JJSEAT_BASE, which the allowlist
// drops. Each plugin carries its own copy: the JS host confines a plugin's
// imports to its own directory.
import { readFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

const parentEnv = (name: string): string => {
  try {
    for (const entry of readFileSync(`/proc/${process.ppid}/environ`, "utf8").split("\0")) {
      if (entry.startsWith(`${name}=`)) return entry.slice(name.length + 1)
    }
  } catch {
    // No /proc, or the parent is another user: no parent fallback.
  }
  return ""
}

export function rexBlock(): string {
  const direct = process.env.OPENCODE_REX_BLOCK || process.env.REX_BLOCK
  if (direct) return direct
  return parentEnv("REX_BLOCK")
}

// jjseat resolves its base the same way; the default lives under the shared
// XDG data root.
export function seatBase(): string {
  const base = process.env.JJSEAT_BASE || parentEnv("JJSEAT_BASE")
  if (base) return base
  const home = process.env.HOME || parentEnv("HOME") || homedir()
  const dataHome = process.env.XDG_DATA_HOME || parentEnv("XDG_DATA_HOME") || join(home, ".local/share")
  return join(dataHome, "jjseat")
}
