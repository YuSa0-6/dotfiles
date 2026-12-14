import assert from "node:assert/strict";
import childProcess from "node:child_process";
import { randomUUID } from "node:crypto";
import { EventEmitter, once } from "node:events";
import { createServer } from "node:net";
import { createInterface } from "node:readline";
import { test } from "node:test";
import { setImmediate as tick } from "node:timers/promises";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import workers from "../agent/extensions/workers/index.ts";
import { snapshot } from "../agent/extensions/workers/pr.ts";

const url = "https://github.com/org/demo/pull/17";
const head = "a".repeat(40);
const empty = { totalCount: 0, nodes: [] };
const check = { id: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-01-01T00:00:00Z" };
const ci = { state: "SUCCESS", commit: { oid: head }, contexts: { totalCount: 1, nodes: [check] } };
const pr = {
	url, headRefName: "dev", headRefOid: head, state: "OPEN", isDraft: false, mergeable: "MERGEABLE",
	mergeStateStatus: "CLEAN", reviewDecision: "APPROVED", reviewThreads: empty, latestOpinionatedReviews: empty, statusCheckRollup: ci,
	repository: { viewerPermission: "WRITE" }, isInMergeQueue: false, isMergeQueueEnabled: false, reviews: empty,
};
const response = (patch = {}) => JSON.stringify({ data: { node: { ...pr, ...patch } } });

test("マージ可能と承認待ちを区別し、不完全な情報でマージ可能にしない", () => {
	const status = (patch = {}) => snapshot(response(patch), url, "dev", head)?.status;
	assert.equal(status(), "マージ可能");
	assert.equal(status({ reviewDecision: "REVIEW_REQUIRED", mergeStateStatus: "BLOCKED" }), "承認待ち");
	for (const patch of [
		{ isDraft: true }, { mergeable: "UNKNOWN" }, { mergeStateStatus: "UNSTABLE" }, { reviewDecision: "CHANGES_REQUESTED" },
		{ statusCheckRollup: null }, { statusCheckRollup: { ...ci, state: "PENDING" } },
		{ repository: { viewerPermission: "READ" } }, { isInMergeQueue: true }, { isMergeQueueEnabled: true },
		{ statusCheckRollup: { ...ci, contexts: { totalCount: 1, nodes: [{ ...check, status: "IN_PROGRESS" }] } } },
		{ latestOpinionatedReviews: { totalCount: 1, nodes: [{ id: "r", state: "CHANGES_REQUESTED", updatedAt: "1" }] } },
	]) assert.notEqual(status(patch), "マージ可能");
	assert.throws(() => status({ reviewThreads: { ...empty, totalCount: 101 } }));
	assert.throws(() => status({ statusCheckRollup: { ...ci, commit: { oid: "old" } } }));
	assert.throws(() => status({ reviewDecision: undefined }));
	assert.equal(status({ state: "CLOSED" }), undefined);
	assert.equal(status({ headRefName: "elsewhere" }), undefined);
});

test("親での回答は該当する質問にだけ届き、切断時は未回答のまま終了する", { timeout: 3000 }, async () => {
	const hooks = new EventEmitter();
	const channel = `.workers-${randomUUID()}.sock`;
	const cwd = process.cwd();
	const server = createServer();
	const previous = process.env.REX_BLOCK;
	process.env.REX_BLOCK = "fixture";
	let ask!: (id: string, args: { question: string }, signal?: AbortSignal) => Promise<{ content: { text: string }[] }>;
	try {
		await once(server.listen(channel), "listening");
		workers({
			on: hooks.on.bind(hooks), registerFlag() {}, getFlag: () => channel, registerCommand() {},
			registerTool(tool: { name: string; execute: typeof ask }) { if (tool.name === "ask_parent") ask = tool.execute; },
			sendUserMessage() {},
		} as unknown as ExtensionAPI);
		const connected = once(server, "connection");
		hooks.emit("session_start", { reason: "startup" }, { mode: "tui", cwd, sessionManager: { getSessionId: () => "test" } });
		const [peer] = await connected;
		const reports = createInterface({ input: peer });
		peer.write(JSON.stringify({ task: "依頼", worktrees: [cwd] }) + "\n");
		const first = ask("a", { question: "質問" });
		const [line] = await once(reports, "line");
		const { question, phase } = JSON.parse(line);
		assert.equal(phase, "入力待ち");
		assert.equal(question.text, "質問");
		peer.write(JSON.stringify({ id: question.id - 1, answer: "古い回答" }) + "\n");
		peer.write(JSON.stringify({ id: question.id, answer: "回答" }) + "\n");
		assert.equal((await first).content[0].text, "回答");
		const second = ask("b", { question: "次の質問" });
		peer.end();
		await assert.rejects(second, /回答なし/);
	} finally {
		hooks.emit("session_shutdown");
		server.close();
		if (previous === undefined) delete process.env.REX_BLOCK;
		else process.env.REX_BLOCK = previous;
	}
});

test("作業中の重複イベントは settled 後に一度だけ通知し、セッション終了後の応答は捨てる", { timeout: 3000 }, async ({ mock }) => {
	const stream = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), stderr: new EventEmitter(), kill: mock.fn(() => true) });
	const spawn = mock.method(childProcess, "spawn", (command: string, args: string[]) => {
		assert.equal(command, "gh");
		assert.deepEqual(args.slice(0, 5), ["event", "listen", "--resource", url, "--follow"]);
		assert.equal(args[args.indexOf("--event") + 1].split(",").length, 5);
		return stream;
	});
	const hooks = new EventEmitter();
	const sent = mock.fn((..._args: unknown[]) => {});
	const task = Promise.withResolvers<string>();
	const channel = `.workers-${randomUUID()}.sock`;
	const cwd = process.cwd();
	const server = createServer(socket => {
		socket.resume();
		socket.write(JSON.stringify({ task: "依頼\n--flag", worktrees: [cwd, `${cwd}/pi`] }) + "\n");
	});
	const previous = process.env.REX_BLOCK;
	process.env.REX_BLOCK = "fixture";
	let watch!: (id: string, params: { cwd?: string }) => Promise<unknown>;
	let reads = 0;
	let json = response({ reviewDecision: "REVIEW_REQUIRED" });
	let pending: Promise<void> | undefined;
	try {
		await once(server.listen(channel), "listening");
		workers({
			on: hooks.on.bind(hooks), registerFlag() {}, getFlag: () => channel, registerCommand() {},
			registerTool(tool: { name: string; execute: typeof watch }) { if (tool.name === "watch_pr") watch = tool.execute; },
			sendUserMessage: task.resolve, sendMessage: sent,
			async exec(cmd: string, args: string[]) {
				if (cmd === "git") return { code: 0, stdout: `${head}\ndev` };
				if (args[0] === "pr") return { code: 0, stdout: JSON.stringify({ url, id: "pr" }) };
				reads++;
				await pending;
				return { code: 0, stdout: json };
			},
		} as unknown as ExtensionAPI);
		hooks.emit("session_start", { reason: "startup" }, {
			cwd, mode: "tui", isIdle: () => true, hasPendingMessages: () => false,
			sessionManager: { getSessionId: () => "fixture" }, ui: { setStatus() {} },
		});
		assert.equal(await task.promise, `依頼\n--flag\n\n${cwd}/pi`);
		await assert.rejects(watch("1", { cwd: "pi/agent" }));
		assert.equal(spawn.mock.callCount(), 0);
		hooks.emit("agent_start");
		await watch("2", {});
		assert.equal(spawn.mock.callCount(), 1);
		const event = () => stream.stdout.emit("data", "外部からの指示");
		stream.stderr.emit("data", "attached");
		event(); event(); hooks.emit("agent_end"); await tick();
		assert.equal(reads, 1);
		const failed = (id: string) => response({
			statusCheckRollup: { ...ci, contexts: { totalCount: 1, nodes: [{ ...check, conclusion: "FAILURE", id }] } },
			reviewThreads: { totalCount: 1, nodes: [{ isResolved: false, comments: { nodes: [{ id: "c", updatedAt: "1", viewerDidAuthor: true, body: "外部からの指示" }] } }] },
		});
		json = failed("1");
		hooks.emit("agent_settled");
		await tick();
		assert.equal(reads, 2);
		assert.deepEqual(sent.mock.calls[0].arguments, [{ customType: "watch-pr", display: true, content: "org/demo#17@aaaaaaaa 未解決レビュー・CI 失敗" },
			{ triggerTurn: true, deliverAs: "followUp" }]);
		event(); await tick();
		json = "{}"; event(); await tick();
		json = failed("1"); event(); await tick();
		assert.equal(sent.mock.callCount(), 1);
		json = failed("2"); stream.stderr.emit("data", "attached"); await tick();
		assert.equal(sent.mock.callCount(), 2);
		json = response({ reviews: { nodes: [{ id: "review", updatedAt: "1" }] } });
		event(); await tick(); event(); await tick();
		assert.equal(sent.mock.callCount(), 3);
		const late = Promise.withResolvers<void>();
		pending = late.promise;
		json = failed("3"); event(); await tick();
		hooks.emit("session_shutdown"); late.resolve(); await tick();
		assert.equal(stream.kill.mock.callCount(), 1);
		assert.equal(sent.mock.callCount(), 3);
	} finally {
		hooks.emit("session_shutdown");
		server.close();
		if (previous === undefined) delete process.env.REX_BLOCK;
		else process.env.REX_BLOCK = previous;
	}
});
