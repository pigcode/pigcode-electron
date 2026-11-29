/** 定时任务输入区工作区栏内的「运行主机」选择/只读标识，以及下方一行主机调度提示（与新会话保持一致）。 */
import type { HostSummary, Schedule, ScheduleStatus } from "@pigcode/contracts"
import {
  HostBadge,
  HostPickerMenu,
  StatusDot,
  hostDisplayName,
  useLocale,
  type HostPickerOption,
  type StatusTone,
} from "@pigcode/ui-primitives"
import { STATUS_KEYS, fill, formatWhen } from "./schedule-format"

export function ScheduleHostControls({
  isEditing,
  hosts,
  hostOptions,
  targetHostId,
  scheduleHost,
  hostOffline,
  saving,
  onSelectHost,
  onAddHost,
}: {
  isEditing: boolean
  hosts?: readonly HostSummary[] | undefined
  hostOptions?: readonly HostPickerOption[] | undefined
  targetHostId?: string | undefined
  scheduleHost?: HostSummary | undefined
  hostOffline: boolean
  saving: boolean
  onSelectHost?: ((hostId: string) => void) | undefined
  onAddHost?: (() => void) | undefined
}) {
  if (!hosts || hosts.length === 0) return null

  if (!isEditing && targetHostId && onSelectHost) {
    return (
      <>
        <span className="draft-workspace-divider" aria-hidden="true" />
        <div className="composer-host-select">
          <HostPickerMenu
            hosts={hosts}
            value={targetHostId}
            options={hostOptions}
            side="top"
            onlineOnly
            disabled={saving}
            onChange={onSelectHost}
            onAddHost={onAddHost}
          />
        </div>
      </>
    )
  }

  if (isEditing && scheduleHost) {
    return (
      <>
        <span className="draft-workspace-divider" aria-hidden="true" />
        <HostBadge host={scheduleHost} showOffline={hostOffline} />
      </>
    )
  }

  return null
}

export function ScheduleStatusField({ schedule, tone }: { schedule: Schedule; tone: StatusTone }) {
  const { t, locale } = useLocale()
  const status: ScheduleStatus = schedule.status
  return (
    <div className="field">
      <span className="label">{t("schedules.field.status")}</span>
      <span className="schedule-status-chip" data-status={status}>
        <StatusDot tone={tone} />
        <span>{t(STATUS_KEYS[status])}</span>
        {status === "active" && schedule.nextRunAt ? (
          <span className="muted">
            {fill(t("schedules.nextRun"), {
              when: formatWhen(schedule.nextRunAt, locale, Date.now()),
            })}
          </span>
        ) : null}
        <span className="muted">
          {fill(t("schedules.runCount"), { count: String(schedule.runCount) })}
        </span>
      </span>
    </div>
  )
}

export function ScheduleHostHint({
  isEditing,
  hosts,
  targetHostId,
  projectCount,
}: {
  isEditing: boolean
  hosts?: readonly HostSummary[] | undefined
  targetHostId?: string | undefined
  projectCount: number
}) {
  const { t } = useLocale()
  if (isEditing || !hosts || hosts.length === 0 || !targetHostId) return null
  const active = hosts.find((h) => h.id === targetHostId) ?? hosts[0]
  const hostName = active ? hostDisplayName(active, t("hosts.localTag")) : ""
  if (!hostName) return null
  const emptyProjects = projectCount === 0
  return (
    <p className="host-field-hint" data-tone={emptyProjects ? "warn" : undefined}>
      {t(emptyProjects ? "hosts.noProjectsOnHost" : "hosts.storedOnHost").replace(
        "{host}",
        hostName,
      )}
    </p>
  )
}
