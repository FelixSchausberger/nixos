// Opens a new orchestrator conversation as a tab in this TUI. The orchestrator
// lives in the primary checkout; the primary is refreshed to main@origin, the
// session is created there with the orchestrator agent, then focused as a tab.
// A worker is spawned from that conversation with jjseat spawn, not from this
// shortcut.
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

// No seat may rebase the primary checkout, and jj never moves a working copy
// when a bookmark advances, so a fetch from a seat or the gc timer leaves the
// primary behind main@origin while its tree silently drifts. Refresh the empty
// working copy onto main@origin before a session reads from there; refuse when
// the primary holds work that only the person may commit or rebase.
const refreshPrimary = async (context: Context, primary: string) => {
  const refuse = (reason: string) =>
    context.ui.toast.show({
      message: `Primary ${primary} ${reason}; commit or rebase the working copy there before opening a task`,
      variant: "error",
    })
  const jj = (args: string[]) => run("jj", args, primary)
  try {
    await jj(["root"])
  } catch (error) {
    // A missing or unexecutable jj binary is not a checkout problem; only a
    // directory jj refuses to open earns the tailored refusal.
    const code = (error as { code?: string } | undefined)?.code
    if (code === "ENOENT" || code === "EACCES") throw error
    context.ui.toast.show({
      message: `Primary ${primary} is not a jj checkout; open a task there manually`,
      variant: "error",
    })
    return false
  }
  const empty = (await jj(["log", "-r", "@", "--no-graph", "-T", "empty"])).trim()
  const description = (await jj(["log", "-r", "@", "--no-graph", "-T", "description"])).trim()
  if (empty !== "true" || description !== "") {
    refuse("is not a clean checkout")
    return false
  }
  let fetched = true
  try {
    await jj(["git", "fetch"])
  } catch {
    // Best effort: other seats and the gc timer usually keep main@origin fresh.
    fetched = false
  }
  const parent = (await jj(["log", "-r", "@-", "--no-graph", "-T", "commit_id"])).trim()
  const main = (await jj(["log", "-r", "main@origin", "--no-graph", "-T", "commit_id"])).trim()
  if (parent === main) return true
  const ahead = (
    await jj(["log", "-r", "main@origin..@-", "--no-graph", "-T", 'commit_id ++ "\\n"'])
  ).trim()
  if (ahead !== "") {
    refuse("has commits that are not on main@origin")
    return false
  }
  await jj(["new", "main@origin"])
  if (!fetched) {
    // The refresh still happens, but against whatever main@origin the last
    // successful fetch left behind; the person must know the tree may be stale.
    context.ui.toast.show({
      message: `Primary ${primary} refreshed to the last fetched main@origin; jj git fetch failed`,
      variant: "info",
    })
  }
  return true
}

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
              if (!(await refreshPrimary(context, primary))) return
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
