import { once } from "node:events";
import { mkdtempSync, readFileSync, realpathSync, rmdir } from "node:fs";
import { connect, createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve, sep } from "node:path";
import { createInterface } from "node:readline";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { type Static, Type, type TSchema } from "typebox";
import { Value } from "typebox/value";
import { ready } from "./pr.ts";
import { watchPRs } from "./watch.ts";

const assignment = Type.Object({
	task: Type.String({ pattern: "\\S", description: "依頼の原文" }),
	worktrees: Type.Array(Type.String({ minLength: 1 }), { minItems: 1, description: "準備済みの別 worktree のルート。先頭が作業ディレクトリ" }),
});
const line = Type.String({ pattern: "^[^\\x00-\\x1f\\x7f-\\x9f]+$" });
const question = Type.Object({ id: Type.Integer(), text: line });
const answer = Type.Object({ id: Type.Integer(), answer: Type.String() });
const status = Type.Object({
	phase: Type.Union([Type.Literal("起動中"), Type.Literal("作業中"), Type.Literal("入力待ち"), Type.Literal("待機中"), Type.Literal("終了")]),
	prs: Type.Record(line, line), ready: Type.Optional(line), question: Type.Optional(question),
});
type Worker = { name: string; worktrees: string[]; window?: string; state: Static<typeof status>; socket?: Socket; close: () => void };

export default function workers(pi: ExtensionAPI) {
	pi.registerFlag("rex-worker", { type: "string", description: "ワーカー専用の接続先" });
	pi.on("session_start", ({ reason }, ctx) => {
		if (ctx.mode !== "tui" || !process.env.REX_BLOCK) return;
		const channel = pi.getFlag("rex-worker");
		if (typeof channel !== "string") parent(pi, ctx);
		else if (reason === "startup") worker(pi, ctx, channel);
	});
}

function receive<T extends TSchema>(socket: Socket, schema: T, accept: (message: Static<T>) => void) {
	const lines = createInterface({ input: socket });
	lines.on("error", () => socket.destroy());
	socket.on("error", () => socket.destroy());
	lines.on("line", line => {
		let message: unknown;
		try { message = JSON.parse(line); } catch { return socket.destroy(); }
		if (Value.Check(schema, message)) accept(message);
		else socket.destroy();
	});
}

function prList(prs: Record<string, string>) {
	return Object.entries(prs).map(([pr, state]) => `${pr} ${state}`).join(" ");
}

