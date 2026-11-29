/** 手机端经由桌面主机汇聚多主机的协议契约：目录、离线快照、路由信封与三段代理控制帧。 */
import { z } from "zod"
import { hostReminderSchema } from "./mobile-reminders"
import { mobileProjectListResultSchema, mobileThreadListResultSchema } from "./mobile-sidebar"
import { hostBadgeColorSchema, hostConnectionStatusSchema, hostKindSchema } from "./remote-hosts"

export const MOBILE_HOSTS_PROXY_FEATURE = "hosts.proxy" as const
export const DESKTOP_MOBILE_PROXY_FEATURE = "mobile.proxy" as const
export const DESKTOP_MOBILE_PROXY_MAX_SESSIONS = 16

export const mobileHostsMethods = {
  list: "hosts.list",
  subscribe: "hosts.subscribe",
  changed: "hosts.changed",
  snapshot: "hosts.snapshot",
  rpc: "host.rpc",
  event: "host.event",
} as const

export type MobileHostsMethod = (typeof mobileHostsMethods)[keyof typeof mobileHostsMethods]

export const mobileHostIdSchema = z.string().min(1).max(64)

const mobileHostNameSchema = z.string().min(1).max(80)
const mobileHostMethodSchema = z.string().min(1).max(128)
const proxyIdSchema = z.string().min(1).max(128)
const requestIdSchema = z.string().min(1).max(128)
const deviceIdSchema = z.string().regex(/^[0-9a-f]{64}$/)
const deviceNameSchema = z.string().min(1).max(80)
const featureListSchema = z.array(z.string().max(80)).max(32)

export const mobileHostDescriptorSchema = z.strictObject({
  id: mobileHostIdSchema,
  name: mobileHostNameSchema,
  kind: hostKindSchema,
  badgeColor: hostBadgeColorSchema,
  status: hostConnectionStatusSchema,
  proxySupported: z.boolean(),
  lastConnectedAt: z.number().int().nullable(),
})
export type MobileHostDescriptor = z.infer<typeof mobileHostDescriptorSchema>

export const mobileHostsListParamsSchema = z.strictObject({})
export const mobileHostsSubscribeParamsSchema = z.strictObject({})
export const mobileHostsSubscribeResultSchema = z.strictObject({})

export const mobileHostsListResultSchema = z.strictObject({
  defaultTargetHostId: mobileHostIdSchema,
  hosts: z.array(mobileHostDescriptorSchema).max(64),
})
export type MobileHostsListResult = z.infer<typeof mobileHostsListResultSchema>

export const mobileHostsChangedSchema = mobileHostsListResultSchema

export const mobileHostSnapshotParamsSchema = z.strictObject({
  hostId: mobileHostIdSchema,
})

export const mobileHostSnapshotResultSchema = z.strictObject({
  hostId: mobileHostIdSchema,
  projects: mobileProjectListResultSchema,
  threads: mobileThreadListResultSchema,
  syncedAt: z.number().int().nullable(),
})
export type MobileHostSnapshotResult = z.infer<typeof mobileHostSnapshotResultSchema>

export const mobileHostRpcParamsSchema = z.strictObject({
  hostId: mobileHostIdSchema,
  method: mobileHostMethodSchema,
  params: z.record(z.string(), z.unknown()).default({}),
})
export type MobileHostRpcParams = z.infer<typeof mobileHostRpcParamsSchema>

export const mobileHostEventNotificationSchema = z.strictObject({
  hostId: mobileHostIdSchema,
  method: mobileHostMethodSchema,
  params: z.record(z.string(), z.unknown()),
})
export type MobileHostEventNotification = z.infer<typeof mobileHostEventNotificationSchema>

export const mobileProxyCloseCodeSchema = z.enum([
  "HOST_OFFLINE",
  "HOST_NOT_FOUND",
  "HOST_UPDATE_REQUIRED",
  "HOST_BUSY",
  "CLOSED",
])
export type MobileProxyCloseCode = z.infer<typeof mobileProxyCloseCodeSchema>

export const desktopMobileProxyCloseReasonSchema = z.enum([
  "closed",
  "limit-exceeded",
  "unauthorized",
])
export type DesktopMobileProxyCloseReason = z.infer<typeof desktopMobileProxyCloseReasonSchema>

export const desktopMobileProxyMessageSchema = z.discriminatedUnion("type", [
  z.strictObject({
    type: z.literal("desktop.mobileProxy.open"),
    proxyId: proxyIdSchema,
    deviceId: deviceIdSchema,
    deviceName: deviceNameSchema,
    features: featureListSchema,
  }),
  z.strictObject({
    type: z.literal("desktop.mobileProxy.opened"),
    proxyId: proxyIdSchema,
    features: featureListSchema,
  }),
  z.strictObject({
    type: z.literal("desktop.mobileProxy.frame"),
    proxyId: proxyIdSchema,
    message: z.unknown(),
  }),
  z.strictObject({
    type: z.literal("desktop.mobileProxy.close"),
    proxyId: proxyIdSchema,
  }),
  z.strictObject({
    type: z.literal("desktop.mobileProxy.closed"),
    proxyId: proxyIdSchema,
    reason: desktopMobileProxyCloseReasonSchema,
  }),
  z.strictObject({
    type: z.literal("desktop.reminder"),
    reminder: hostReminderSchema,
  }),
])
export type DesktopMobileProxyMessage = z.infer<typeof desktopMobileProxyMessageSchema>

export const mainToHostBridgeMessageSchema = z.discriminatedUnion("type", [
  z.strictObject({
    type: z.literal("catalog.sync"),
    defaultTargetHostId: mobileHostIdSchema,
    localBadgeColor: hostBadgeColorSchema,
    remoteHosts: z.array(mobileHostDescriptorSchema).max(64),
  }),
  z.strictObject({
    type: z.literal("snapshot.reply"),
    requestId: requestIdSchema,
    snapshot: mobileHostSnapshotResultSchema,
  }),
  z.strictObject({
    type: z.literal("proxy.opened"),
    proxyId: proxyIdSchema,
    features: featureListSchema,
  }),
  z.strictObject({
    type: z.literal("proxy.frame"),
    proxyId: proxyIdSchema,
    message: z.unknown(),
  }),
  z.strictObject({
    type: z.literal("proxy.closed"),
    proxyId: proxyIdSchema,
    code: mobileProxyCloseCodeSchema,
  }),
  z.strictObject({
    type: z.literal("host.reminder"),
    hostId: mobileHostIdSchema,
    reminder: hostReminderSchema,
  }),
])
export type MainToHostBridgeMessage = z.infer<typeof mainToHostBridgeMessageSchema>

export const hostToMainBridgeMessageSchema = z.discriminatedUnion("type", [
  z.strictObject({
    type: z.literal("proxy.open"),
    proxyId: proxyIdSchema,
    hostId: mobileHostIdSchema,
    deviceId: deviceIdSchema,
    deviceName: deviceNameSchema,
    features: featureListSchema,
  }),
  z.strictObject({
    type: z.literal("proxy.frame"),
    proxyId: proxyIdSchema,
    message: z.unknown(),
  }),
  z.strictObject({
    type: z.literal("proxy.close"),
    proxyId: proxyIdSchema,
  }),
  z.strictObject({
    type: z.literal("snapshot.get"),
    requestId: requestIdSchema,
    hostId: mobileHostIdSchema,
  }),
])
export type HostToMainBridgeMessage = z.infer<typeof hostToMainBridgeMessageSchema>
