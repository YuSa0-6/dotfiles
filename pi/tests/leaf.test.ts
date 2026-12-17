import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import type { ExtensionAPI, ExtensionCommandContext, RegisteredCommand } from "@earendil-works/pi-coding-agent";
import rexco from "../agent/extensions/rexco/index.ts";

test("/leaf opens diff, review, plan and open on the left", async t => {
	const hooks = new EventEmitter();
	const cwd = mkdtempSync(join(process.cwd(), ".leaf-"));
	const previous = process.env.REX_BLOCK;
	process.env.REX_BLOCK = "block:parent";
	t.after(() => {
		hooks.emit("session_shutdown");
		rmSync(cwd, { recursive: true, force: true });
		if (previous === undefined) delete process.env.REX_BLOCK;
		else process.env.REX_BLOCK = previous;
	});
	let leaf!: RegisteredCommand["handler"];
	let missing = "";
	const runs: string[][] = [];
	const branch: unknown[] = [];
	const tree = join(cwd, "two words");
	let valid = true;
	let selections = 0;
	const ui = {
		onTerminalInput: () => () => {},
		select(_title: string, choices: string[]) {
			selections++;
			assert.deepEqual(choices, ["現在  " + cwd, "feat  " + tree]);
			return choices[1];
		},
	};
	const ctx = { cwd, mode: "tui", ui, sessionManager: { getSessionId: () => "test", getBranch: () => branch } } as unknown as ExtensionCommandContext;
	rexco({
		on: hooks.on.bind(hooks), registerTool() {},
		registerCommand(name: string, cmd: RegisteredCommand) {
			assert.equal(name, "leaf");
			leaf = cmd.handler;
		},
		async exec(command: string, args: string[]) {
			if (command === "/bin/sh") {
				assert.deepEqual(args.slice(2), ["feat", "b1"]);
				if (args[1] === "observe") return { code: 0, stdout: "DONE 3" };
				assert.equal(args[1], "worktree");
				return { code: valid ? 0 : 4, stdout: tree };
			}
			if (command === "git") return { code: 0, stdout: cwd };
			if (command === "which") {
				if (missing === "tree") valid = false;
				assert.deepEqual(args, ["leaf"]);
				return { code: missing === "leaf" ? 1 : 0, stdout: "/bin/leaf\n" };
			}
			assert.equal(command, "rex");
			runs.push(args);
			return { code: missing === "rex" ? 1 : 0, stderr: "spawn rex ENOENT" };
		},
	} as unknown as ExtensionAPI);
	hooks.emit("session_start", { reason: "startup" }, ctx);
	const split = ["split", "-b", "block:parent", "--split=left", "--ratio", "50", "--focus=false", "--shell", "none", "--env", "PATH", "-c"];
	await leaf("", ctx);
	assert.deepEqual(runs.pop(), [...split, cwd, "--", "/bin/leaf", "diff", "--branch"]);
	await leaf("review", ctx);
	assert.deepEqual(runs.pop(), [...split, cwd, "--keep-open", "--", "/bin/leaf", "review", "--print", "--branch"]);
	const name = "--plan $(echo hi).md";
	writeFileSync(join(cwd, name), "# plan");
	await leaf(`plan ${name}`, ctx);
	assert.deepEqual(runs.pop(), [...split, cwd, "--keep-open", "--", "/bin/leaf", "plan", "--print", join(cwd, name)]);
	await leaf(`open ${join(cwd, name)}`, ctx);
	assert.deepEqual(runs.pop(), [...split, cwd, "--", "/bin/leaf", "open", join(cwd, name)]);
	await assert.rejects(leaf(`open ${join(cwd, "absent.md")}`, ctx), /ファイル/);
	await assert.rejects(leaf("plan", ctx), /使い方/);
	missing = "leaf";
	await assert.rejects(leaf("", ctx), /leaf/);
	assert.equal(runs.length, 0);
	missing = "rex";
	await assert.rejects(leaf("", ctx), /rex ENOENT/);
	assert.deepEqual(runs.pop(), [...split, cwd, "--", "/bin/leaf", "diff", "--branch"]);
	missing = "";
	const data = { cwd, session: "test", parent: "block:parent", task: "feat", block: "b1" };
	for (const override of [{ parent: "other", block: "b2" }, { session: "other", block: "b3" }, {}])
		branch.push({ type: "custom", customType: "rexco-watch", data: { ...data, ...override } });
	hooks.emit("session_tree");
	await leaf("review", ctx);
	assert.deepEqual(runs.pop(), [...split, tree, "--keep-open", "--", "/bin/leaf", "review", "--print", "--branch"]);
	missing = "tree";
	await assert.rejects(leaf("", ctx), /worktree/);
	assert.equal(runs.length, 0);
	await leaf("", ctx);
	assert.equal(selections, 2);
	assert.deepEqual(runs.pop(), [...split, cwd, "--", "/bin/leaf", "diff", "--branch"]);
});
