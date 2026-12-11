// Records the Rex pane that shows each session this TUI has visited, so a tool
// shell can resolve REX_BLOCK from OPENCODE_SESSION_ID, including after a
// session moves to another pane and the inherited block is stale. jjseat open
// also reads these claims to refuse a second writer for a workspace whose
// conversation is still open.
//
// The tab store is shared across TUI processes (tabs.scope=global keeps the
// vertical strip complete), so the plugin claims only sessions the route has
// shown or the new-seat plugin added to seat.sessions; a pane must not claim
// another pane's tabs. Only the terminal client loads it (cli.json), never the
// server role.
import { mkdirSync, rmSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

type Route = { type: string; sessionID?: string }
type SeatState = { sessions: string[] }

type Storage = {
  memory<Value extends object>(
    key: string,
    options: { initial: Value },
  ): readonly [Value, (mutation: (draft: Value) => void) => void]
}

type Context = {
  ui: {
    router: { current(): Route }
    tabs: {
      enabled(): boolean
      list(): readonly { sessionID: string }[]
    }
  }
  data: { session: { root(sessionID: string): string } }
  storage: Storage
}

const POLL_MS = 1000
const SEAT_KEY = "seat.sessions"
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

    const [seat, setSeat] = context.storage.memory<SeatState>(SEAT_KEY, { initial: { sessions: [] } })
    const written = new Map<string, string>()
    let disposed = false
    let warned = false

    const remember = (sessionID: string) => {
      if (seat.sessions.includes(sessionID)) return
      setSeat((draft) => {
        if (!draft.sessions.includes(sessionID)) draft.sessions.push(sessionID)
      })
    }

    const keep = (ids: Set<string>) => {
      if (!seat.sessions.some((id) => !ids.has(id))) return
      setSeat((draft) => {
        draft.sessions = draft.sessions.filter((id) => ids.has(id))
      })
    }

    const routeRoot = () => {
      const route = context.ui.router.current()
      if (route.type !== "session" || !route.sessionID || route.sessionID === "dummy") return undefined
      return context.data.session.root(route.sessionID)
    }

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

    const track = () => {
      if (disposed) return
      const current = routeRoot()
      if (current) remember(current)
      const known = new Set(seat.sessions)
      if (current) known.add(current)

      // The tab list is global; only sessions this TUI has visited keep a
      // claim. A closed tab is forgotten so a stale claim cannot resolve a
      // task to a pane that no longer shows the session.
      if (context.ui.tabs.enabled()) {
        const open = new Set<string>()
        for (const tab of context.ui.tabs.list()) {
          if (tab.sessionID && tab.sessionID !== "dummy") open.add(tab.sessionID)
        }
        for (const id of [...known]) {
          if (id !== current && !open.has(id)) known.delete(id)
        }
        keep(known)
      }

      for (const sessionID of known) {
        if (written.has(sessionID)) continue
        // The pid in the name keeps two panes that show one session apart, so
        // a claim left behind by a TUI that exited can be told from a live one.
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
        if (!known.has(sessionID)) remove(sessionID)
      }
    }

    // A one-second poll reads the route and the shared tab list; the route
    // history keeps background conversations of this TUI claimed.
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
