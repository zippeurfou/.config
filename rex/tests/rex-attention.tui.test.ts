// Tests for ~/.config/opencode/plugins/rex-attention/tui.ts: the OSC 7501 records it
// writes for each sequence of opencode 2 TUI events.
// Run (from ~/.config): bun test ./rex/tests/rex-attention.tui.test.ts
//
// No Rex and no opencode are involved. The TUI context is faked: an event registry,
// session roots, the current route, a toast recorder, and a renderer whose
// setProgramStatus records every call and whose keyInput emits keypresses. Timers are
// fake, so the 1500 ms settle is stepped exactly. The plugin is imported statically: under
// fake timers, bun 1.3.5 hangs on a second dynamic import of a module that failed to parse.
import { afterEach, expect, jest, test } from "bun:test"
import { EventEmitter } from "node:events"
import plugin from "../../opencode/plugins/rex-attention/tui.ts"

// The only records the plugin may write: one child of opencode's root, id "done".
const DONE = { state: "done", id: "done", app: "opencode" }
const ERROR = { state: "error", id: "done", app: "opencode" }
const CLEAR = { state: "clear", id: "done" }

type Env = { REX_BLOCK?: string; TERM_PROGRAM?: string; TMUX?: string }
const REX: Env = { REX_BLOCK: "block:fake", TERM_PROGRAM: "rex" }
const KEYS = ["REX_BLOCK", "TERM_PROGRAM", "TMUX"] as const
const saved: Env = Object.fromEntries(KEYS.map((k) => [k, process.env[k]]))

function setEnv(env: Env) {
  for (const k of KEYS) {
    if (env[k] === undefined) delete process.env[k]
    else process.env[k] = env[k]
  }
}

afterEach(() => {
  jest.useRealTimers()
  setEnv(saved)
})

type Handler = (event: { type: string; data: any }) => void

// A fake Plugin.Context: `parents` maps child session -> parent, `route` is what the pane shows.
function fakeCtx(route: { type: string; sessionID?: string }, parents: Record<string, string>) {
  const handlers = new Map<string, Handler[]>()
  const root = (id: string): string => (parents[id] ? root(parents[id]) : id)
  const calls: any[] = [] // every setProgramStatus call, in order
  const toasts: any[] = []
  const renderer = {
    keyInput: new EventEmitter(),
    refuse: false, // answer false, as OpenTUI does while suspended or when output is full
    fail: undefined as Error | undefined, // throw, as OpenTUI does for an invalid report
    setProgramStatus(status: any) {
      calls.push(status)
      if (renderer.fail) throw renderer.fail
      return !renderer.refuse
    },
  }
  const ctx = {
    renderer,
    data: {
      on(type: string, fn: Handler) {
        handlers.set(type, [...(handlers.get(type) ?? []), fn])
        return () => handlers.set(type, (handlers.get(type) ?? []).filter((f) => f !== fn))
      },
      session: { root },
    },
    ui: { router: { current: () => route }, toast: { show: (toast: any) => toasts.push(toast) } } as Record<string, any>,
  }
  const emit = (type: string, data: any) => (handlers.get(type) ?? []).forEach((fn) => fn({ type, data }))
  const key = () => renderer.keyInput.emit("keypress", { name: "a", sequence: "a" })
  const listening = () =>
    [...handlers.values()].reduce((n, list) => n + list.length, 0) + (renderer.keyInput?.listenerCount("keypress") ?? 0)
  return { ctx, renderer, calls, toasts, emit, key, listening }
}

function tui({ route = { type: "session", sessionID: "s1" }, parents = {}, env = REX } = {}) {
  setEnv(env)
  jest.useFakeTimers()
  const fake = fakeCtx(route, parents)
  const original = fake.renderer.setProgramStatus
  const cleanup = plugin.setup(fake.ctx)
  const advance = (ms: number) => jest.advanceTimersByTime(ms)
  return { ...fake, original, cleanup, advance }
}

