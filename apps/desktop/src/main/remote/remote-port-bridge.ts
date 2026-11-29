import type { DesktopPlatform } from "@pigcode/contracts"
import type { RemoteNoiseSession } from "./remote-noise-client"

export interface PortLike {
  postMessage(message: unknown): void
  on?(event: "message", listener: (ev: { data: unknown }) => void): void
  addEventListener?(event: "message", listener: (ev: MessageEvent) => void): void
  start?(): void
  close(): void
}

export interface ChannelPair {
  port1: PortLike
  port2: PortLike
}

/** 将 Node 运行时平台标识映射为桌面端配对协议平台值。 */
export function detectDesktopPlatform(raw: NodeJS.Platform = process.platform): DesktopPlatform {
  if (raw === "darwin") return "macos"
  if (raw === "win32") return "windows"
  return "linux"
}

export const MAIN_SNAPSHOT_ID_PREFIX = "__main_snapshot__:"

/** 判断消息是否属于 Electron Main 内部通道（手机代理、远端提醒、内部快照 RPC），双向均禁止经过桌面 Renderer。 */
export function isMainInternalRemoteMessage(msg: unknown): boolean {
  if (typeof msg !== "object" || msg === null || Array.isArray(msg)) return false
  const record = msg as Record<string, unknown>
  if (
    typeof record.type === "string" &&
    (record.type.startsWith("desktop.mobileProxy.") || record.type === "desktop.reminder")
  ) {
    return true
  }
  if (
    record.jsonrpc === "2.0" &&
    typeof record.id === "string" &&
    record.id.startsWith(MAIN_SNAPSHOT_ID_PREFIX)
  ) {
    return true
  }
  return false
}

/** 将远端 Noise 会话双向绑定到一对 MessagePort 上。 */
export function bindRemoteSessionPort(
  createChannel: () => ChannelPair,
  session: RemoteNoiseSession,
  onPortReady?: (port: PortLike) => void,
): PortLike {
  const { port1, port2 } = createChannel()
  const unsubscribeSession = session.onMessage((msg) => {
    if (isMainInternalRemoteMessage(msg)) return
    try {
      port1.postMessage(msg)
    } catch {
      // port closed during reload
    }
  })
  const onPortMsg = (ev: { data: unknown }) => {
    if (isMainInternalRemoteMessage(ev.data)) return
    try {
      session.send(ev.data)
    } catch {
      // ignore write on closed remote session
    }
  }
  if (port1.addEventListener) {
    port1.addEventListener("message", onPortMsg as (e: MessageEvent) => void)
  } else {
    port1.on?.("message", onPortMsg)
  }
  port1.start?.()

  const binding: PortLike = {
    postMessage: (m) => port1.postMessage(m),
    close: () => {
      unsubscribeSession()
      try {
        port1.close()
      } catch {
        // ignore
      }
    },
  }
  onPortReady?.(port2)
  return binding
}
