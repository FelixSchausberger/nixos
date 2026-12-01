// Records the Rex pane that shows each OpenCode session, so a tool shell the
// shared server spawns can resolve REX_BLOCK from OPENCODE_SESSION_ID alone.
// The shared server runs outside any pane and has no REX_BLOCK; this plugin
// runs in the pane's TUI, which does. Only the terminal client loads it
// (cli.json), never the server role.
import { mkdirSync, rmSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

type Route = { type: string; sessionID?: string }

type Context = {
  ui: { router: { current(): Route } }
  data: { session: { root(sessionID: string): string } }
}

// One claim per second is enough: a seat only has to exist before the agent
// runs its first tool call, and a session switch is a human-paced event.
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

    let shown: string | undefined
    let written: string | undefined
    let disposed = false
    let warned = false

    const clear = () => {
      if (!written) return
      try {
        rmSync(written, { force: true })
      } catch (error) {
        log(`could not remove ${written}: ${String(error)}`)
      }
      written = undefined
    }

    const track = () => {
      if (disposed) return
      const route = context.ui.router.current()
      // A subagent opens in the same view as its parent, and only a root
      // session can own a task, so the claim follows the root.
      const root =
        route.type === "session" && route.sessionID ? context.data.session.root(route.sessionID) : undefined
      if (root === shown) return
      clear()
      shown = root
      if (!root) return
      // The pid in the name keeps two panes that show one session apart, so a
      // claim left behind by a TUI that exited can be told from a live one.
      const file = join(state, `${root}.${process.pid}`)
      try {
        mkdirSync(state, { recursive: true })
        writeFileSync(file, `${block}\n`)
        written = file
        log(`recorded ${root} in ${block}`)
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

    // OpenCode 2.3 gives TUI plugins only `effect` and `@opencode/plugin`, so
    // there is no reactive view subscription to wait on; the router accessor
    // returns the current route outside a reactive context.
    const timer = setInterval(track, POLL_MS)
    timer.unref?.()
    track()

    return () => {
      disposed = true
      clearInterval(timer)
      clear()
    }
  },
}