const overloaded = { type: "provider", message: "overloaded", status: 529 }
const started = (sessionID: string) => ["session.execution.started", { sessionID }] as const
const retried = (sessionID: string) =>
  ["session.retry.scheduled", { sessionID, assistantMessageID: "msg_1", attempt: 1, at: 0, error: overloaded }] as const
const succeeded = (sessionID: string) => ["session.execution.succeeded", { sessionID }] as const
const failed = (sessionID: string) => ["session.execution.failed", { sessionID, error: overloaded }] as const
const interrupted = (sessionID: string) => ["session.execution.interrupted", { sessionID, reason: "user" }] as const

type Tui = ReturnType<typeof tui>
// A turn of `sessionID` that ends well and settles.
function turn(t: Tui, sessionID = "s1") {
  t.emit(...started(sessionID))
  t.emit(...succeeded(sessionID))
  t.advance(1500)
}

// Break: the plugin runs under iTerm2 or tmux (iTerm2 has its own OSC 7501 status feature),
// or trusts REX_BLOCK alone, which a tmux server started from a Rex pane passes to its panes.
test("outside Rex it does nothing", () => {
  const inside = tui()
  turn(inside)
  expect(inside.calls).toEqual([CLEAR, DONE]) // the same steps inside Rex
  const outside: Env[] = [
    { TERM_PROGRAM: "rex" }, // no REX_BLOCK
    { ...REX, TMUX: "/private/tmp/tmux-501/default,1,0" }, // tmux started from a Rex pane
    { REX_BLOCK: "block:fake", TERM_PROGRAM: "iTerm.app" },
  ]
  for (const env of outside) {
    const t = tui({ env })
    expect(t.cleanup).toBeUndefined()
    expect(t.listening()).toBe(0)
    turn(t)
    t.key()
    expect(t.calls).toEqual([])
    expect(t.toasts).toEqual([])
  }
})

