// The JS host passes only its environment allowlist (OPENCODE_*, XDG_*, TERM*,
// PATH) to plugins, so the debug flag crosses as OPENCODE_SEAT_TITLE_DEBUG.
const DEBUG = process.env.SEAT_TITLE_DEBUG === "1" || process.env.OPENCODE_SEAT_TITLE_DEBUG === "1"
export const log = (msg: string) => {
  if (DEBUG) console.error(`[seat-title] ${msg}`)
}
