/**
 * Electron Main 多主机手机代理桥接器：
 * 连接本地 Host A 桥接端口与各已连远程主机 Noise 会话，负责目录同步、三段代理帧路由、
 * 远端提醒转发，以及独立于渲染窗口的远程侧栏离线快照刷新与持久化。
 */
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  desktopMobileProxyMessageSchema,
  hostToMainBridgeMessageSchema,
  projectSchema,
  threadSchema,
  type DesktopMobileProxyMessage,
  type HostConnectionStatus,
  type HostToMainBridgeMessage,
  type MainToHostBridgeMessage,
  type MobileProxyCloseCode,
} from "@pigcode/contracts"
import {
  RemoteHostSnapshotStore,
  buildSnapshotFromDesktopLists,
} from "./remote-host-snapshot-store"
import {
  bindBridgePort,
  buildRemoteHostDescriptors,
  isPlainObject,
  isRemoteMobileProxyEnvelope,
  isSnapshotChangeNotification,
  mapProxyCloseReason,
  safeClosePort,
  safeSendToRemote,
  type RemoteMobileProxyCatalog,
} from "./remote-mobile-proxy-protocol"
import type { RemoteNoiseSession } from "./remote-noise-client"
import { MAIN_SNAPSHOT_ID_PREFIX, type PortLike } from "./remote-port-bridge"

export { buildRemoteHostDescriptors, type RemoteMobileProxyCatalog }

const DEFAULT_SNAPSHOT_DEBOUNCE_MS = 1_500
const DEFAULT_SNAPSHOT_RPC_TIMEOUT_MS = 8_000

export interface RemoteMobileProxyBridgeDeps {
  profileDir: string
  getCatalog: () => RemoteMobileProxyCatalog
  getLiveSession: (hostId: string) => RemoteNoiseSession | undefined
  getHostStatus: (hostId: string) => HostConnectionStatus | undefined
  snapshotDebounceMs?: number | undefined
  snapshotRpcTimeoutMs?: number | undefined
}

interface PendingSnapshotRpc {
  hostId: string
  session: RemoteNoiseSession
  timer: ReturnType<typeof setTimeout>
  resolve: (value: unknown) => void
  reject: (error: Error) => void
}

interface DebounceTimerEntry {
  session: RemoteNoiseSession
  timer: ReturnType<typeof setTimeout>
}

export class RemoteMobileProxyBridge {
  private readonly snapshots: RemoteHostSnapshotStore
  private readonly snapshotDebounceMs: number
  private readonly snapshotRpcTimeoutMs: number
  private readonly proxyRoutes = new Map<string, string>()
  private readonly debounceTimers = new Map<string, DebounceTimerEntry>()
  private readonly activeRefreshes = new Map<string, Promise<void>>()
  private readonly dirtySnapshots = new Set<string>()
  private readonly pendingSnapshotRpcs = new Map<string, PendingSnapshotRpc>()
  private readonly hostGeneration = new Map<string, number>()
  private bridgePort: PortLike | undefined
  private detachBridgeListener: (() => void) | undefined
  private snapshotRpcSeq = 0
  private disposed = false

  constructor(private readonly deps: RemoteMobileProxyBridgeDeps) {
    this.snapshots = new RemoteHostSnapshotStore(deps.profileDir)
    this.snapshotDebounceMs = deps.snapshotDebounceMs ?? DEFAULT_SNAPSHOT_DEBOUNCE_MS
    this.snapshotRpcTimeoutMs = deps.snapshotRpcTimeoutMs ?? DEFAULT_SNAPSHOT_RPC_TIMEOUT_MS
  }

  /** 挂载或替换与本地 Host A 通信的专用桥接端口；重启替换时先关闭旧端口上所有孤儿远程代理会话。 */
  attachLocalHostBridge(port: PortLike): void {
    if (this.disposed) return safeClosePort(port)
    if (this.bridgePort || this.proxyRoutes.size > 0) {
      this.closeAllRemoteProxyRoutes()
      this.detachBridgePort(this.bridgePort !== port)
    }
    this.bridgePort = port
    this.detachBridgeListener = bindBridgePort(port, (payload) => {
      if (this.disposed || this.bridgePort !== port) return
      const parsed = hostToMainBridgeMessageSchema.safeParse(payload)
      if (parsed.success) this.handleHostBridgeMessage(parsed.data)
    })
    this.syncCatalog()
  }

  /** 将最新默认主机、本机识别色与远程主机目录推送给本地 Host A。 */
  syncCatalog(): void {
    if (this.disposed || !this.bridgePort) return
    this.sendToLocalHost({ type: "catalog.sync", ...this.deps.getCatalog() })
  }

