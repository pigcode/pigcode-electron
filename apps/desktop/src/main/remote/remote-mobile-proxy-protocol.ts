/**
 * Electron Main 多主机手机代理桥接协议辅助函数：
 * 端口消息解绑适配、快速热路径判定、快照变更白名单过滤与 63 台上限目录描述符组装。
 */
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  type DesktopMobileProxyCloseReason,
  type HostBadgeColor,
  type HostConnectionStatus,
  type MobileHostDescriptor,
  type MobileProxyCloseCode,
} from "@pigcode/contracts"
import type { StoredRemoteHost } from "./remote-host-store"
import type { RemoteNoiseSession } from "./remote-noise-client"
import type { PortLike } from "./remote-port-bridge"

/** 目录上限 64（含本机 1 台），因此远端主机目录最多携带 63 台。 */
export const MAX_CATALOG_REMOTE_HOSTS = 63

const SNAPSHOT_CHANGE_METHODS: ReadonlySet<string> = new Set([
  "sidebar.changed",
  "thread.changed",
  "project.changed",
])

export interface RemoteMobileProxyCatalog {
  defaultTargetHostId: string
  localBadgeColor: HostBadgeColor
  remoteHosts: MobileHostDescriptor[]
}

type DetachablePort = PortLike & {
  off?(event: "message", listener: (ev: unknown) => void): unknown
  removeListener?(event: "message", listener: (ev: unknown) => void): unknown
  removeEventListener?(event: "message", listener: (ev: unknown) => void): void
}

export function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value)
}

/** O(1) 热路径预判：仅匹配 `desktop.mobileProxy.*` 与 `desktop.reminder`，避免常规流式 RPC 触发 Zod 校验分配。 */
export function isRemoteMobileProxyEnvelope(msg: unknown): boolean {
  return (
    isPlainObject(msg) &&
    typeof msg.type === "string" &&
    (msg.type.startsWith("desktop.mobileProxy.") || msg.type === "desktop.reminder")
  )
}

/** 仅允许明确白名单通知触发侧栏快照防抖刷新，避免高频 `thread.delta` / `thread.event` 洪泛或饿死防抖。 */
export function isSnapshotChangeNotification(msg: unknown): boolean {
  return (
    isPlainObject(msg) &&
    msg.jsonrpc === "2.0" &&
    msg.id == null &&
    typeof msg.method === "string" &&
    SNAPSHOT_CHANGE_METHODS.has(msg.method)
  )
}

/** 将不同运行时的 MessagePort 事件订阅归一化，并返回幂等解绑函数。 */
export function bindBridgePort(port: PortLike, onPayload: (payload: unknown) => void): () => void {
  const p = port as DetachablePort
  let active = true
  const onRaw = (raw: unknown): void => {
    if (active) onPayload(isPlainObject(raw) && "data" in raw ? raw.data : raw)
  }
  let detach = () => void (active = false)
  if (typeof p.on === "function") {
    p.on("message", onRaw as (ev: { data: unknown }) => void)
    detach = () => {
      active = false
      if (typeof p.off === "function") p.off("message", onRaw)
      else p.removeListener?.("message", onRaw)
    }
  } else if (typeof p.addEventListener === "function") {
    p.addEventListener("message", onRaw as (ev: MessageEvent) => void)
    detach = () => {
      active = false
      p.removeEventListener?.("message", onRaw)
    }
  }
  port.start?.()
  return detach
}

export function mapProxyCloseReason(reason: DesktopMobileProxyCloseReason): MobileProxyCloseCode {
  if (reason === "limit-exceeded") return "HOST_BUSY"
  return reason === "unauthorized" ? "HOST_OFFLINE" : "CLOSED"
}

export function safeClosePort(port: PortLike | undefined): void {
  try {
    port?.close()
  } catch {
    // 忽略重复关闭
  }
}

export function safeSendToRemote(session: RemoteNoiseSession | undefined, message: unknown): void {
  try {
    session?.send(message)
  } catch {
    // 远端会话已关闭时忽略清理帧写入错误。
  }
}

/** 将已保存远程主机列表与实时连接状态组装为发送给本地 Host A 的目录描述符（最多 63 台）。 */
export function buildRemoteHostDescriptors(
  hosts: readonly StoredRemoteHost[],
  getLiveSession: (hostId: string) => RemoteNoiseSession | undefined,
  getHostStatus: (hostId: string) => HostConnectionStatus | undefined,
): MobileHostDescriptor[] {
  return hosts.slice(0, MAX_CATALOG_REMOTE_HOSTS).map((saved) => {
    const status: HostConnectionStatus = getHostStatus(saved.id) ?? "offline"
    const session = getLiveSession(saved.id)
    return {
      id: saved.id,
      name: saved.name,
      kind: saved.kind,
      badgeColor: saved.badgeColor,
      status,
      proxySupported:
        status === "connected" && session !== undefined
          ? session.features.includes(DESKTOP_MOBILE_PROXY_FEATURE)
          : false,
      lastConnectedAt: saved.lastConnectedAt,
    }
  })
}
