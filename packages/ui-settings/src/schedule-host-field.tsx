/** 定时任务编辑器里的「执行主机」选择与只读标识字段（参考 Orca：单机也常驻显示并支持直接添加主机）。 */
import type { HostSummary } from "@pigcode/contracts"
import { HostBadge, HostPickerMenu, hostDisplayName, useLocale } from "@pigcode/ui-primitives"

export function ScheduleHostField({
  isEditing,
  hosts,
  targetHostId,
  scheduleHost,
  projectCount,
  hostOffline,
  saving,
  onSelectHost,
  onAddHost,
}: {
  isEditing: boolean
  hosts?: readonly HostSummary[] | undefined
  targetHostId?: string | undefined
  scheduleHost?: HostSummary | undefined
  projectCount?: number | undefined
  hostOffline: boolean
  saving: boolean
  onSelectHost?: ((hostId: string) => void) | undefined
  onAddHost?: (() => void) | undefined
}) {
  const { t } = useLocale()
  if (!hosts || hosts.length === 0) return null

  if (!isEditing && targetHostId && onSelectHost) {
    const active = hosts.find((h) => h.id === targetHostId) ?? hosts[0]
    const hostName = active ? hostDisplayName(active, t("hosts.localTag")) : ""
    const emptyProjects = projectCount === 0
    return (
      <div className="field">
        <span className="label">{t("hosts.targetHost")}</span>
        <HostPickerMenu
          hosts={hosts}
          value={targetHostId}
          variant="field"
          onlineOnly
          disabled={saving}
          onChange={onSelectHost}
          onAddHost={onAddHost}
        />
        {hostName ? (
          <p className="host-field-hint" data-tone={emptyProjects ? "warn" : undefined}>
            {t(emptyProjects ? "hosts.noProjectsOnHost" : "hosts.storedOnHost").replace(
              "{host}",
              hostName,
            )}
          </p>
        ) : null}
      </div>
    )
  }

  if (isEditing && scheduleHost) {
    return (
      <div className="field">
        <span className="label">{t("hosts.targetHost")}</span>
        <div>
          <HostBadge host={scheduleHost} showOffline={hostOffline} />
        </div>
      </div>
    )
  }

  return null
}
