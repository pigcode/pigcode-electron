/** M5 UI 交互验收：自动标题、命令面板、快捷键与右侧面板。 */
import { mkdirSync, rmSync } from "node:fs"
import { _electron as electron, expect, test } from "@playwright/test"
import { addProject, launchArgs } from "./projects"

/** 过滤 undefined，满足 Playwright env 的 string 值约束。 */
function launchEnv(): Record<string, string> {
  return Object.fromEntries(
    Object.entries(process.env).filter(
      (entry): entry is [string, string] => entry[1] !== undefined,
    ),
  )
}

test("polished shell: auto title, command palette and shortcuts", async () => {
  const projectRoot = "/tmp/pigcode-ui-polish"
  rmSync(projectRoot, { recursive: true, force: true })
  mkdirSync(projectRoot, { recursive: true })
  const app = await electron.launch({
    args: launchArgs(),
    env: { ...launchEnv(), PIGCODE_AGENT: "fake" },
  })
  try {
    const page = await app.firstWindow()
    await addProject(app, page, projectRoot)
    const project = page.locator(".proj-block").filter({ hasText: "pigcode-ui-polish" })
    await project.locator(".proj-add").click()

    await expect(page.locator(".tiptap")).toHaveAttribute("contenteditable", "true")
    await page.getByRole("textbox").fill("检查登录流程")
    await page.keyboard.press("Enter")
    await expect(page.locator(".msg-user").filter({ hasText: "检查登录流程" })).toBeVisible()

    // 第一条消息后自动命名线程，侧栏与线程头同步显示；线程头的标签栏只有主会话一个标签。
    await expect(page.locator(".sess-title").first()).toHaveText("检查登录流程")
    await expect(page.locator(".panel-top .title-text")).toHaveText("检查登录流程")
    await expect(page.locator(".panel-top").getByRole("tab")).toHaveText(["检查登录流程"])

    // ⌘K 打开命令面板；过滤后回车执行“显示或隐藏右侧面板”。
    await page.keyboard.press("Meta+k")
    await expect(page.locator(".palette")).toBeVisible()
    await page.locator(".palette input").fill("右侧面板")
    await page.keyboard.press("Enter")
    await expect(page.locator(".right-panel")).toBeVisible()
    await expect(page.getByLabel("打开一个面板")).toBeVisible()

    // ⌘J 再次收起右侧面板（只隐藏不卸载）；⌘B 收起侧栏。
    await page.keyboard.press("Meta+j")
    await expect(page.locator(".right-panel")).toBeHidden()
    await page.keyboard.press("Meta+b")
    await expect(page.locator(".app")).toHaveClass(/is-collapsed/)

    // 侧栏收起后：顶行按钮容器位于 workspace 之后且本身及间隙均为 no-drag，点击搜索与展开侧栏均可正常响应。
    const collapsedMetrics = await page.evaluate(() => {
      const workspace = document.querySelector(".workspace")
      const controls = document.querySelector(".window-controls")
      const gap = document.querySelector(".window-controls-gap")
      const spacer = document.querySelector(".panel-top .spacer")
      const readRegion = (el: Element | null) =>
        el
          ? getComputedStyle(el).getPropertyValue("app-region") ||
            getComputedStyle(el).getPropertyValue("-webkit-app-region")
          : ""
      return {
        controlsAfterWorkspace: Boolean(
          workspace &&
          controls &&
          workspace.compareDocumentPosition(controls) & Node.DOCUMENT_POSITION_FOLLOWING,
        ),
        controlsRegion: readRegion(controls),
        gapRegion: readRegion(gap),
        controlsRight: controls?.getBoundingClientRect().right ?? 0,
        spacerLeft: spacer?.getBoundingClientRect().left ?? 0,
      }
    })
    expect(collapsedMetrics.controlsAfterWorkspace).toBe(true)
    expect(collapsedMetrics.controlsRegion).toBe("no-drag")
    expect(collapsedMetrics.gapRegion).toBe("no-drag")
    expect(collapsedMetrics.controlsRight).toBeLessThanOrEqual(collapsedMetrics.spacerLeft)

    await page.locator(".window-controls").getByRole("button", { name: "搜索" }).click()
    await expect(page.locator(".palette")).toBeVisible()
    await expect(page.locator(".palette input")).toBeFocused()
    await page.keyboard.press("Escape")
    await expect(page.locator(".palette")).toBeHidden()

    await page.locator(".window-controls").getByRole("button", { name: "展开侧栏" }).click()
    await expect(page.locator(".app")).not.toHaveClass(/is-collapsed/)

    // 切到定时任务后再收起侧栏：隐藏的 chat-keep 不得暴露 drag 区域，左上角展开按钮仍可点击。
    await page.getByRole("button", { name: "定时任务" }).click()
    await page.locator(".window-controls").getByRole("button", { name: "收起侧栏" }).click()
    await expect(page.locator(".app")).toHaveClass(/is-collapsed/)
    const hiddenChatDrag = await page.evaluate(() => {
      const keep = document.querySelector(".chat-keep[data-hidden]")
      const spacer = keep?.querySelector(".panel-top .spacer") ?? null
      return {
        keepVisibility: keep ? getComputedStyle(keep).visibility : "",
        spacerRegion: spacer
          ? getComputedStyle(spacer).getPropertyValue("app-region") ||
            getComputedStyle(spacer).getPropertyValue("-webkit-app-region")
          : "",
      }
    })
    expect(hiddenChatDrag.keepVisibility).toBe("hidden")
    expect(hiddenChatDrag.spacerRegion).toBe("no-drag")
    await page.locator(".window-controls").getByRole("button", { name: "展开侧栏" }).click()
    await expect(page.locator(".app")).not.toHaveClass(/is-collapsed/)
  } finally {
    await app.close()
  }
})
