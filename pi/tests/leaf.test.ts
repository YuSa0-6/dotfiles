import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import type { ExtensionAPI, ExtensionCommandContext, RegisteredCommand } from "@earendil-works/pi-coding-agent";
import leafExtension from "../agent/extensions/leaf.ts";

test("/leaf opens diff, review, plan and open on the left", async t => {
	const cwd = mkdtempSync(join(process.cwd(), ".leaf-"));
	const previous = process.env.REX_BLOCK;
	process.env.REX_BLOCK = "block:parent";
	t.after(() => {
		rmSync(cwd, { recursive: true, force: true });
		if (previous === undefined) delete process.env.REX_BLOCK;
		else process.env.REX_BLOCK = previous;
	});
	let leaf!: RegisteredCommand["handler"];
	let missing = "";
	const runs: string[][] = [];
	const ctx = { cwd, mode: "tui" } as unknown as ExtensionCommandContext;
	leafExtension({
		registerCommand(name: string, cmd: RegisteredCommand) {
			assert.equal(name, "leaf");
			leaf = cmd.handler;
		},
		async exec(command: string, args: string[]) {
			if (command === "git") return { code: missing === "git" ? 128 : 0, stdout: cwd, stderr: "not a git repository" };
			if (command === "which") {
				assert.deepEqual(args, ["leaf"]);
				return { code: missing === "leaf" ? 1 : 0, stdout: "/bin/leaf\n" };
			}
			assert.equal(command, "rex");
			runs.push(args);
			return { code: missing === "rex" ? 1 : 0, stderr: "spawn rex ENOENT" };
		},
	} as unknown as ExtensionAPI);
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
	missing = "git";
	await assert.rejects(leaf("", ctx), /worktree/);
	missing = "leaf";
	await assert.rejects(leaf("", ctx), /leaf/);
	assert.equal(runs.length, 0);
	missing = "rex";
	await assert.rejects(leaf("", ctx), /rex ENOENT/);
	assert.deepEqual(runs.pop(), [...split, cwd, "--", "/bin/leaf", "diff", "--branch"]);
	missing = "";
	await leaf("", { ...ctx, mode: "print" } as unknown as ExtensionCommandContext);
	assert.equal(runs.length, 0);
});
