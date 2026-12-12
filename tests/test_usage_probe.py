"""Unit tests for native `agy usage --json` probe, transcript burn, channels, and secret redaction."""

from __future__ import annotations

from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from faiz_dash.collectors.usage_probe import (
    collect_transcript_burn,
    parse_ps_eww_channels,
    parse_usage_json,
    run_usage_json_probe,
)
from faiz_dash.models import redact_secrets

SAMPLE_USAGE_JSON = json.dumps(
    {
        "conversation_id": "",
        "status": "SUCCESS",
        "duration_seconds": 0,
        "num_turns": 0,
        "command": {
            "name": "usage",
            "data": {
                "groups": [
                    {
                        "name": "Gemini Models",
                        "description": "Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen",
                        "buckets": [
                            {
                                "id": "gemini-weekly",
                                "name": "Weekly Limit Remaining",
                                "window": "weekly",
                                "remaining_fraction": 0.480344,
                                "reset_time": "2026-12-13T05:47:38Z",
                            },
                            {
                                "id": "gemini-5h",
                                "name": "Five Hour Limit Remaining",
                                "window": "5h",
                                "remaining_fraction": 0.945472,
                                "reset_time": "2026-12-08T15:05:39Z",
                            },
                        ],
                    },
                    {
                        "name": "Claude and GPT models",
                        "description": "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5",
                        "buckets": [
                            {
                                "id": "3p-weekly",
                                "name": "Weekly Limit Remaining",
                                "window": "weekly",
                                "remaining_fraction": 0.5,
                                "reset_time": "2026-12-12T04:57:15Z",
                            },
                            {
                                "id": "3p-5h",
                                "name": "Five Hour Limit Remaining",
                                "window": "5h",
                                "remaining_fraction": 1,
                                "reset_time": "1970-01-01T00:00:00Z",
                            },
                        ],
                    },
                ]
            },
        },
    }
)


