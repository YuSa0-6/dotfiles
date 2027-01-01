#!/usr/bin/env python3
"""bin/check-pr-artifacts を、偽の gh を PATH に置いてコマンドとして確かめる。"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

CHECKER = Path(__file__).resolve().parents[1] / "check-pr-artifacts"
HEAD = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
OLD = "0f1e2d3c4b5a69788796a5b4c3d2e1f001234567"
HTML = "<!DOCTYPE html><html><body><p>この PR で構成の変更なし</p></body></html>"
CONTEXT_HTML = "<!DOCTYPE html><p>配信基盤</p><p>この PR で中が変わる</p>"
ZOOMED_HTML = "<!DOCTYPE html><h1>レベル 2</h1><p>レベル 1 の「配信 基盤」の中</p><p>この PR</p>"
HEADER = "| 機能 / 下位機能 | 入口 | 検証の種類 | 検証の中身 | 結果 | 証拠 |\n|---|---|---|---|---|---|\n"
GOOD_ROW = "| 送信できる | `/form` | e2e | form.spec.ts | PASS。`pnpm test form`、a1b2c3d、3 件 | [CI](https://example.com/1) |"
FORMAL = "\n\nすべて未検証（形式）。設定だけの変更のため。\n"

FAKE_GH = """#!/bin/sh
case "$1 $2" in
  "pr view") cat "$FAKE/pr.json" ;;
  "api repos/o/r/pulls/1/files?per_page=100") cat "$FAKE/files.json" ;;
  "pr-artifact list")
    case " $* " in *" --commit all "*) cat "$FAKE/artifacts.json" ;; *) echo '[]' ;; esac ;;
  *) echo "想定外の呼び出し: $*" >&2; exit 9 ;;
