// Tells Rex when this opencode has finished a turn, for Rex's Dock badge and tab dot and
// the jump_waiting action in ~/.config/rex. opencode's TUI already reports working,
// blocked (a prompt), idle and clear on its root OSC 7501 record, and Rex alerts only on
// blocked. This adds one record of its own, a child with id "done" and app opencode:
//   done   every session this pane has shown has ended and stayed quiet for 1.5 s,
//          and the last one to end succeeded
//   error  the same, but the last one to end failed
//   clear  at startup, when a turn starts, a key is pressed in this pane, or the plugin
//          unloads
// An interrupted turn writes nothing. Rex's app decides what you have seen; opencode's
// own clear on exit removes the record too. It never writes a record without an id and
// never wraps setProgramStatus, so it cannot hide opencode's prompt record.
// Inert unless REX_BLOCK is set, TERM_PROGRAM is rex and TMUX is unset: a tmux server
// started from a Rex pane passes REX_BLOCK to all its panes.
// Tests: ~/.config/rex/tests/rex-attention.tui.test.ts. Design: ~/.config/rex/README.md.
//
// Session rules as in plugins/agent-attention.ts (AgentAttentionTui): the event stream
// carries every session on the server, so only sessions this TUI has shown count, with
// subagents folded into their root. On the first unexpected error it shows one toast and
// turns itself off, so opencode keeps working.
const SETTLE_MS = 1500
const ID = "done"

export default {
  id: "rex-attention",
  setup(ctx: any) {
    if (!process.env.REX_BLOCK || process.env.TERM_PROGRAM !== "rex" || process.env.TMUX) return

    let told = "" // what Rex holds for our record, as far as we know: unknown at first
    const show = (state: "done" | "error" | "clear") => {
      if (state === told) return // never repeat a state: a second done would alert again
      const status = state === "clear" ? { state, id: ID } : { state, id: ID, app: "opencode" }
      // false: not written (suspended, output full); the next trigger tries again.
      if (ctx.renderer.setProgramStatus(status)) told = state
    }

    const off: Array<() => void> = []
    let idle: ReturnType<typeof setTimeout> | undefined
    let dead = false // turned itself off
    const stop = () => {
      off.splice(0).forEach((unsubscribe) => unsubscribe())
      clearTimeout(idle)
    }
    // One toast, then off for good. Nothing here may throw into opencode.
    const fail = (error: unknown) => {
      dead = true
      const message = error instanceof Error ? error.message : String(error)
      try {
        ctx.ui.toast.show({ variant: "error", title: "rex-attention", message: `turned off: ${message}` })
      } catch {}
      try {
        stop()
      } catch {}
      try {
        show("clear")
      } catch {}
    }
    const guard =
      (fn: (...args: any[]) => void) =>
      (...args: any[]) => {
        try {
          fn(...args)
        } catch (error) {
          fail(error)
        }
      }

    const working = new Set<string>() // sessions mid-turn: the root ones and their subagents
    let outcome = "" // of the last session to end: succeeded, failed or interrupted
    // v2 runs subagents in background child sessions whose report wakes the parent, so a
    // turn can look finished for a moment: wait before done; new work cancels it.
    const finish = guard(() => {
      if (outcome === "failed") show("error")
      else if (outcome === "succeeded") show("done")
    })
    const start = (d: any) => {
      working.add(d.sessionID)
      clearTimeout(idle)
      show("clear")
    }
    const end = (how: string) => (d: any) => {
      if (!working.delete(d.sessionID)) return // never busy here: nothing to report
      outcome = how
      if (working.size === 0) idle = setTimeout(finish, SETTLE_MS)
    }

    const root = (id: string): string => ctx.data.session.root(id)
    const shown = new Set<string>() // root sessions this pane has displayed
    const mine = (id?: string) => {
      const route = ctx.ui.router.current()
      if (route?.type === "session") shown.add(root(route.sessionID))
      return !!id && shown.has(root(id))
    }
    const on = (type: string, fn: (d: any) => void) => {
      const handler = guard((event: any) => {
        if (mine(event.data.sessionID)) fn(event.data)
      })
      off.push(ctx.data.on(type, handler))
    }
    const key = guard(() => show("clear"))

    try {
      on("session.execution.started", start)
      on("session.retry.scheduled", start)
      on("session.execution.succeeded", end("succeeded"))
      on("session.execution.failed", end("failed"))
      on("session.execution.interrupted", end("interrupted"))
      ctx.renderer.keyInput.on("keypress", key)
      off.push(() => ctx.renderer.keyInput.off("keypress", key))
      show("clear") // an earlier run may have left a done up (a crash, a clear refused on unload)
    } catch (error) {
      fail(error) // part of the API is gone: undo what was attached
    }
    return () => {
      if (dead) return
      stop()
      show("clear")
    }
  },
}
