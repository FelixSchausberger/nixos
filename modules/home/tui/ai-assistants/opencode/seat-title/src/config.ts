// SEAT_TITLE_DEBUG for the TypeScript client, OPENCODE_SEAT_TITLE_DEBUG for the
// native one: the JS host passes only its environment allowlist (OPENCODE_*,
// XDG_*, TERM*, PATH) to plugins, so the plain debug variable never arrives.
const DEBUG = process.env.SEAT_TITLE_DEBUG === "1" || process.env.OPENCODE_SEAT_TITLE_DEBUG === "1"
export const log = (msg: string) => {
  if (DEBUG) console.error(`[seat-title] ${msg}`)
}
