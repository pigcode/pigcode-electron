/** 本地主机 A 多主机代理的端口适配、协议错误映射与状态校验辅助函数。 */
import {
  HOST_LOCAL_ID,
  MOBILE_HOSTS_PROXY_FEATURE,
  mobileHostEventNotificationSchema,
  mobileHostsListResultSchema,
  mobileHostsMethods,
  mobileReminderMethods,
  type HostBadgeColor,
  type HostConnectionStatus,
  type MobileHostDescriptor,
  type MobileHostEventNotification,
  type MobileHostSnapshotResult,
  type MobileHostsListResult,
  type MobileProxyCloseCode,
} from "@pigcode/contracts"
import { mobileErrorMessages, MobileRequestError, type MobileErrorCode } from "./request-error"

const MAX_HOST_NAME_LEN = 80
export const MAX_REMOTE_HOSTS = 63

/** 单跳防护：禁止经由 `host.rpc` 透传到远端主机 B 的多主机目录、代理路由与单跳本机直连控制方法。 */
const FORBIDDEN_REMOTE_METHODS: ReadonlySet<string> = new Set<string>([
  ...Object.values(mobileHostsMethods),
  mobileReminderMethods.configure,
  "relay.saveReceipt",
])

/** 单跳防护：发送 `proxy.open.features` 前预先剥离的单跳本机特性，与远端主机 B 防护保持对称。 */
const SINGLE_HOP_FORBIDDEN_FEATURES: ReadonlySet<string> = new Set<string>([
  MOBILE_HOSTS_PROXY_FEATURE,
  "reminders.status",
  "reminders.apns",
  "relay.saveReceipt",
])

/** 判断方法是否属于禁止在 `host.rpc` 内部透传的单跳受限方法或命名空间。 */
export function isForbiddenNestedHostMethod(method: string): boolean {
  return (
    method.startsWith("host.") ||
    method.startsWith("hosts.") ||
    method.startsWith("reminders.") ||
    FORBIDDEN_REMOTE_METHODS.has(method)
  )
}

/** 发送 `proxy.open.features` 前剥离单跳本机特性，避免向远端主机 B 暴露多跳或直连控制能力。 */
export function filterProxyOpenFeatures(features: readonly string[]): string[] {
  return features.filter((feature) => !SINGLE_HOP_FORBIDDEN_FEATURES.has(feature))
}

/** 同时兼容 Electron MessagePortMain、Node worker_threads.MessagePort 与 Web MessagePort 的端口接口。 */
export interface BridgePortLike {
  postMessage(message: unknown): void
  close(): void
  start?(): void
  on?(event: "message", listener: (value: unknown) => void): unknown
  off?(event: "message", listener: (value: unknown) => void): unknown
  removeListener?(event: "message", listener: (value: unknown) => void): unknown
  addEventListener?(event: "message", listener: (event: unknown) => void): void
  removeEventListener?(event: "message", listener: (event: unknown) => void): void
}

export interface HostCatalogState {
  defaultTargetHostId: string
  localBadgeColor: HostBadgeColor
  remoteHosts: MobileHostDescriptor[]
}

export interface PendingRpcCall {
  rpcId: string
  frame: { jsonrpc: "2.0"; id: string; method: string; params: Record<string, unknown> }
  settled: boolean
  timer: ReturnType<typeof setTimeout>
  resolve: (value: unknown) => void
  reject: (error: Error) => void
}

export interface ProxyChannelState {
  proxyId: string
  hostId: string
  peer: PeerSessionInternal
  state: "opening" | "open"
  features: string[]
  queued: PendingRpcCall[]
  inFlight: Map<string, PendingRpcCall>
}

export interface PendingSnapshotRequest {
  requestId: string
  peer: PeerSessionInternal
  timer: ReturnType<typeof setTimeout>
  resolve: (snapshot: MobileHostSnapshotResult) => void
  reject: (error: Error) => void
}

export interface PeerSessionInternal {
  deviceId: string
  deviceName: string
  features: readonly string[]
  sendNotification: (message: unknown) => void
  subscribed: boolean
  closed: boolean
  channelsByHostId: Map<string, ProxyChannelState>
}

function unwrapBridgeMessage(value: unknown): unknown {
  if (typeof value === "object" && value !== null && "data" in value) {
    return (value as { data: unknown }).data
  }
  return value
}

/** 将不同运行时的 MessagePort 事件订阅归一化，并返回幂等解绑函数。 */
export function bindBridgePort(
  port: BridgePortLike,
  onPayload: (payload: unknown) => void,
): () => void {
  let active = true
  const dispatch = (raw: unknown): void => {
    if (!active) return
    onPayload(unwrapBridgeMessage(raw))
  }

  let detach: () => void
  if (typeof port.on === "function") {
    const listener = (value: unknown) => dispatch(value)
    port.on("message", listener)
    detach = () => {
      active = false
      if (typeof port.off === "function") port.off("message", listener)
      else port.removeListener?.("message", listener)
    }
  } else if (typeof port.addEventListener === "function") {
    const listener = (event: unknown) => dispatch(event)
    port.addEventListener("message", listener)
    detach = () => {
      active = false
      port.removeEventListener?.("message", listener)
    }
  } else {
    detach = () => {
      active = false
    }
  }

  port.start?.()
  return detach
}

