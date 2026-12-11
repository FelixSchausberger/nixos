// A seat opens under a filler name because waiting for a title would put
// seconds between the keypress and the OpenCode TUI. This plugin closes the
// loop: when OpenCode reports a root session's title, it runs `jjseat title`
// with that session's location, which renames the jj workspace, rewrites the
// change description and, for the active conversation, renames the Rex window
// in one guarded step. Each root session is claimed once, so several
// conversations in one TUI are handled independently.
import { log } from "./config"
import { runCommand } from "./process"

type Route = { type: string; sessionID?: string }
type Location = { directory?: string }
type SessionInfo = { title?: string; parentID?: string; location?: Location }
type RenamedEvent = {
  data: { sessionID: string; title: string }
  location?: Location
}

type Context = {
  ui: {
    router: { current(): Route }
    tabs: {
      enabled(): boolean
      list(): readonly { sessionID: string; active: boolean }[]
    }
  }
  data: {
    session: {
      root(sessionID: string): string
      get(sessionID: string): SessionInfo | undefined
      sync(sessionID: string): Promise<unknown>
    }
    on(type: "session.renamed", handler: (event: RenamedEvent) => void): () => void
  }
}

const FILLER = /^t-\d{4,6}(-\d)?$/

export default {
  id: "seat.title",
  async setup(context: Context) {
    if (!process.env.REX_BLOCK) {
      log("not inside a Rex pane - disabled")
      return
    }

    const claimed = new Set<string>()
    const attempts = new Map<string, number>()
    let disposed = false

    // A window shared by several conversations must not follow whichever
    // session renamed last; only the active tab names it.
    const active = (rootID: string) => {
      if (!context.ui.tabs.enabled()) return true
      return context.ui.tabs.list().some((tab) => tab.sessionID === rootID && tab.active)
    }

    const claim = async (sessionID: string, title?: string, directory?: string) => {
      if (disposed || claimed.has(sessionID)) return
      let info = context.data.session.get(sessionID)
      if (!info) {
        await context.data.session.sync(sessionID).catch(() => undefined)
        info = context.data.session.get(sessionID)
      }
      // A subagent title belongs to its root session, and only a root session
      // owns a seat.
      const rootID = context.data.session.root(sessionID)
      if (rootID !== sessionID || claimed.has(rootID)) return
      const text = (title ?? info?.title)?.trim()
      if (!text || FILLER.test(text)) return
      const dir = directory ?? info?.location?.directory
      if (!dir) {
        log(`no location for ${rootID}; leaving the seat unclaimed`)
        return
      }
      const count = (attempts.get(rootID) ?? 0) + 1
      attempts.set(rootID, count)
      const args = ["title", "--dir", dir]
      if (!active(rootID)) args.push("--no-window")
      args.push(text)
      const result = await runCommand("jjseat", args)
      if (result.exitCode === 0) {
        claimed.add(rootID)
        log(`claimed the seat as ${JSON.stringify(text)}`)
        return
      }
      if (count >= 3) {
        claimed.add(rootID)
        log(`stopped after ${count} failed claims for ${rootID}`)
      }
    }

    // The plugin can load after the title agent has already named the current
    // session, so check the visible route once before waiting for events.
    const current = () => {
      const route = context.ui.router.current()
      if (route.type !== "session" || !route.sessionID) return
      void claim(route.sessionID).catch((error) => {
        log(`current session claim failed: ${error instanceof Error ? error.message : String(error)}`)
      })
    }

    const unsubscribe = context.data.on("session.renamed", (event) => {
      void claim(event.data.sessionID, event.data.title, event.location?.directory).catch((error) => {
        log(`rename claim failed: ${error instanceof Error ? error.message : String(error)}`)
      })
    })

    current()

    return () => {
      disposed = true
      unsubscribe()
    }
  },
}