class TestUsageProbe(unittest.TestCase):
    def test_parse_usage_json_two_bucket_and_reset_formatting(self) -> None:
        now_ep = datetime(2026, 12, 8, 11, 20, 0, tzinfo=timezone.utc).timestamp()
        parsed = parse_usage_json(SAMPLE_USAGE_JSON, now_epoch=now_ep)
        buckets = {b["group_name"]: b for b in parsed["buckets"]}
        self.assertEqual(set(buckets.keys()), {"GEMINI MODELS", "CLAUDE AND GPT MODELS"})

        gem = buckets["GEMINI MODELS"]
        self.assertAlmostEqual(gem["weekly_pct"], 48.03)
        self.assertAlmostEqual(gem["five_hour_pct"], 94.55)
        self.assertEqual(gem["weekly_refresh"], "Refreshes in 114h 27m")
        self.assertEqual(gem["five_hour_refresh"], "Refreshes in 3h 45m")
        self.assertEqual(gem["models"], ["Gemini 4 Neon", "Gemini 4 Carbon", "Gemini 4 Hydrogen"])

        cla = buckets["CLAUDE AND GPT MODELS"]
        self.assertAlmostEqual(cla["weekly_pct"], 50.0)
        self.assertAlmostEqual(cla["five_hour_pct"], 100.0)
        self.assertEqual(cla["five_hour_refresh"], "Quota available")

    def test_parse_usage_json_go_9digit_nanoseconds(self) -> None:
        now_ep = datetime(2026, 12, 8, 8, 0, 0, tzinfo=timezone.utc).timestamp()
        payload = json.loads(SAMPLE_USAGE_JSON)
        payload["command"]["data"]["groups"][0]["buckets"][0]["reset_time"] = "2026-12-09T08:00:00.123456789Z"
        parsed = parse_usage_json(json.dumps(payload), now_epoch=now_ep)
        gem = {b["group_name"]: b for b in parsed["buckets"]}["GEMINI MODELS"]
        self.assertEqual(gem["weekly_refresh"], "Refreshes in 24h 0m")

    def test_parse_usage_json_full_bucket_omits_reset_time(self) -> None:
        now_ep = datetime(2026, 12, 8, 8, 0, 0, tzinfo=timezone.utc).timestamp()
        payload = json.loads(SAMPLE_USAGE_JSON)
        del payload["command"]["data"]["groups"][1]["buckets"][1]["reset_time"]
        parsed = parse_usage_json(json.dumps(payload), now_epoch=now_ep)
        cla = {b["group_name"]: b for b in parsed["buckets"]}["CLAUDE AND GPT MODELS"]
        self.assertEqual(cla["five_hour_pct"], 100.0)
        self.assertEqual(cla["five_hour_refresh"], "Quota available")

    def test_schema_drift_falls_back_to_stale_cache_and_handles_cold_start(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_path = root / "usage_snapshot.json"
            lock_path = root / "usage_probe.lock"

            bad_payloads = [
                json.dumps({"status": "SUCCESS", "command": {"data": {"groups": []}}}),
                json.dumps({
                    "status": "SUCCESS",
                    "command": {
                        "data": {
                            "groups": [
                                {
                                    "name": "Gemini Models",
                                    "buckets": [{"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 1.5, "reset_time": "2026-12-09T08:00:00Z"}],
                                }
                            ]
                        }
                    },
                }),
                json.dumps({
                    "status": "SUCCESS",
                    "command": {
                        "data": {
                            "groups": [
                                {
                                    "name": "Gemini Models",
                                    "buckets": [{"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.5, "reset_time": "not-a-timestamp"}],
                                }
                            ]
                        }
                    },
                }),
            ]

            for bad in bad_payloads:
                fake_proc = mock.Mock(returncode=0, stdout=bad, stderr="")
                with mock.patch("faiz_dash.collectors.usage_probe.subprocess.run", return_value=fake_proc):
                    # Cold-start (no cache file yet) -> must not raise
                    cold = run_usage_json_probe(
                        cache_path=cache_path,
                        lock_path=lock_path,
                        agy_bin="/bin/echo",
                        force=True,
                    )
                    self.assertEqual(cold["buckets"], [])
                    self.assertTrue(cold["stale"])
                    self.assertTrue(cold.get("error"))

            # With prior cache present -> must return stale=True cached buckets
            cache_path.write_text(
                json.dumps({
                    "account": "cached@example.com",
                    "pty_fetched_epoch": int(time.time()) - 600,
                    "buckets": [{"group_name": "GEMINI MODELS", "weekly_pct": 77.0}],
                }),
                encoding="utf-8",
            )
            fake_empty = mock.Mock(returncode=0, stdout=bad_payloads[0], stderr="")
            with mock.patch("faiz_dash.collectors.usage_probe.subprocess.run", return_value=fake_empty):
                stale_res = run_usage_json_probe(
                    cache_path=cache_path,
                    lock_path=lock_path,
                    agy_bin="/bin/echo",
                    force=True,
                )
            self.assertTrue(stale_res["stale"])
            self.assertTrue(stale_res["from_cache"])
            self.assertEqual(stale_res["buckets"][0]["weekly_pct"], 77.0)

    def test_strips_adc_auth_and_reads_cli_log_account(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_path = root / "usage_snapshot.json"
            lock_path = root / "usage_probe.lock"
            cli_log = root / "cli.log"
            cli_log.write_text(
                "applyAuthResult: email=pro@example.com, authMethod=consumer, quotaProject=\n",
                encoding="utf-8",
            )

            captured_env = {}

            def _fake_run(cmd, *, env, **kwargs):
                captured_env.update(env)
                return mock.Mock(returncode=0, stdout=SAMPLE_USAGE_JSON, stderr="")

            with mock.patch.dict(os.environ, {"AGY_ADC_AUTH": "1"}):
                with mock.patch("faiz_dash.collectors.usage_probe.subprocess.run", side_effect=_fake_run):
                    res = run_usage_json_probe(
                        cache_path=cache_path,
                        lock_path=lock_path,
                        cli_log_path=cli_log,
                        agy_bin="/usr/local/bin/agy",
                        force=True,
                    )

            self.assertNotIn("AGY_ADC_AUTH", captured_env)
            self.assertFalse(res["stale"])
            self.assertFalse(res["from_cache"])
            self.assertEqual(res["account"], "pro@example.com")
            self.assertEqual(len(res["buckets"]), 2)

    def test_lock_contention_returns_cached_snapshot_without_spawning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_path = root / "usage_snapshot.json"
            lock_path = root / "usage_probe.lock"
            cache_path.write_text(
                json.dumps({
                    "account": "locked@example.com",
                    "pty_fetched_epoch": int(time.time()),
                    "buckets": [{"group_name": "GEMINI MODELS", "weekly_pct": 66.0}],
                }),
                encoding="utf-8",
            )
            fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                with mock.patch("faiz_dash.collectors.usage_probe.subprocess.run") as run_mock:
                    res = run_usage_json_probe(
                        cache_path=cache_path,
                        lock_path=lock_path,
                        agy_bin="/usr/local/bin/agy",
                        force=True,
                    )
                run_mock.assert_not_called()
                self.assertTrue(res.get("lock_busy"))
                self.assertEqual(res["account"], "locked@example.com")
            finally:
                fcntl.flock(fd, fcntl.LOCK_UN)
                os.close(fd)

    def test_parse_ps_eww_channels(self) -> None:
        ps_text = "\n".join(
            [
                "101 /usr/local/bin/agy --dangerously-skip-permissions SHELL=/bin/zsh",
                "102 /usr/local/bin/agy --model gemini-4-hydrogen-medium AGY_ADC_AUTH=1 USER=dev",
                "103 /usr/local/bin/agy FAIZ_NO_DASH=1 TERM=xterm-256color",
                "104 /bin/zsh -c agy",
            ]
        )
        pro, gcp = parse_ps_eww_channels(ps_text)
        self.assertEqual(pro, 1)
        self.assertEqual(gcp, 1)

    def test_incremental_transcript_byte_offset(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_path = root / "conversation_summaries.db"
            brain_dir = root / "brain"
            offsets_path = root / "dash_offsets.json"
            conv_id = "conv-123"
            t_dir = brain_dir / conv_id / ".system_generated" / "logs"
            t_dir.mkdir(parents=True)
            t_file = t_dir / "transcript.jsonl"

            now = datetime.now(timezone.utc)
            ts_recent = now.isoformat().replace("+00:00", "Z")

            conn = sqlite3.connect(db_path)
            conn.execute(
                "CREATE TABLE conversation_summaries "
                "(conversation_id TEXT PRIMARY KEY, last_modified_time TEXT, not_fully_idle INTEGER)"
            )
            conn.execute(
                "INSERT INTO conversation_summaries VALUES (?, ?, ?)",
                (conv_id, ts_recent, 1),
            )
            conn.commit()
            conn.close()

            line1 = json.dumps(
                {
                    "created_at": ts_recent,
                    "model": "gemini-4-hydrogen-high",
                    "input_tokens": 1000,
                    "cache_read_tokens": 800,
                    "output_tokens": 200,
                }
            )
            t_file.write_text(line1 + "\n", encoding="utf-8")

            burn1 = collect_transcript_burn(
                db_path=db_path,
                brain_dir=brain_dir,
                offsets_path=offsets_path,
                now_epoch=now.timestamp(),
            )
            self.assertEqual(burn1.tokens_1h, 1200)
            self.assertEqual(burn1.tokens_24h, 1200)
            self.assertAlmostEqual(burn1.cache_hit_rate, round(800 / 1800, 4))
            self.assertEqual(burn1.active_sessions, 1)

            saved_offset_1 = json.loads(offsets_path.read_text(encoding="utf-8"))[conv_id]["byte_offset"]
            self.assertEqual(saved_offset_1, t_file.stat().st_size)

            line2 = json.dumps(
                {
                    "created_at": ts_recent,
                    "model": "gemini-4-neon-high",
                    "input_tokens": 1000,
                    "cache_read_tokens": 200,
                    "output_tokens": 300,
                }
            )
            with t_file.open("a", encoding="utf-8") as fh:
                fh.write(line2 + "\n")

            burn2 = collect_transcript_burn(
                db_path=db_path,
                brain_dir=brain_dir,
                offsets_path=offsets_path,
                now_epoch=now.timestamp(),
            )
            self.assertEqual(burn2.tokens_1h, 2500)
            self.assertEqual(burn2.tokens_24h, 2500)
            self.assertAlmostEqual(burn2.cache_hit_rate, round(1000 / 3000, 4))
            self.assertEqual(burn2.by_model_24h["gemini-4-hydrogen-high"], 1200)
            self.assertEqual(burn2.by_model_24h["gemini-4-neon-high"], 1300)

    def test_cooldown_reuses_fresh_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_path = root / "usage_snapshot.json"
            lock_path = root / "usage_probe.lock"
            cache_path.write_text(
                json.dumps(
                    {
                        "account": "cached@example.com",
                        "buckets": [{"group_name": "GEMINI MODELS", "weekly_pct": 88.0}],
                    }
                ),
                encoding="utf-8",
            )
            res = run_usage_json_probe(
                cache_path=cache_path,
                lock_path=lock_path,
                agy_bin="/nonexistent/agy",
                cooldown_sec=120.0,
                force=False,
            )
            self.assertTrue(res.get("from_cache"))
            self.assertEqual(res["account"], "cached@example.com")

    def test_redact_secrets(self) -> None:
        raw = "key=sk-abc1234567890 google=AIzaSyDummyKey123456789 auth=Bearer tok_secret_xyz123"
        redacted = redact_secrets(raw)
        self.assertNotIn("sk-abc1234567890", redacted)
        self.assertNotIn("AIzaSyDummyKey123456789", redacted)
        self.assertNotIn("tok_secret_xyz123", redacted)
        self.assertIn("sk-***", redacted)
        self.assertIn("AIzaSy***", redacted)
        self.assertIn("Bearer ***", redacted)

    def test_ch_map_attribution_24h_mtime_scan_and_gcp_win_gc(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            brain_dir = root / "brain"
            cache_dir = root / "cache"
            ch_dir = cache_dir / "ch_map"
            win_dir = cache_dir / "gcp_win"
            ch_dir.mkdir(parents=True)
            win_dir.mkdir(parents=True)
            offsets_path = root / "dash_offsets.json"
            now = datetime.now(timezone.utc)
            now_ep = now.timestamp()
            ts_recent = now.isoformat().replace("+00:00", "Z")

            # Create 12 sessions across 24h (> old SQLite LIMIT 10!)
            # conv-mix starts on 'sub', switches to 'gcp' mid-session
            for idx in range(12):
                cid = f"conv-{idx:02d}"
                t_dir = brain_dir / cid / ".system_generated" / "logs"
                t_dir.mkdir(parents=True)
                t_file = t_dir / "transcript.jsonl"
                if idx == 0:
                    l1 = json.dumps({"created_at": ts_recent, "model": "claude-sonnet", "input_tokens": 100, "cache_read_tokens": 900, "output_tokens": 50}) + "\n"
                    l2 = json.dumps({"created_at": ts_recent, "model": "gemini-4-hydrogen", "input_tokens": 300, "cache_read_tokens": 700, "output_tokens": 100}) + "\n"
                    t_file.write_text(l1 + l2, encoding="utf-8")
                    off1 = len(l1.encode("utf-8"))
                    off2 = off1 + len(l2.encode("utf-8"))
                    (ch_dir / f"{cid}.log").write_text(
                        f"{off1}\t{int(now_ep - 20)}\tsub\n{off2}\t{int(now_ep - 5)}\tgcp\n",
                        encoding="utf-8",
                    )
                elif idx == 11:
                    # Legacy session with no ch_map
                    t_file.write_text(
                        json.dumps({"created_at": ts_recent, "model": "gemini-4-neon", "input_tokens": 50, "cache_read_tokens": 0, "output_tokens": 50}) + "\n",
                        encoding="utf-8",
                    )
                else:
                    t_file.write_text(
                        json.dumps({"created_at": ts_recent, "model": "gemini-4-hydrogen", "input_tokens": 200, "cache_read_tokens": 0, "output_tokens": 50}) + "\n",
                        encoding="utf-8",
                    )
                    (ch_dir / f"{cid}.log").write_text(f"2000\t{int(now_ep - 10)}\tgcp\n", encoding="utf-8")

            # Two active gcp_win .tsv files + one stale (>10m) .tsv to test GC
            fresh_a = win_dir / "conv-00.tsv"
            fresh_b = win_dir / "conv-01.tsv"
            stale_tsv = win_dir / "conv-old.tsv"
            fresh_a.write_text(f"# sz=100\n1\t{int(now_ep - 15)}\t50000\n", encoding="utf-8")
            fresh_b.write_text(f"# sz=100\n1\t{int(now_ep - 5)}\t75000\n", encoding="utf-8")
            stale_tsv.write_text(f"# sz=10\n1\t{int(now_ep - 900)}\t999999\n", encoding="utf-8")
            os.utime(stale_tsv, (now_ep - 700, now_ep - 700))

            burn = collect_transcript_burn(
                db_path=root / "missing.db",
                brain_dir=brain_dir,
                offsets_path=offsets_path,
                cache_dir=cache_dir,
                now_epoch=now_ep,
            )
            self.assertEqual(burn.active_sessions, 12)
            self.assertIn("sub", burn.by_channel)
            self.assertIn("gcp", burn.by_channel)
            self.assertIn("legacy", burn.by_channel)
            self.assertEqual(burn.by_channel["sub"].tokens_24h, 150)
            self.assertEqual(burn.by_channel["gcp"].tokens_24h, 400 + 10 * 250)
            self.assertEqual(burn.by_channel["legacy"].tokens_24h, 100)
            self.assertEqual(burn.gcp_tpm_60, 125_000)
            self.assertEqual(burn.gcp_rpm_60, 2)
            self.assertEqual(burn.gcp_active_cids, 2)
            self.assertFalse(stale_tsv.exists())

    def test_usage_probe_no_pty_preserves_old_sub_buckets_up_to_30d(self) -> None:
        import asyncio
        from faiz_dash.collectors.usage_probe import UsageProbe

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_dir = root / "cache"
            cache_dir.mkdir(parents=True)
            now_ep = time.time()
            # 2-hour-old Sub cache (>5m normal TTL, <30d preservation limit)
            (cache_dir / "usage_snapshot.json").write_text(
                json.dumps({
                    "account": "sub-user@example.com",
                    "pty_fetched_epoch": int(now_ep - 7200),
                    "buckets": [
                        {"group_name": "GEMINI MODELS", "five_hour_pct": 88.0, "weekly_pct": 91.0},
                    ],
                }),
                encoding="utf-8",
            )
            probe = UsageProbe(cache_dir=cache_dir)
            with mock.patch("faiz_dash.collectors.usage_probe.detect_process_channels", return_value=mock.Mock(sub_count=0, gcp_count=1, quota_project="", active_auth_method="gcp_adc")), \
                 mock.patch("faiz_dash.collectors.usage_probe.collect_transcript_burn", return_value=mock.Mock(tokens_1h=10, tokens_24h=20, cache_hit_rate=0.5, active_sessions=1, by_model_24h={}, by_channel={}, gcp_tpm_60=0, gcp_rpm_60=0, gcp_active_cids=1)):
                snap = asyncio.run(probe.collect(probe_pty=False))
            self.assertEqual(snap.account, "sub-user@example.com")
            self.assertEqual(snap.pty_fetched_epoch, int(now_ep - 7200))
            self.assertEqual(len(snap.buckets), 1)
            self.assertAlmostEqual(snap.buckets[0].five_hour_pct or 0.0, 88.0)

    def test_telemetry_hook_sessionstart_posttool_and_channel_switch(self) -> None:
        import subprocess

        telemetry_py = Path.home() / ".agents" / "scripts" / "telemetry.py"
        if not telemetry_py.exists():
            self.skipTest("telemetry.py not present")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fake_home = root / "home"
            cid = "cid-hook-smoke"
            logs_dir = fake_home / ".gemini" / "antigravity-cli" / "brain" / cid / ".system_generated" / "logs"
            logs_dir.mkdir(parents=True)
            t_file = logs_dir / "transcript.jsonl"
            now_s = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
            t_file.write_text(
                json.dumps({"step_index": 1, "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": now_s, "input_tokens": 4000, "cache_read_tokens": 16000, "output_tokens": 500}) + "\n",
                encoding="utf-8",
            )
            hook_in = json.dumps({"hookEventName": "PostToolUse", "conversationId": cid, "transcriptPath": str(t_file), "toolCall": {"name": "read_file"}}).encode("utf-8")

            env_gcp = {**os.environ, "HOME": str(fake_home), "AGY_ADC_AUTH": "1"}
            res1 = subprocess.run([sys.executable, str(telemetry_py), "hook"], input=hook_in, env=env_gcp, capture_output=True)
            self.assertEqual(res1.returncode, 0)
            ch_log = fake_home / ".agents" / "cache" / "ch_map" / f"{cid}.log"
            win_tsv = fake_home / ".agents" / "cache" / "gcp_win" / f"{cid}.tsv"
            self.assertTrue(ch_log.exists())
            self.assertIn("\tgcp\n", ch_log.read_text(encoding="utf-8"))
            self.assertTrue(win_tsv.exists())
            tsv_lines = win_tsv.read_text(encoding="utf-8").splitlines()
            self.assertTrue(tsv_lines[0].startswith("# sz="))
            self.assertIn("\t20500", tsv_lines[1])

            # Resuming same conversation in Sub mode (SessionStart) unlinks stale .tsv and logs sub
            env_sub = {k: v for k, v in env_gcp.items() if k != "AGY_ADC_AUTH"}
            sub_in = json.dumps({"hookEventName": "SessionStart", "conversationId": cid, "transcriptPath": str(t_file)}).encode("utf-8")
            res2 = subprocess.run([sys.executable, str(telemetry_py), "hook"], input=sub_in, env=env_sub, capture_output=True)
            self.assertEqual(res2.returncode, 0)
            self.assertFalse(win_tsv.exists())
            self.assertIn("\tsub\n", ch_log.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
