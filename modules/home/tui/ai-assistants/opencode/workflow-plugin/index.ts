// Server-only workflow plugin shared by every OpenCode client. It keeps the
// session role visible in /sessions by prefixing root titles with `o: ` for
// orchestrators and `w: ` for workers. It also guards the first prompt of a
// new orchestrator session: the shared working copy in the primary checkout
// must be empty, clean, and refreshed onto main@origin before admission. An
// orchestrator session outside the primary is refused so the native `+ New
// session` button in a worker worktree cannot start a second orchestrator.
import { Plugin } from "@opencode/plugin"
import { execFile } from "node:child_process"
import { access, realpath } from "node:fs/promises"
import { isAbsolute, join, relative } from "node:path"

type LocationRef = { directory?: string }
type SessionInfo = {
  id: string
  parentID?: string
  agent?: string
  title?: string
  location?: LocationRef
  time?: { idle?: number | string | null }
}
type AgentEntry = { id?: string }
type AgentList = { data?: readonly AgentEntry[] } | readonly AgentEntry[]
type SessionPage = {
  data?: readonly SessionInfo[]
  cursor?: { next?: string; previous?: string }
}
type SessionEvent = {
  type: string
  location?: LocationRef
  data?: { sessionID?: string }
}
type Context = {
  location: { directory: string; project: { canonical: string } }
  options: { jj?: string } & Record<string, unknown>
  agent: { list(): Promise<AgentList> }
  event: {
    subscribe(options: { types: string[]; signal: AbortSignal }): AsyncIterable<SessionEvent>
  }
  session: {
    hook(name: "prompt", callback: (event: { sessionID: string }) => Promise<void>): Promise<unknown>
    get(input: { sessionID: string }): Promise<SessionInfo>
    list(input: {
      directory?: string
      parentID?: string | null
      limit?: number
      cursor?: string
    }): Promise<SessionPage>
    update(input: { sessionID: string; title: string }): Promise<void>
  }
}

const ROLE_PREFIXES: Record<string, string> = {
  orchestrator: "o: ",
  worker: "w: ",
}
const EXISTING_ROLE_PREFIX = /^(?:o|w):\s*/
const TITLE_EVENTS = ["session.created", "session.agent.selected", "session.renamed"]
const GUARD_PREFIX = "orchestrator guard"
const JJ_TIMEOUT_MS = 10000
const JJ_MAX_BUFFER = 4 * 1024 * 1024

const errorMessage = (error: unknown): string => (error instanceof Error ? error.message : String(error))

const runJj = (binary: string, args: string[], cwd: string): Promise<string> =>
  new Promise((resolve, reject) => {
    execFile(
      binary,
      args,
      { cwd, timeout: JJ_TIMEOUT_MS, encoding: "utf8", maxBuffer: JJ_MAX_BUFFER },
      (error, stdout, stderr) => {
        if (error) {
          const detail = (stderr || "").trim()
          reject(new Error(detail || error.message))
          return
        }
        resolve(stdout)
      },
    )
  })

const firstAgent = async (ctx: Context): Promise<string | undefined> => {
  const result = await ctx.agent.list()
  const agents = Array.isArray(result) ? result : result?.data ?? []
  return agents[0]?.id
}

// An API-created session may carry no stored agent and still run as the
// configured default, which the host puts first in its agent list.
const effectiveAgent = async (ctx: Context, session: SessionInfo): Promise<string | undefined> =>
  session.agent ?? firstAgent(ctx)

const sameDirectory = async (left?: string, right?: string): Promise<boolean> => {
  if (!left || !right) return false
  if (left === right) return true
  try {
    return (await realpath(left)) === (await realpath(right))
  } catch {
    return false
  }
}

const isWithinDirectory = (parent: string, child: string): boolean => {
  const rel = relative(parent, child)
  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel))
}

// The primary must stay an empty working copy on main@origin: jj never moves a
// working copy when a bookmark advances, so a fetch from a seat or timer would
// otherwise leave the tree silently behind. Refuse when the primary holds work
// that only the person may commit or rebase.
const guardPrimary = async (ctx: Context, primary: string): Promise<void> => {
  const configured = ctx.options.jj
  const binary = typeof configured === "string" && configured ? configured : "jj"
  const jj = (args: string[]) => runJj(binary, args, primary)
  const refuse = (reason: string): never => {
    throw new Error(`${GUARD_PREFIX}: primary ${primary} ${reason}`)
  }
  await jj(["root"])
  const empty = (await jj(["log", "-r", "@", "--no-graph", "-T", "empty"])).trim()
  const description = (await jj(["log", "-r", "@", "--no-graph", "-T", "description"])).trim()
  if (empty !== "true" || description !== "") {
    refuse("is not a clean checkout; commit or rebase the working copy there before opening a task")
  }
  let fetched = true
  try {
    await jj(["git", "fetch"])
  } catch (error) {
    fetched = false
    console.warn(`${GUARD_PREFIX}: jj git fetch failed in ${primary}: ${errorMessage(error)}`)
  }
  const parent = (await jj(["log", "-r", "@-", "--no-graph", "-T", "commit_id"])).trim()
  const main = (await jj(["log", "-r", "main@origin", "--no-graph", "-T", "commit_id"])).trim()
  if (parent !== main) {
    const ahead = (
      await jj(["log", "-r", "main@origin..@-", "--no-graph", "-T", 'commit_id ++ "\\n"'])
    ).trim()
    if (ahead !== "") {
      refuse("has commits that are not on main@origin; commit or rebase the working copy there before opening a task")
    }
    await jj(["new", "main@origin"])
  }
  if (!fetched) {
    console.warn(`${GUARD_PREFIX}: primary ${primary} refreshed to the last fetched main@origin`)
  }
}