  /** 绑定单台已连远程主机的控制帧、远端提醒与内部快照刷新逻辑，并返回退订清理函数。 */
  attachRemoteSession(hostId: string, session: RemoteNoiseSession): () => void {
    if (this.disposed) return () => undefined
    const unsubscribe = session.onMessage((msg) => {
      if (this.disposed) return
      if (isRemoteMobileProxyEnvelope(msg)) {
        const proxyParsed = desktopMobileProxyMessageSchema.safeParse(msg)
        if (proxyParsed.success) this.handleRemoteControlMessage(hostId, proxyParsed.data)
        return
      }
      if (
        isPlainObject(msg) &&
        msg.jsonrpc === "2.0" &&
        typeof msg.id === "string" &&
        msg.id.startsWith(MAIN_SNAPSHOT_ID_PREFIX)
      ) {
        this.settleSnapshotRpc(hostId, session, msg)
        return
      }
      if (isSnapshotChangeNotification(msg)) this.scheduleSnapshotRefresh(hostId, session)
    })

    // 连接建立即拉取一次快照（兼容新旧远程主机，且不依赖渲染窗口是否打开）。
    void this.refreshSnapshot(hostId, session)

    return () => {
      unsubscribe()
      this.clearDebounceTimer(hostId, session)
      this.rejectPendingSnapshotRpcs(hostId, session)
    }
  }

  /** 经由内部 JSON-RPC（`__main_snapshot__:*`）拉取远端项目与会话列表并原子写入离线快照。 */
  refreshSnapshot(hostId: string, session: RemoteNoiseSession): Promise<void> {
    if (this.disposed) return Promise.resolve()
    const existing = this.activeRefreshes.get(hostId)
    if (existing) return existing

    const generation = this.hostGeneration.get(hostId) ?? 0
    const task = this.runSnapshotRefresh(hostId, session, generation).finally(() => {
      if (this.activeRefreshes.get(hostId) !== task) return
      this.activeRefreshes.delete(hostId)
      if (
        !this.disposed &&
        this.dirtySnapshots.delete(hostId) &&
        (this.hostGeneration.get(hostId) ?? 0) === generation &&
        this.deps.getLiveSession(hostId) === session
      ) {
        void this.refreshSnapshot(hostId, session)
      }
    })
    this.activeRefreshes.set(hostId, task)
    return task
  }

  /** 远程主机断线时取消待执行刷新、拒绝在途快照 RPC，并通知本地 Host 关闭该主机全部代理通道。 */
  handleHostDisconnected(hostId: string): void {
    this.resetHostActivity(hostId, "HOST_OFFLINE")
  }

  /** 远程主机被移除时关闭活跃代理通道并删除其本地离线快照。 */
  handleHostRemoved(hostId: string): void {
    this.resetHostActivity(hostId, "HOST_NOT_FOUND")
    this.snapshots.remove(hostId)
  }

  /** 释放所有定时器、在途请求、活跃远程代理会话与本地桥接监听。 */
  dispose(): void {
    if (this.disposed) return
    this.disposed = true

    for (const entry of this.debounceTimers.values()) clearTimeout(entry.timer)
    this.debounceTimers.clear()
    this.dirtySnapshots.clear()
    for (const pending of [...this.pendingSnapshotRpcs.values()]) {
      clearTimeout(pending.timer)
      pending.reject(new Error("remote mobile proxy bridge disposed"))
    }
    this.pendingSnapshotRpcs.clear()
    this.activeRefreshes.clear()
    this.closeAllRemoteProxyRoutes()
    this.detachBridgePort(true)
  }

  private detachBridgePort(close: boolean): void {
    this.detachBridgeListener?.()
    this.detachBridgeListener = undefined
    const prev = this.bridgePort
    this.bridgePort = undefined
    if (close) safeClosePort(prev)
  }

  private async runSnapshotRefresh(
    hostId: string,
    session: RemoteNoiseSession,
    generation: number,
  ): Promise<void> {
    try {
      const [rawProjects, rawThreads] = await Promise.all([
        this.callSnapshotRpc(hostId, session, "project.list"),
        this.callSnapshotRpc(hostId, session, "thread.list"),
      ])
      if (
        this.disposed ||
        (this.hostGeneration.get(hostId) ?? 0) !== generation ||
        this.deps.getLiveSession(hostId) !== session
      ) {
        return
      }
      if (!Array.isArray(rawProjects) || !Array.isArray(rawThreads)) return
      const projects = rawProjects.map((item) => projectSchema.parse(item))
      const threads = rawThreads.map((item) => threadSchema.parse(item))
      this.snapshots.save(hostId, buildSnapshotFromDesktopLists(projects, threads, Date.now()))
    } catch {
      // 远端断线、超时或响应异常时静默吞掉，绝不影响 Main 进程稳定性。
    }
  }

