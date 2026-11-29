/** 验证 RemoteNoiseSession.features 暴露与 remote-port-bridge 双向内部帧分流（防入站透传与出站伪造）。 */
import { MessageChannel } from "node:worker_threads"
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  parseDesktopPairingInput,
  rpcSuccessSchema,
} from "@pigcode/contracts"
import { noiseKeyPair } from "@pigcode/host/mobile/noise"
import { startMobileHost } from "@pigcode/host/rpc/mobile-test-fixture"
import { describe, expect, it } from "vitest"
import { pairWithRemoteHost, type RemoteNoiseSession } from "./remote-noise-client"
import {
  MAIN_SNAPSHOT_ID_PREFIX,
  bindRemoteSessionPort,
  isMainInternalRemoteMessage,
  type PortLike,
} from "./remote-port-bridge"

function createFakeSession() {
  const sent: unknown[] = []
  const listeners = new Set<(msg: unknown) => void>()
  const session: RemoteNoiseSession = {
    channel: "lan",
    latencyMs: 5,
    hostKey: "A".repeat(43),
    hostName: "Remote Host",
    runtime: "desktop",
    lanAddresses: ["ws://127.0.0.1:9999/ws"],
    features: [DESKTOP_MOBILE_PROXY_FEATURE],
    send: (message) => sent.push(message),
    onMessage: (listener) => {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    onClose: () => () => undefined,
    close: () => listeners.clear(),
  }
  return {
    session,
    sent,
    emitMessage: (msg: unknown) => {
      for (const listener of [...listeners]) listener(msg)
    },
  }
}

describe("RemoteNoiseSession features", () => {
  it("exposes desktop.welcome.features including mobile.proxy from a real remote host", async () => {
    const remoteHost = await startMobileHost()
    try {
      const hostCall = async (method: string, params: Record<string, unknown> = {}) =>
        rpcSuccessSchema.parse(await remoteHost.call(method, params)).result
      const started = (await hostCall("desktop.pairing.start")) as {
        attempt: { id: string; link: string }
      }
      const parsed = parseDesktopPairingInput(started.attempt.link)
      expect(parsed.ok).toBe(true)
      if (!parsed.ok) return

      const pairPromise = pairWithRemoteHost({
        payload: parsed.payload,
        clientIdentity: noiseKeyPair(),
        localName: "Desktop Test",
        localPlatform: "macos",
        signal: new AbortController().signal,
        onVerify: () => undefined,
      })

      const deadline = Date.now() + 5_000
      let confirmation = ""
      while (Date.now() < deadline) {
        const view = (await hostCall("desktop.pairing")) as {
          status: string
          attempt: { candidate: { confirmation: string } | null } | null
        }
        if (view.status === "verify" && view.attempt?.candidate) {
          confirmation = view.attempt.candidate.confirmation
          break
        }
        await new Promise((r) => setTimeout(r, 20))
      }
      expect(confirmation).toBeTruthy()
      await hostCall("desktop.pairing.confirm", { id: started.attempt.id, confirmation })

      const session = await pairPromise
      try {
        expect(session.features).toContain(DESKTOP_MOBILE_PROXY_FEATURE)
      } finally {
        session.close()
      }
    } finally {
      await remoteHost.stop()
    }
  })
})

describe("remote-port-bridge internal frame demux", () => {
  it("classifies internal proxy, reminder, and snapshot frames separately from desktop RPC traffic", () => {
    const internalFrames: unknown[] = [
      { type: "desktop.mobileProxy.open", proxyId: "p1" },
      { type: "desktop.mobileProxy.opened", proxyId: "p1" },
      { type: "desktop.mobileProxy.frame", proxyId: "p1" },
      { type: "desktop.mobileProxy.close", proxyId: "p1" },
      { type: "desktop.mobileProxy.closed", proxyId: "p1" },
      { type: "desktop.reminder", reminder: {} },
      { jsonrpc: "2.0", id: `${MAIN_SNAPSHOT_ID_PREFIX}req-1`, result: [] },
      { jsonrpc: "2.0", id: `${MAIN_SNAPSHOT_ID_PREFIX}req-2`, error: { code: -32000 } },
    ]
    const passthroughFrames: unknown[] = [
      null,
      undefined,
      "desktop.reminder",
      42,
      [],
      { jsonrpc: "2.0", id: "req-1", result: [] },
      { jsonrpc: "2.0", id: 7, result: {} },
      { jsonrpc: "2.0", id: `prefix-${MAIN_SNAPSHOT_ID_PREFIX}1`, result: [] },
      { jsonrpc: "2.0", method: "sidebar.changed", params: {} },
    ]

    for (const frame of internalFrames) expect(isMainInternalRemoteMessage(frame)).toBe(true)
    for (const frame of passthroughFrames) expect(isMainInternalRemoteMessage(frame)).toBe(false)
  })

  it("never forwards inbound internal frames to Renderer port and drops outbound spoofed internal frames from Renderer", async () => {
    const fake = createFakeSession()
    let rendererPort: PortLike | undefined

    const binding = bindRemoteSessionPort(
      () => {
        const ch = new MessageChannel()
        return { port1: ch.port1 as unknown as PortLike, port2: ch.port2 as unknown as PortLike }
      },
      fake.session,
      (port) => {
        rendererPort = port
      },
    )

    expect(rendererPort).toBeDefined()
    const receivedByRenderer: unknown[] = []
    rendererPort!.addEventListener?.("message", ((ev: MessageEvent) => {
      receivedByRenderer.push(ev.data)
    }) as (ev: MessageEvent) => void)
    rendererPort!.start?.()

    try {
      // 入站：内部帧全部在 Main 拦截，仅透传正常桌面 JSON-RPC 回包与通知
      const inboundFrames: unknown[] = [
        { type: "desktop.mobileProxy.opened", proxyId: "p1", features: [] },
        { jsonrpc: "2.0", id: "desktop-1", result: { ok: true } },
        {
          type: "desktop.mobileProxy.frame",
          proxyId: "p1",
          message: { jsonrpc: "2.0", id: "m1", result: [] },
        },
        { type: "desktop.reminder", reminder: { kind: "completed", threadId: "t1" } },
        { jsonrpc: "2.0", id: `${MAIN_SNAPSHOT_ID_PREFIX}projects`, result: [{ id: "p1" }] },
        { type: "desktop.mobileProxy.closed", proxyId: "p1", reason: "closed" },
        { jsonrpc: "2.0", method: "sidebar.changed", params: {} },
      ]
      for (const frame of inboundFrames) fake.emitMessage(frame)

      // 出站：拦截 Renderer 伪造的内部代理/提醒/快照请求，正常桌面 RPC 照常透传
      const outboundFrames: unknown[] = [
        { type: "desktop.mobileProxy.open", proxyId: "spoof-1", deviceId: "0".repeat(64) },
        { type: "desktop.mobileProxy.frame", proxyId: "spoof-1", message: {} },
        { type: "desktop.reminder", reminder: { kind: "completed" } },
        {
          jsonrpc: "2.0",
          id: `${MAIN_SNAPSHOT_ID_PREFIX}spoof`,
          method: "project.list",
          params: {},
        },
        { jsonrpc: "2.0", id: "out-1", method: "project.list", params: {} },
      ]
      for (const frame of outboundFrames) rendererPort!.postMessage(frame)

      await new Promise((r) => setTimeout(r, 40))

      expect(receivedByRenderer).toEqual([
        { jsonrpc: "2.0", id: "desktop-1", result: { ok: true } },
        { jsonrpc: "2.0", method: "sidebar.changed", params: {} },
      ])
      expect(fake.sent).toEqual([
        { jsonrpc: "2.0", id: "out-1", method: "project.list", params: {} },
      ])
    } finally {
      binding.close()
      rendererPort?.close()
    }
  })
})
