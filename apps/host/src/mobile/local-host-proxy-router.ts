/** 本地主机 A 的多主机代理路由器：接入 Main 桥接端口、维护目录快照、多路复用远程 RPC 并转发事件与提醒。 */
import { randomUUID } from "node:crypto"
import {
  HOST_LOCAL_ID,
  mainToHostBridgeMessageSchema,
  mobileHostsMethods,
  type HostReminder,
  type HostToMainBridgeMessage,
  type MainToHostBridgeMessage,
  type MobileHostSnapshotResult,
  type MobileHostsListResult,
} from "@pigcode/contracts"
import {
  MAX_REMOTE_HOSTS,
  bindBridgePort,
  buildMobileHostsList,
  errorForCloseCode,
  filterProxyOpenFeatures,
  isForbiddenNestedHostMethod,
  parseRemoteHostEvent,
  remoteHostUnavailableError,
  sanitizeHostLabel,
  settleRemoteRpcReply,
  type BridgePortLike,
  type HostCatalogState,
  type PeerSessionInternal,
  type PendingRpcCall,
  type PendingSnapshotRequest,
  type ProxyChannelState,
} from "./local-host-proxy-protocol"
import { MobileRequestError } from "./request-error"

export type { BridgePortLike } from "./local-host-proxy-protocol"

const DEFAULT_SNAPSHOT_TIMEOUT_MS = 4_000
const DEFAULT_CALL_TIMEOUT_MS = 30_000

export interface LocalHostMobileProxyBridgeOptions {
  localHostName: () => string
  onRemoteReminder: (hostId: string, reminder: HostReminder) => void
  snapshotTimeoutMs?: number
  callTimeoutMs?: number
}

export interface CreatePeerProxySessionOptions {
  deviceId: string
  deviceName: string
  features: readonly string[]
  sendNotification: (message: unknown) => void
}

export interface RemoteCallOptions {
  timeoutMs?: number
}

export interface PeerMobileProxySession {
  listHosts(): MobileHostsListResult
  subscribeHosts(): void
  getSnapshot(hostId: string): Promise<MobileHostSnapshotResult>
  callRemote(
    hostId: string,
    method: string,
    params: Record<string, unknown>,
    options?: RemoteCallOptions,
  ): Promise<unknown>
  close(): void
}

/** 本地主机 A 的手机多主机代理桥接器：管理 Electron Main 桥接通道与每部手机的代理子会话。 */
export class LocalHostMobileProxyBridge {
  private readonly snapshotTimeoutMs: number
  private readonly callTimeoutMs: number
  private readonly peers = new Set<PeerSessionInternal>()
  private readonly channelsByProxyId = new Map<string, ProxyChannelState>()
  private readonly pendingSnapshots = new Map<string, PendingSnapshotRequest>()
  private catalog: HostCatalogState = {
    defaultTargetHostId: HOST_LOCAL_ID,
    localBadgeColor: "blue",
    remoteHosts: [],
  }
  private port: BridgePortLike | undefined
  private detachListener: (() => void) | undefined
  private rpcSeq = 0
  private disposed = false

  constructor(private readonly options: LocalHostMobileProxyBridgeOptions) {
    this.snapshotTimeoutMs = options.snapshotTimeoutMs ?? DEFAULT_SNAPSHOT_TIMEOUT_MS
    this.callTimeoutMs = options.callTimeoutMs ?? DEFAULT_CALL_TIMEOUT_MS
  }

  /** 是否已挂载来自 Electron Main 的有效桥接端口（headless CLI Host 始终为 false）。 */
  get attached(): boolean {
    return !this.disposed && this.port !== undefined
  }

  /** 挂载或替换与 Electron Main 通信的专用桥接端口。 */
  attachPort(port: BridgePortLike): void {
    if (this.disposed) {
      this.safeClosePort(port)
      return
    }
    const previous = this.port
    if (previous) {
      this.failAllPendingOnPortReset()
      this.detachCurrentPort(previous !== port)
    }

    this.port = port
    this.detachListener = bindBridgePort(port, (payload) => {
      if (this.disposed || this.port !== port) return
      const parsed = mainToHostBridgeMessageSchema.safeParse(payload)
      if (parsed.success) this.handleMainMessage(parsed.data)
    })
  }

