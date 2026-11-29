import { describe, expect, it } from "vitest"
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  DESKTOP_MOBILE_PROXY_MAX_SESSIONS,
  MOBILE_HOSTS_PROXY_FEATURE,
  desktopMobileProxyCloseReasonSchema,
  desktopMobileProxyMessageSchema,
  desktopWelcomeSchema,
  hostToMainBridgeMessageSchema,
  mainToHostBridgeMessageSchema,
  mobileFeatures,
  mobileHostDescriptorSchema,
  mobileHostEventNotificationSchema,
  mobileHostIdSchema,
  mobileHostRpcParamsSchema,
  mobileHostSnapshotParamsSchema,
  mobileHostSnapshotResultSchema,
  mobileHostsChangedSchema,
  mobileHostsListParamsSchema,
  mobileHostsListResultSchema,
  mobileHostsMethods,
  mobileHostsSubscribeParamsSchema,
  mobileHostsSubscribeResultSchema,
  mobileProxyCloseCodeSchema,
  mobileSummaryItemSchema,
  remoteHostsFileSchema,
} from "./index"

describe("mobile multi-host proxy contracts", () => {
  const validDeviceId = "a".repeat(64)
  const validNow = "2026-11-29T16:00:00.000Z"

  const localDescriptor = {
    id: "local",
    name: "MacBook Pro",
    kind: "local" as const,
    badgeColor: "blue" as const,
    status: "connected" as const,
    proxySupported: true,
    lastConnectedAt: null,
  }

  const remoteDescriptor = {
    id: "0123456789abcdef",
    name: "Home Linux NAS",
    kind: "headless" as const,
    badgeColor: "green" as const,
    status: "connected" as const,
    proxySupported: true,
    lastConnectedAt: 1_800_000_000_000,
  }

  const validReminder = {
    version: 1,
    eventId: "evt_1",
    threadId: "th_1",
    kind: "approval" as const,
  }

  const validSnapshot = {
    hostId: remoteDescriptor.id,
    projects: [{ id: "pr_1", name: "Pigcode" }],
    threads: [
      {
        id: "th_1",
        projectId: "pr_1",
        title: "修复多主机代理",
        updatedAt: validNow,
        archived: false,
        pinned: true,
        status: "waiting-approval" as const,
        unread: true,
        agentName: "Claude",
        pendingKind: "approval" as const,
      },
    ],
    syncedAt: 1_800_000_000_000,
  }

  it("declares hosts.proxy within the mobile hello feature budget and exposes constants", () => {
    expect(MOBILE_HOSTS_PROXY_FEATURE).toBe("hosts.proxy")
    expect(DESKTOP_MOBILE_PROXY_FEATURE).toBe("mobile.proxy")
    expect(DESKTOP_MOBILE_PROXY_MAX_SESSIONS).toBe(16)
    expect(mobileFeatures).toContain(MOBILE_HOSTS_PROXY_FEATURE)
    expect(mobileFeatures.length).toBeLessThanOrEqual(32)
    expect(mobileHostsMethods).toEqual({
      list: "hosts.list",
      subscribe: "hosts.subscribe",
      changed: "hosts.changed",
      snapshot: "hosts.snapshot",
      rpc: "host.rpc",
      event: "host.event",
    })
  })

  it("validates mobileHostDescriptorSchema strictly and rejects extra fields", () => {
    expect(mobileHostIdSchema.safeParse("local").success).toBe(true)
    expect(mobileHostIdSchema.safeParse("").success).toBe(false)
    expect(mobileHostIdSchema.safeParse("x".repeat(65)).success).toBe(false)

    expect(mobileHostDescriptorSchema.parse(localDescriptor)).toEqual(localDescriptor)
    expect(mobileHostDescriptorSchema.parse(remoteDescriptor)).toEqual(remoteDescriptor)
    expect(
      mobileHostDescriptorSchema.safeParse({ ...remoteDescriptor, extraField: "unexpected" })
        .success,
    ).toBe(false)
    expect(
      mobileHostDescriptorSchema.safeParse({ ...remoteDescriptor, name: "n".repeat(81) }).success,
    ).toBe(false)
    expect(
      mobileHostDescriptorSchema.safeParse({ ...remoteDescriptor, lastConnectedAt: 12.5 }).success,
    ).toBe(false)
  })

  it("validates hosts.list, hosts.subscribe, hosts.changed, and hosts.snapshot schemas", () => {
    expect(mobileHostsListParamsSchema.safeParse({}).success).toBe(true)
    expect(mobileHostsListParamsSchema.safeParse({ extra: 1 }).success).toBe(false)
    expect(mobileHostsSubscribeParamsSchema.safeParse({}).success).toBe(true)
    expect(mobileHostsSubscribeParamsSchema.safeParse({ extra: 1 }).success).toBe(false)
    expect(mobileHostsSubscribeResultSchema.safeParse({}).success).toBe(true)
    expect(mobileHostsSubscribeResultSchema.safeParse({ extra: 1 }).success).toBe(false)

    const catalog = {
      defaultTargetHostId: "local",
      hosts: [localDescriptor, remoteDescriptor],
    }
    expect(mobileHostsListResultSchema.parse(catalog)).toEqual(catalog)
    expect(mobileHostsChangedSchema.parse(catalog)).toEqual(catalog)
    expect(
      mobileHostsListResultSchema.safeParse({
        defaultTargetHostId: "local",
        hosts: Array.from({ length: 65 }, (_, i) => ({ ...remoteDescriptor, id: `host_${i}` })),
      }).success,
    ).toBe(false)

    expect(mobileHostSnapshotParamsSchema.parse({ hostId: remoteDescriptor.id })).toEqual({
      hostId: remoteDescriptor.id,
    })
    expect(
      mobileHostSnapshotParamsSchema.safeParse({ hostId: remoteDescriptor.id, extra: true })
        .success,
    ).toBe(false)

    expect(mobileHostSnapshotResultSchema.parse(validSnapshot)).toEqual(validSnapshot)
    expect(
      mobileHostSnapshotResultSchema.parse({
        hostId: remoteDescriptor.id,
        projects: [],
        threads: [],
        syncedAt: null,
      }).syncedAt,
    ).toBeNull()
    expect(
      mobileHostSnapshotResultSchema.safeParse({ ...validSnapshot, extra: true }).success,
    ).toBe(false)
  })

  it("validates host.rpc and host.event envelopes", () => {
    expect(
      mobileHostRpcParamsSchema.parse({ hostId: remoteDescriptor.id, method: "project.list" }),
    ).toEqual({
      hostId: remoteDescriptor.id,
      method: "project.list",
      params: {},
    })

    const rpcWithParams = {
      hostId: remoteDescriptor.id,
      method: "thread.list",
      params: { offset: 0, limit: 20 },
    }
    expect(mobileHostRpcParamsSchema.parse(rpcWithParams)).toEqual(rpcWithParams)
    expect(
      mobileHostRpcParamsSchema.safeParse({ hostId: remoteDescriptor.id, method: "" }).success,
    ).toBe(false)
    expect(
      mobileHostRpcParamsSchema.safeParse({ hostId: remoteDescriptor.id, method: "m".repeat(129) })
        .success,
    ).toBe(false)
    expect(
      mobileHostRpcParamsSchema.safeParse({
        hostId: remoteDescriptor.id,
        method: "project.list",
        extra: true,
      }).success,
    ).toBe(false)

    const event = { hostId: remoteDescriptor.id, method: "sidebar.changed", params: {} }
    expect(mobileHostEventNotificationSchema.parse(event)).toEqual(event)
    expect(
      mobileHostEventNotificationSchema.safeParse({
        hostId: remoteDescriptor.id,
        method: "sidebar.changed",
      }).success,
    ).toBe(false)
    expect(mobileHostEventNotificationSchema.safeParse({ ...event, extra: 1 }).success).toBe(false)
  })

  it("validates close codes, close reasons, and desktop.mobileProxy.* control frames", () => {
    for (const code of [
      "HOST_OFFLINE",
      "HOST_NOT_FOUND",
      "HOST_UPDATE_REQUIRED",
      "HOST_BUSY",
      "CLOSED",
    ]) {
      expect(mobileProxyCloseCodeSchema.parse(code)).toBe(code)
    }
    expect(mobileProxyCloseCodeSchema.safeParse("UNKNOWN").success).toBe(false)

    for (const reason of ["closed", "limit-exceeded", "unauthorized"]) {
      expect(desktopMobileProxyCloseReasonSchema.parse(reason)).toBe(reason)
    }
    expect(desktopMobileProxyCloseReasonSchema.safeParse("other").success).toBe(false)

    const validMessages = [
      {
        type: "desktop.mobileProxy.open",
        proxyId: "proxy_1",
        deviceId: validDeviceId,
        deviceName: "iPhone 16 Pro",
        features: ["sidebar.read", "timeline.read"],
      },
      { type: "desktop.mobileProxy.opened", proxyId: "proxy_1", features: ["sidebar.read"] },
      {
        type: "desktop.mobileProxy.frame",
        proxyId: "proxy_1",
        message: { jsonrpc: "2.0", id: "1", method: "project.list", params: {} },
      },
      { type: "desktop.mobileProxy.close", proxyId: "proxy_1" },
      { type: "desktop.mobileProxy.closed", proxyId: "proxy_1", reason: "limit-exceeded" },
      { type: "desktop.reminder", reminder: validReminder },
    ]
    for (const msg of validMessages) {
      expect(desktopMobileProxyMessageSchema.parse(msg)).toEqual(msg)
    }

    expect(
      desktopMobileProxyMessageSchema.safeParse({
        type: "desktop.mobileProxy.open",
        proxyId: "proxy_1",
        deviceId: "not-a-hex-fingerprint",
        deviceName: "iPhone",
        features: [],
      }).success,
    ).toBe(false)
    expect(
      desktopMobileProxyMessageSchema.safeParse({
        type: "desktop.mobileProxy.open",
        proxyId: "proxy_1",
        deviceId: validDeviceId,
        deviceName: "",
        features: [],
      }).success,
    ).toBe(false)
    expect(
      desktopMobileProxyMessageSchema.safeParse({
        type: "desktop.mobileProxy.open",
        proxyId: "proxy_1",
        deviceId: validDeviceId,
        deviceName: "iPhone",
        features: Array.from({ length: 33 }, (_, i) => `f${i}`),
      }).success,
    ).toBe(false)
    expect(
      desktopMobileProxyMessageSchema.safeParse({
        type: "desktop.mobileProxy.close",
        proxyId: "proxy_1",
        extra: true,
      }).success,
    ).toBe(false)
  })

  it("validates Main <-> Host bridge message schemas", () => {
    const mainToHostMessages = [
      {
        type: "catalog.sync",
        defaultTargetHostId: "local",
        localBadgeColor: "amber",
        remoteHosts: [remoteDescriptor],
      },
      { type: "snapshot.reply", requestId: "req_1", snapshot: validSnapshot },
      { type: "proxy.opened", proxyId: "proxy_1", features: ["sidebar.read"] },
      {
        type: "proxy.frame",
        proxyId: "proxy_1",
        message: { jsonrpc: "2.0", id: "1", result: [] },
      },
      { type: "proxy.closed", proxyId: "proxy_1", code: "HOST_UPDATE_REQUIRED" },
      { type: "host.reminder", hostId: remoteDescriptor.id, reminder: validReminder },
    ]
    for (const msg of mainToHostMessages) {
      expect(mainToHostBridgeMessageSchema.parse(msg)).toEqual(msg)
    }

    expect(
      mainToHostBridgeMessageSchema.safeParse({
        type: "snapshot.reply",
        requestId: "",
        snapshot: validSnapshot,
      }).success,
    ).toBe(false)
    expect(
      mainToHostBridgeMessageSchema.safeParse({
        type: "proxy.closed",
        proxyId: "proxy_1",
        code: "NOT_A_CODE",
      }).success,
    ).toBe(false)

    const hostToMainMessages = [
      {
        type: "proxy.open",
        proxyId: "proxy_1",
        hostId: remoteDescriptor.id,
        deviceId: validDeviceId,
        deviceName: "iPhone 16 Pro",
        features: ["sidebar.read"],
      },
      {
        type: "proxy.frame",
        proxyId: "proxy_1",
        message: { jsonrpc: "2.0", id: "1", method: "thread.list", params: {} },
      },
      { type: "proxy.close", proxyId: "proxy_1" },
      { type: "snapshot.get", requestId: "req_2", hostId: remoteDescriptor.id },
    ]
    for (const msg of hostToMainMessages) {
      expect(hostToMainBridgeMessageSchema.parse(msg)).toEqual(msg)
    }

    expect(
      hostToMainBridgeMessageSchema.safeParse({
        type: "snapshot.get",
        requestId: "r".repeat(129),
        hostId: remoteDescriptor.id,
      }).success,
    ).toBe(false)
    expect(
      hostToMainBridgeMessageSchema.safeParse({
        type: "proxy.open",
        proxyId: "proxy_1",
        hostId: remoteDescriptor.id,
        deviceId: "bad",
        deviceName: "iPhone",
        features: [],
      }).success,
    ).toBe(false)
  })

  it("validates desktopWelcomeSchema features, remoteHostsFileSchema localBadgeColor, and mobileSummaryItemSchema host fields", () => {
    const baseWelcome = {
      type: "desktop.welcome" as const,
      version: 1,
      hostKey: "A".repeat(43),
      hostName: "Home Linux NAS",
    }
    expect(desktopWelcomeSchema.parse(baseWelcome)).toEqual(baseWelcome)
    expect(
      desktopWelcomeSchema.parse({ ...baseWelcome, features: [DESKTOP_MOBILE_PROXY_FEATURE] }),
    ).toEqual({ ...baseWelcome, features: ["mobile.proxy"] })
    expect(
      desktopWelcomeSchema.safeParse({
        ...baseWelcome,
        features: Array.from({ length: 33 }, (_, i) => `f${i}`),
      }).success,
    ).toBe(false)

    expect(remoteHostsFileSchema.parse({}).localBadgeColor).toBe("blue")
    expect(remoteHostsFileSchema.parse({ localBadgeColor: "rose" }).localBadgeColor).toBe("rose")
    expect(remoteHostsFileSchema.safeParse({ localBadgeColor: "neon" }).success).toBe(false)

    const baseSummaryItem = {
      threadId: "th_1",
      projectId: "pr_1",
      projectName: "Pigcode",
      title: "跨主机任务",
      updatedAt: validNow,
      status: "completed" as const,
      unread: true,
      pinned: false,
    }
    expect(mobileSummaryItemSchema.parse(baseSummaryItem)).toEqual(baseSummaryItem)
    expect(
      mobileSummaryItemSchema.parse({
        ...baseSummaryItem,
        hostId: remoteDescriptor.id,
        hostName: remoteDescriptor.name,
        badgeColor: "violet",
      }),
    ).toEqual({
      ...baseSummaryItem,
      hostId: remoteDescriptor.id,
      hostName: remoteDescriptor.name,
      badgeColor: "violet",
    })
    expect(mobileSummaryItemSchema.safeParse({ ...baseSummaryItem, hostId: "" }).success).toBe(
      false,
    )
    expect(
      mobileSummaryItemSchema.safeParse({ ...baseSummaryItem, hostName: "h".repeat(81) }).success,
    ).toBe(false)
    expect(
      mobileSummaryItemSchema.safeParse({ ...baseSummaryItem, badgeColor: "invalid" }).success,
    ).toBe(false)
  })
})
