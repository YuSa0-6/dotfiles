import { type ExtensionAPI, type ExtensionContext, ToolExecutionComponent } from "@earendil-works/pi-coding-agent";

// /reload と /new をまたいで保持するのはユーザーの表示設定だけ。
const view = ((globalThis as typeof globalThis & { __piFocusView?: { focus: boolean } }).__piFocusView ??= { focus: true });

const activities = new Map([
	["read", "Reading files"],
	["edit", "Editing files"],
	["write", "Writing files"],
	["grep", "Searching files"],
	["find", "Finding files"],
	["ls", "Listing files"],
	["bash", "Running shell commands"],
	["powershell", "Running shell commands"],
	["codemode", "Running script"],
	["ask_user", "Waiting for input"],
]);

export default function focus(pi: ExtensionAPI) {
	const active = new Map<string, string>();
	const proto = ToolExecutionComponent.prototype;
	const render = proto.render;

	// registerToolRenderer の外で描画される画像や余白も、折りたたみ時だけ隠す。
	function renderTool(this: ToolExecutionComponent, width: number) {
		if (view.focus && this["expanded"] === false) return [];
		return render.call(this, width);
	}

	function clearActivity(ctx: ExtensionContext) {
		if (!active.size) return;
		active.clear();
		ctx.ui.setWorkingMessage();
	}

	pi.on("session_start", (_event, ctx) => {
		if (!ctx.hasUI) return;
		proto.render = renderTool;
		if (view.focus) ctx.ui.setHiddenThinkingLabel("");
	});

	pi.on("session_shutdown", (_event, ctx) => {
		clearActivity(ctx);
		if (proto.render === renderTool) proto.render = render;
	});

	pi.on("tool_execution_start", ({ toolCallId, toolName }, ctx) => {
		if (!ctx.hasUI || !view.focus) return;
		const label = activities.get(toolName) ?? (toolName.startsWith("mcp__") ? "Calling MCP" : "Running tool");
		active.set(toolCallId, label);
		ctx.ui.setWorkingMessage(label);
	});

	pi.on("tool_execution_end", ({ toolCallId }, ctx) => {
		if (active.delete(toolCallId)) ctx.ui.setWorkingMessage([...active.values()].at(-1));
	});

	pi.on("agent_end", (_event, ctx) => clearActivity(ctx));

	pi.registerCommand("focus", {
		description: "ツール実行を作業中の1行にまとめる: /focus [on|off]",
		handler: async (args, ctx) => {
			const arg = args.trim();
			view.focus = arg === "on" ? true : arg === "off" ? false : !view.focus;
			if (!view.focus) clearActivity(ctx);
			ctx.ui.setHiddenThinkingLabel(view.focus ? "" : undefined);
			ctx.ui.notify(`Focus view ${view.focus ? "enabled" : "disabled"}`);
		},
	});
}
