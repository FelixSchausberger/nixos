// A seat opens under a filler name because waiting for a title would put
// seconds between the keypress and the OpenCode TUI. This plugin closes the
// loop: when OpenCode reports a root session's title, it pins the session
// title behind its agent role (`o: ` for orchestrators, `w: ` for workers) and,
// inside a Rex pane, runs `jjseat title` with the unprefixed title, which
// renames the jj workspace, rewrites the change description and, for the active
// conversation, renames the Rex window in one guarded step.
//
// A title update emits another session.renamed event; the handler only calls
// session.update when the title is not already prefixed, so the update settles
// instead of looping.
//
// The tab store is shared across TUI processes, so an event is only this TUI's
// when the session is the current route or one this TUI has shown. The
// plugins record the current route in storage.memory("seat.sessions"); the
// new-task plugin adds the session it creates.
import { log } from "./config"
import { rexBlock } from "./env"
import { runCommand } from "./process"

type Route = { type: string; sessionID?: string }
type Location = { directory?: string }
type SessionInfo = { title?: string; parentID?: string; agent?: string; location?: Location }
type RenamedEvent = {
  data: { sessionID: string; title: string }
  location?: Location
}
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
      list(): readonly { sessionID: string; active: boolean }[]
    }
  }
  client: {
    session: {
      update(input: { sessionID: string; title?: string }): Promise<unknown>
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
  storage: Storage
}

const FILLER = /^t-\d{4,6}(-\d)?$/
const ROLE_PREFIX = /^(?:o|w):\s*/
const ROLE_PREFIXES: Record<string, string> = {
  orchestrator: "o: ",
  worker: "w: ",
}
const SEAT_KEY = "seat.sessions"

const stripRole = (text: string) => text.replace(ROLE_PREFIX, "").trim()

export default {
  id: "seat.title",
  async setup(context: Context) {
    const block = rexBlock()
    if (!block) log("not inside a Rex pane - seat claiming disabled")

    const [seat, setSeat] = context.storage.memory<SeatState>(SEAT_KEY, { initial: { sessions: [] } })
    const claimed = new Set<string>()
    const claiming = new Set<string>()
    const attempts = new Map<string, number>()
    const timers = new Set<ReturnType<typeof setTimeout>>()
    const titleUpdates = new Map<string, Promise<void>>()
    let disposed = false

    const remember = (sessionID: string) => {
      if (seat.sessions.includes(sessionID)) return
      setSeat((draft) => {
        if (!draft.sessions.includes(sessionID)) draft.sessions.push(sessionID)
      })
    }

    const routeRoot = () => {
      const route = context.ui.router.current()
      if (route.type !== "session" || !route.sessionID || route.sessionID === "dummy") return undefined
      return context.data.session.root(route.sessionID)
    }

    const known = (rootID: string) => routeRoot() === rootID || seat.sessions.includes(rootID)

    // The shared tab store may update after a new tab is created; the current
    // route is the immediate signal, so the visible session can name the window
    // even before its tab is persisted.
    const active = (rootID: string) => {
      if (routeRoot() === rootID) return true
      if (!context.ui.tabs.enabled()) return false
      return context.ui.tabs.list().some((tab) => tab.sessionID === rootID && tab.active)
    }

    const retry = (rootID: string, text: string, dir: string, attempt: number) => {
      const timer = setTimeout(() => {
        timers.delete(timer)
        if (!disposed) void claim(rootID, text, dir)
      }, 1000 * attempt)
      timer.unref?.()
      timers.add(timer)
    }

    const claim = async (rootID: string, text: string, dir: string | undefined) => {
      if (disposed || claimed.has(rootID) || claiming.has(rootID)) return
      if (context.data.session.root(rootID) !== rootID) return
      if (!known(rootID)) return
      if (!dir) {
        log(`no location for ${rootID}; leaving the seat unclaimed`)
        return
      }
      const count = attempts.get(rootID) ?? 0
      if (count >= 3) {
        claimed.add(rootID)
        return
      }
      attempts.set(rootID, count + 1)
      const args = ["title", "--dir", dir]
      if (!active(rootID)) args.push("--no-window")
      args.push("--", text)
      // jjseat renames the Rex window with REX_BLOCK from its own environment,
      // which the JS host does not pass on; hand it the pane's block. The JS
      // host runs in a private temporary directory, so run jjseat in the
      // session's workspace; its own repo discovery reads the cwd.
      claiming.add(rootID)
      const result = await runCommand("jjseat", args, { cwd: dir, env: { REX_BLOCK: block } }).finally(() =>
        claiming.delete(rootID),
      )
      if (result.exitCode === 0) {
        claimed.add(rootID)
        log(`claimed the seat as ${JSON.stringify(text)}`)
        return
      }
      if (count + 1 >= 3) {
        claimed.add(rootID)
        log(`stopped after ${count + 1} failed claims for ${rootID}`)
        return
      }
      retry(rootID, text, dir, count + 1)
    }

    // Serialize title updates per root so a newer rename cannot be overwritten
    // by an older in-flight update. An event carrying the prefixed title is a
    // no-op, so the update's own session.renamed event stops the loop.
    const pinTitle = (rootID: string, raw: string, base: string, prefix: string) => {
      const desired = `${prefix}${base}`
      if (raw === desired) return
      const previous = titleUpdates.get(rootID) ?? Promise.resolve()
      const next = previous
        .catch(() => undefined)
        .then(async () => {
          if (disposed) return
          try {
            await context.client.session.update({ sessionID: rootID, title: desired })
            log(`prefixed ${rootID} as ${JSON.stringify(desired)}`)
          } catch (error) {
            log(`could not prefix ${rootID}: ${error instanceof Error ? error.message : String(error)}`)
          }
        })
      titleUpdates.set(rootID, next)
      void next.finally(() => {
        if (titleUpdates.get(rootID) === next) titleUpdates.delete(rootID)
      })
    }

    const handleSession = async (sessionID: string, title?: string, directory?: string) => {
      if (disposed) return
      let info = context.data.session.get(sessionID)
      if (!info) {
        await context.data.session.sync(sessionID).catch(() => undefined)
        info = context.data.session.get(sessionID)
      }
      // A subagent title belongs to its root session, and only a root session
      // owns a seat or a role prefix.
      const rootID = context.data.session.root(sessionID)
      if (rootID !== sessionID) return
      if (!known(rootID)) return
      const raw = (title ?? info?.title)?.trim()
      if (!raw) return
      const base = stripRole(raw)
      if (!base || FILLER.test(base)) return
      const prefix = ROLE_PREFIXES[info?.agent ?? ""] ?? ""
      if (prefix) pinTitle(rootID, raw, base, prefix)
      if (!block) return
      // The native host's session record does not always carry a location, and
      // OPENCODE_DIRECTORY is the directory the client was started in.
      const dir = directory ?? info?.location?.directory ?? process.env.OPENCODE_DIRECTORY
      void claim(rootID, base, dir)
    }

    const handleEvent = (sessionID: string, title: string, directory?: string) => {
      const rootID = context.data.session.root(sessionID)
      if (!known(rootID)) return
      void handleSession(sessionID, title, directory).catch((error) => {
        log(`rename handling failed: ${error instanceof Error ? error.message : String(error)}`)
      })
    }

    // The plugin can load after the title agent has already named the current
    // session, and a TUI can start with open tabs from an earlier run, so check
    // the visible route and the open tabs once before waiting for events.
    const seen = new Set<string>()
    const addInitial = (sessionID?: string) => {
      if (!sessionID || sessionID === "dummy") return
      const rootID = context.data.session.root(sessionID)
      if (!rootID || rootID === "dummy") return
      seen.add(rootID)
    }
    const route = context.ui.router.current()
    if (route.type === "session") addInitial(route.sessionID)
    if (context.ui.tabs.enabled()) {
      for (const tab of context.ui.tabs.list()) addInitial(tab.sessionID)
    }
    for (const rootID of seen) {
      remember(rootID)
      void handleSession(rootID).catch((error) => {
        log(`initial session handling failed: ${error instanceof Error ? error.message : String(error)}`)
      })
    }

    const unsubscribe = context.data.on("session.renamed", (event) => {
      handleEvent(event.data.sessionID, event.data.title, event.location?.directory)
    })

    return () => {
      disposed = true
      unsubscribe()
      for (const timer of timers) clearTimeout(timer)
      timers.clear()
    }
  },
}
