import { createHash, randomUUID } from "node:crypto"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { mobileAttachmentMethods } from "@pigcode/contracts"
import { Context } from "cordis"
import { expect } from "vitest"
import { FakeAgentDriver } from "../agents/fake"
import { apply as agents } from "../agents/registry"
import { MemoryTransport } from "../rpc/memory-transport"
import { ThreadFeed } from "../rpc/thread-feed"
import { apply as attachments } from "../services/attachments"
import { apply as projects } from "../services/projects"
import { apply as sessions } from "../services/sessions"
import { apply as settings } from "../services/settings"
import { apply as storage } from "../services/storage"
import { apply as threads } from "../services/threads"
import { createProxiedMobileDeviceAccess } from "./mobile-device-access"
import { noiseKeyPair } from "./noise"
import { PairedDevices } from "./paired-devices"
import { MobileSidebarRpc } from "./sidebar-rpc"

function makePng(totalBytes = 128): Buffer {
  const buf = Buffer.alloc(Math.max(33, totalBytes))
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0)
  buf.writeUInt32BE(13, 8)
  buf.write("IHDR", 12, "ascii")
  buf.writeUInt32BE(64, 16)
  buf.writeUInt32BE(64, 20)
  return buf
}

export function savePeer(
  devices: PairedDevices,
  role: "desktop" | "mobile",
  publicKey: string,
): void {
  devices.save({
    role,
    publicKey,
    name: role === "desktop" ? "MacBook Pro" : "iPhone",
    platform: role === "desktop" ? "macos" : "ios",
    lastConnectedAt: Date.now(),
  })
}

export async function withPairedDevices<T>(
  fn: (ctx: Context, devices: PairedDevices) => Promise<T> | T,
): Promise<T> {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-access-"))
  const ctx = new Context()
  try {
    await ctx.plugin(settings, { path: join(dir, "settings.json") })
    return await fn(ctx, new PairedDevices(ctx.settings))
  } finally {
    await ctx.fiber.dispose()
    rmSync(dir, { recursive: true, force: true })
  }
}

export async function createProxiedRpcFixture(mobileDeviceId = "b".repeat(64)) {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-access-rpc-"))
  const ctx = new Context()
  const receivedInputs: Array<{ text: string; attachmentsCount: number }> = []
  const gates = new Map<string, Promise<void>>()
  const releases = new Map<string, () => void>()

  class ControlledFakeDriver extends FakeAgentDriver {
    override readonly features = { ...new FakeAgentDriver().features, images: true }

    override async send(
      session: Parameters<FakeAgentDriver["send"]>[0],
      input: Parameters<FakeAgentDriver["send"]>[1],
      runtime: Parameters<FakeAgentDriver["send"]>[2],
    ) {
      receivedInputs.push({ text: input.text, attachmentsCount: input.attachments?.length ?? 0 })
      const gate = gates.get(input.text)
      if (gate) {
        await Promise.race([
          gate,
          new Promise<void>((resolve) => {
            if (runtime.signal.aborted) resolve()
            else runtime.signal.addEventListener("abort", () => resolve(), { once: true })
          }),
        ])
        if (runtime.signal.aborted) return
      }
      await super.send(session, input, runtime)
    }
  }

  await ctx.plugin(storage, { path: ":memory:" })
  await ctx.plugin(settings, { path: join(dir, "settings.json") })
  await ctx.plugin(attachments, { attachmentsDir: join(dir, "attachments") })
  await ctx.plugin(projects)
  await ctx.plugin(threads)
  await ctx.plugin(sessions)
  await ctx.plugin(agents)
  ctx.agents.register(new ControlledFakeDriver())

  const project = ctx.projects.add("/tmp/pigcode-proxied-project", "远程项目")
  const thread = ctx.threads.create(project.id, "远程会话", "fake")
  const devices = new PairedDevices(ctx.settings)
  const desktopKey = noiseKeyPair().publicKey.toString("base64url")
  savePeer(devices, "desktop", desktopKey)

  let proxyClosed = false
  const access = createProxiedMobileDeviceAccess(devices, {
    desktopPublicKey: desktopKey,
    mobileDeviceId,
    isClosed: () => proxyClosed,
  })
  const wire = new MemoryTransport({ skip: ["sidebar.changed", "timeline.event"] })
  const rpc = new MobileSidebarRpc(ctx, new ThreadFeed(ctx), wire.host, devices, {
    computerKey: Buffer.alloc(32, 9),
    computerName: "远程主机 B",
    deviceKey: access.receiptOwnerKey,
    access,
    features: [
      "sidebar.read",
      "sidebar.write",
      "connection.status",
      "computer.summary",
      "run.write",
      "queue.write",
      "request.write",
      "draft.write",
      "composer.attachments",
    ],
    relayRevision: () => undefined,
  })
  rpc.start()

  const call = async (method: string, params: Record<string, unknown> = {}) => {
    const id = randomUUID()
    wire.client.send({ jsonrpc: "2.0", id, method, params })
    const reply = await wire.client.next()
    expect(reply).toMatchObject({ id, jsonrpc: "2.0" })
    return reply as { result?: unknown; error?: { code: string; retryable: boolean } }
  }

  const uploadPng = async (fileName = "shot.png") => {
    const png = makePng()
    const uploadId = randomUUID()
    const sha256 = createHash("sha256").update(png).digest("hex")
    expect(
      await call(mobileAttachmentMethods.uploadStart, {
        uploadId,
        mimeType: "image/png",
        fileName,
        totalBytes: png.length,
        sha256,
      }),
    ).toMatchObject({ result: { uploadId } })
    expect(
      await call(mobileAttachmentMethods.uploadChunk, {
        uploadId,
        offset: 0,
        dataBase64: png.toString("base64"),
      }),
    ).toMatchObject({ result: { uploadId, receivedBytes: png.length } })
    const done = (await call(mobileAttachmentMethods.uploadFinish, { uploadId })) as {
      result: { attachment: { id: string } }
    }
    return done.result.attachment.id
  }

  return {
    ctx,
    devices,
    desktopKey,
    mobileDeviceId,
    access,
    project,
    thread,
    receivedInputs,
    call,
    uploadPng,
    pairDesktop: () => savePeer(devices, "desktop", desktopKey),
    setClosed: (closed: boolean) => {
      proxyClosed = closed
    },
    blockText: (text: string) => {
      gates.set(
        text,
        new Promise<void>((resolve) => {
          releases.set(text, resolve)
        }),
      )
      return () => releases.get(text)?.()
    },
    dispose: async () => {
      for (const release of releases.values()) release()
      rpc.stop()
      await ctx.fiber.dispose()
      rmSync(dir, { recursive: true, force: true })
    },
  }
}
