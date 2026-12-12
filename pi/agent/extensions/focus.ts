/**
 * Focus view: Claude Code の `/focus` に近い表示にする。
 *
 * - hideThinkingBlock 時の "Thinking..." ラベルを消し、thinking を完全に非表示にする
 * - 折りたたみ時は codemode を隠し、連続する bash は件数、他のツールは呼び出しの 1 行目だけを表示する
 *   ctrl+o (app.tools.expand) で展開すると各ツール本来の表示に戻る
 *
 * extension のツールは描画関数を外から差し替えられないため、
 * ToolExecutionComponent の prototype を差し替えて全ツールに効かせている。
 *
 * `/focus [on|off]` で切り替えられる。
 */

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { AssistantMessageComponent, ToolExecutionComponent } from "@earendil-works/pi-coding-agent";
import { Container, truncateToWidth } from "@earendil-works/pi-tui";

type ShellGroup = { count: number; failed: number; running: number };
const shellGroups = new WeakMap<ToolExecutionComponent, ShellGroup | null>();

class FirstLine extends Container {
	constructor(readonly inner: any) {
		super();
	}
	render(width: number): string[] {
		return this.inner.render(width).slice(0, 1);
	}
	invalidate(): void {
		this.inner.invalidate?.();
	}
}

class HiddenResult extends Container {}

// /reload や /new で extension は読み込み直されるが prototype の差し替えは残るので、状態はプロセスで 1 つにする
const state: { focus: boolean; patched: boolean } = ((globalThis as any).__piFocusView ??= { focus: true, patched: false });

function patchToolRendering() {
	const proto = (ToolExecutionComponent as any)?.prototype;
	if (!proto || state.patched) return;
	state.patched = true;

	// 履歴の再描画や展開でも件数がずれないよう、実行イベントではなく表示順でまとめる。
	const renderContainer = Container.prototype.render;
	Container.prototype.render = function (width: number) {
		if (state.focus && this.constructor === Container) groupShellCommands(this.children, width);
		return renderContainer.call(this, width);
	};

	// 呼び出しだけを隠すと背景と余白が残るため、行全体を描画しない
	const origRender = proto.render;
	proto.render = function (width: number) {
		if (state.focus && !this.expanded) {
			if (this.toolName === "codemode") return [];
			if (this.toolName === "bash") {
				const group = shellGroups.get(this);
				if (group === null) return [];
				if (group) return renderShellSummary(group, width);
			}
		}
		return origRender.call(this, width);
	};

	// renderer は context.lastComponent を自分の返した component として再利用するので、差し替えた component は渡さない
	const origContext = proto.getRenderContext;
	proto.getRenderContext = function (lastComponent: any) {
		const last =
			lastComponent instanceof FirstLine ? lastComponent.inner : lastComponent instanceof HiddenResult ? undefined : lastComponent;
		return origContext.call(this, last);
	};

	const origCall = proto.getCallRenderer;
	proto.getCallRenderer = function () {
		const renderer = origCall.call(this);
		if (!state.focus || this.expanded) return renderer;
		return (args: any, theme: any, context: any) => {
			const component = renderer
				? renderer(args, theme, context)
				: this.createCallFallback();
			return new FirstLine(component);
		};
	};

	const origResult = proto.getResultRenderer;
	proto.getResultRenderer = function () {
		if (!state.focus || this.expanded) return origResult.call(this);
		return () => new HiddenResult();
	};

	// 描画定義を持たないツール用の表示
	const origFormat = proto.formatToolExecution;
	proto.formatToolExecution = function () {
		if (!state.focus || this.expanded) return origFormat.call(this);
		return origFormat.call(this).split("\n")[0];
	};
}

function groupShellCommands(children: Container["children"], width: number) {
	let group: ShellGroup | undefined;
	for (const child of children) {
		if (child instanceof ToolExecutionComponent) {
			const tool = child as any;
			if (!tool.expanded && tool.toolName === "codemode") continue;
			if (!tool.expanded && tool.toolName === "bash") {
				if (group) {
					shellGroups.set(child, null);
				} else {
					group = { count: 0, failed: 0, running: 0 };
					shellGroups.set(child, group);
				}
				group.count++;
				if (tool.isPartial) group.running++;
				else if (tool.result?.isError) group.failed++;
				continue;
			}
		}
		// ツール呼び出しだけの応答や非表示の thinking は会話の区切りにしない。
		if (group && child instanceof AssistantMessageComponent && child.render(width).length === 0) continue;
		group = undefined;
	}
}

function renderShellSummary({ count, failed, running }: ShellGroup, width: number) {
	const activity = running ? "Running" : "Ran";
	const summary = `${activity} ${count} shell command${count === 1 ? "" : "s"}`;
	const status = failed ? ` (${failed} failed)` : "";
	return ["", truncateToWidth(`  ${summary}${status}`, width)];
}

export default function (pi: ExtensionAPI) {
	patchToolRendering();

	const apply = (ctx: ExtensionContext) => {
		if (state.focus) ctx.ui.setHiddenThinkingLabel("");
		else ctx.ui.setHiddenThinkingLabel();
	};

	pi.on("session_start", async (_event, ctx) => apply(ctx));

	pi.registerCommand("focus", {
		description: "Focus view (thinking とツール出力を隠す) を切り替える: /focus [on|off]",
		handler: async (args, ctx) => {
			const arg = args.trim();
			state.focus = arg === "on" ? true : arg === "off" ? false : !state.focus;
			apply(ctx);
			ctx.ui.notify(`Focus view ${state.focus ? "enabled" : "disabled"}`);
		},
	});
}
