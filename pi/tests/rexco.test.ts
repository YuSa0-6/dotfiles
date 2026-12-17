import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { test, type TestContext } from "node:test";
import { setImmediate as tick } from "node:timers/promises";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { attention } from "../agent/extensions/rexco/attention.ts";
import { watchRexco } from "../agent/extensions/rexco/rexco.ts";

function fixture(t: TestContext) {
	t.mock.timers.enable({ apis: ["setTimeout"] });
	const hooks = new EventEmitter();
	const messages: string[] = [];
	const branch: unknown[] = [];
	const state = { draft: "", session: "test", status: "WORKING 1", reads: 0, code: 0 };
	let input!: () => void;
	let start!: (id: string, args: { task: string; block: string }) => Promise<unknown>;
	const ctx = {
		cwd: process.cwd(), hasUI: true, isIdle: () => true, hasPendingMessages: () => false,
		sessionManager: { getSessionId: () => state.session, getBranch: () => branch },
		ui: { getEditorText: () => state.draft, getEditorComponent: () => undefined,
			onTerminalInput(fn: () => void) { input = fn; return () => {}; } },
	} as unknown as ExtensionContext;
	const pi = {
		on: hooks.on.bind(hooks),
		appendEntry(customType: string, data: unknown) { branch.push({ type: "custom", customType, data }); },
		registerTool(tool: { name: string; execute: typeof start }) { assert.equal(tool.name, "watch_rexco"); start = tool.execute; },
		sendMessage(message: { content: string; display: boolean }, options: unknown) {
			assert.equal(message.display, false);
			assert.deepEqual(options, { triggerTurn: true, deliverAs: "followUp" });
			messages.push(message.content);
			branch.push({ type: "custom_message", ...message });
		},
		async exec(command: string, args: string[]) {
			assert.equal(command, "/bin/sh");
			assert.deepEqual(args.slice(1), ["observe", "test", "b1"]);
			state.reads++;
			return { code: state.code, stdout: state.status };
		},
	} as unknown as ExtensionAPI;
	const inbox = attention(pi, ctx);
	const watches = watchRexco(pi, ctx, inbox, "parent");
	t.after(() => { watches.clear(); inbox.stop(); });
	return { state, messages, hooks, watches, branch, input: () => input(), start: () => start("id", { task: "test", block: "b1" }),
		async advance(ms = 5000) { t.mock.timers.tick(ms); await tick(); t.mock.timers.tick(100); await tick(); } };
}

test("作業中と完了は起動せず、同じ判断依頼は一度だけ届ける", async t => {
	const { state, start, advance, messages } = fixture(t);
	await start(); await start();
	assert.equal(state.reads, 1);
	await advance();
	assert.equal(messages.length, 0);
	state.status = "NEEDS_DECISION 2";
	await advance(); await advance();
	assert.equal(messages.length, 1);
	assert.match(messages[0], /NEEDS_DECISION 2/);
	state.status = "DONE 3";
	await advance(); const reads = state.reads; await advance();
	assert.equal(state.reads, reads);
	assert.equal(messages.length, 1);
});

test("会話の実行中・質問中・下書き中は保留し、解消済みの依頼は捨てる", async t => {
	const { state, hooks, start, advance, messages, input } = fixture(t);
	hooks.emit("agent_start");
	state.status = "BLOCKED 1";
	await start(); await advance();
	hooks.emit("ui_prompt_start"); hooks.emit("agent_settled", { aborted: false }); await advance();
	state.draft = "draft"; hooks.emit("ui_prompt_end"); await advance();
	state.status = "UNKNOWN -"; await advance();
	assert.equal(messages.length, 0);
	state.draft = ""; input(); await advance(100);
	assert.equal(messages.length, 1);
	assert.doesNotMatch(messages[0], /BLOCKED/);
	assert.match(messages[0], /UNKNOWN/);
});

test("監視不能を通知し、無効な出力は会話に入れない", async t => {
	const { state, start, advance, messages } = fixture(t);
	await start(); state.status = "unexpected-data";
	await advance(); await advance(); assert.equal(messages.length, 0);
	await advance(); await advance(); assert.equal(messages.length, 1);
	assert.match(messages[0], /監視不能/);
	assert.doesNotMatch(messages[0], /unexpected-data/);
});

test("セッションが変われば保留中の異常を送らない", async t => {
	const { state, start, advance, messages } = fixture(t);
	state.status = "EXITED -"; await start(); state.session = "other";
	await advance(); assert.deepEqual(messages, []);
});

test("下書きを消す直前に担当が回収された場合は古い通知を送らない", async t => {
	const { state, start, advance, messages, input } = fixture(t);
	state.status = "EXITED -";
	state.draft = "draft";
	await start(); await advance(100);
	state.code = 4; state.draft = "";
	input(); await advance(100);
	assert.equal(messages.length, 0);
});

test("監視復元の読み取り中にブランチが切り替わっても旧ブランチに通知しない", async t => {
	const { state, start, branch, watches, advance, messages } = fixture(t);
	await start();
	state.status = "BLOCKED 2";
	watches.restore();
	branch.length = 0;
	watches.restore();
	await advance();
	assert.equal(branch.length, 0);
	assert.equal(messages.length, 0);
});

test("再読み込み後は現ブランチだけを復元し、通知済みの同じ rev は送らない", async t => {
	const { state, messages, branch, watches, start, advance } = fixture(t);
	state.status = "NEEDS_DECISION 1";
	await Promise.all([start(), start()]);
	await advance(100);
	assert.equal(messages.length, 1);
	assert.equal(branch.length, 2);
	watches.restore(); await advance();
	assert.equal(messages.length, 1);
	const saved = branch.splice(0);
	watches.restore();
	state.status = "NEEDS_DECISION 2";
	await advance();
	assert.equal(messages.length, 1);
	branch.push(...saved);
	watches.restore(); await advance();
	assert.equal(messages.length, 2);
	assert.match(messages[1], /NEEDS_DECISION 2/);
});

test("未通知の保留は復元し、不一致・回収済みの担当を監視不能として扱わない", async t => {
	const { state, messages, watches, start, advance } = fixture(t);
	state.status = "BLOCKED 1"; state.draft = "draft";
	await start(); await advance();
	state.draft = ""; watches.restore(); await advance();
	assert.equal(messages.length, 1);
	state.code = 4; watches.restore();
	await advance(); await advance(); await advance();
	assert.equal(watches.runs.size, 0);
	assert.equal(messages.length, 1);
	await assert.rejects(start(), /起動元/);
});
