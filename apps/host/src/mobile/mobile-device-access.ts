import type { QueueDeviceSource } from "../storage/queued-message-store"
import { pairedDeviceId, type PairedDevices } from "./paired-devices"

/** 统一封装直连手机与桌面代理手机子会话的权限校验、回执归属与队列来源。 */
export interface MobileDeviceAccess {
  readonly receiptOwnerKey: string
  readonly actorId: string
  isAuthorized(): boolean
  runAuthorization(): () => boolean
  queueSource(): QueueDeviceSource | undefined
}

export function createDirectMobileDeviceAccess(
  devices: PairedDevices,
  deviceKey: string,
): MobileDeviceAccess {
  return {
    receiptOwnerKey: deviceKey,
    actorId: `device:${pairedDeviceId(deviceKey)}`,
    isAuthorized: () => Boolean(devices.find(deviceKey)),
    runAuthorization: () => devices.runAuthorization(deviceKey),
    queueSource: () => devices.queueSource(deviceKey),
  }
}

export function proxiedReceiptOwnerPrefix(desktopPublicKey: string): string {
  return `proxy:${pairedDeviceId(desktopPublicKey)}:`
}

export function matchesRevokedOwnerKey(ownerKey: string, revokedPublicKey: string): boolean {
  return (
    ownerKey === revokedPublicKey ||
    ownerKey.startsWith(proxiedReceiptOwnerPrefix(revokedPublicKey))
  )
}

export function createProxiedMobileDeviceAccess(
  devices: PairedDevices,
  opts: {
    desktopPublicKey: string
    mobileDeviceId: string
    isClosed: () => boolean
  },
): MobileDeviceAccess {
  return {
    receiptOwnerKey: `${proxiedReceiptOwnerPrefix(opts.desktopPublicKey)}${opts.mobileDeviceId}`,
    actorId: `device:${opts.mobileDeviceId}`,
    isAuthorized: () => !opts.isClosed() && Boolean(devices.find(opts.desktopPublicKey)),
    runAuthorization: () => {
      if (opts.isClosed()) return () => false
      const desktopPermit = devices.runAuthorization(opts.desktopPublicKey)
      return () => !opts.isClosed() && desktopPermit()
    },
    queueSource: () => (opts.isClosed() ? undefined : devices.queueSource(opts.desktopPublicKey)),
  }
}