esac
"""


def feature_map(*rows):
    return HEADER + "\n".join(rows) + FORMAL


def artifact(name, body, commit=HEAD, kind=None, updated="2026-01-01T00:00:00Z"):
    kind = kind or {"Architecture": "embedded_html"}.get(name, "generic")
    return {"name": name, "type": kind, "commitOid": commit, "updatedAt": updated, "body": body}


class CheckPrArtifacts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # 実行ファイルを作り直すたびに macOS が検査して待たされるので、偽の gh は 1 つを使い回す。
        bin_dir = tempfile.TemporaryDirectory()
        cls.addClassCleanup(bin_dir.cleanup)
        cls.gh_dir = Path(bin_dir.name)
        gh = cls.gh_dir / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)

    def setUp(self):
        data = tempfile.TemporaryDirectory()
        self.addCleanup(data.cleanup)
        self.root = Path(data.name)

    def run_checker(self, *args):
        env = {**os.environ, "PATH": f"{self.gh_dir}:{os.environ['PATH']}", "FAKE": str(self.root)}
        # shebang の python3 が mise の shim だと、起動だけで 1 回 1 秒近くかかる。
        done = subprocess.run([sys.executable, str(CHECKER), "o/r", "1", *map(str, args)],
                              env=env, capture_output=True, text=True)
        self.output = done.stdout + done.stderr
        return done.returncode

    def check(self, *artifacts, body="Architecture と FeatureMap を Artifact に置いた。",
              changed=("src/form.ts",)):
        # 1 件ずつのページに分け、最後のページまで読むことも確かめる。
        (self.root / "files.json").write_text(json.dumps([[{"filename": name}] for name in changed]))
        (self.root / "pr.json").write_text(json.dumps({"headRefOid": HEAD, "body": body}))
        (self.root / "artifacts.json").write_text(json.dumps(artifacts))
        return self.run_checker()

    def check_map(self, markdown):
        return self.check(artifact("Architecture", HTML), artifact("FeatureMap", markdown))

    def assert_only_ng(self, name):
        failed = [line for line in self.output.splitlines() if line.startswith("NG")]
        self.assertEqual(len(failed), 1, self.output)
        self.assertIn(name, failed[0])

    def test_two_artifacts_on_head_pass(self):
        self.assertEqual(self.check_map(feature_map(GOOD_ROW)), 0, self.output)

    def test_runs_as_a_command(self):
        done = subprocess.run([str(CHECKER), "--help"], capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_missing_artifact(self):
        self.assertEqual(self.check(artifact("Architecture", HTML)), 1)
        self.assert_only_ng("FeatureMap がある")

    def test_file_name_published_as_the_artifact_name(self):
        self.assertEqual(self.check(artifact("Architecture.html", HTML, kind="embedded_html"),
                                    artifact("FeatureMap", feature_map(GOOD_ROW))), 1)
        self.assert_only_ng("Architecture がある: 無い。あるのは Architecture.html")

    def test_artifact_left_on_an_old_commit_is_stale_not_missing(self):
        self.assertEqual(self.check(artifact("Architecture", HTML, commit=OLD),
                                    artifact("FeatureMap", feature_map(GOOD_ROW))), 1)
        self.assert_only_ng("Architecture が head に結び付く: 0f1e2d3")

    def check_levels(self, level1, level2=ZOOMED_HTML, changed=("README.md", "envs/stg/vpc.tf"), commit=HEAD):
        diagrams = [artifact("Architecture", level2), artifact("FeatureMap", feature_map(GOOD_ROW))]
        if level1:
            diagrams.append(artifact("Architecture-context", level1, commit=commit, kind="embedded_html"))
        return self.check(*diagrams, changed=changed)

    def test_infrastructure_pr_needs_level_1(self):
        for name in ("envs/stg/vpc.tf", "stg.tfvars", "tests/vpc.tftest.hcl"):
            with self.subTest(name):
                self.assertEqual(self.check_levels(None, changed=("README.md", name)), 1)
                self.assert_only_ng("Architecture-context がある: 無い")

    def test_infrastructure_pr_with_both_levels_passes(self):
        self.assertEqual(self.check_levels(CONTEXT_HTML), 0, self.output)

    def test_other_pr_is_reminded_about_level_1_without_failing(self):
        self.assertEqual(self.check_levels(None, changed=("docs/terraform.md",)), 0, self.output)
        self.assertIn("--  Architecture-context がある", self.output)

    def test_level_1_left_on_an_old_commit(self):
        for changed in ("envs/stg/vpc.tf", "src/form.ts"):
            with self.subTest(changed):
                self.assertEqual(self.check_levels(CONTEXT_HTML, changed=(changed,), commit=OLD), 1)
                self.assert_only_ng("Architecture-context が head に結び付く")

    def test_level_2_must_name_a_box_that_level_1_has(self):
        self.assertEqual(self.check_levels(CONTEXT_HTML, level2=HTML), 1)
        self.assert_only_ng("レベル 1 の箱から Architecture へ辿れる: Architecture に")
        self.assertEqual(self.check_levels(CONTEXT_HTML.replace("配信基盤", "受付")), 1)
        self.assert_only_ng("レベル 1 の箱から Architecture へ辿れる: 「配信基盤」が")

    def test_same_name_from_two_people_uses_the_one_on_head(self):
        self.assertEqual(self.check(artifact("Architecture", HTML),
                                    artifact("Architecture", HTML, commit=OLD, updated="2026-02-01T00:00:00Z"),
                                    artifact("FeatureMap", feature_map(GOOD_ROW))), 0, self.output)

    def test_wrong_type(self):
        self.assertEqual(self.check(artifact("Architecture", HTML, kind="generic"),
                                    artifact("FeatureMap", feature_map(GOOD_ROW))), 1)
        self.assert_only_ng("Architecture がある")

    def test_view_header_mixed_into_the_diagram(self):
        self.assertEqual(self.check(artifact("Architecture", "name:\tArchitecture\nnumber:\t1\n--\n" + HTML),
                                    artifact("FeatureMap", feature_map(GOOD_ROW))), 1)
        self.assert_only_ng("Architecture が HTML だけ")

    def test_diagram_that_mentions_the_pr_only_in_a_comment(self):
        self.assertEqual(self.check(artifact("Architecture", "<!DOCTYPE html><!-- この PR --><p>構成</p>"),
                                    artifact("FeatureMap", feature_map(GOOD_ROW))), 1)
        self.assert_only_ng("Architecture に「この PR」の印")

    def test_pass_needs_the_head_sha_in_its_own_row(self):
        for result in ("PASS。`pnpm test form`、3 件", "PASS。`pnpm test form`、0f1e2d3、3 件",
                       "PASS。`pnpm test form`、run 50949416629"):
            with self.subTest(result):
                row = f"| 送信できる | `/form` | e2e | form.spec.ts | {result} | ログ |"
                self.assertEqual(self.check_map(f"対象: {HEAD}\n\n" + feature_map(GOOD_ROW, row)), 1)
                self.assert_only_ng("PASS に head の SHA: 1/2。無いのは 6 行目")

    def test_sha_may_touch_japanese_text(self):
        row = "| 送信できる | `/form` | e2e | - | PASS。`pnpm test form`を対象a1b2c3dで実行 | ログ |"
        self.assertEqual(self.check_map(feature_map(row)), 0, self.output)

    def test_file_names_settings_and_urls_are_not_commands(self):
        for span in ("form.spec.ts", "enabled = false", "GET /session", "HttpOnly"):
            with self.subTest(span):
                row = f"| 送信できる | 画面 | e2e | `{span}` | PASS。a1b2c3d | ログ |"
                self.assertEqual(self.check_map(feature_map(row)), 1)
                self.assert_only_ng("PASS にコマンド")

    def test_commands_with_env_script_path_and_pipe(self):
        for span in ("CI=1 pnpm test", "./verify.sh", "git log \\| wc -l", "$ terraform test"):
            with self.subTest(span):
                row = f"| 送信できる | 画面 | e2e | - | PASS。`{span}`、a1b2c3d | ログ |"
                self.assertEqual(self.check_map(feature_map(row)), 0, self.output)

    def test_pass_without_evidence(self):
        row = "| 送信できる | 画面 | e2e | - | PASS。`pnpm test form`、a1b2c3d | — |"
        self.assertEqual(self.check_map(feature_map(row)), 1)
        self.assert_only_ng("PASS に証拠")

    def test_unverified_on_head_may_cite_an_older_pass(self):
        row = "| 送信できる | 画面 | e2e | - | 未検証。0f1e2d3 では PASS | — |"
        self.assertEqual(self.check_map(feature_map(GOOD_ROW, row)), 0, self.output)

    def test_success_in_other_words_is_not_a_result(self):
        row = "| 送信できる | 画面 | 手動 | - | すべて成功 | ログ |"
        self.assertEqual(self.check_map(feature_map(row)), 1)
        self.assert_only_ng("結果が PASS / FAIL / 未検証")

    def test_index_and_code_block_tables_are_ignored(self):
        index = "| # | 機能 | 結果 |\n|---|---|---|\n| 1 | 送信 | PASS |\n\n"
        block = "\n```\n" + HEADER + "| 例 | - | - | - | PASS | - |\n```\n"
        self.assertEqual(self.check_map(index + feature_map(GOOD_ROW) + block), 0, self.output)

    def test_feature_map_without_the_six_columns(self):
        self.assertEqual(self.check_map("| 機能 | 結果 |\n|---|---|\n| 送信 | PASS |\n" + FORMAL), 1)
        self.assert_only_ng("FeatureMap に 6 列の表")
        self.assertIn("--  PASS に head の SHA: 対象の行が無い", self.output)

    def test_formal_verification_must_be_mentioned(self):
        self.assertEqual(self.check_map(HEADER + GOOD_ROW), 1)
        self.assert_only_ng("形式検証の有無")

    def test_pr_body_must_name_both(self):
        self.assertEqual(self.check(artifact("Architecture", HTML), artifact("FeatureMap", feature_map(GOOD_ROW)),
                                    body="Architecture だけ"), 1)
        self.assert_only_ng("PR 本文が 2 つに触れる: FeatureMap")

    def test_local_files_before_publishing(self):
        self.check()
        html, markdown = self.root / "a.html", self.root / "f.md"
        html.write_text(HTML)
        markdown.write_text(feature_map(GOOD_ROW))
        self.assertEqual(self.run_checker("--files", html, markdown), 0, self.output)
        self.assertIn("--  Architecture が head に結び付く: 公開前", self.output)
        context = self.root / "c.html"
        context.write_text(CONTEXT_HTML)
        html.write_text(ZOOMED_HTML)
        self.assertEqual(self.run_checker("--files", html, markdown, "--context", context), 0, self.output)
        self.assertIn("ok  レベル 1 の箱から Architecture へ辿れる", self.output)

    def test_unreadable_pr_is_not_reported_as_missing(self):
        self.assertEqual(self.run_checker(), 2)
        self.assertNotIn("NG", self.output)


if __name__ == "__main__":
    unittest.main()
