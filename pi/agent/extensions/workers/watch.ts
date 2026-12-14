import childProcess, { type ChildProcess } from "node:child_process";
import { realpathSync } from "node:fs";
import { resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { query, ready, snapshot, type Snapshot } from "./pr.ts";

const events = ["review.submitted", "state.changed", "head.changed", "merge_conflict", "check_suite.status.changed"]
	.map(event => `com.github.pull_request.${event}.v1`).join(",");
type Watch = { stop: () => void; label?: string; resume?: () => void };

export function watchPRs(pi: ExtensionAPI, ctx: ExtensionContext, trees: string[], idle: () => boolean,
	publish: (label: string, status?: string, becameReady?: boolean) => void) {
	const watches = new Map<string, Watch>();
	const owner = ctx.sessionManager.getSessionId();
	let stopped = false;
	const stopAll = () => { for (const watch of watches.values()) watch.stop(); };
	pi.registerCommand("unwatch-pr", { description: "このワーカーの PR 監視をすべて停止", handler: async () => stopAll() });
	pi.registerTool({
		name: "watch_pr", label: "PR 監視",
		description: "担当 worktree の現在のブランチの PR を監視します。cwd の既定値は最初の worktree です。",
		parameters: Type.Object({ cwd: Type.Optional(Type.String()) }),
		async execute(_id, { cwd }, signal) {
			if (stopped) throw new Error("親との接続が終了しました");
			const dir = realpathSync(resolve(ctx.cwd, cwd ?? "."));
			if (!trees.includes(dir)) throw new Error("担当外の worktree です");
			if (watches.has(dir)) throw new Error("この worktree は監視中です");
			const controller = new AbortController();
			const start = signal ? AbortSignal.any([signal, controller.signal]) : controller.signal;
			const current = () => !controller.signal.aborted && ctx.sessionManager.getSessionId() === owner;
			let listener: ChildProcess | undefined;
			let fallback: NodeJS.Timeout | undefined;
			const expiry = setTimeout(stop, 24 * 60 * 60_000);
			const watch: Watch = { stop };
			watches.set(dir, watch);

			function stop() {
				if (controller.signal.aborted) return;
				controller.abort();
				clearTimeout(expiry);
				clearInterval(fallback);
				listener?.kill();
				watches.delete(dir);
				if (watch.label) publish(watch.label);
			}
			async function run(command: string, args: string[], signal: AbortSignal) {
				signal.throwIfAborted();
				const result = await pi.exec(command, args, { cwd: dir, signal, timeout: 15_000 });
				signal.throwIfAborted();
				if (result.code || result.killed || !current()) throw new Error(`${command} の実行に失敗しました`);
				return result.stdout.trim();
			}
			try {
				const { url, id } = JSON.parse(await run("gh", ["pr", "view", "--json", "id,url"], start));
				const match = typeof url === "string" && /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/([1-9]\d*)$/.exec(url);
				if (!match || typeof id !== "string" || !id) throw new Error("GitHub.com の PR が見つかりません");
				const label = `${match[1]}#${match[2]}`;
				if ([...watches.values()].some(w => w.label === label)) throw new Error("この PR は監視中です");
				watch.label = label;
				let last: Snapshot | undefined;
				let dirty = false;
				let checking = false;

				async function read(signal: AbortSignal) {
					const json = await run("gh", ["api", "graphql", "--hostname", "github.com", "-f", `query=${query}`, "-f", `id=${id}`], signal);
					const [head, branch] = (await run("git", ["rev-parse", "HEAD", "--abbrev-ref", "HEAD"], signal)).split("\n");
					return snapshot(json, url, branch, head);
				}
				function apply(next: Snapshot) {
					const sameHead = last?.head === next.head;
					const added = new Set<string>();
					for (const [key, fact] of next.facts) if (!sameHead || !last?.facts.has(key)) added.add(fact);
					if (next.review && next.review !== last?.review) added.add("レビュー投稿");
					publish(label, next.status, next.status === ready && (!sameHead || last?.status !== ready));
					if (last && added.size) pi.sendMessage({
						customType: "watch-pr", display: true,
						content: `${label}@${next.head.slice(0, 8)} ${[...added].join("・")}`,
					}, { triggerTurn: true, deliverAs: "followUp" });
					last = next;
				}
				async function flush() {
					if (!dirty || checking || !current() || !idle()) return;
					checking = true;
					dirty = false;
					try {
						const next = await read(controller.signal);
						if (!current()) return;
						if (!next) return stop();
						if (!idle()) dirty = true;
						if (!dirty) apply(next);
					} catch {
						if (current()) publish(label, "確認不能");
					} finally {
						checking = false;
						if (dirty) void flush();
					}
				}
				function invalidate() { dirty = true; void flush(); }
				function listen() {
					if (listener || !current()) return;
					const child = childProcess.spawn("gh", ["event", "listen", "--resource", url, "--follow", "--event", events, "--timeout", "24h"],
						{ cwd: dir, stdio: ["ignore", "pipe", "pipe"] });
					listener = child;
					child.stdout.on("data", invalidate);
					child.stderr.on("data", invalidate); // 初回接続・再接続の通知。切断中のイベントは再送されない。
					child.on("error", () => {});
					child.on("close", () => { listener = undefined; });
				}
				const first = await read(start);
				if (!first || !current() || start.aborted) throw new Error("このブランチに開いている PR がありません");
				apply(first);
				watch.resume = () => { if (checking) dirty = true; void flush(); };
				listen();
				fallback = setInterval(() => { listen(); invalidate(); }, 5 * 60_000);
				return { content: [{ type: "text", text: `${label} 監視中・${first.status}` }], details: undefined };
			} catch (error) {
				stop();
				if (error instanceof SyntaxError) throw new Error("GitHub の応答を確認できません");
				throw error;
			}
		},
	});
	return {
		resume() { for (const watch of watches.values()) watch.resume?.(); },
		stop() { stopped = true; stopAll(); },
	};
}