const runGuard = async (ctx: Context, primary: string): Promise<void> => {
  try {
    await guardPrimary(ctx, primary)
  } catch (error) {
    if (error instanceof Error && error.message.startsWith(`${GUARD_PREFIX}:`)) throw error
    throw new Error(`${GUARD_PREFIX}: ${errorMessage(error)}`)
  }
}

export default Plugin.define({
  id: "fleet.workflow",
  async setup(ctx: Context) {
    const handled = new Set<string>()
    const pluginDirectory = ctx.location.directory
    const controller = new AbortController()

    const prefixTitle = async (session: SessionInfo): Promise<void> => {
      if (!session || session.parentID) return
      if (!(await sameDirectory(session.location?.directory, pluginDirectory))) return
      const title = (session.title ?? "").trim()
      if (!title) return
      const agent = await effectiveAgent(ctx, session)
      const prefix = agent ? ROLE_PREFIXES[agent] : undefined
      if (!prefix) return
      const base = title.replace(EXISTING_ROLE_PREFIX, "").trim()
      if (!base) return
      const desired = `${prefix}${base}`
      if (title === desired) return
      await ctx.session.update({ sessionID: session.id, title: desired })
    }

    const handleTitleEvent = async (event: SessionEvent): Promise<void> => {
      if (event.location && !(await sameDirectory(event.location.directory, pluginDirectory))) return
      const sessionID = event.data?.sessionID
      if (!sessionID) return
      const session = await ctx.session.get({ sessionID })
      await prefixTitle(session)
    }

    await ctx.session.hook("prompt", async (event) => {
      const session = await ctx.session.get({ sessionID: event.sessionID })
      if (!session || session.parentID) return
      const agent = await effectiveAgent(ctx, session)
      if (agent !== "orchestrator") return

      let primary: string
      try {
        primary = await realpath(ctx.location.project.canonical)
      } catch (error) {
        throw new Error(
          `${GUARD_PREFIX}: cannot resolve primary checkout ${ctx.location.project.canonical}: ${errorMessage(error)}`,
        )
      }
      try {
        await access(join(primary, ".jj"))
      } catch {
        // Only jj repositories carry the primary guard; leave other projects alone.
        return
      }

      const sessionDirectory = session.location?.directory
      let resolvedSession: string | undefined
      if (sessionDirectory) {
        try {
          resolvedSession = await realpath(sessionDirectory)
        } catch {
          resolvedSession = undefined
        }
      }
      if (!resolvedSession || !isWithinDirectory(primary, resolvedSession)) {
        throw new Error(
          `${GUARD_PREFIX}: orchestrator sessions must run in the primary checkout ${primary}, not ${sessionDirectory ?? "an unknown directory"}`,
        )
      }
      if (handled.has(event.sessionID) || session.time?.idle != null) return

      await runGuard(ctx, primary)
      handled.add(event.sessionID)
    })

    const loop = (async () => {
      try {
        for await (const event of ctx.event.subscribe({ types: TITLE_EVENTS, signal: controller.signal })) {
          try {
            await handleTitleEvent(event)
          } catch (error) {
            console.warn(`[fleet.workflow] title update failed: ${errorMessage(error)}`)
          }
        }
      } catch (error) {
        if (!controller.signal.aborted) {
          console.warn(`[fleet.workflow] event stream stopped: ${errorMessage(error)}`)
        }
      }
    })()
    void loop

    try {
      let cursor: string | undefined
      do {
        const page = await ctx.session.list({
          directory: pluginDirectory,
          parentID: null,
          limit: 100,
          ...(cursor ? { cursor } : {}),
        })
        for (const session of page.data ?? []) {
          try {
            await prefixTitle(session)
          } catch (error) {
            console.warn(`[fleet.workflow] title sweep failed for ${session.id}: ${errorMessage(error)}`)
          }
        }
        const next = page.cursor?.next
        cursor = next && next !== cursor ? next : undefined
      } while (cursor)
    } catch (error) {
      console.warn(`[fleet.workflow] title sweep failed: ${errorMessage(error)}`)
    }

    return () => {
      controller.abort()
      return loop.then(() => undefined)
    }
  },
})
