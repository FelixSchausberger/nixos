// Lists the orchestrated workers and opens the selected session's tab on
// demand. Workers run in the background; no event opens a tab automatically.
// The owner marker in the jjseat base is the one-writer guard, not a tab.
import { execFile } from "node:child_process"

type Worker = {
  workspace: string
  session: string
  agent: string
  state: string
  outcome: string
  pr: string | null
  report: string
  task: string
  orchestrator: string
}

type Context = {
  location?: { directory?: string }
  ui: {
    tabs: { focus(sessionID: string): boolean }
    router: { navigate(destination: { type: "session"; sessionID: string }): void }
    dialog: {
      select(input: {
        title: string
        options: readonly { title: string; value: string; description?: string }[]
      }): Promise<string | undefined>
    }
    toast: { show(options: { message: string; variant?: "info" | "error" }): void }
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
  id: "seat.workers",
  setup(context: Context) {
    context.keymap.layer(() => ({
      mode: "global",
      commands: [
        {
          id: "seat.workers",
          title: "Workers",
          palette: true,
          slash: { name: "workers" },
          bind: "ctrl+alt+w",
          async run() {
            try {
              const cwd = context.location?.directory ?? process.cwd()
              const stdout = await run("jjseat", ["workers", "--json"], cwd)
              const workers = JSON.parse(stdout) as Worker[]
              if (workers.length === 0) {
                context.ui.toast.show({ message: "No workers", variant: "info" })
                return
              }
              const chosen = await context.ui.dialog.select({
                title: "Workers",
                options: workers.map((worker) => ({
                  title: worker.workspace,
                  value: worker.session,
                  description: `${worker.agent} · ${worker.state} · ${worker.outcome}${worker.pr ? ` · ${worker.pr}` : ""}`,
                })),
              })
              if (!chosen) return
              if (!context.ui.tabs.focus(chosen)) {
                context.ui.router.navigate({ type: "session", sessionID: chosen })
              }
            } catch (error) {
              context.ui.toast.show({
                message: `Workers failed: ${error instanceof Error ? error.message : String(error)}`,
                variant: "error",
              })
            }
          },
        },
      ],
    }))
  },
}
