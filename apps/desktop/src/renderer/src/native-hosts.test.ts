/** 验证 Renderer 启动时从 `pigcodeNative.hosts` 同步本机色标与远程主机目录到 `HostPool`。 */
// @vitest-environment jsdom
import {
  HOST_LOCAL_ID,
  type HostBadgeColor,
  type HostDefaults,
  type HostOutboundPairingStatus,
  type HostSummary,
} from "@pigcode/contracts"
import {
  AppStore,
  Connection,
  HostPool,
  type HostPoolSnapshotStorage,
} from "@pigcode/client-runtime"
import { describe, expect, it, vi } from "vitest"
import { bindNativeHosts } from "./native-hosts"

const NAS_HOST: HostSummary = {
  id: "nas-1",
  name: "Home NAS",
  hostKey: "N".repeat(43),
  kind: "headless",
  badgeColor: "green",
  status: "connected",
  channel: "relay",
  latencyMs: 24,
  lanAddresses: [],
  relayAddress: "wss://relay.example/ws/v1/connect",
  lastConnectedAt: 1_700_000_000_000,
  lastError: null,
}

const IDLE_PAIRING: HostOutboundPairingStatus = {
  state: "idle",
  hostName: null,
  hostKey: null,
  verificationCode: null,
  hostId: null,
  errorCode: null,
}

function createMemoryStorage(initial: Record<string, string> = {}): HostPoolSnapshotStorage {
  const map = new Map(Object.entries(initial))
  return {
    getItem: (key) => map.get(key) ?? null,
    setItem: (key, value) => map.set(key, value),
    removeItem: (key) => map.delete(key),
  }
}

function createStubConnection(): Connection {
  return {
    call: vi.fn().mockResolvedValue([]),
    attach: vi.fn(),
    detach: vi.fn(),
    onScheduleRunChange: () => () => undefined,
  } as unknown as Connection
}

describe("bindNativeHosts", () => {
  it("hydrates localBadgeColor, hosts, defaults, and pairing from Main on startup", async () => {
    const storage = createMemoryStorage({ "pigcode.hostPool.localColor": "amber" })
    const hostPool = new HostPool({
      localConnection: createStubConnection(),
      localStore: new AppStore(),
      localName: "My Mac",
      storage,
    })
    expect(hostPool.getSnapshot().localBadgeColor).toBe("amber")

    const listeners: {
      hosts?: (payload: { hosts: HostSummary[]; defaults: HostDefaults }) => void
      pairing?: (state: HostOutboundPairingStatus) => void
    } = {}
    const offHosts = vi.fn()
    const offPairing = vi.fn()

    const unbind = bindNativeHosts(
      {
        getState: async () => ({
          hosts: [NAS_HOST],
          defaults: { defaultTargetHostId: "nas-1" },
          pairing: { ...IDLE_PAIRING, state: "connecting", hostName: "Lab Box" },
          localBadgeColor: "rose",
        }),
        onHostsChanged: (listener) => {
          listeners.hosts = listener
          return offHosts
        },
        onPairingChanged: (listener) => {
          listeners.pairing = listener
          return offPairing
        },
      },
      hostPool,
    )

    await vi.waitFor(() => {
      expect(hostPool.getSnapshot().localBadgeColor).toBe("rose")
    })
    expect(hostPool.listHosts()[0]?.badgeColor).toBe("rose")
    expect(storage.getItem("pigcode.hostPool.localColor")).toBe("rose")
    expect(hostPool.listHosts().map((h) => h.id)).toEqual([HOST_LOCAL_ID, "nas-1"])
    expect(hostPool.getSnapshot().defaults).toEqual({ defaultTargetHostId: "nas-1" })
    expect(hostPool.getSnapshot().pairingState.state).toBe("connecting")

    listeners.hosts?.({
      hosts: [{ ...NAS_HOST, name: "Renamed NAS" }],
      defaults: { defaultTargetHostId: HOST_LOCAL_ID },
    })
    expect(hostPool.listHosts()[1]?.name).toBe("Renamed NAS")
    expect(hostPool.getSnapshot().defaults.defaultTargetHostId).toBe(HOST_LOCAL_ID)

    listeners.pairing?.(IDLE_PAIRING)
    expect(hostPool.getSnapshot().pairingState.state).toBe("idle")

    unbind()
    expect(offHosts).toHaveBeenCalledTimes(1)
    expect(offPairing).toHaveBeenCalledTimes(1)
  })

  it("keeps existing localBadgeColor when Main omits or returns an invalid color", async () => {
    const storage = createMemoryStorage({ "pigcode.hostPool.localColor": "violet" })
    const hostPool = new HostPool({
      localConnection: createStubConnection(),
      localStore: new AppStore(),
      storage,
    })

    const unbind = bindNativeHosts(
      {
        getState: async () => ({
          hosts: [],
          defaults: { defaultTargetHostId: HOST_LOCAL_ID },
          pairing: IDLE_PAIRING,
          localBadgeColor: "neon" as unknown as HostBadgeColor,
        }),
        onHostsChanged: () => () => undefined,
        onPairingChanged: () => () => undefined,
      },
      hostPool,
    )

    await Promise.resolve()
    await Promise.resolve()
    expect(hostPool.getSnapshot().localBadgeColor).toBe("violet")
    unbind()
  })
})