  private handleHostBridgeMessage(msg: HostToMainBridgeMessage): void {
    if (msg.type === "proxy.open") return this.handleProxyOpen(msg)
    if (msg.type === "proxy.frame") return this.handleProxyFrame(msg)
    if (msg.type === "proxy.close") {
      const hostId = this.proxyRoutes.get(msg.proxyId)
      this.proxyRoutes.delete(msg.proxyId)
      if (hostId) {
        safeSendToRemote(this.deps.getLiveSession(hostId), {
          type: "desktop.mobileProxy.close",
          proxyId: msg.proxyId,
        })
      }
      return
    }
    this.sendToLocalHost({
      type: "snapshot.reply",
      requestId: msg.requestId,
      snapshot: this.snapshots.get(msg.hostId),
    })
  }

  private handleProxyOpen(msg: Extract<HostToMainBridgeMessage, { type: "proxy.open" }>): void {
    const priorHostId = this.proxyRoutes.get(msg.proxyId)
    if (priorHostId !== undefined) {
      this.proxyRoutes.delete(msg.proxyId)
      if (priorHostId !== msg.hostId) {
        safeSendToRemote(this.deps.getLiveSession(priorHostId), {
          type: "desktop.mobileProxy.close",
          proxyId: msg.proxyId,
        })
      }
    }

    const hostStatus = this.deps.getHostStatus(msg.hostId)
    if (hostStatus === undefined) return this.closeLocalProxy(msg.proxyId, "HOST_NOT_FOUND")
    const session = this.deps.getLiveSession(msg.hostId)
    if (!session || hostStatus !== "connected") {
      return this.closeLocalProxy(msg.proxyId, "HOST_OFFLINE")
    }
    if (!session.features.includes(DESKTOP_MOBILE_PROXY_FEATURE)) {
      return this.closeLocalProxy(msg.proxyId, "HOST_UPDATE_REQUIRED")
    }

    this.proxyRoutes.set(msg.proxyId, msg.hostId)
    this.forwardToRemoteOrClose(msg.proxyId, session, {
      type: "desktop.mobileProxy.open",
      proxyId: msg.proxyId,
      deviceId: msg.deviceId,
      deviceName: msg.deviceName,
      features: msg.features,
    })
  }

  private handleProxyFrame(msg: Extract<HostToMainBridgeMessage, { type: "proxy.frame" }>): void {
    const hostId = this.proxyRoutes.get(msg.proxyId)
    const session = hostId ? this.deps.getLiveSession(hostId) : undefined
    if (!hostId || !session || this.deps.getHostStatus(hostId) !== "connected") {
      this.proxyRoutes.delete(msg.proxyId)
      return this.closeLocalProxy(msg.proxyId, "HOST_OFFLINE")
    }
    this.forwardToRemoteOrClose(msg.proxyId, session, {
      type: "desktop.mobileProxy.frame",
      proxyId: msg.proxyId,
      message: msg.message,
    })
  }

  private handleRemoteControlMessage(hostId: string, msg: DesktopMobileProxyMessage): void {
    if (msg.type === "desktop.reminder") {
      return this.sendToLocalHost({ type: "host.reminder", hostId, reminder: msg.reminder })
    }
    if (msg.type === "desktop.mobileProxy.open" || msg.type === "desktop.mobileProxy.close") return
    if (this.proxyRoutes.get(msg.proxyId) !== hostId) return

    if (msg.type === "desktop.mobileProxy.opened") {
      this.sendToLocalHost({ type: "proxy.opened", proxyId: msg.proxyId, features: msg.features })
    } else if (msg.type === "desktop.mobileProxy.frame") {
      this.sendToLocalHost({ type: "proxy.frame", proxyId: msg.proxyId, message: msg.message })
    } else if (msg.type === "desktop.mobileProxy.closed") {
      this.proxyRoutes.delete(msg.proxyId)
      this.closeLocalProxy(msg.proxyId, mapProxyCloseReason(msg.reason))
    }
  }

  private scheduleSnapshotRefresh(hostId: string, session: RemoteNoiseSession): void {
    if (this.disposed) return
    if (this.activeRefreshes.has(hostId)) {
      this.dirtySnapshots.add(hostId)
      this.clearDebounceTimer(hostId)
      return
    }
    this.clearDebounceTimer(hostId)
    const timer = setTimeout(() => {
      const current = this.debounceTimers.get(hostId)
      if (current?.timer === timer) this.debounceTimers.delete(hostId)
      if (this.disposed || this.deps.getLiveSession(hostId) !== session) return
      if (this.activeRefreshes.has(hostId)) {
        this.dirtySnapshots.add(hostId)
      } else {
        void this.refreshSnapshot(hostId, session)
      }
    }, this.snapshotDebounceMs)
    timer.unref?.()
    this.debounceTimers.set(hostId, { session, timer })
  }