  /** 为已认证且协商了 `hosts.proxy` 的手机 Peer 创建隔离的代理会话句柄。 */
  createPeerSession(opts: CreatePeerProxySessionOptions): PeerMobileProxySession {
    const internal: PeerSessionInternal = {
      deviceId: opts.deviceId,
      deviceName: sanitizeHostLabel(opts.deviceName, "Mobile"),
      features: [...opts.features],
      sendNotification: opts.sendNotification,
      subscribed: false,
      closed: this.disposed,
      channelsByHostId: new Map(),
    }
    if (!this.disposed) this.peers.add(internal)

    return {
      listHosts: () => buildMobileHostsList(this.options.localHostName(), this.catalog),
      subscribeHosts: () => {
        if (!internal.closed) internal.subscribed = true
      },
      getSnapshot: (hostId) => this.requestSnapshot(internal, hostId),
      callRemote: (hostId, method, params, options) =>
        this.invokeRemote(internal, hostId, method, params, options),
      close: () => this.closePeerSession(internal),
    }
  }

  /** 本机主机名变更时，立即向所有已订阅 `hosts.subscribe` 的手机端推送最新 `hosts.changed`。 */
  notifyLocalHostNameChanged(): void {
    if (this.disposed) return
    this.broadcastCatalogChanged()
  }

  /** 释放所有手机代理会话、取消在途请求并分离桥接端口。 */
  dispose(): void {
    if (this.disposed) return
    this.disposed = true
    for (const peer of [...this.peers]) this.closePeerSession(peer, false)
    this.peers.clear()
    for (const pending of [...this.pendingSnapshots.values()]) {
      clearTimeout(pending.timer)
      pending.reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
    }
    this.pendingSnapshots.clear()
    this.detachCurrentPort(true)
  }

  private safeClosePort(port: BridgePortLike): void {
    try {
      port.close()
    } catch {
      // 忽略重复关闭
    }
  }

  private detachCurrentPort(closePort: boolean): void {
    const prev = this.port
    this.port = undefined
    this.detachListener?.()
    this.detachListener = undefined
    if (closePort && prev) this.safeClosePort(prev)
  }

  private failAllPendingOnPortReset(): void {
    const err = new MobileRequestError("HOST_OFFLINE", undefined, true)
    for (const channel of [...this.channelsByProxyId.values()]) {
      this.closeChannel(channel, err, false)
    }
    for (const pending of [...this.pendingSnapshots.values()]) {
      clearTimeout(pending.timer)
      this.pendingSnapshots.delete(pending.requestId)
      pending.reject(err)
    }
  }

  private postToMain(message: HostToMainBridgeMessage): boolean {
    if (this.disposed || !this.port) return false
    try {
      this.port.postMessage(message)
      return true
    } catch {
      return false
    }
  }

  private handleMainMessage(msg: MainToHostBridgeMessage): void {
    switch (msg.type) {
      case "catalog.sync":
        this.handleCatalogSync(msg)
        break
      case "snapshot.reply": {
        const pending = this.pendingSnapshots.get(msg.requestId)
        if (!pending) break
        clearTimeout(pending.timer)
        this.pendingSnapshots.delete(msg.requestId)
        pending.resolve(msg.snapshot)
        break
      }
      case "proxy.opened":
        this.handleProxyOpened(msg)
        break
      case "proxy.frame":
        this.handleProxyFrame(msg)
        break
      case "proxy.closed": {
        const channel = this.channelsByProxyId.get(msg.proxyId)
        if (channel) this.closeChannel(channel, errorForCloseCode(msg.code), false)
        break
      }
      case "host.reminder":
        try {
          this.options.onRemoteReminder(msg.hostId, msg.reminder)
        } catch (error) {
          console.error("[host] remote reminder callback failed", error)
        }
        break
    }
  }

