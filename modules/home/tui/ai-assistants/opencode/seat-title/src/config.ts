const DEBUG = process.env.SEAT_TITLE_DEBUG === "1"
export const log = (msg: string) => {
  if (DEBUG) console.error(`[seat-title] ${msg}`)
}
