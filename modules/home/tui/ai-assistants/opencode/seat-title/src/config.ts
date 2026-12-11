const env = (key: string, def: string) => {
  const v = process.env[key]
  return v && v.length > 0 ? v : def
}

const pollParsed = Number.parseInt(env("SEAT_TITLE_POLL_MS", "1000"), 10)
export const POLL_MS = Number.isFinite(pollParsed) && pollParsed >= 250 ? pollParsed : 1000

const DEBUG = process.env.SEAT_TITLE_DEBUG === "1"
export const log = (msg: string) => {
  if (DEBUG) console.error(`[seat-title] ${msg}`)
}
