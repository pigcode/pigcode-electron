/** 在已认证的桌面端 Noise 连接上托管受限手机端代理子会话（严格单跳、复用手机端 allowlist）。 */
import {
  DESKTOP_MOBILE_PROXY_MAX_SESSIONS,
  MOBILE_HOSTS_PROXY_FEATURE,
  desktopMobileProxyMessageSchema,
  mobileFeatures,
  type DesktopMobileProxyCloseReason,
  type DesktopMobileProxyMessage,
} from "@pigcode/contracts"
import type { Context } from "cordis"
import type { ThreadFeed } from "../rpc/thread-feed"
import { createProxiedMobileDeviceAccess } from "./mobile-device-access"
import { MOBILE_MAX_MESSAGE_BYTES } from "./mobile-frames"
import type { PairedDevices } from "./paired-devices"
import { serveMobileSidebar } from "./sidebar-rpc"

const PROXY_TYPE_PREFIX = "desktop.mobileProxy."

/** 代理子会话无条件剥离的特性：严禁多跳级联，且不直接绑定远程主机 B 的 APNs/Relay 回执。 */
const PROXIED_FORBIDDEN_FEATURES = new Set<string>([
  MOBILE_HOSTS_PROXY_FEATURE,
  "reminders.status",
  "reminders.apns",
  "relay.saveReceipt",
])

interface ActiveProxySession {
  closed: boolean
  rpc: {
    receive: (message: unknown) => void
    close: () => void
  }
}

export interface DesktopMobileProxyHostOptions {
  ctx: Context
  feed: ThreadFeed
  devices: PairedDevices
  computerKey: Buffer
  computerName: () => string
  desktopPublicKey: string
  send: (message: unknown) => void
  maxSessions?: number
}

function isProxyControlEnvelope(raw: unknown): boolean {
  return (
    typeof raw === "object" &&
    raw !== null &&
    "type" in raw &&
    typeof raw.type === "string" &&
    raw.type.startsWith(PROXY_TYPE_PREFIX)
  )
}

/** 远程主机 B 的桌面代理子会话宿主：按 proxyId 复用手机端 allowlist，并隔离上限与生命周期。 */
export class DesktopMobileProxyHost {
  private readonly sessions = new Map<string, ActiveProxySession>()
  private readonly maxSessions: number
  private disposed = false

  constructor(private readonly opts: DesktopMobileProxyHostOptions) {
    this.maxSessions = opts.maxSessions ?? DESKTOP_MOBILE_PROXY_MAX_SESSIONS
  }

  get activeCount(): number {
    return this.sessions.size
  }

  /**
   * 尝试消费 `desktop.mobileProxy.*` 控制帧。
   * 返回 `false` 表示非代理消息（例如原生桌面 JSON-RPC 2.0），应透传给桌面 `RpcServer`。
   */
  handleMessage(raw: unknown): boolean {
    if (!isProxyControlEnvelope(raw)) return false
    if (this.disposed) return true

    const parsed = desktopMobileProxyMessageSchema.safeParse(raw)
    if (!parsed.success) return true

    switch (parsed.data.type) {
      case "desktop.mobileProxy.open":
        this.openSession(parsed.data)
        break
      case "desktop.mobileProxy.frame":
        this.forwardFrame(parsed.data)
        break
      case "desktop.mobileProxy.close":
        this.closeSession(parsed.data.proxyId, false)
        break
      default:
        break
    }
    return true
  }

  /** 原子关闭所有活跃代理子会话并释放其 sidebar / timeline / terminal / preview 订阅。 */
  closeAll(): void {
    if (this.disposed) return
    this.disposed = true
    const entries = [...this.sessions.values()]
    this.sessions.clear()
    for (const entry of entries) entry.closed = true
    for (const entry of entries) {
      try {
        entry.rpc.close()
      } catch (error) {
        console.error("[host] failed to close proxied mobile session", error)
      }
    }
  }

  private openSession(
    msg: Extract<DesktopMobileProxyMessage, { type: "desktop.mobileProxy.open" }>,
  ): void {
    if (!this.opts.devices.find(this.opts.desktopPublicKey)) {
      this.safeSend({
        type: "desktop.mobileProxy.closed",
        proxyId: msg.proxyId,
        reason: "unauthorized",
      })
      return
    }

    if (this.sessions.has(msg.proxyId)) {
      this.closeSession(msg.proxyId, false)
    }

    if (this.sessions.size >= this.maxSessions) {
      this.safeSend({
        type: "desktop.mobileProxy.closed",
        proxyId: msg.proxyId,
        reason: "limit-exceeded",
      })
      return
    }

    const negotiated = mobileFeatures.filter(
      (feature) => !PROXIED_FORBIDDEN_FEATURES.has(feature) && msg.features.includes(feature),
    )

    const entry: ActiveProxySession = {
      closed: false,
      rpc: {
        receive() {},
        close() {},
      },
    }
    const access = createProxiedMobileDeviceAccess(this.opts.devices, {
      desktopPublicKey: this.opts.desktopPublicKey,
      mobileDeviceId: msg.deviceId,
      isClosed: () => this.disposed || entry.closed,
    })

    entry.rpc = serveMobileSidebar(
      this.opts.ctx,
      this.opts.feed,
      this.opts.devices,
      {
        computerKey: this.opts.computerKey,
        computerName: this.opts.computerName(),
        deviceKey: access.receiptOwnerKey,
        access,
        features: negotiated,
        relayRevision: () => undefined,
      },
      (out) => {
        if (!this.disposed && !entry.closed) {
          this.safeSend({
            type: "desktop.mobileProxy.frame",
            proxyId: msg.proxyId,
            message: out,
          })
        }
      },
    )

    this.sessions.set(msg.proxyId, entry)
    this.safeSend({
      type: "desktop.mobileProxy.opened",
      proxyId: msg.proxyId,
      features: negotiated,
    })
  }

  private forwardFrame(
    msg: Extract<DesktopMobileProxyMessage, { type: "desktop.mobileProxy.frame" }>,
  ): void {
    const entry = this.sessions.get(msg.proxyId)
    if (!entry || entry.closed) return

    if (!this.opts.devices.find(this.opts.desktopPublicKey)) {
      this.closeSession(msg.proxyId, true, "unauthorized")
      return
    }

    let payloadBytes: number
    try {
      const serialized = JSON.stringify(msg.message)
      if (serialized === undefined) return
      payloadBytes = Buffer.byteLength(serialized, "utf8")
    } catch {
      this.closeSession(msg.proxyId, true, "closed")
      return
    }

    if (payloadBytes > MOBILE_MAX_MESSAGE_BYTES) {
      this.closeSession(msg.proxyId, true, "closed")
      return
    }

    entry.rpc.receive(msg.message)
  }

  private closeSession(
    proxyId: string,
    notify: boolean,
    reason: DesktopMobileProxyCloseReason = "closed",
  ): void {
    const entry = this.sessions.get(proxyId)
    if (!entry) return
    entry.closed = true
    this.sessions.delete(proxyId)
    try {
      entry.rpc.close()
    } catch (error) {
      console.error("[host] failed to close proxied mobile session", error)
    }
    if (notify) {
      this.safeSend({
        type: "desktop.mobileProxy.closed",
        proxyId,
        reason,
      })
    }
  }

  private safeSend(message: unknown): void {
    if (this.disposed) return
    try {
      this.opts.send(message)
    } catch {
      // 底层桌面连接已断开，忽略后续异步推送
    }
  }
}