  private handleCatalogSync(msg: Extract<MainToHostBridgeMessage, { type: "catalog.sync" }>): void {
    const nextRemoteHosts = msg.remoteHosts
      .filter((host) => host.id !== HOST_LOCAL_ID)
      .slice(0, MAX_REMOTE_HOSTS)
    const nextById = new Map(nextRemoteHosts.map((host) => [host.id, host]))
    this.catalog = {
      defaultTargetHostId: msg.defaultTargetHostId,
      localBadgeColor: msg.localBadgeColor,
      remoteHosts: nextRemoteHosts,
    }

    for (const channel of [...this.channelsByProxyId.values()]) {
      const error = remoteHostUnavailableError(nextById.get(channel.hostId))
      if (error) this.closeChannel(channel, error, true)
    }

    this.broadcastCatalogChanged()
  }

  private broadcastCatalogChanged(): void {
    const list = buildMobileHostsList(this.options.localHostName(), this.catalog)
    for (const peer of this.peers) {
      if (peer.closed || !peer.subscribed) continue
      this.safeNotifyPeer(peer, {
        jsonrpc: "2.0",
        method: mobileHostsMethods.changed,
        params: list,
      })
    }
  }

  private handleProxyOpened(msg: Extract<MainToHostBridgeMessage, { type: "proxy.opened" }>): void {
    const channel = this.channelsByProxyId.get(msg.proxyId)
    if (!channel || channel.state !== "opening") return
    channel.state = "open"
    channel.features = [...msg.features]
    for (const pending of channel.queued.splice(0)) {
      if (pending.settled) continue
      if (
        !this.postToMain({ type: "proxy.frame", proxyId: channel.proxyId, message: pending.frame })
      ) {
        this.closeChannel(channel, new MobileRequestError("HOST_OFFLINE", undefined, true), false)
        return
      }
    }
  }

  private handleProxyFrame(msg: Extract<MainToHostBridgeMessage, { type: "proxy.frame" }>): void {
    const channel = this.channelsByProxyId.get(msg.proxyId)
    if (
      !channel ||
      channel.peer.closed ||
      typeof msg.message !== "object" ||
      msg.message === null
    ) {
      return
    }
    const record = msg.message as Record<string, unknown>
    if (settleRemoteRpcReply(channel, record)) return

    const event = parseRemoteHostEvent(channel.hostId, record)
    if (event) {
      this.safeNotifyPeer(channel.peer, {
        jsonrpc: "2.0",
        method: mobileHostsMethods.event,
        params: event,
      })
    }
  }

  private requestSnapshot(
    peer: PeerSessionInternal,
    hostId: string,
  ): Promise<MobileHostSnapshotResult> {
    if (hostId === HOST_LOCAL_ID || !this.catalog.remoteHosts.some((h) => h.id === hostId)) {
      return Promise.reject(new MobileRequestError("HOST_NOT_FOUND", undefined, false))
    }
    if (peer.closed || !this.attached) {
      return Promise.reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
    }

    const requestId = randomUUID()
    return new Promise<MobileHostSnapshotResult>((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pendingSnapshots.delete(requestId)) {
          reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
        }
      }, this.snapshotTimeoutMs).unref()