// Break: no done at all, a done before the turn has settled, or more than one.
test("an unseen finished turn writes one done after 1500 ms", () => {
  const t = tui()
  t.emit(...started("s1"))
  t.emit(...succeeded("s1"))
  t.advance(1499)
  expect(t.calls).toEqual([CLEAR]) // the settle window is still open
  t.advance(1)
  expect(t.calls).toEqual([CLEAR, DONE])
  t.advance(60_000)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: a failed turn shows as done, so Rex can't tell it from a success.
test("a failed turn writes error", () => {
  const t = tui()
  t.emit(...started("s1"))
  t.emit(...failed("s1"))
  t.advance(1500)
  expect(t.calls).toEqual([CLEAR, ERROR])
})

// Break: cancelling a turn yourself (Esc) raises the badge, or leaves the plugin unable to
// report the next turn.
test("an interrupted turn writes nothing", () => {
  const t = tui()
  t.emit(...started("s1"))
  t.emit(...interrupted("s1"))
  t.advance(5000)
  expect(t.calls).toEqual([CLEAR])
  turn(t)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: a background subagent's report waking the parent gives done, clear, done (two
// badges for one turn), or a done while the child still works.
test("a subagent waking the parent inside the window gives one done, after the final turn", () => {
  const t = tui({ route: { type: "session", sessionID: "main" }, parents: { sub: "main" } })
  t.emit(...started("main"))
  t.emit(...started("sub"))
  t.emit(...succeeded("main")) // the parent's turn ends while the child still runs
  t.advance(5000)
  expect(t.calls).toEqual([CLEAR])
  t.emit(...succeeded("sub"))
  t.advance(300)
  t.emit(...started("main")) // woken by the child's report
  t.emit(...succeeded("main"))
  t.advance(1499)
  expect(t.calls).toEqual([CLEAR])
  t.advance(1)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: any failure inside the turn wins, so a subagent error the parent recovered from
// shows as error. The outcome is the last end's, and the parent ends last.
test("a failed subagent does not turn the parent's done into error", () => {
  const t = tui({ parents: { sub: "s1" } })
  t.emit(...started("s1"))
  t.emit(...started("sub"))
  t.emit(...failed("sub"))
  t.emit(...succeeded("s1"))
  t.advance(1500)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: the previous turn's badge stays up while the next turn runs.
test("a new turn clears the record", () => {
  const t = tui()
  turn(t)
  t.emit(...started("s1"))
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR])
  t.emit(...succeeded("s1"))
  t.advance(1500)
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR, DONE]) // the next finished turn gives a fresh done
})

// Break: the badge stays after you come back and type in the pane.
test("a keypress clears the record", () => {
  const t = tui()
  turn(t)
  t.key()
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR])
})

// Break: an end with no start (opencode just started, or the turn began before this pane
// showed the session) raises a badge, or typing into a fresh opencode writes more than
// the startup clear. Like the tmux plugin's "idle at startup", only that clear goes out.
test("a never-busy session writes nothing", () => {
  const t = tui()
  t.emit(...interrupted("s1"))
  t.emit(...failed("s1"))
  t.emit(...succeeded("s1"))
  t.key()
  t.advance(5000)
  expect(t.calls).toEqual([CLEAR])
  turn(t)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: the plugin writes opencode's root record (no id), which can bury a blocked prompt
// for its whole life, or a clear without id, which wipes every record on the terminal; or
// it wraps the renderer's setProgramStatus to intercept opencode's own writes.
test("it never writes a record without id", () => {
  const t = tui({ parents: { sub: "s1" } })
  turn(t)
  t.key()
  t.emit(...started("s1"))
  t.emit(...started("sub"))
  t.emit(...retried("s1"))
  t.emit(...failed("sub"))
  t.emit(...failed("s1"))
  t.advance(1500)
  t.emit(...started("s1"))
  t.emit(...interrupted("s1"))
  t.advance(1500)
  turn(t)
  t.cleanup()
  expect(new Set(t.calls.map((status) => status.state))).toEqual(new Set(["done", "clear", "error"]))
  expect(t.calls.filter((status) => status.id !== "done")).toEqual([])
  expect(t.renderer.setProgramStatus).toBe(t.original)
})

// Break: every key, retry and subagent start writes another clear.
test("the same state is never written twice in a row", () => {
  const t = tui({ parents: { sub: "s1" } })
  turn(t)
  t.key()
  t.key()
  t.emit(...started("s1"))
  t.emit(...retried("s1"))
  t.emit(...started("sub"))
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR])
})

// Break: the plugin believes a write the renderer refused (suspended, output full), so the
// done stays up after you type, or the next finished turn sends done again and re-alerts.
test("a refused write is retried on the next trigger", () => {
  const t = tui()
  turn(t)
  t.renderer.refuse = true
  t.emit(...started("s1")) // refused: Rex still shows done
  t.renderer.refuse = false
  t.emit(...succeeded("s1"))
  t.advance(1500) // finished again, and Rex already shows done
  t.key()
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR, CLEAR]) // the clear at the turn start was refused
})

// Break: disabling or hot-reloading the plugin leaves the badge up, or its handlers, key
// listener and settle timer keep running afterwards.
test("cleanup clears the record and stops listening", () => {
  const t = tui()
  turn(t)
  t.cleanup()
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR])
  expect(t.listening()).toBe(0)
  turn(t)
  t.key()
  expect(t.calls).toEqual([CLEAR, DONE, CLEAR])

  const pending = tui() // unloaded inside the settle window
  pending.emit(...started("s1"))
  pending.emit(...succeeded("s1"))
  pending.cleanup()
  pending.advance(5000)
  expect(pending.calls).toEqual([CLEAR])
})

