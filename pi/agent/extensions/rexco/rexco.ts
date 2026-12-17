import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { isAbsolute, join, resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import type { attention } from "./attention.ts";

const script = join(process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi/agent"), "skills/rexco/scripts/rexco.sh");
const states = /^(STARTING|WORKING|DONE|BLOCKED|NEEDS_DECISION|UNREPORTED|UNKNOWN|EXITED|GONE) (\d+|-)$/;
const taskPattern = "^[a-z0-9][a-z0-9-]{0,39}$";
type Run = { session: string; parent: string; cwd: string; task: string; block: string };
const key = (run: Run) => JSON.stringify([run.session, run.parent, run.cwd, run.task, run.block]);

export function watchRexco(pi: ExtensionAPI, ctx: ExtensionContext, inbox: ReturnType<typeof attention>, parent: string) {
	const session = ctx.sessionManager.getSessionId();
	const runs = new Map<string, Run>();
	const active = new Map<string, Promise<void>>();
	const notified = new Map<string, string>();
	let lifetime = new AbortController();

	pi.registerTool({
		name: "watch_rexco", label: "Rex 担当の判断待ち・異常を監視", exposure: "model-only",
		description: "rexco spawn 成功後に呼ぶ。起動元の cwd、task、出力の block をそのまま指定。判断待ち・異常だけをこの会話に届ける。",
		parameters: Type.Object({
			task: Type.String({ pattern: taskPattern }), block: Type.String({ pattern: "^\\S+$" }), cwd: Type.Optional(Type.String()),
		}),
		async execute(_id, { task, block, cwd }, signal) {
			const run = { session, parent, cwd: realpathSync(resolve(ctx.cwd, cwd ?? ".")), task, block };
			await start(run, false, signal);
			return { content: [{ type: "text", text: task + ": 監視を登録しました" }], details: undefined };
		},
	});

	function clear() {
		lifetime.abort();
		active.clear();
		runs.clear();
		notified.clear();
		inbox.clear();
	}
	function restore() {
		clear();
		lifetime = new AbortController();
		if (!inbox.current()) return;
		for (const entry of ctx.sessionManager.getBranch()) {
			if (entry.type === "custom" && entry.customType === "rexco-watch") {
				const run = entry.data as Run;
				if (run?.session === session && run.parent === parent &&
					typeof run.cwd === "string" && isAbsolute(run.cwd) && !/[\0\r\n]/.test(run.cwd) &&
					typeof run.task === "string" && new RegExp(taskPattern).test(run.task) &&
					typeof run.block === "string" && /^\S+$/.test(run.block)) runs.set(key(run), run);
			}
			if (entry.type === "custom_message" && entry.customType === "rexco-decision" && Array.isArray(entry.details)) {
				for (const item of entry.details) if (item?.run && item.summary) notified.set(item.run, item.summary);
			}
		}
		for (const run of runs.values()) void start(run, true);
	}

	async function worktree(run: Run, signal: AbortSignal) {
		if (!inbox.current() || signal.aborted) return;
		const result = await pi.exec("/bin/sh", [script, "worktree", run.task, run.block], { cwd: run.cwd, signal, timeout: 5000 })
			.catch(() => undefined);
		if (!result || result.code || signal.aborted || !inbox.current()) return;
		const path = result.stdout.replace(/\n$/, "");
		if (isAbsolute(path) && !/[\0\r\n]/.test(path)) return path;
	}

	function start(run: Run, restoring: boolean, startSignal?: AbortSignal) {
		const id = key(run);
		const existing = active.get(id);
		if (existing) return existing;
		const { signal } = lifetime;
		let failures = 0;
		let timer: NodeJS.Timeout | undefined;
		const stop = () => {
			clearTimeout(timer);
			signal.removeEventListener("abort", stop);
			active.delete(id);
		};
		signal.addEventListener("abort", stop, { once: true });
		const ready = check(true);
		active.set(id, ready);
		return ready;

		async function observe(abort: AbortSignal) {
			const result = await pi.exec("/bin/sh", [script, "observe", run.task, run.block], { cwd: run.cwd, signal: abort, timeout: 10000 });
			abort.throwIfAborted();
			if (!inbox.current()) throw new Error("セッションが変わりました");
			if (result.code === 4) return;
			const status = result.stdout.trim();
			if (result.code || !states.test(status)) throw new Error(run.task + ": Rex の状態を確認できません");
			return status;
		}

		async function check(first: boolean) {
			const abort = first && startSignal ? AbortSignal.any([startSignal, signal]) : signal;
			let status: string | undefined;
			try {
				status = await observe(abort);
				abort.throwIfAborted();
				if (!status) {
					inbox.disconnect(id);
					runs.delete(id);
					if (!first || restoring) return stop();
					throw new Error(run.task + ": 起動元・block が一致しません");
				}
				failures = 0;
			} catch (error) {
				if (first && !restoring) {
					if (!signal.aborted) stop();
					throw error;
				}
				if (signal.aborted || !inbox.current()) return;
				if (++failures < 3) return schedule();
				status = "監視不能";
			}
			if (!runs.has(id)) {
				pi.appendEntry("rexco-watch", run);
				runs.set(id, run);
			}
			const phase = status.split(" ")[0];
			if (["STARTING", "WORKING", "DONE"].includes(phase) || notified.get(id) === status) {
				inbox.disconnect(id);
			} else {
				const { task, block, cwd } = run;
				const summary = status;
				inbox.add({
					item: { run: id, task, block, cwd, summary },
					confirm: async () => {
						try { return await observe(signal) === summary; }
						catch { return !signal.aborted && summary === "監視不能"; }
					},
					sent: () => notified.set(id, summary),
				});
			}
			if (phase === "DONE" || (["EXITED", "GONE", "監視不能"].includes(phase) && notified.get(id) === status)) stop();
			else schedule();
		}
		function schedule() { timer = setTimeout(() => void check(false), 5000); }
	}
	restore();
	return { clear, restore, runs, worktree };
}
