// Opens a new orchestrator conversation as a tab in this TUI. The orchestrator
// lives in the primary checkout; the session is created there with the
// orchestrator agent, then focused as a tab. A worker is spawned from that
// conversation with jjseat spawn, not from this shortcut.
import { execFile } from "node:child_process"

type SeatState = { sessions: string[] }

type Storage = {
  memory<Value extends object>(
    key: string,
    options: { initial: Value },
  ): readonly [Value, (mutation: (draft: Value) => void) => void]
}

type Context = {
  location?: { directory?: string }
  ui: {
    tabs: { focus(sessionID: string): boolean }
    router: { navigate(destination: { type: "session"; sessionID: string }): void }
    toast: { show(options: { message: string; variant?: "info" | "error" }): void }
  }
  client: {
    session: {
      create(input: { location: { directory: string }; agent?: string }): Promise<{
        id?: string
        data?: { id?: string }
      }>
    }
  }
  keymap: {
    layer(factory: () => {
      mode: string
      commands: readonly {
        id: string
        title: string
        palette: boolean
        slash: { name: string }
        bind: string
        run: () => Promise<void>
      }[]
    }): void
  }
  storage: Storage
}

const run = (command: string, args: string[], cwd: string) =>
  new Promise<string>((resolve, reject) => {
    execFile(
      command,
      args,
      { cwd, timeout: 10000, encoding: "utf8", maxBuffer: 4 * 1024 * 1024 },
      (error, stdout) => {
        if (error) reject(error)
        else resolve(stdout)
      },
    )
  })

export default {
  id: "seat.orchestrator",
  setup(context: Context) {
    context.keymap.layer(() => ({
      mode: "global",
      commands: [
        {
          id: "seat.orchestrator",
          title: "New orchestration task",
          palette: true,
          slash: { name: "new-task" },
          bind: "ctrl+alt+n",
          async run() {
            try {
              const cwd = context.location?.directory ?? process.cwd()
              const primary = (await run("jjseat", ["primary"], cwd)).trim()
              if (!primary) throw new Error("jjseat did not return the primary checkout")
              const created = await context.client.session.create({
                location: { directory: primary },
                agent: "orchestrator",
              })
              const id = created?.id ?? created?.data?.id
              if (!id) throw new Error("OpenCode did not return a new session")
              if (!context.ui.tabs.focus(id)) {
                context.ui.router.navigate({ type: "session", sessionID: id })
              }
              const [seat, setSeat] = context.storage.memory<SeatState>("seat.sessions", {
                initial: { sessions: [] },
              })
              if (!seat.sessions.includes(id)) {
                setSeat((draft) => {
                  if (!draft.sessions.includes(id)) draft.sessions.push(id)
                })
              }
            } catch (error) {
              context.ui.toast.show({
                message: `New task failed: ${error instanceof Error ? error.message : String(error)}`,
                variant: "error",
              })
            }
          },
        },
      ],
    }))
  },
}
