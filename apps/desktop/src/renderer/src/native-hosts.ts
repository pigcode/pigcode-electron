/** Renderer 与 Electron Main `pigcodeNative.hosts` 桥接：启动同步本机色标与目录并监听变更。 */
import type { HostPool } from "@pigcode/client-runtime"
import { hostBadgeColorSchema } from "@pigcode/contracts"

export type NativeHostsBridge = NonNullable<NonNullable<Window["pigcodeNative"]>["hosts"]>

/** 将 Main 侧多主机初始状态（含 `localBadgeColor`）与后续推送同步到 Renderer `HostPool`。 */
export function bindNativeHosts(
  nativeHosts: Pick<NativeHostsBridge, "getState" | "onHostsChanged" | "onPairingChanged">,
  hostPool: HostPool,
): () => void {
  let active = true
  void nativeHosts
    .getState()
    .then(({ hosts, defaults, pairing, localBadgeColor }) => {
      if (!active) return
      const parsedColor = hostBadgeColorSchema.safeParse(localBadgeColor)
      if (parsedColor.success) hostPool.setLocalBadgeColor(parsedColor.data)
      hostPool.syncRemoteHosts(hosts, defaults)
      hostPool.setPairingState(pairing)
    })
    .catch(() => undefined)
  const offHosts = nativeHosts.onHostsChanged(({ hosts, defaults }) => {
    hostPool.syncRemoteHosts(hosts, defaults)
  })
  const offPairing = nativeHosts.onPairingChanged((pairing) => {
    hostPool.setPairingState(pairing)
  })
  return () => {
    active = false
    offHosts()
    offPairing()
  }
}