function worker(pi: ExtensionAPI, ctx: ExtensionContext, channel: string) {
	const socket = connect(channel);
	const trees: string[] = [];
	const prs: Record<string, string> = {};
	let running = false;
	let waiting = false;
	let sequence = 0;
	let pending: { question: Static<typeof question>; resolve: (answer?: string) => void } | undefined;
	const idle = () => !running && !waiting && !pending && ctx.isIdle() && !ctx.hasPendingMessages();
	function send(ready?: string) {
		const phase = waiting || pending ? "入力待ち" : running ? "作業中" : "待機中";
		if (socket.writable) socket.write(JSON.stringify({ phase, prs, ready, question: pending?.question }) + "\n");
	}
	const watches = watchPRs(pi, ctx, trees, idle, (label, state, becameReady) => {
		if (prs[label] === state && !becameReady) return;
		if (state) prs[label] = state;
		else delete prs[label];
		ctx.ui.setStatus("workers", prList(prs) || undefined);
		send(becameReady ? label : undefined);
	});
	pi.on("cache_warming_decision", () => ({ action: "stop" }));
	pi.on("agent_start", () => { running = true; send(); });
	pi.on("agent_settled", () => { running = false; send(); watches.resume(); });
	pi.on("ui_prompt_start", () => { waiting = true; send(); });
	pi.on("ui_prompt_end", () => { waiting = false; send(); watches.resume(); });
	function stop() {
		socket.destroy();
		pending?.resolve();
		watches.stop();
	}
	socket.once("close", stop);
	pi.on("session_shutdown", stop);
	pi.on("session_tree", stop);
	receive(socket, Type.Union([assignment, answer]), message => {
		if (socket.destroyed) return;
		if ("answer" in message) {
			if (pending?.question.id === message.id) pending.resolve(message.answer);
			return;
		}
		const { task, worktrees } = message;
		if (trees.length || worktrees[0] !== realpathSync(ctx.cwd)) return socket.destroy();
		trees.push(...worktrees);
		pi.sendUserMessage(task + (trees.length > 1 ? `\n\n${trees.slice(1).join("\n")}` : ""), { deliverAs: "followUp" });
	});
	pi.registerTool({
		name: "ask_parent", label: "親ウィンドウで質問", executionMode: "sequential", exposure: "model-only",
		description: "親の Pi で人間に質問し、回答を受け取る。親のモデルには送信しない。",
		parameters: Type.Object({ question: line }),
		async execute(_id, { question: text }, signal) {
			signal?.throwIfAborted();
			if (socket.destroyed || pending) throw new Error("親への質問を開始できません");
			const response = Promise.withResolvers<string | undefined>();
			const cancel = () => response.resolve(undefined);
			pending = { question: { id: ++sequence, text }, resolve: response.resolve };
			signal?.addEventListener("abort", cancel, { once: true });
			send();
			const reply = await response.promise;
			signal?.removeEventListener("abort", cancel);
			pending = undefined;
			send();
			if (!reply) throw new Error("回答なし");
			return { content: [{ type: "text", text: reply }], details: undefined };
		},
	});
}

async function linkedTree(pi: ExtensionAPI, cwd: string, parent: string, signal: AbortSignal) {
	if (cwd === parent || parent.startsWith(cwd + sep) || /[\x00-\x1f\x7f]/.test(cwd)) throw new Error("親とは別の worktree が必要です");
	const result = await pi.exec("git", ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"],
		{ cwd, signal, timeout: 5000 });
	const [root, git, common] = result.stdout.trimEnd().split("\n");
	// .git のコピーやサブモジュールではなく、Git 側の登録先もこのルートを指すことを確認する。
	if (result.code || realpathSync(root) !== cwd || dirname(realpathSync(git)) !== join(realpathSync(common), "worktrees") ||
		realpathSync(resolve(git, readFileSync(join(git, "gitdir"), "utf8").trimEnd())) !== join(cwd, ".git"))
		throw new Error(`リンクされた worktree のルートではありません: ${cwd}`);
}