// Break: an exception escapes into opencode's event bus, key handling or timers, or the
// plugin keeps going (a toast per event) instead of switching itself off.
test("a throwing setProgramStatus shows one toast and disables the plugin", () => {
  const boom = new TypeError("bad program status report")
  // Where the throw happens, and what was tried by then.
  const cases: Array<[string, (t: Tui) => void, any[]]> = [
    ["settle timer", (t) => turn(t), [CLEAR, DONE]],
    ["event", (t) => t.emit(...started("s1")), [CLEAR, DONE, CLEAR, CLEAR]], // disabling tries the clear again
    ["keypress", (t) => t.key(), [CLEAR, DONE, CLEAR, CLEAR]],
  ]
  for (const [where, trigger, tried] of cases) {
    const t = tui()
    if (where !== "settle timer") turn(t) // done is up, so the trigger writes a clear
    t.renderer.fail = boom
    expect(() => trigger(t)).not.toThrow()
    expect(t.calls).toEqual(tried)
    expect(t.toasts).toEqual([{ variant: "error", title: "rex-attention", message: expect.stringContaining(boom.message) }])
    expect(t.listening()).toBe(0)
    turn(t)
    t.key()
    t.cleanup()
    expect(t.calls).toEqual(tried)
    expect(t.toasts).toHaveLength(1)
  }

  const quiet = tui() // no toast service: still switches itself off
  delete quiet.ctx.ui.toast
  quiet.renderer.fail = boom
  expect(() => turn(quiet)).not.toThrow()
  expect(quiet.listening()).toBe(0)
})

// Break: an opencode upgrade that drops part of the plugin API makes setup throw halfway,
// leaving the handlers it already attached running with no cleanup for the host to call.
test("a setup error shows one toast and leaves nothing attached", () => {
  setEnv(REX)
  jest.useFakeTimers()
  const fake = fakeCtx({ type: "session", sessionID: "s1" }, {})
  delete (fake.renderer as Record<string, any>).keyInput // gone in some future version
  let cleanup: any
  expect(() => (cleanup = plugin.setup(fake.ctx))).not.toThrow()
  expect(fake.toasts).toHaveLength(1)
  expect(fake.listening()).toBe(0)
  fake.emit(...started("s1"))
  fake.emit(...succeeded("s1"))
  jest.advanceTimersByTime(1500)
  cleanup?.()
  expect(fake.calls).toEqual([CLEAR]) // turning off still clears what an earlier run left
  expect(fake.toasts).toHaveLength(1)
})

// Break: the shared event stream makes this pane react to another pane's sessions: their
// turns raise this pane's badge, or their starts clear it.
test("another pane's session is ignored", () => {
  const t = tui()
  turn(t, "other")
  expect(t.calls).toEqual([CLEAR])
  turn(t)
  t.emit(...started("other"))
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: navigating to another session makes this pane forget the one still running in
// the background, so its finish never shows.
test("a session shown earlier still counts after navigating away", () => {
  const route = { type: "session", sessionID: "s1" }
  const t = tui({ route, parents: { sub: "s1" } })
  t.emit(...started("s1")) // shown while routed
  route.sessionID = "s2" // you switch to another session in this pane
  t.emit(...started("sub"))
  t.emit(...succeeded("s1"))
  t.emit(...succeeded("sub"))
  t.advance(1500)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: a turn this pane first sees at a retry (it began before the pane showed the
// session) never counts.
test("a retry counts as work, like a start", () => {
  const t = tui()
  t.emit(...retried("s1"))
  t.emit(...succeeded("s1"))
  t.advance(1500)
  expect(t.calls).toEqual([CLEAR, DONE])
})

// Break: a done left by an opencode that died without teardown (kill -9, a crash), or by a
// cleanup clear refused during a hot reload, survives a restart in the pane: a badge and a
// jump target again, through the first turn and every key.
test("a restart in the same pane clears an inherited done on start", () => {
  const t = tui() // Rex may still show the previous process's done
  expect(t.calls).toEqual([CLEAR])

  // The renderer refuses that first write (not set up yet, suspended, output full): the
  // first turn start clears instead.
  setEnv(REX)
  jest.useFakeTimers()
  const late = fakeCtx({ type: "session", sessionID: "s1" }, {})
  late.renderer.refuse = true
  plugin.setup(late.ctx)
  late.renderer.refuse = false
  late.emit(...started("s1"))
  expect(late.calls).toEqual([CLEAR, CLEAR]) // the first was refused
})