  private callSnapshotRpc(
    hostId: string,
    session: RemoteNoiseSession,
    method: string,
  ): Promise<unknown> {
    const id = `${MAIN_SNAPSHOT_ID_PREFIX}${++this.snapshotRpcSeq}`
    return new Promise<unknown>((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pendingSnapshotRpcs.delete(id)) {
          reject(new Error(`snapshot rpc timed out: ${method}`))
        }
      }, this.snapshotRpcTimeoutMs)
      timer.unref?.()

      this.pendingSnapshotRpcs.set(id, { hostId, session, timer, resolve, reject })
      try {
        session.send({ jsonrpc: "2.0", id, method, params: {} })
      } catch (error) {
        if (this.pendingSnapshotRpcs.delete(id)) clearTimeout(timer)
        reject(error instanceof Error ? error : new Error(String(error)))
      }
    })
  }

  private settleSnapshotRpc(
    hostId: string,
    session: RemoteNoiseSession,
    msg: Record<string, unknown>,
  ): void {
    const pending = this.pendingSnapshotRpcs.get(msg.id as string)
    if (!pending || pending.hostId !== hostId || pending.session !== session) return
    this.pendingSnapshotRpcs.delete(msg.id as string)
    clearTimeout(pending.timer)
    if ("error" in msg && msg.error != null) {
      const err = isPlainObject(msg.error) && typeof msg.error.message === "string"
      pending.reject(
        new Error(err ? (msg.error as { message: string }).message : "snapshot failed"),
      )
    } else if ("result" in msg) {
      pending.resolve(msg.result)
    } else {
      pending.reject(new Error("invalid snapshot rpc reply"))
    }
  }

  private resetHostActivity(hostId: string, closeCode: "HOST_OFFLINE" | "HOST_NOT_FOUND"): void {
    this.hostGeneration.set(hostId, (this.hostGeneration.get(hostId) ?? 0) + 1)
    this.clearDebounceTimer(hostId)
    this.dirtySnapshots.delete(hostId)
    this.rejectPendingSnapshotRpcs(hostId)
    this.activeRefreshes.delete(hostId)
    for (const [proxyId, routedHostId] of [...this.proxyRoutes.entries()]) {
      if (routedHostId !== hostId) continue
      this.proxyRoutes.delete(proxyId)
      this.closeLocalProxy(proxyId, closeCode)
    }
  }

  private closeAllRemoteProxyRoutes(): void {
    const routes = [...this.proxyRoutes.entries()]
    this.proxyRoutes.clear()
    for (const [proxyId, hostId] of routes) {
      safeSendToRemote(this.deps.getLiveSession(hostId), {
        type: "desktop.mobileProxy.close",
        proxyId,
      })
    }
  }

  private clearDebounceTimer(hostId: string, session?: RemoteNoiseSession): void {
    const entry = this.debounceTimers.get(hostId)
    if (!entry || (session && entry.session !== session)) return
    clearTimeout(entry.timer)
    this.debounceTimers.delete(hostId)
  }

  private rejectPendingSnapshotRpcs(hostId: string, session?: RemoteNoiseSession): void {
    for (const [id, pending] of [...this.pendingSnapshotRpcs.entries()]) {
      if (pending.hostId !== hostId || (session && pending.session !== session)) continue
      this.pendingSnapshotRpcs.delete(id)
      clearTimeout(pending.timer)
      pending.reject(new Error("remote host disconnected"))
    }
  }

  private forwardToRemoteOrClose(proxyId: string, session: RemoteNoiseSession, payload: unknown) {
    try {
      session.send(payload)
    } catch {
      this.proxyRoutes.delete(proxyId)
      this.closeLocalProxy(proxyId, "HOST_OFFLINE")
    }
  }

  private closeLocalProxy(proxyId: string, code: MobileProxyCloseCode): void {
    this.sendToLocalHost({ type: "proxy.closed", proxyId, code })
  }

  private sendToLocalHost(message: MainToHostBridgeMessage): void {
    if (this.disposed || !this.bridgePort) return
    try {
      this.bridgePort.postMessage(message)
    } catch {
      // 本地 Host 重启期间端口可能已失效，待新 Host 启动后重新挂载桥接端口。
    }
  }
}
