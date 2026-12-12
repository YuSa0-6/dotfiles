/**
 * Focus view: Claude Code の `/focus` に近い表示にする。
 *
 * - hideThinkingBlock 時の "Thinking..." ラベルを消し、thinking を完全に非表示にする
 * - 折りたたみ時は codemode を非表示にし、他のツールは呼び出しの 1 行目だけにする
 *   ctrl+o (app.tools.expand) で展開すると各ツール本来の表示に戻る
 *
 * extension のツールは描画関数を外から差し替えられないため、
 * ToolExecutionComponent の prototype を差し替えて全ツールに効かせている。
 *
 * `/focus [on|off]` で切り替えられる。
 */

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { ToolExecutionComponent } from "@earendil-works/pi-coding-agent";
import { Container } from "@earendil-works/pi-tui";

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

	// 呼び出しだけを隠すと背景と余白が残るため、行全体を描画しない
	const origRender = proto.render;
	proto.render = function (width: number) {
		if (state.focus && !this.expanded && this.toolName === "codemode") return [];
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
