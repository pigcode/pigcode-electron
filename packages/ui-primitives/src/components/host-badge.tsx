/** 多主机图标、识别小圆点、静谧胶囊徽标与 Orca / Paseo 风格主机下拉选择器。 */
import { Check, ChevronDown, Laptop, Plus, Server } from "lucide-react"
import {
  HOST_LOCAL_ID,
  type HostBadgeColor,
  type HostKind,
  type HostSummary,
} from "@pigcode/contracts"
import { useLocale, type MessageKey } from "../locale/locale"
import { cn } from "./cn"
import { Menu } from "./menu"

export const HOST_COLOR_OPTIONS: readonly HostBadgeColor[] = [
  "blue",
  "green",
  "amber",
  "violet",
  "rose",
  "slate",
]

export function hostDisplayName(
  host: Pick<HostSummary, "id" | "name" | "kind">,
  localFallback: string,
): string {
  if (host.kind === "local" && (!host.name || host.name === "Local Host")) {
    return localFallback
  }
  return host.name || localFallback
}

export function HostIcon({ kind, className }: { kind: HostKind; className?: string | undefined }) {
  const Component = kind === "headless" ? Server : Laptop
  return <Component className={cn("ic", className)} aria-hidden="true" />
}

export function HostDot({
  color,
  offline = false,
  className,
}: {
  color: HostBadgeColor
  offline?: boolean | undefined
  className?: string | undefined
}) {
  return (
    <span
      className={cn("host-dot", className)}
      data-host-color={color}
      data-offline={offline ? "" : undefined}
      aria-hidden="true"
    />
  )
}

export function HostBadge({
  host,
  className,
  showOffline = false,
  compact = false,
}: {
  host: HostSummary
  className?: string | undefined
  showOffline?: boolean | undefined
  /** 紧凑模式（侧栏会话行）：本机固定显示简短的「本机」，悬停提示完整主机名。 */
  compact?: boolean | undefined
}) {
  const { t } = useLocale()
  const offline = host.status !== "connected"
  const fullName = hostDisplayName(host, t("hosts.localTag"))
  const label = compact && host.id === HOST_LOCAL_ID ? t("hosts.localTag") : fullName
  return (
    <span
      className={cn("host-chip", className)}
      data-host-color={host.badgeColor}
      data-offline={offline ? "" : undefined}
      title={offline ? `${fullName} · ${t("hosts.offlineBadge")}` : fullName}
    >
      <HostDot color={host.badgeColor} offline={offline} />
      <span className="truncate">{label}</span>
      {showOffline && offline ? <span>· {t("hosts.offlineBadge")}</span> : null}
    </span>
  )
}

/** 自定义主机下拉行（用于新会话中区分已配置目录主机与「设置目录」主机）。 */
export interface HostPickerOption {
  host: HostSummary
  ready?: boolean | undefined
  detail?: string | undefined
  meta?: string | undefined
  disabled?: boolean | undefined
  onAction?: (() => void) | undefined
}

function defaultHostMeta(host: HostSummary, t: (key: MessageKey) => string): string {
  if (host.status !== "connected") return t("hosts.offlineBadge")
  if (host.id === "local") return t("hosts.localTag")
  const channel = t(`settings.remoteHosts.channel.${host.channel}` as MessageKey)
  return host.latencyMs !== null ? `${channel} · ${host.latencyMs}ms` : channel
}

