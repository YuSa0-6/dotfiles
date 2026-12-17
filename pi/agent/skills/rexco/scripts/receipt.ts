import { randomBytes } from "node:crypto";
import { chmodSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { getKeybindings } from "@earendil-works/pi-tui";

type Pending = { id: string; prompt: string; socket: Socket };

export default function (pi: ExtensionAPI) {
  const dir = process.env.REXCO_RECEIPT_DIR;
  if (!dir) return;
  delete process.env.REXCO_RECEIPT_DIR;
  const endpoint = join(dir, "receipt-endpoint.json");
  const token = randomBytes(32).toString("hex");
  let pending: Pending | undefined;
  let terminalInputUncertain = false;
  let server: ReturnType<typeof createServer> | undefined;

  pi.on("session_start", (_event, ctx) => {
    if (ctx.mode !== "tui" || !process.stdin.isTTY || !process.stdout.isTTY) return;
    ctx.ui.onTerminalInput((data) => {
      if (!getKeybindings().matches(data, "tui.input.submit") || editorText(ctx) !== "") {
        terminalInputUncertain = true;
      }
      return undefined;
    });
    server = createServer((socket) => receive(socket, ctx));
    server.listen(0, "127.0.0.1", () => {
      const address = server?.address();
      if (!address || typeof address === "string") return;
      const tmp = `${endpoint}.${process.pid}`;
      writeFileSync(tmp, JSON.stringify({ port: address.port, token }), { mode: 0o600 });
      chmodSync(tmp, 0o600);
      renameSync(tmp, endpoint);
    });
  });

  pi.on("before_agent_start", (event) => {
    if (pending && event.messageType === "user" && event.prompt === pending.prompt) {
      pending.socket.end(JSON.stringify({ id: pending.id, status: "received" }) + "\n");
      pending = undefined;
    }
  });

  pi.on("session_shutdown", () => {
    server?.close();
    try { unlinkSync(endpoint); } catch {}
  });

  function receive(socket: Socket, ctx: ExtensionContext) {
    let input = "";
    socket.setEncoding("utf8");
    socket.setTimeout(15000, () => socket.destroy());
    socket.on("error", () => {});
    socket.on("data", (chunk: string) => {
      input += chunk;
      if (input.length > 65536) return socket.destroy();
      if (!input.includes("\n")) return;
      socket.removeAllListeners("data");
      let request: unknown;
      try { request = JSON.parse(input.slice(0, input.indexOf("\n"))); } catch { return socket.destroy(); }
      if (!request || typeof request !== "object" || !("token" in request) || request.token !== token ||
          !("id" in request) || typeof request.id !== "string" || !/^reply-[0-9a-f]{32}$/.test(request.id) ||
          !("text" in request) || typeof request.text !== "string" || !request.text) return socket.destroy();
      const reject = (status: string) => socket.end(JSON.stringify({ id: request.id, status }) + "\n");
      if (pending || !ctx.isIdle() || ctx.hasPendingMessages()) return reject("busy");
      const editor = terminalInputUncertain ? undefined : editorText(ctx);
      if (typeof editor !== "string") return reject("unknown-editor");
      if (editor.length !== 0) return reject("draft");
      const prompt = `[rexco ${request.id}] ${request.text}`;
      pending = { id: request.id, prompt, socket };
      try { pi.sendUserMessage(prompt); } catch { pending = undefined; socket.destroy(); }
    });
  }
}

function editorText(ctx: ExtensionContext) {
  try {
    if (!ctx.ui.getEditorComponent()) return ctx.ui.getEditorText();
  } catch {
    return undefined;
  }
}
