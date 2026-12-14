// Lists the workers this orchestrator owns, plus manual ones, and opens the
// selected one in a floating popup above the TUI on demand. Workers run
// headless in the background; no event opens a view automatically. The owner
// marker in the jjseat base is the one-writer guard, not the popup.
import { execFile } from "node:child_process"
import { rexBlock } from "./env"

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
    router: {
      current(): { type: string; sessionID?: string }
      navigate(destination: { type: "session"; sessionID: string }): void
    }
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
              const route = context.ui.router.current()
              const current = route.type === "session" ? route.sessionID : undefined
              const visible = current
                ? workers.filter(
                    (worker) => worker.orchestrator === "" || worker.orchestrator === current,
                  )
                : workers
              if (visible.length === 0) {
                context.ui.toast.show({ message: "No workers", variant: "info" })
                return
              }
              const chosen = await context.ui.dialog.select({
                title: "Workers",
                options: visible.map((worker) => ({
                  title: worker.workspace,
                  value: worker.workspace,
                  // The workspace is the task slug; the description carries the
                  // full task and whether the seat is a manual one, so two
                  // workers with similar slugs stay distinguishable.
                  description: [
                    worker.task,
                    worker.orchestrator === "" ? "manual" : worker.agent,
                    worker.state,
                    worker.outcome,
                    worker.pr ?? "",
                  ]
                    .filter((part) => part !== "")
                    .join(" · "),
                })),
              })
              if (!chosen) return
              const worker = visible.find((candidate) => candidate.workspace === chosen)
              if (!worker) return
              // The JS host strips REX_BLOCK; rexBlock() reads the wrapper's
              // OPENCODE_REX_BLOCK and the client's /proc fallback.
              const block = rexBlock()
              if (block) {
                try {
                  await run(
                    "rex",
                    [
                      "do",
                      "-b",
                      block,
                      "worker_popup",
                      `workspace=${worker.workspace}`,
                      `session=${worker.session}`,
                    ],
                    cwd,
                  )
                } catch (error) {
                  // Inside Rex the popup is the only worker view: falling back
                  // to a tab would open the worker beside the orchestrator
                  // instead of above it, so report the failure and stop.
                  context.ui.toast.show({
                    message: `Worker popup failed: ${error instanceof Error ? error.message : String(error)}`,
                    variant: "error",
                  })
                }
                return
              }
              if (!context.ui.tabs.focus(worker.session)) {
                context.ui.router.navigate({ type: "session", sessionID: worker.session })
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
