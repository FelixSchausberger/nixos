// Opens a background tab in this TUI for a session that jjseat spawned. The
// spawn metadata, not a tab, is the claim: the owner marker in the jjseat base
// is the one-writer guard, and this plugin must never steal focus from the
// orchestrator conversation that spawned the worker.
//
// A moved session has no metadata in the event, so the location is resolved
// from the session store. Subagent sessions inherit the parent's metadata and
// are skipped; an archived session is not reopened.
type JjseatMetadata = { task?: string; workspace?: string; orchestrator?: string }
type SessionMetadata = { jjseat?: JjseatMetadata }
type SessionInfo = {
  parentID?: string
  metadata?: SessionMetadata
  time?: { archived?: number }
}

type CreatedEvent = {
  data: {
    sessionID: string
    parentID?: string
    metadata?: SessionMetadata
  }
}

type MovedEvent = {
  data: { sessionID: string }
}

type Context = {
  ui: {
    tabs: {
      enabled(): boolean
      list(): readonly { sessionID: string }[]
      open(sessionID: string): boolean
    }
  }
  data: {
    session: {
      get(sessionID: string): SessionInfo | undefined
      sync(sessionID: string): Promise<unknown>
    }
    on(type: "session.created", handler: (event: CreatedEvent) => void): () => void
    on(type: "session.moved", handler: (event: MovedEvent) => void): () => void
  }
}

const openFor = (context: Context, sessionID: string, metadata?: SessionMetadata) => {
  if (!metadata?.jjseat) return
  const info = context.data.session.get(sessionID)
  if (info?.parentID) return
  if (info?.time?.archived) return
  if (!context.ui.tabs.enabled()) return
  if (context.ui.tabs.list().some((tab) => tab.sessionID === sessionID)) return
  context.ui.tabs.open(sessionID)
}

export default {
  id: "seat.watch",
  setup(context: Context) {
    const created = context.data.on("session.created", (event) => {
      if (event.data.parentID) return
      openFor(context, event.data.sessionID, event.data.metadata)
    })

    const moved = context.data.on("session.moved", (event) => {
      void (async () => {
        let info = context.data.session.get(event.data.sessionID)
        if (!info) {
          await context.data.session.sync(event.data.sessionID).catch(() => undefined)
          info = context.data.session.get(event.data.sessionID)
        }
        if (!info) return
        openFor(context, event.data.sessionID, info.metadata)
      })()
    })

    return () => {
      created()
      moved()
    }
  },
}
