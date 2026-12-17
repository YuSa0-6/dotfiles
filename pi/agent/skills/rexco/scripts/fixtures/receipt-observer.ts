import { appendFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { matchesKey } from "@earendil-works/pi-tui";

export default function (pi: ExtensionAPI) {
  const dir = process.env.REXCO_TEST_DIR ?? process.env.REXCO_RECEIPT_DIR!;
  pi.registerProvider("receipt-fixture", {
    baseUrl: "http://127.0.0.1:1/v1",
    apiKey: "fixture",
    api: "openai-completions",
    models: [{ id: "fixture", name: "fixture", reasoning: false, input: ["text"], contextWindow: 4096, maxTokens: 128, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } }],
  });
  pi.registerCommand("fixture-dialog", {
    description: "Open a dummy input dialog",
    handler: async (_args, ctx) => { await ctx.ui.input("Dummy dialog"); },
  });
  pi.on("session_start", (_event, ctx) => {
    if (process.env.REXCO_TEST_EDITOR === "prefilled") ctx.ui.setEditorText("human-dummy-draft");
    if (process.env.REXCO_TEST_EDITOR === "custom") ctx.ui.setEditorComponent((tui, theme, keys) => new CustomEditor(tui, theme, keys));
    if (process.env.REXCO_TEST_CONSUME === "1") {
      ctx.ui.onTerminalInput((data) => {
        if (data.includes("human-dummy-draft")) {
          ctx.ui.setWidget("fixture-draft", ["human-dummy-draft"]);
          return { consume: true };
        }
      });
    }
    ctx.ui.onTerminalInput((data) => {
      if (matchesKey(data, "super+enter")) writeFileSync(join(dir, "cmd-enter"), "received");
      return undefined;
    });
    writeFileSync(join(dir, "ready"), "ready");
  });
  pi.on("input", (event) => {
    if (event.text.endsWith("/brief.md を読み、書かれた指示に従ってください。")) {
      writeFileSync(join(dir, "brief-received"), "received");
      return { action: "handled" };
    }
    appendFileSync(join(dir, "inputs"), JSON.stringify(event.text) + "\n");
    if (process.env.REXCO_TEST_STOP === "1") process.exit(73);
    if (process.env.REXCO_TEST_INPUT === "handled") return { action: "handled" };
    if (process.env.REXCO_TEST_INPUT === "transformed") return { action: "transform", text: event.text + " altered" };
  });
  pi.on("before_agent_start", (event) => {
    if (event.messageType === "user") appendFileSync(join(dir, "started"), JSON.stringify(event.prompt) + "\n");
  });
}
