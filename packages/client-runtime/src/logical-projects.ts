/** 跨主机逻辑项目聚合：按归一化名称把分布在多台主机上的同名项目归并为一个可跨机运行的逻辑项目。 */
import { HOST_LOCAL_ID, type HostSummary, type Project } from "@pigcode/contracts"

export interface HostProjectBinding {
  host: HostSummary
  project: Project
}

export interface LogicalProjectGroup {
  /** 逻辑项目标识（归一化项目名），供侧栏合并与新会话跨机选型复用。 */
  key: string
  /** 显示名称（优先取本机或首个在线主机的项目名）。 */
  name: string
  /** 默认落点绑定（优先本机，其次首个在线主机，再次首个绑定）。 */
  primary: HostProjectBinding
  /** 按 hostId 索引的各主机实际 checkout。 */
  bindings: Record<string, HostProjectBinding>
  /** 有序主机列表（与 HostPool 顺序一致）。 */
  hosts: HostSummary[]
}

export function normalizeLogicalProjectKey(name: string): string {
  return name.trim().toLowerCase()
}

export function groupLogicalProjects(
  entries: readonly HostProjectBinding[],
): LogicalProjectGroup[] {
  const groups = new Map<string, LogicalProjectGroup>()
  const ordered: LogicalProjectGroup[] = []

  for (const entry of entries) {
    const key = normalizeLogicalProjectKey(entry.project.name) || entry.project.id
    let group = groups.get(key)
    if (!group) {
      group = {
        key,
        name: entry.project.name,
        primary: entry,
        bindings: { [entry.host.id]: entry },
        hosts: [entry.host],
      }
      groups.set(key, group)
      ordered.push(group)
      continue
    }

    if (!group.bindings[entry.host.id]) {
      group.bindings[entry.host.id] = entry
      group.hosts.push(entry.host)
    }

    // 主落点优先选本机，其次优先选在线主机。
    const currentIsLocal = group.primary.host.id === HOST_LOCAL_ID
    const nextIsLocal = entry.host.id === HOST_LOCAL_ID
    const currentOnline = group.primary.host.status === "connected"
    const nextOnline = entry.host.status === "connected"
    if (nextIsLocal || (!currentIsLocal && !currentOnline && nextOnline)) {
      group.primary = entry
      group.name = entry.project.name
    }
  }

  return ordered
}