function parent(pi: ExtensionAPI, ctx: ExtensionContext) {
	const workers = new Map<string, Worker>();
	let lifetime = new AbortController();
	const summary = ({ name, state }: Worker) => `${name} ${state.phase} ${prList(state.prs)}`.trimEnd();
	const render = () => ctx.ui.setStatus("workers", [...workers.values()].map(summary).join(" ｜ ") || undefined);
	function reset() {
		lifetime.abort();
		for (const w of workers.values()) w.close();
		workers.clear();
		render();
		lifetime = new AbortController();
	}
	pi.on("session_shutdown", reset);
	pi.on("session_tree", reset);
	pi.registerCommand("workers", {
		description: "担当からの質問に回答するか、選んだ Rex ウィンドウを開く",
		async handler(_, ctx) {
			const { signal } = lifetime;
			const choices = new Map([...workers].map(([id, w]) => [`${summary(w)}  ${id}  ${w.worktrees.join("  ")}`, w]));
			const choice = await ctx.ui.select(choices.size ? "ワーカーに回答・移動" : "ワーカーなし", choices.size ? [...choices.keys()] : ["閉じる"]);
			const w = choice && choices.get(choice);
			if (!w || signal.aborted) return;
			const question = w.state.question;
			if (question) {
				const answer = await ctx.ui.input(`${w.name}｜${question.text}`);
				if (answer?.trim() && w.socket?.writable && w.state.question?.id === question.id)
					w.socket.write(JSON.stringify({ id: question.id, answer }) + "\n");
			} else if (w.window && w.state.phase !== "終了") {
				const result = await pi.exec("rex", ["window", "focus", w.window], { timeout: 10_000, signal });
				if (result.code) throw new Error("ウィンドウを開けません");
			}
		},
	});
	pi.registerTool({
		name: "start_worker", label: "ワーカー起動",
		description: "ユーザーが委任した作業を、別の Git worktree と Rex ウィンドウの独立した Pi で開始する。権限は同じ OS ユーザーのもの。",
		parameters: Type.Object({ name: Type.String({ pattern: "^[\\p{L}\\p{N}][\\p{L}\\p{N}_.-]{0,31}$" }), ...assignment.properties }),
		async execute(_id, { name, task, worktrees }, cancel) {
			const signal = cancel ? AbortSignal.any([cancel, lifetime.signal]) : lifetime.signal;
			const trees = worktrees.map(path => realpathSync(resolve(ctx.cwd, path)));
			if (new Set(trees).size !== trees.length) throw new Error("worktree が重複しています");
			const parent = realpathSync(ctx.cwd);
			await Promise.all(trees.map(dir => linkedTree(pi, dir, parent, signal)));
			signal.throwIfAborted();
			if ([...workers.values()].some(w => w.state.phase !== "終了" && trees.some(dir => w.worktrees.includes(dir))))
				throw new Error("別のワーカーが使用中の worktree です");

			const dir = mkdtempSync(join(tmpdir(), "pi-worker-"));
			const id = basename(dir);
			const channel = join(dir, "ipc");
			const server = createServer();
			const w: Worker = { name, worktrees: trees, state: { phase: "起動中", prs: {} }, close };
			workers.set(id, w);
			const timeout = setTimeout(close, 120_000);
			function close() {
				clearTimeout(timeout);
				if (server.listening) server.close();
				w.socket?.destroy();
				w.state = { phase: "終了", prs: {} };
				if (workers.has(id)) render();
			}
			server.on("close", () => rmdir(dir, () => {}));
			server.once("connection", client => {
				if (w.state.phase === "終了" || !workers.has(id)) return client.destroy();
				server.close();
				w.socket = client;
				client.once("close", close);
				receive(client, status, state => {
					if (!workers.has(id) || client.destroyed) return;
					clearTimeout(timeout);
					if (state.phase === "入力待ち" && w.state.phase !== state.phase) ctx.ui.notify(`${name} が入力待ちです（/workers）`);
					if (state.ready && state.prs[state.ready] === ready) ctx.ui.notify(`${name} ${state.ready} ${ready}`);
					w.state = state;
					render();
				});
				client.write(JSON.stringify({ task, worktrees: trees }) + "\n");
			});
			try {
				await once(server.listen(channel), "listening");
				signal.throwIfAborted();
				const model = ctx.model ? ["--model", `${ctx.model.provider}/${ctx.model.id}`, "--thinking", pi.getThinkingLevel()] : [];
				const profile = process.env.PI_CODING_AGENT_DIR ? ["--env", "PI_CODING_AGENT_DIR"] : [];
				const result = await pi.exec("rex", ["window", "new", name, "--focus=false", "--shell", "none", "--env", "PATH", ...profile,
					"--json", "-c", trees[0], "--", "/usr/bin/env", "pi", "--no-approve", ...model, "--name", name, "--rex-worker", channel], { signal, timeout: 15_000 });
				signal.throwIfAborted();
				const window = !result.code && JSON.parse(result.stdout).window_id;
				if (typeof window !== "string" || !window) throw new Error("Rex ウィンドウの起動に失敗しました");
				w.window = window;
				render();
				return { content: [{ type: "text", text: `${name} (${id}) ${window} ${w.state.phase}` }], details: undefined };
			} catch (error) {
				workers.delete(id);
				if (!server.listening && !w.socket) rmdir(dir, () => {});
				close();
				throw error;
			}
		},
	});
}
