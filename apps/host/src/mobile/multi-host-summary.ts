/** 多主机手机端摘要汇聚：合并本机与在线远程主机的 mobile.summary，并受条数与 48 KiB 预算约束。 */
import {
  HOST_LOCAL_ID,
  mobileComputerSummaryResultSchema,
  mobileSummaryMaxItems,
  mobileSummaryMethods,
  type MobileComputerSummaryResult,
  type MobileHostDescriptor,
  type MobileSummaryCounts,
  type MobileSummaryItem,
  type RpcRequest,
} from "@pigcode/contracts"
import type { MobileComputerSummary } from "./computer-summary"
import type { PeerMobileProxySession } from "./local-host-proxy-router"

const SUMMARY_JSON_BUDGET_BYTES = 48 * 1024
const DEFAULT_REMOTE_SUMMARY_TIMEOUT_MS = 2_000

interface RankedMultiHostItem {
  rank: 0 | 1 | 2
  updatedMs: number
  hostId: string
  item: MobileSummaryItem
}

function itemRank(item: MobileSummaryItem): 0 | 1 | 2 {
  if (item.status === "waiting-approval") return 0
  if (item.status === "failed") return 1
  return 2
}

function toTimestampMs(iso: string): number {
  const ms = Date.parse(iso)
  return Number.isNaN(ms) ? 0 : ms
}

function tagSummaryItem(
  item: MobileSummaryItem,
  host: Pick<MobileHostDescriptor, "id" | "name" | "badgeColor">,
): RankedMultiHostItem {
  const tagged: MobileSummaryItem = {
    ...item,
    hostId: host.id,
    hostName: host.name,
    badgeColor: host.badgeColor,
  }
  return {
    rank: itemRank(tagged),
    updatedMs: toTimestampMs(tagged.updatedAt),
    hostId: host.id,
    item: tagged,
  }
}

async function fetchRemoteSummary(
  hostProxy: PeerMobileProxySession,
  host: MobileHostDescriptor,
  timeoutMs: number,
): Promise<{ host: MobileHostDescriptor; summary: MobileComputerSummaryResult } | null> {
  try {
    const raw = await hostProxy.callRemote(host.id, mobileSummaryMethods.summary, {}, { timeoutMs })
    const parsed = mobileComputerSummaryResultSchema.safeParse(raw)
    if (!parsed.success) return null
    return { host, summary: parsed.data }
  } catch {
    return null
  }
}

/** 汇聚本机与在线 `proxySupported` 远程主机的 `mobile.summary`；无远程主机时直接返回单机结果。 */
export async function dispatchMultiHostSummary(
  localSummary: MobileComputerSummary,
  hostProxy: PeerMobileProxySession,
  request: RpcRequest,
  remoteTimeoutMs = DEFAULT_REMOTE_SUMMARY_TIMEOUT_MS,
): Promise<MobileComputerSummaryResult> {
  const local = localSummary.dispatch(request)
  const catalog = hostProxy.listHosts()
  const remoteHosts = catalog.hosts.filter((host) => host.id !== HOST_LOCAL_ID)
  if (remoteHosts.length === 0) return local

  const localHost = catalog.hosts.find((host) => host.id === HOST_LOCAL_ID) ?? {
    id: HOST_LOCAL_ID,
    name: local.computerName,
    badgeColor: "blue" as const,
  }

  const eligibleRemotes = remoteHosts.filter(
    (host) => host.status === "connected" && host.proxySupported,
  )
  const fetched = await Promise.all(
    eligibleRemotes.map((host) => fetchRemoteSummary(hostProxy, host, remoteTimeoutMs)),
  )
  const remotes = fetched.filter(
    (entry): entry is { host: MobileHostDescriptor; summary: MobileComputerSummaryResult } =>
      entry !== null,
  )

  const counts: MobileSummaryCounts = { ...local.counts }
  const candidates: RankedMultiHostItem[] = local.items.map((item) =>
    tagSummaryItem(item, localHost),
  )
  let truncated = local.truncated

  for (const { host, summary } of remotes) {
    counts.attention += summary.counts.attention
    counts.error += summary.counts.error
    counts.unread += summary.counts.unread
    counts.working += summary.counts.working
    counts.total += summary.counts.total
    if (summary.truncated) truncated = true
    for (const item of summary.items) {
      candidates.push(tagSummaryItem(item, host))
    }
  }

  candidates.sort((a, b) => {
    if (a.rank !== b.rank) return a.rank - b.rank
    if (a.updatedMs !== b.updatedMs) return b.updatedMs - a.updatedMs
    if (a.hostId !== b.hostId) return a.hostId < b.hostId ? -1 : 1
    if (a.item.threadId !== b.item.threadId) return a.item.threadId < b.item.threadId ? -1 : 1
    return 0
  })

  const syncedAt = new Date().toISOString()
  let usedBytes = Buffer.byteLength(
    JSON.stringify({
      jsonrpc: "2.0",
      id: request.id,
      result: {
        computerId: local.computerId,
        computerName: local.computerName,
        syncedAt,
        counts,
        items: [],
        truncated: false,
      },
    }),
    "utf8",
  )

  const items: MobileSummaryItem[] = []
  for (const { item } of candidates) {
    if (items.length >= mobileSummaryMaxItems) {
      truncated = true
      break
    }
    const itemBytes = Buffer.byteLength(JSON.stringify(item), "utf8") + (items.length > 0 ? 1 : 0)
    if (usedBytes + itemBytes > SUMMARY_JSON_BUDGET_BYTES) {
      truncated = true
      break
    }
    items.push(item)
    usedBytes += itemBytes
  }

  return mobileComputerSummaryResultSchema.parse({
    computerId: local.computerId,
    computerName: local.computerName,
    syncedAt,
    counts,
    items,
    truncated,
  })
}
