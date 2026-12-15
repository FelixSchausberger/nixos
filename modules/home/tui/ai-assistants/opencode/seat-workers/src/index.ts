// Lists the workers this orchestrator owns, plus manual ones, and opens the
// selected one in a floating popup above the TUI on demand. Workers run
// headless in the background; no event opens a view automatically. The owner
// marker in the jjseat base is the one-writer guard, not the popup; the same
// markers feed the prompt footer's worker count for the current orchestrator.
import { execFile } from "node:child_process"
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { createSignal } from "solid-js"
import { jsx } from "@opentui/solid/jsx-runtime"
import { rexBlock, seatBase } from "./env"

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

// One row of an owner marker; the marker is authoritative for live seats.
type Owner = {
  workspace: string
  session: string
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
    slot(input: {
      append: string
      render(input: { sessionID?: string }): unknown
    }): unknown
  }
  data: {
    session: {
      root(sessionID: string): string
      status(sessionID: string): string
    }
    on(type: string, handler: (event: unknown) => void): () => void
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

const OWNER_POLL_MS = 2000

const readOwners = (base: string): Owner[] => {
  let names: string[]
  try {
    names = readdirSync(base)
  } catch {
    return []
  }
  const owners: Owner[] = []
  for (const name of names) {
    if (!name.endsWith(".owner")) continue
    let text: string
    try {
      text = readFileSync(join(base, name), "utf8")
    } catch {
      continue
    }
    let session = ""
    let orchestrator = ""
    for (const line of text.split("\n")) {
      if (session === "" && line.startsWith("session=")) session = line.slice("session=".length)
      else if (orchestrator === "" && line.startsWith("orchestrator=")) {
        orchestrator = line.slice("orchestrator=".length)
      }
    }
    if (session !== "") owners.push({ workspace: name.slice(0, -".owner".length), session, orchestrator })
  }
  return owners
}

// A directory poll only watches for marker add/remove/rewrite; the render
// itself reads the markers and queries session status. Session events arrive
// directly, so this interval only catches filesystem changes without an event.
const ownersDigest = (base: string): string =>
  readOwners(base)
    .map((owner) => `${owner.workspace}=${owner.session}|${owner.orchestrator}`)
    .join("\n")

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
    const base = seatBase()
    const [revision, setRevision] = createSignal(0)
    const refresh = () => setRevision((value) => value + 1)
    let disposed = false
    let digest = ownersDigest(base)

    // Owner markers are written and removed outside the session event stream,
    // so the poll bumps the footer revision when the marker set changes.
    const timer = setInterval(() => {
      if (disposed) return
      const next = ownersDigest(base)
      if (next === digest) return
      digest = next
      refresh()
    }, OWNER_POLL_MS)
    timer.unref?.()

    const unsubscribers = [
      context.data.on("session.status", refresh),
      context.data.on("session.created", refresh),
      context.data.on("session.deleted", refresh),
      context.data.on("session.archived", refresh),
      context.data.on("session.unarchived", refresh),
    ]

    context.ui.slot({
      append: "prompt.footer.status",
      render(input: { sessionID?: string }) {
        // Track the revision so a marker change in the poll re-renders the
        // footer; the session status reads below track their own snapshots.
        revision()
        const route = context.ui.router.current()
        const sessionID = input.sessionID ?? (route.type === "session" ? route.sessionID : undefined)
        if (!sessionID || sessionID === "dummy") return null
        const orchestrator = context.data.session.root(sessionID)
        const workers = readOwners(base).filter((owner) => owner.orchestrator === orchestrator)
        if (workers.length === 0) return null
        const running = workers.filter(
          (worker) => context.data.session.status(worker.session) === "running",
        ).length
        return jsx("text", { children: `Workers ${workers.length} · ${running} running` })
      },
    })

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

    return () => {
      disposed = true
      clearInterval(timer)
      for (const unsubscribe of unsubscribers) unsubscribe()
    }
  },
}