export function HostPickerMenu({
  hosts,
  value,
  onChange,
  options,
  onAddHost,
  variant = "chip",
  side = "bottom",
  onlineOnly = false,
  disabled = false,
  label,
  className,
}: {
  hosts: readonly HostSummary[]
  value: string
  onChange: (hostId: string) => void
  options?: readonly HostPickerOption[] | undefined
  onAddHost?: (() => void) | undefined
  variant?: "chip" | "field" | "sidebar" | undefined
  side?: "top" | "bottom" | undefined
  onlineOnly?: boolean | undefined
  disabled?: boolean | undefined
  label?: string | undefined
  className?: string | undefined
}) {
  const { t } = useLocale()
  const active = hosts.find((h) => h.id === value) ?? hosts[0]
  if (!active) return null
  const activeOffline = active.status !== "connected"
  const activeName = hostDisplayName(active, t("hosts.localTag"))
  const activeMeta = defaultHostMeta(active, t)

  const resolvedOptions: HostPickerOption[] =
    options && options.length > 0
      ? [...options]
      : hosts.map((host) => {
          const offline = host.status !== "connected"
          return {
            host,
            ready: true,
            meta: defaultHostMeta(host, t),
            disabled: onlineOnly && offline,
          }
        })

  const radioOptions = resolvedOptions.filter((opt) => !opt.onAction)
  const actionOptions = resolvedOptions.filter((opt) => Boolean(opt.onAction))

  const triggerClass =
    variant === "field"
      ? cn("input select-trigger host-picker-field", className)
      : variant === "sidebar"
        ? cn("host-picker-sidebar", className)
        : cn("chip-btn host-picker-chip", className)

  return (
    <Menu.Root>
      <Menu.Trigger
        type="button"
        className={triggerClass}
        data-size={variant === "field" ? "xl" : undefined}
        disabled={disabled}
        aria-label={label ?? t("hosts.targetHost")}
        title={label ?? t("hosts.targetHost")}
      >
        {variant === "sidebar" ? (
          <>
            <span className="host-picker-sidebar-dot">
              <HostDot color={active.badgeColor} offline={activeOffline} />
            </span>
            <span className="host-picker-name truncate">{activeName}</span>
            <ChevronDown className="ic host-picker-caret" aria-hidden="true" />
          </>
        ) : variant === "field" ? (
          <>
            <HostIcon kind={active.kind} className="host-picker-icon" />
            <HostDot color={active.badgeColor} offline={activeOffline} />
            <span className="host-picker-name truncate">{activeName}</span>
            <span className="host-picker-meta">{activeMeta}</span>
            <ChevronDown className="ic host-picker-caret" aria-hidden="true" />
          </>
        ) : (
          <>
            <HostIcon kind={active.kind} className="host-picker-icon" />
            <HostDot color={active.badgeColor} offline={activeOffline} />
            <span className="truncate">{activeName}</span>
            <ChevronDown className="ic chip-caret" aria-hidden="true" />
          </>
        )}
      </Menu.Trigger>
      <Menu.Portal>
        <Menu.Positioner side={side} align="start" sideOffset={6}>
          <Menu.Popup className="host-picker-menu">
            {radioOptions.length > 0 ? (
              <Menu.RadioGroup value={active.id} onValueChange={(nextId) => onChange(nextId)}>
                {radioOptions.map(({ host, detail, meta, disabled: itemDisabled }) => {
                  const offline = host.status !== "connected"
                  const name = hostDisplayName(host, t("hosts.localTag"))
                  return (
                    <Menu.RadioItem
                      key={host.id}
                      value={host.id}
                      disabled={itemDisabled}
                      closeOnClick
                    >
                      <HostIcon kind={host.kind} />
                      <span className="host-menu-main">
                        <span className="host-menu-title">
                          <HostDot color={host.badgeColor} offline={offline} />
                          <span className="truncate">{name}</span>
                        </span>
                        {detail ? <span className="menu-item-desc truncate">{detail}</span> : null}
                      </span>
                      {meta ? <span className="menu-meta">{meta}</span> : null}
                      <Menu.RadioItemIndicator className="menu-indicator">
                        <Check className="ic ic-sm check-mark" aria-hidden="true" />
                      </Menu.RadioItemIndicator>
                    </Menu.RadioItem>
                  )
                })}
              </Menu.RadioGroup>
            ) : null}
            {actionOptions.length > 0 ? (
              <>
                {radioOptions.length > 0 ? <Menu.Separator /> : null}
                {actionOptions.map(({ host, detail, meta, onAction, disabled: itemDisabled }) => {
                  const offline = host.status !== "connected"
                  const name = hostDisplayName(host, t("hosts.localTag"))
                  return (
                    <Menu.Item key={host.id} disabled={itemDisabled} onClick={() => onAction?.()}>
                      <HostIcon kind={host.kind} />
                      <span className="host-menu-main">
                        <span className="host-menu-title">
                          <HostDot color={host.badgeColor} offline={offline} />
                          <span className="truncate">{name}</span>
                        </span>
                        {detail ? <span className="menu-item-desc truncate">{detail}</span> : null}
                      </span>
                      {meta ? <span className="host-menu-action">{meta}</span> : null}
                    </Menu.Item>
                  )
                })}
              </>
            ) : null}
            {onAddHost ? (
              <>
                <Menu.Separator />
                <Menu.Item onClick={onAddHost}>
                  <Plus className="ic" aria-hidden="true" />
                  <span className="grow">{t("hosts.addHostMenu")}</span>
                </Menu.Item>
              </>
            ) : null}
          </Menu.Popup>
        </Menu.Positioner>
      </Menu.Portal>
    </Menu.Root>
  )
}
