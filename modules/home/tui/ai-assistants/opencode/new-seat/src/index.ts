// Starts a new conversation in a fresh jjseat workspace from the focused
// OpenCode TUI. The seat is created without a TUI, the session starts at that
// location, and the per-TUI seat.sessions memory keeps its claim local to this
// pane. The title agent names the workspace through seat-title.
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
      create(input: { location: { directory: string } }): Promise<{ id?: string; data?: { id?: string } }>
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

const SEAT_KEY = "seat.sessions"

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
  id: "seat.new",
  setup(context: Context) {
    context.keymap.layer(() => ({
      mode: "global",
      commands: [
        {
          id: "seat.new",
          title: "New agent seat",
          palette: true,
          slash: { name: "new-seat" },
          bind: "ctrl+alt+n",
          async run() {
            try {
              const cwd = context.location?.directory ?? process.cwd()
              const stdout = await run("jjseat", ["new", "--no-exec"], cwd)
              const directory = stdout.trim()
              if (!directory) throw new Error("jjseat did not return a seat directory")
              const created = await context.client.session.create({ location: { directory } })
              const id = created?.id ?? created?.data?.id
              if (!id) throw new Error("OpenCode did not return a new session")
              if (!context.ui.tabs.focus(id)) {
                context.ui.router.navigate({ type: "session", sessionID: id })
              }
              const [seat, setSeat] = context.storage.memory<SeatState>(SEAT_KEY, {
                initial: { sessions: [] },
              })
              if (!seat.sessions.includes(id)) {
                setSeat((draft) => {
                  if (!draft.sessions.includes(id)) draft.sessions.push(id)
                })
              }
            } catch (error) {
              context.ui.toast.show({
                message: `New seat failed: ${error instanceof Error ? error.message : String(error)}`,
                variant: "error",
              })
            }
          },
        },
      ],
    }))
  },
}
