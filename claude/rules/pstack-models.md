# pstack model configuration. One line per role. Delete a line to fall back to the skill default.
# `inherit-parent` or `auto` as a value: the role runs on the parent chat model (omit Agent `model` and spawn `general-purpose`). Alias entries in a panel list still count toward its fan-out.
# `<model> <effort>` (such as `opus high`): spawn an Agent with that `model` and `effort`.
# External CLI values are not Agent subagents. Write the brief to a file, run the CLI with Bash from the task's cwd (`dangerouslyDisableSandbox: true`, since each CLI writes to its home config; `run_in_background: true` for parallel seats), and take its stdout as the seat's result or verdict. Judges and reviewers run read-only, with the flag shown per CLI. These seats are non-Claude vendors, so they can judge.
# `pi <provider/model>:<thinking>`: `pi -p --no-session --model <provider/model> --thinking <thinking> @<brief> < /dev/null` (pi waits until stdin closes); read-only adds `--exclude-tools edit,write,apply_patch`. The shell tool stays, so a read-only brief must also say not to change files. If pi fails (such as a TLS `self signed certificate` error), rerun with `codex exec --skip-git-repo-check --sandbox <read-only|workspace-write> -m <model without provider/> -c model_reasoning_effort=<thinking> "$(cat <brief>)"`.
# `grok <model> <effort>`: `grok -p "$(cat <brief>)" --model <model> --reasoning-effort <effort>`; read-only adds `--permission-mode plan`. `grok models` lists the models (cursor.com login: grok-*, gemini-4-*, gpt-*).
# `devin <model>`: `devin -p "$(cat <brief>)" --model <model> --permission-mode accept-edits`; read-only uses `--permission-mode normal`. The model name carries the effort (such as `swe-2-1-medium`). Devin refuses a folder it has not trusted: if it says `untrusted workspace`, drop the seat and say so. `devin models` lists the models.
# defaults: 3
# budget: medium (high)
feature, refactoring: opus high
bug-fix: opus high
perf-issue: opus high
hillclimb: opus high
judgment and prose: pi openai-codex/gpt-6.3-astra:high
arena runners: fable medium, opus medium, pi openai-codex/gpt-6.3-astra:high, devin swe-2-1-medium
arena cross-judge pool: pi openai-codex/gpt-6.3-astra:high, devin swe-2-1-medium, opus medium
swarm workers: opus medium
interrogate reviewers: fable medium, opus medium, pi openai-codex/gpt-6.3-astra:high, devin swe-2-1-medium
