// A seat opens under a filler name because waiting for a title would put
// seconds between the keypress and the OpenCode TUI. This plugin closes the
// loop: once OpenCode names the session, it runs `jjseat title`, which renames
// the jj workspace, rewrites the change description and renames the Rex
// window in one guarded step.
import { log, POLL_MS } from "./config"
import { runCommand } from "./process"

type Route = { type: string; sessionID?: string }
type SessionInfo = { title?: string; parentID?: string }

type Context = {
  ui: { router: { current(): Route } }
  data: {
    session: {
      root(sessionID: string): string
      get(sessionID: string): SessionInfo | undefined
      sync(sessionID: string): Promise<unknown>
    }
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

    let claimed = false
    let attempts = 0
    let disposed = false

    let timer: ReturnType<typeof setInterval> | undefined

    const finish = (reason: string) => {
      claimed = true
      if (timer) clearInterval(timer)
      log(reason)
    }

    const tick = async () => {
      if (disposed || claimed) return
      const route = context.ui.router.current()
      if (route.type !== "session" || !route.sessionID) return
      const rootID = context.data.session.root(route.sessionID)
      let info = context.data.session.get(rootID)
      if (!info) {
        await context.data.session.sync(rootID).catch(() => undefined)
        info = context.data.session.get(rootID)
        if (!info) return
      }
      const title = info.title?.trim()
      if (!title || FILLER.test(title)) return

      attempts += 1
      const result = await runCommand("jjseat", ["title", title])
      if (result.exitCode === 0) {
        finish(`claimed the seat as ${JSON.stringify(title)}`)
        return
      }
      if (attempts >= 3) finish(`stopped after ${attempts} failed claims`)
    }

    const run = () => {
      void tick().catch((error) => {
        log(`tick failed: ${error instanceof Error ? error.message : String(error)}`)
      })
    }

    timer = setInterval(run, POLL_MS)
    timer.unref?.()
    run()

    return async () => {
      disposed = true
      if (timer) clearInterval(timer)
    }
  },
}
