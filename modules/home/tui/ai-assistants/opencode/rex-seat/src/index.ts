// Records the Rex pane that shows each OpenCode session, so a tool shell the
// shared server spawns can resolve REX_BLOCK from OPENCODE_SESSION_ID when it
// did not inherit the pane environment. This plugin runs in the pane's TUI,
// which has REX_BLOCK. It follows every open root-session tab, not only the
// active one, so a background conversation keeps its claim. Only the terminal
// client loads it (cli.json), never the server role.
import { mkdirSync, rmSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

type Route = { type: string; sessionID?: string }

type Context = {
  ui: {
    router: { current(): Route }
    tabs: {
      enabled(): boolean
      list(): readonly { sessionID: string }[]
    }
  }
  data: { session: { root(sessionID: string): string } }
}

const POLL_MS = 1000
const DEBUG = process.env.REX_SEAT_DEBUG === "1"
const log = (message: string) => {
  if (DEBUG) console.error(`[rex-seat] ${message}`)
}

// The rexume wrapper reads the same path. An unset XDG_STATE_HOME falls back
// to the same default on both sides.
const state = join(process.env.XDG_STATE_HOME ?? join(homedir(), ".local/state"), "opencode", "rex-seat")

export default {
  id: "rex.seat",
  setup(context: Context) {
    const block = process.env.REX_BLOCK
    // Outside a Rex pane there is no block to report and no rexume command
    // that could need one.
    if (!block) {
      log("not inside a Rex pane - disabled")
      return
    }

    const written = new Map<string, string>()
    let disposed = false
    let warned = false

    const remove = (sessionID: string) => {
      const file = written.get(sessionID)
      if (!file) return
      written.delete(sessionID)
      try {
        rmSync(file, { force: true })
      } catch (error) {
        log(`could not remove ${file}: ${String(error)}`)
      }
    }

    const roots = () => {
      const ids = new Set<string>()
      // Every open tab keeps its claim while its conversation runs, not just
      // the tab the user is looking at.
      if (context.ui.tabs.enabled()) {
        for (const tab of context.ui.tabs.list()) {
          if (tab.sessionID && tab.sessionID !== "dummy") ids.add(tab.sessionID)
        }
      }
      const route = context.ui.router.current()
      if (route.type === "session" && route.sessionID && route.sessionID !== "dummy") {
        ids.add(context.data.session.root(route.sessionID))
      }
      return ids
    }

    const track = () => {
      if (disposed) return
      const current = roots()
      for (const sessionID of current) {
        if (written.has(sessionID)) continue
        // The pid in the name keeps two panes that show one session apart, so a
        // claim left behind by a TUI that exited can be told from a live one.
        const file = join(state, `${sessionID}.${process.pid}`)
        try {
          mkdirSync(state, { recursive: true })
          writeFileSync(file, `${block}\n`)
          written.set(sessionID, file)
          log(`recorded ${sessionID} in ${block}`)
        } catch (error) {
          // The seat is an optimisation; a read-only or full state directory
          // must not surface as an unhandled error inside the TUI, and the
          // caller still gets rexume's own explanation.
          if (!warned) {
            warned = true
            log(`could not record the seat: ${String(error)}`)
          }
        }
      }
      for (const sessionID of [...written.keys()]) {
        if (!current.has(sessionID)) remove(sessionID)
      }
    }

    // A one-second poll reads the tab list, which is the authority for every
    // conversation the TUI holds.
    const timer = setInterval(track, POLL_MS)
    timer.unref?.()
    track()

    return () => {
      disposed = true
      clearInterval(timer)
      for (const sessionID of [...written.keys()]) remove(sessionID)
    }
  },
}