      this.pendingSnapshots.set(requestId, { requestId, peer, timer, resolve, reject })
      if (!this.postToMain({ type: "snapshot.get", requestId, hostId })) {
        clearTimeout(timer)
        this.pendingSnapshots.delete(requestId)
        reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
      }
    })
  }

  private invokeRemote(
    peer: PeerSessionInternal,
    hostId: string,
    method: string,
    params: Record<string, unknown>,
    options?: RemoteCallOptions,
  ): Promise<unknown> {
    if (isForbiddenNestedHostMethod(method)) {
      return Promise.reject(new MobileRequestError("METHOD_NOT_AVAILABLE", undefined, false))
    }
    const hostError = remoteHostUnavailableError(
      this.catalog.remoteHosts.find((item) => item.id === hostId),
    )
    if (hostError) return Promise.reject(hostError)
    if (peer.closed || !this.attached) {
      return Promise.reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
    }

    const activeChannel = this.ensurePeerChannel(peer, hostId)
    if (!activeChannel) {
      return Promise.reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
    }

    const requestedTimeout = options?.timeoutMs
    const effectiveTimeoutMs =
      typeof requestedTimeout === "number" &&
      Number.isFinite(requestedTimeout) &&
      requestedTimeout > 0
        ? Math.min(requestedTimeout, this.callTimeoutMs)
        : this.callTimeoutMs

    const rpcId = `px-${++this.rpcSeq}`
    const frame = { jsonrpc: "2.0" as const, id: rpcId, method, params }
    return new Promise<unknown>((resolve, reject) => {
      const pending: PendingRpcCall = {
        rpcId,
        frame,
        settled: false,
        timer: setTimeout(
          () => this.onCallTimeout(activeChannel, pending),
          effectiveTimeoutMs,
        ).unref(),
        resolve,
        reject,
      }
      activeChannel.inFlight.set(rpcId, pending)
      if (activeChannel.state === "opening") {
        activeChannel.queued.push(pending)
        return
      }
      if (
        !this.postToMain({ type: "proxy.frame", proxyId: activeChannel.proxyId, message: frame })
      ) {
        this.closeChannel(
          activeChannel,
          new MobileRequestError("HOST_OFFLINE", undefined, true),
          false,
        )
      }
    })
  }

  private ensurePeerChannel(
    peer: PeerSessionInternal,
    hostId: string,
  ): ProxyChannelState | undefined {
    const existing = peer.channelsByHostId.get(hostId)
    if (existing) return existing
    const proxyId = randomUUID()
    const channel: ProxyChannelState = {
      proxyId,
      hostId,
      peer,
      state: "opening",
      features: [],
      queued: [],
      inFlight: new Map(),
    }
    peer.channelsByHostId.set(hostId, channel)
    this.channelsByProxyId.set(proxyId, channel)
    const opened = this.postToMain({
      type: "proxy.open",
      proxyId,
      hostId,
      deviceId: peer.deviceId,
      deviceName: peer.deviceName,
      features: filterProxyOpenFeatures(peer.features),
    })
    if (!opened) {
      this.closeChannel(channel, new MobileRequestError("HOST_OFFLINE", undefined, true), false)
      return undefined
    }
    return channel
  }

  private onCallTimeout(channel: ProxyChannelState, pending: PendingRpcCall): void {
    if (pending.settled) return
    pending.settled = true
    channel.inFlight.delete(pending.rpcId)
    const idx = channel.queued.indexOf(pending)
    if (idx >= 0) channel.queued.splice(idx, 1)
    pending.reject(new MobileRequestError("HOST_OFFLINE", undefined, true))
    if (channel.state === "opening" && channel.inFlight.size === 0) {
      this.closeChannel(channel, new MobileRequestError("HOST_OFFLINE", undefined, true), true)
    }
  }

  private closeChannel(
    channel: ProxyChannelState,
    error: MobileRequestError,
    notifyMain: boolean,
  ): void {
    if (!this.channelsByProxyId.delete(channel.proxyId)) return
    if (channel.peer.channelsByHostId.get(channel.hostId) === channel) {
      channel.peer.channelsByHostId.delete(channel.hostId)
    }
    const all = new Set<PendingRpcCall>([...channel.queued.splice(0), ...channel.inFlight.values()])
    channel.inFlight.clear()
    for (const pending of all) {
      if (pending.settled) continue
      pending.settled = true
      clearTimeout(pending.timer)
      pending.reject(error)
    }
    if (notifyMain) this.postToMain({ type: "proxy.close", proxyId: channel.proxyId })
  }

  private closePeerSession(peer: PeerSessionInternal, notifyMain = true): void {
    if (peer.closed) return
    peer.closed = true
    peer.subscribed = false
    this.peers.delete(peer)

    const closeError = new MobileRequestError("HOST_OFFLINE", undefined, true)
    for (const pending of [...this.pendingSnapshots.values()]) {
      if (pending.peer !== peer) continue
      clearTimeout(pending.timer)
      this.pendingSnapshots.delete(pending.requestId)
      pending.reject(closeError)
    }
    for (const channel of [...peer.channelsByHostId.values()]) {
      this.closeChannel(channel, closeError, notifyMain)
    }
    peer.channelsByHostId.clear()
  }

  private safeNotifyPeer(peer: PeerSessionInternal, message: unknown): void {
    if (peer.closed) return
    try {
      peer.sendNotification(message)
    } catch {
      // 底层连接已关闭时忽略异步通知失败
    }
  }
}