export function sanitizeHostLabel(raw: string, fallback: string): string {
  const trimmed = raw.trim()
  if (!trimmed) return fallback
  const sliced = trimmed.slice(0, MAX_HOST_NAME_LEN).replace(/[\uD800-\uDBFF]$/, "")
  return sliced || fallback
}

export function buildMobileHostsList(
  localHostName: string,
  catalog: HostCatalogState,
): MobileHostsListResult {
  const localHost: MobileHostDescriptor = {
    id: HOST_LOCAL_ID,
    name: sanitizeHostLabel(localHostName, "Pigcode"),
    kind: "local",
    badgeColor: catalog.localBadgeColor,
    status: "connected",
    proxySupported: true,
    lastConnectedAt: null,
  }
  const hosts = [localHost, ...catalog.remoteHosts.slice(0, MAX_REMOTE_HOSTS)]
  const defaultTargetHostId = hosts.some((h) => h.id === catalog.defaultTargetHostId)
    ? catalog.defaultTargetHostId
    : HOST_LOCAL_ID
  return mobileHostsListResultSchema.parse({ defaultTargetHostId, hosts })
}

export function isRetryableOfflineStatus(status: HostConnectionStatus): boolean {
  return status === "connecting" || status === "offline"
}

/** 校验远程主机是否在线且支持手机代理；不可用时返回对应 MobileRequestError。 */
export function remoteHostUnavailableError(
  host: MobileHostDescriptor | undefined,
): MobileRequestError | null {
  if (!host) return new MobileRequestError("HOST_NOT_FOUND", undefined, false)
  if (host.status !== "connected") {
    return new MobileRequestError("HOST_OFFLINE", undefined, isRetryableOfflineStatus(host.status))
  }
  if (!host.proxySupported) {
    return new MobileRequestError("HOST_UPDATE_REQUIRED", undefined, false)
  }
  return null
}

export function errorForCloseCode(code: MobileProxyCloseCode): MobileRequestError {
  switch (code) {
    case "HOST_NOT_FOUND":
      return new MobileRequestError("HOST_NOT_FOUND", undefined, false)
    case "HOST_OFFLINE":
      return new MobileRequestError("HOST_OFFLINE", undefined, true)
    case "HOST_UPDATE_REQUIRED":
      return new MobileRequestError("HOST_UPDATE_REQUIRED", undefined, false)
    case "HOST_BUSY":
      return new MobileRequestError("HOST_BUSY", undefined, true)
    case "CLOSED":
      return new MobileRequestError("HOST_OFFLINE", undefined, true)
  }
}

export function parseRemoteHostEvent(
  hostId: string,
  record: Record<string, unknown>,
): MobileHostEventNotification | null {
  if (record.id != null || typeof record.method !== "string") return null
  const rawParams = record.params
  const normalized =
    rawParams === undefined
      ? {}
      : typeof rawParams === "object" && rawParams !== null && !Array.isArray(rawParams)
        ? (rawParams as Record<string, unknown>)
        : null
  if (!normalized) return null
  const parsed = mobileHostEventNotificationSchema.safeParse({
    hostId,
    method: record.method,
    params: normalized,
  })
  return parsed.success ? parsed.data : null
}

function isKnownMobileErrorCode(code: string): code is MobileErrorCode {
  return Object.prototype.hasOwnProperty.call(mobileErrorMessages, code)
}

export function translateRemoteRpcError(rawError: unknown): MobileRequestError {
  if (typeof rawError !== "object" || rawError === null) {
    return new MobileRequestError("COMMAND_FAILED")
  }
  const err = rawError as { code?: unknown; message?: unknown; retryable?: unknown }
  const rawCode = typeof err.code === "string" ? err.code : ""
  const code: MobileErrorCode = isKnownMobileErrorCode(rawCode) ? rawCode : "COMMAND_FAILED"
  const message = typeof err.message === "string" ? err.message : undefined
  const retryable = typeof err.retryable === "boolean" ? err.retryable : undefined
  return new MobileRequestError(code, message, retryable)
}

/** 结算匹配到的远程 JSON-RPC 应答帧（支持 result 或 error 翻译）。 */
export function settleRemoteRpcReply(
  channel: ProxyChannelState,
  record: Record<string, unknown>,
): boolean {
  if (typeof record.id !== "string" && typeof record.id !== "number") return false
  const pending = channel.inFlight.get(String(record.id))
  if (!pending || pending.settled) return true
  pending.settled = true
  clearTimeout(pending.timer)
  channel.inFlight.delete(pending.rpcId)
  if ("error" in record && record.error != null) {
    pending.reject(translateRemoteRpcError(record.error))
  } else if ("result" in record) {
    pending.resolve(record.result)
  } else {
    pending.reject(new MobileRequestError("COMMAND_FAILED"))
  }
  return true
}
