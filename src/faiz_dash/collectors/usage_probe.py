"""Native `agy usage --json` probe, channel detection, and incremental transcript burn collector."""

from __future__ import annotations

import asyncio
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import time
from typing import Any, Optional

from ..gateways.exec_util import resolve_binary, run_exec
from ..models import (
    ChannelBurnSummary,
    ModelBucketQuota,
    ProcessChannelInfo,
    QuotaSnapshot,
    TokenBurnStats,
)
from ..store import DEFAULT_CACHE_DIR, atomic_write_json

DEFAULT_AGY_BIN = resolve_binary("agy", "/usr/local/bin/agy", "/opt/homebrew/bin/agy")
DEFAULT_DB_PATH = Path.home() / ".gemini" / "antigravity-cli" / "conversation_summaries.db"
DEFAULT_BRAIN_DIR = Path.home() / ".gemini" / "antigravity-cli" / "brain"
DEFAULT_CLI_LOG = Path.home() / ".gemini" / "antigravity-cli" / "cli.log"

_MODELS_RE = re.compile(r"Models within this group:\s*([^\r\n]+)")
_AUTH_LOG_RE = re.compile(
    r"applyAuthResult:\s*email=[^,]+,\s*authMethod=([a-zA-Z0-9_-]+),\s*quotaProject=([^\s,]*)"
)
_AUTH_EMAIL_RE = re.compile(r"applyAuthResult:\s*email=([^,\s]+)")


def _parse_rfc3339_utc(ts_str: str) -> Optional[float]:
    """Parse RFC3339/ISO-8601 UTC timestamps including Go 9-digit nanoseconds."""
    if not isinstance(ts_str, str) or not ts_str.strip():
        return None
    normalized = ts_str.strip()
    if normalized.endswith("Z"):
        normalized = normalized[:-1] + "+00:00"
    normalized = re.sub(r"\.(\d{6})\d+(?=[+-]\d{2}:\d{2}$|$)", r".\1", normalized)
    try:
        dt = datetime.fromisoformat(normalized)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()


def _format_refresh_from_reset(
    reset_epoch: Optional[float],
    now_epoch: float,
    remaining_fraction: float,
) -> str:
    if remaining_fraction >= 1.0 or reset_epoch is None or reset_epoch <= 86400.0:
        return "Quota available"
    delta = max(0, int(reset_epoch - now_epoch))
    if delta < 60:
        return "Refreshes in <1m"
    hours, rem = divmod(delta, 3600)
    mins = rem // 60
    if hours > 0:
        return f"Refreshes in {hours}h {mins}m"
    return f"Refreshes in {mins}m"


def parse_usage_json(raw_json: str, *, now_epoch: Optional[float] = None) -> dict[str, Any]:
    """Parse `agy usage --json` output into normalized quota bucket dicts."""
    payload = json.loads(raw_json)
    if not isinstance(payload, dict):
        raise ValueError("Usage JSON root must be an object")
    if str(payload.get("status") or "").upper() == "ERROR":
        raise ValueError("Usage JSON reported ERROR status")

    cmd_data = (payload.get("command") or {}).get("data")
    if not isinstance(cmd_data, dict):
        raise ValueError("Missing command.data in usage JSON")

    groups = cmd_data.get("groups")
    if not isinstance(groups, list) or not groups:
        raise ValueError("Empty or missing groups in usage JSON")

    now_ts = now_epoch if now_epoch is not None else time.time()
    buckets: list[dict[str, Any]] = []

    for group in groups:
        if not isinstance(group, dict):
            raise ValueError("Invalid group entry in usage JSON")
        group_name = str(group.get("name") or "").strip().upper()
        if not group_name:
            raise ValueError("Missing group name in usage JSON")

        desc = str(group.get("description") or "")
        m_match = _MODELS_RE.search(desc)
        models = [m.strip() for m in m_match.group(1).split(",") if m.strip()] if m_match else []

        raw_buckets = group.get("buckets")
        if not isinstance(raw_buckets, list) or not raw_buckets:
            raise ValueError(f"Missing buckets for group {group_name}")

        weekly_pct: Optional[float] = None
        weekly_refresh = ""
        five_hour_pct: Optional[float] = None
        five_hour_refresh = ""

        for item in raw_buckets:
            if not isinstance(item, dict):
                raise ValueError("Invalid bucket entry in usage JSON")
            frac = item.get("remaining_fraction")
            if isinstance(frac, bool) or not isinstance(frac, (int, float)) or frac < 0.0 or frac > 1.0:
                raise ValueError(f"Invalid remaining_fraction: {frac!r}")
            reset_raw = item.get("reset_time")
            if reset_raw is None or (isinstance(reset_raw, str) and not reset_raw.strip()):
                if float(frac) >= 1.0:
                    reset_ep = None
                else:
                    raise ValueError(f"Invalid reset_time: {reset_raw!r}")
            else:
                reset_ep = _parse_rfc3339_utc(reset_raw if isinstance(reset_raw, str) else "")
                if reset_ep is None:
                    raise ValueError(f"Invalid reset_time: {reset_raw!r}")

            pct = round(float(frac) * 100.0, 2)
            refresh_str = _format_refresh_from_reset(reset_ep, now_ts, float(frac))
            win = str(item.get("window") or "").strip().lower()
            bid = str(item.get("id") or "").strip().lower()

            if win == "weekly" or "weekly" in bid:
                weekly_pct = pct
                weekly_refresh = refresh_str
            elif win == "5h" or "5h" in bid:
                five_hour_pct = pct
                five_hour_refresh = refresh_str

        if weekly_pct is None and five_hour_pct is None:
            raise ValueError(f"No recognized windows in group {group_name}")

        buckets.append(
            {
                "group_name": group_name,
                "models": models,
                "weekly_pct": weekly_pct,
                "weekly_refresh": weekly_refresh,
                "five_hour_pct": five_hour_pct,
                "five_hour_refresh": five_hour_refresh,
            }
        )

    if not buckets:
        raise ValueError("No valid quota buckets parsed from usage JSON")

    return {"account": "", "buckets": buckets}


def _read_account_from_cli_log(cli_log_path: Path = DEFAULT_CLI_LOG) -> str:
    if not cli_log_path.exists():
        return ""
    try:
        size = cli_log_path.stat().st_size
        read_from = max(0, size - 32_768)
        with cli_log_path.open("rb") as fh:
            fh.seek(read_from)
            tail = fh.read().decode("utf-8", errors="replace")
        matches = _AUTH_EMAIL_RE.findall(tail)
        return matches[-1].strip() if matches else ""
    except OSError:
        return ""


def _read_fresh_usage_cache(cache_path: Path, cooldown_sec: float) -> Optional[dict[str, Any]]:
    if not cache_path.exists():
        return None
    try:
        st_mt = cache_path.stat().st_mtime
        data = json.loads(cache_path.read_text(encoding="utf-8"))
        if not isinstance(data, dict) or not data.get("buckets"):
            return None
        fetched_ep = float(data.get("pty_fetched_epoch") or st_mt)
        age = time.time() - fetched_ep
        if age > cooldown_sec:
            return None
        data["pty_fetched_epoch"] = int(fetched_ep)
        data["from_cache"] = True
        data["stale"] = bool(data.get("stale", False))
        return data
    except Exception:
        return None


def _fallback_stale_cache(cache_file: Path, error_msg: str, *, lock_busy: bool = False) -> dict[str, Any]:
    cached = _read_fresh_usage_cache(cache_file, 30 * 86400.0)
    if cached is not None:
        cached["stale"] = True
        cached["from_cache"] = True
        cached["error"] = error_msg
        if lock_busy:
            cached["lock_busy"] = True
        return cached
    out: dict[str, Any] = {"account": "", "buckets": [], "error": error_msg, "stale": True}
    if lock_busy:
        out["lock_busy"] = True
    return out


def run_usage_json_probe(
    *,
    cache_path: Optional[Path] = None,
    lock_path: Optional[Path] = None,
    agy_bin: str = DEFAULT_AGY_BIN,
    cli_log_path: Path = DEFAULT_CLI_LOG,
    cooldown_sec: float = 35.0,
    timeout_sec: float = 20.0,
    force: bool = False,
) -> dict[str, Any]:
    """Run `agy usage --json` under non-blocking flock with stale-cache fallback."""
    cache_file = cache_path or (DEFAULT_CACHE_DIR / "usage_snapshot.json")
    lock_file = lock_path or (DEFAULT_CACHE_DIR / "usage_probe.lock")
    lock_file.parent.mkdir(parents=True, exist_ok=True)

    if not force:
        cached = _read_fresh_usage_cache(cache_file, cooldown_sec)
        if cached is not None:
            return cached

    lock_fd = os.open(str(lock_file), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            cached = _read_fresh_usage_cache(cache_file, max(cooldown_sec, 3600.0))
            if cached is not None:
                cached["lock_busy"] = True
                return cached
            return _fallback_stale_cache(cache_file, "usage probe lock busy", lock_busy=True)

        if not force:
            cached = _read_fresh_usage_cache(cache_file, cooldown_sec)
            if cached is not None:
                return cached

        env = os.environ.copy()
        env["FAIZ_NO_DASH"] = "1"
        env["FAIZ_STATUSLINE_SILENT"] = "1"
        env.pop("AGY_ADC_AUTH", None)

        try:
            proc = subprocess.run(
                [agy_bin, "usage", "--json"],
                env=env,
                text=True,
                capture_output=True,
                timeout=timeout_sec,
            )
        except subprocess.TimeoutExpired:
            return _fallback_stale_cache(cache_file, f"agy usage --json timed out after {timeout_sec:.0f}s")
        except OSError as exc:
            return _fallback_stale_cache(cache_file, f"agy usage --json failed to launch: {exc}")

        if proc.returncode != 0:
            err_tail = (proc.stderr or proc.stdout or "").strip().splitlines()
            msg = err_tail[-1] if err_tail else f"exit code {proc.returncode}"
            return _fallback_stale_cache(cache_file, f"agy usage --json error: {msg}")

        try:
            parsed = parse_usage_json(proc.stdout)
        except (json.JSONDecodeError, ValueError) as exc:
            return _fallback_stale_cache(cache_file, f"agy usage --json parse error: {exc}")

        account = _read_account_from_cli_log(cli_log_path)
        if not account:
            prev = _read_fresh_usage_cache(cache_file, 30 * 86400.0)
            if prev:
                account = str(prev.get("account") or "")

        parsed["account"] = account
        parsed["from_cache"] = False
        parsed["stale"] = False
        parsed["pty_fetched_epoch"] = int(time.time())
        return parsed
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(lock_fd)


run_pty_usage_probe = run_usage_json_probe


def parse_ps_eww_channels(ps_output: str) -> tuple[int, int]:
    """Count running Sub vs GCP (`AGY_ADC_AUTH=1`) agy CLI processes from `ps eww`."""
    sub_count = 0
    gcp_count = 0
    for line in ps_output.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        parts = stripped.split(None, 2)
        if len(parts) < 2:
            continue
        exe = parts[1]
        if Path(exe).name != "agy":
            continue
        if "FAIZ_NO_DASH=1" in stripped:
            continue
        if "AGY_ADC_AUTH=1" in stripped:
            gcp_count += 1
        else:
            sub_count += 1
    return sub_count, gcp_count


async def detect_process_channels(
    *,
    cli_log_path: Path = DEFAULT_CLI_LOG,
    semaphore: Optional[asyncio.Semaphore] = None,
) -> ProcessChannelInfo:
    """Identify active `faiz`(Sub) vs `faiz-gcp` processes and last cli.log auth result."""
    res = await run_exec(["ps", "eww", "-axo", "pid,command"], semaphore=semaphore, timeout=3.0)
    sub_count, gcp_count = parse_ps_eww_channels(res.stdout) if res.returncode == 0 else (0, 0)

    auth_method = ""
    quota_project = ""
    if cli_log_path.exists():
        try:
            size = cli_log_path.stat().st_size
            read_from = max(0, size - 32_768)
            with cli_log_path.open("rb") as fh:
                fh.seek(read_from)
                tail = fh.read().decode("utf-8", errors="replace")
            matches = _AUTH_LOG_RE.findall(tail)
            if matches:
                auth_method, quota_project = matches[-1]
        except OSError:
            pass

    if not quota_project and (gcp_count > 0 or os.environ.get("AGY_ADC_AUTH") == "1"):
        env_creds = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "").strip()
        adc_file = Path(env_creds).expanduser() if env_creds else (Path.home() / ".config" / "gcloud" / "application_default_credentials.json")
        if adc_file.is_file():
            try:
                adc_obj = json.loads(adc_file.read_text(encoding="utf-8"))
                if isinstance(adc_obj, dict):
                    qp = str(adc_obj.get("quota_project_id") or "").strip()
                    if qp and qp != "your-gcp-project":
                        quota_project = qp
            except Exception:
                pass

    return ProcessChannelInfo(
        sub_count=sub_count,
        gcp_count=gcp_count,
        quota_project=quota_project.strip(),
        active_auth_method=auth_method.strip(),
    )


def _parse_iso_timestamp(ts_str: str) -> Optional[float]:
    return _parse_rfc3339_utc(ts_str)


_SAFE_CID_RE = re.compile(r"[^a-zA-Z0-9._-]")


def _safe_cid(cid: str) -> str:
    cleaned = _SAFE_CID_RE.sub("_", (cid or "").strip())
    return (cleaned or "unknown")[:180]


def _read_ch_map_entries(ch_map_dir: Path, conv_id: str) -> list[tuple[int, str]]:
    if not ch_map_dir.is_dir():
        return []
    log_path = ch_map_dir / f"{_safe_cid(conv_id)}.log"
    if not log_path.is_file():
        return []
    entries: list[tuple[int, str]] = []
    try:
        for raw_ln in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
            parts = raw_ln.strip().split("\t")
            if len(parts) >= 3 and parts[0].isdigit():
                ch = parts[2].strip()
                if ch in {"legacy", "sub", "gcp"}:
                    entries.append((int(parts[0]), ch))
    except OSError:
        return []
    return entries


def _resolve_channel_at_offset(entries: list[tuple[int, str]], line_end_offset: Optional[int]) -> str:
    if not entries:
        return "legacy"
    if line_end_offset is None:
        return entries[-1][1]
    for eof, ch in entries:
        if eof >= line_end_offset:
            return ch
    return entries[-1][1]


def _aggregate_gcp_win(gcp_win_dir: Path, now_ts: float) -> tuple[int, int, int]:
    """Sum active 60s GCP TSV shards and prune stale shards (>10m)."""
    if not gcp_win_dir.is_dir():
        return 0, 0, 0
    tpm = 0
    rpm = 0
    active_cids = 0
    cutoff_win = now_ts - 60.0
    cutoff_gc = now_ts - 600.0
    try:
        entries = list(gcp_win_dir.iterdir())
    except OSError:
        return 0, 0, 0
    for entry in entries:
        if not entry.is_file() or not entry.name.endswith(".tsv"):
            continue
        try:
            st = entry.stat()
        except OSError:
            continue
        if st.st_mtime < cutoff_gc:
            try:
                entry.unlink()
            except OSError:
                pass
            continue
        file_has_recent = False
        try:
            for raw_ln in entry.read_text(encoding="utf-8", errors="replace").splitlines():
                s_ln = raw_ln.strip()
                if not s_ln or s_ln.startswith("#"):
                    continue
                parts = s_ln.split("\t")
                if len(parts) < 3:
                    continue
                try:
                    ts_i = int(parts[1])
                    gross = int(parts[2])
                except ValueError:
                    continue
                if cutoff_win <= ts_i <= now_ts + 10.0:
                    tpm += max(0, gross)
                    rpm += 1
                    file_has_recent = True
        except OSError:
            continue
        if file_has_recent:
            active_cids += 1
    return tpm, rpm, active_cids


def collect_transcript_burn(
    *,
    db_path: Path = DEFAULT_DB_PATH,
    brain_dir: Path = DEFAULT_BRAIN_DIR,
    offsets_path: Optional[Path] = None,
    cache_dir: Optional[Path] = None,
    now_epoch: Optional[float] = None,
) -> TokenBurnStats:
    """Incrementally scan all 24h transcripts by byte_offset for Sub/GCP/Legacy burn."""
    now_ts = now_epoch if now_epoch is not None else time.time()
    cutoff_24h = now_ts - 86400.0
    cutoff_1h = now_ts - 3600.0
    offsets_file = offsets_path or (DEFAULT_CACHE_DIR / "dash_offsets.json")
    active_cache_dir = cache_dir or (offsets_file.parent if offsets_path is not None else DEFAULT_CACHE_DIR)
    ch_map_dir = active_cache_dir / "ch_map"

    offsets_state: dict[str, Any] = {}
    if offsets_file.exists():
        try:
            loaded = json.loads(offsets_file.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                offsets_state = loaded
        except Exception:
            offsets_state = {}

    db_idle_flags: dict[str, bool] = {}
    if db_path.exists():
        try:
            conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=2.0)
            try:
                conn.execute("PRAGMA query_only = ON")
                cur = conn.execute("SELECT conversation_id, not_fully_idle FROM conversation_summaries")
                for cid_val, idle_flag in cur.fetchall():
                    if cid_val:
                        db_idle_flags[str(cid_val)] = bool(idle_flag)
            finally:
                conn.close()
        except sqlite3.Error:
            db_idle_flags = {}

    recent_transcripts: list[tuple[str, Path, os.stat_result]] = []
    if brain_dir.is_dir():
        try:
            for conv_dir in brain_dir.iterdir():
                if not conv_dir.is_dir() or conv_dir.name.startswith("."):
                    continue
                t_path = conv_dir / ".system_generated" / "logs" / "transcript.jsonl"
                if not t_path.is_file():
                    continue
                try:
                    st = t_path.stat()
                except OSError:
                    continue
                if st.st_mtime >= cutoff_24h:
                    recent_transcripts.append((conv_dir.name, t_path, st))
        except OSError:
            pass

    if db_idle_flags:
        active_sessions = sum(1 for flag in db_idle_flags.values() if flag)
    else:
        active_sessions = sum(1 for _, _, st in recent_transcripts if st.st_mtime >= (now_ts - 180.0))

    changed = False
    for conv_id, t_path, st in recent_transcripts:
        entry = offsets_state.get(conv_id)
        if not isinstance(entry, dict):
            entry = {"byte_offset": 0, "mtime": 0.0, "records": []}
            offsets_state[conv_id] = entry

        prev_offset = int(entry.get("byte_offset", 0))
        records: list[dict[str, Any]] = list(entry.get("records", []))

        if st.st_size < prev_offset:
            prev_offset = 0
            records = []

        if st.st_size > prev_offset:
            try:
                with t_path.open("rb") as fh:
                    fh.seek(prev_offset)
                    chunk = fh.read()
                last_nl = chunk.rfind(b"\n")
                if last_nl != -1:
                    complete_bytes = chunk[: last_nl + 1]
                    new_offset = prev_offset + len(complete_bytes)
                    cursor = prev_offset
                    for raw_b_line in complete_bytes.splitlines(keepends=True):
                        cursor += len(raw_b_line)
                        line = raw_b_line.decode("utf-8", errors="replace").strip()
                        if not line:
                            continue
                        try:
                            obj = json.loads(line)
                        except json.JSONDecodeError:
                            continue
                        in_tok = int(obj.get("input_tokens") or 0)
                        cache_tok = int(obj.get("cache_read_tokens") or 0)
                        out_tok = int(obj.get("output_tokens") or 0)
                        if in_tok == 0 and cache_tok == 0 and out_tok == 0:
                            continue
                        ts_val = _parse_iso_timestamp(str(obj.get("created_at") or "")) or st.st_mtime
                        records.append(
                            {
                                "ts": ts_val,
                                "model": str(obj.get("model") or "unknown"),
                                "in": in_tok,
                                "cache": cache_tok,
                                "out": out_tok,
                                "off": cursor,
                            }
                        )
                    entry["byte_offset"] = new_offset
                    entry["mtime"] = st.st_mtime
                    changed = True
            except OSError:
                pass

        pruned = [r for r in records if float(r.get("ts", 0)) >= cutoff_24h]
        if len(pruned) != len(records):
            changed = True
        entry["records"] = pruned[-1000:]

    if changed:
        for ent in offsets_state.values():
            if isinstance(ent, dict) and float(ent.get("mtime", 0.0)) < cutoff_24h:
                ent["records"] = []
        if len(offsets_state) > 100:
            sorted_keys = sorted(
                offsets_state.keys(),
                key=lambda k: float(offsets_state[k].get("mtime", 0.0)),
                reverse=True,
            )[:100]
            offsets_state = {k: offsets_state[k] for k in sorted_keys}
        atomic_write_json(offsets_file, offsets_state, max_bytes=1_048_576)

    tokens_1h = 0
    tokens_24h = 0
    total_input_24h = 0
    total_cache_24h = 0
    by_model: dict[str, int] = {}

    ch_acc: dict[str, dict[str, Any]] = {}
    for ch_key in ("sub", "gcp", "legacy"):
        ch_acc[ch_key] = {
            "t1h": 0,
            "t24h": 0,
            "inp": 0,
            "cache": 0,
            "models": {},
            "cids": set(),
        }

    recent_mtime_by_cid = {cid: st.st_mtime for cid, _, st in recent_transcripts}

    for conv_id, entry in offsets_state.items():
        if not isinstance(entry, dict):
            continue
        recs = entry.get("records", [])
        if not recs:
            continue
        ch_entries = _read_ch_map_entries(ch_map_dir, conv_id)
        is_cid_active = bool(
            db_idle_flags.get(conv_id)
            or (recent_mtime_by_cid.get(conv_id, 0.0) >= (now_ts - 180.0))
        )
        for rec in recs:
            ts_val = float(rec.get("ts", 0.0))
            if ts_val < cutoff_24h:
                continue
            in_tok = int(rec.get("in", 0))
            cache_tok = int(rec.get("cache", 0))
            out_tok = int(rec.get("out", 0))
            total_tok = in_tok + out_tok
            model = str(rec.get("model") or "unknown")
            rec_off = rec.get("off")
            ch_name = _resolve_channel_at_offset(ch_entries, int(rec_off) if rec_off is not None else None)
            if ch_name not in ch_acc:
                ch_name = "legacy"

            tokens_24h += total_tok
            total_input_24h += in_tok
            total_cache_24h += cache_tok
            by_model[model] = by_model.get(model, 0) + total_tok
            if ts_val >= cutoff_1h:
                tokens_1h += total_tok

            bucket = ch_acc[ch_name]
            bucket["t24h"] += total_tok
            bucket["inp"] += in_tok
            bucket["cache"] += cache_tok
            bucket["models"][model] = bucket["models"].get(model, 0) + total_tok
            if is_cid_active:
                bucket["cids"].add(conv_id)
            if ts_val >= cutoff_1h:
                bucket["t1h"] += total_tok

    total_prompt_24h = total_input_24h + total_cache_24h
    hit_rate = (total_cache_24h / total_prompt_24h) if total_prompt_24h > 0 else 0.0
    hit_rate = max(0.0, min(1.0, hit_rate))

    by_channel: dict[str, ChannelBurnSummary] = {}
    for ch_key, b in ch_acc.items():
        if b["t24h"] == 0 and not b["cids"] and ch_key == "legacy":
            continue
        ch_den = b["inp"] + b["cache"]
        ch_hit = max(0.0, min(1.0, (b["cache"] / ch_den) if ch_den > 0 else 0.0))
        by_channel[ch_key] = ChannelBurnSummary(
            tokens_1h=b["t1h"],
            tokens_24h=b["t24h"],
            cache_hit_rate=round(ch_hit, 4),
            active_sessions=len(b["cids"]),
            by_model_24h=dict(sorted(b["models"].items(), key=lambda kv: kv[1], reverse=True)[:6]),
        )

    gcp_tpm_60, gcp_rpm_60, gcp_active_cids = _aggregate_gcp_win(active_cache_dir / "gcp_win", now_ts)

    return TokenBurnStats(
        tokens_1h=tokens_1h,
        tokens_24h=tokens_24h,
        cache_hit_rate=round(hit_rate, 4),
        active_sessions=active_sessions,
        by_model_24h=dict(sorted(by_model.items(), key=lambda kv: kv[1], reverse=True)[:6]),
        by_channel=by_channel,
        gcp_tpm_60=gcp_tpm_60,
        gcp_rpm_60=gcp_rpm_60,
        gcp_active_cids=gcp_active_cids,
    )


class UsageProbe:
    """Coordinator combining `agy usage --json`, channel ps/log detection, and transcript burn."""

    def __init__(
        self,
        *,
        cache_dir: Optional[Path] = None,
        agy_bin: str = DEFAULT_AGY_BIN,
        db_path: Path = DEFAULT_DB_PATH,
        brain_dir: Path = DEFAULT_BRAIN_DIR,
        cli_log_path: Path = DEFAULT_CLI_LOG,
        semaphore: Optional[asyncio.Semaphore] = None,
        pty_cooldown_sec: float = 15.0,
    ) -> None:
        self.cache_dir = cache_dir or DEFAULT_CACHE_DIR
        self.agy_bin = agy_bin
        self.db_path = db_path
        self.brain_dir = brain_dir
        self.cli_log_path = cli_log_path
        self.semaphore = semaphore
        self.pty_cooldown_sec = pty_cooldown_sec
        self._last_buckets: tuple[ModelBucketQuota, ...] = ()
        self._last_account: str = ""

    async def collect(self, *, probe_pty: bool = True, force_pty: bool = False) -> QuotaSnapshot:
        now_iso = datetime.now(timezone.utc).isoformat()
        channels_task = detect_process_channels(
            cli_log_path=self.cli_log_path,
            semaphore=self.semaphore,
        )
        burn_task = asyncio.to_thread(
            collect_transcript_burn,
            db_path=self.db_path,
            brain_dir=self.brain_dir,
            offsets_path=self.cache_dir / "dash_offsets.json",
            cache_dir=self.cache_dir,
        )

        probe_data: dict[str, Any] = {}
        error: Optional[str] = None
        source = "local"
        stale = False

        if probe_pty:
            try:
                probe_data = await asyncio.to_thread(
                    run_usage_json_probe,
                    cache_path=self.cache_dir / "usage_snapshot.json",
                    lock_path=self.cache_dir / "usage_probe.lock",
                    agy_bin=self.agy_bin,
                    cli_log_path=self.cli_log_path,
                    cooldown_sec=self.pty_cooldown_sec,
                    timeout_sec=20.0,
                    force=force_pty,
                )
                if probe_data.get("from_cache"):
                    source = "cache"
                elif probe_data.get("buckets"):
                    source = "cli_json"
                stale = bool(probe_data.get("stale", False))
                if probe_data.get("error"):
                    error = str(probe_data["error"])
            except Exception as exc:
                error = str(exc)
        else:
            cached = _read_fresh_usage_cache(self.cache_dir / "usage_snapshot.json", 30 * 86400.0)
            if cached:
                probe_data = cached
                source = "cache"
                stale = bool(cached.get("stale", False))

        channels, burn = await asyncio.gather(channels_task, burn_task)
        if burn.gcp_active_cids > channels.gcp_count:
            channels = ProcessChannelInfo(
                sub_count=channels.sub_count,
                gcp_count=burn.gcp_active_cids,
                quota_project=channels.quota_project,
                active_auth_method=channels.active_auth_method,
            )

        raw_buckets = probe_data.get("buckets") or []
        if raw_buckets:
            buckets = tuple(
                ModelBucketQuota(
                    group_name=str(b.get("group_name", "")),
                    models=tuple(b.get("models") or ()),
                    weekly_pct=b.get("weekly_pct"),
                    weekly_refresh=str(b.get("weekly_refresh", "")),
                    five_hour_pct=b.get("five_hour_pct"),
                    five_hour_refresh=str(b.get("five_hour_refresh", "")),
                )
                for b in raw_buckets
            )
            account = str(probe_data.get("account") or self._last_account)
            self._last_buckets = buckets
            self._last_account = account
        else:
            buckets = self._last_buckets
            account = self._last_account
            if buckets:
                stale = True

        fetched_epoch = int(
            probe_data.get("pty_fetched_epoch") or (time.time() if source == "cli_json" and raw_buckets else 0)
        )
        effective_fetched_at = str(probe_data.get("fetched_at") or now_iso) if source == "cache" else now_iso

        return QuotaSnapshot(
            fetched_at=effective_fetched_at,
            account=account,
            buckets=buckets,
            channels=channels,
            burn=burn,
            source=source,
            pty_fetched_epoch=fetched_epoch,
            error=error,
            stale=stale,
        )


def read_opencode_shadow_summary(
    cache_dir: Optional[Path] = None,
    *,
    now_epoch: Optional[float] = None,
) -> Optional[dict[str, Any]]:
    """Read Zone A OpenCode Ultra 3P shadow ledger & worker heartbeat (zero-cost read-only)."""
    root = cache_dir or DEFAULT_CACHE_DIR
    quota_path = root / "quota_opencode_pilot.json"
    hb_path = root / "heartbeats" / "opencode-worker.json"
    if not quota_path.exists() and not hb_path.exists():
        return None
    now_ts = time.time() if now_epoch is None else float(now_epoch)
    out: dict[str, Any] = {"pool": "ultra_3p_pilot"}
    if quota_path.exists():
        try:
            qdata = json.loads(quota_path.read_text(encoding="utf-8"))
            if isinstance(qdata, dict):
                recent = [
                    float(t)
                    for t in (qdata.get("recent_request_timestamps") or [])
                    if isinstance(t, (int, float)) and now_ts - float(t) <= 60.0
                ]
                out.update(
                    {
                        "runs": int(qdata.get("runs") or 0),
                        "successful_runs": int(qdata.get("successful_runs") or 0),
                        "total_input_tokens": int(qdata.get("total_input_tokens") or 0),
                        "total_output_tokens": int(qdata.get("total_output_tokens") or 0),
                        "total_reasoning_tokens": int(qdata.get("total_reasoning_tokens") or 0),
                        "rpm_60s": len(recent),
                        "last_model": str(qdata.get("last_model") or ""),
                        "last_run_at": float(qdata.get("last_run_at") or 0.0),
                        "dpop_verified_at": float(qdata.get("dpop_verified_at") or 0.0),
                        "by_model": qdata.get("by_model") if isinstance(qdata.get("by_model"), dict) else {},
                    }
                )
        except Exception:
            pass
    if hb_path.exists():
        try:
            hb = json.loads(hb_path.read_text(encoding="utf-8"))
            if isinstance(hb, dict):
                out["worker_status"] = str(hb.get("status") or "UNKNOWN")
                if hb.get("advisory"):
                    out["advisory"] = str(hb["advisory"])
                if hb.get("action_required"):
                    out["action_required"] = str(hb["action_required"])
                if hb.get("retry_after_ts") is not None:
                    out["retry_after_ts"] = float(hb["retry_after_ts"])
        except Exception:
            pass
    return out if len(out) > 1 else None


def read_gflow_quota_summary(
    cache_dir: Optional[Path] = None,
    *,
    now_epoch: Optional[float] = None,
) -> Optional[dict[str, Any]]:
    """Read Google Flow Ultra L2 local quota & circuit breaker ledger (zero-cost read-only)."""
    root = cache_dir or DEFAULT_CACHE_DIR
    quota_path = root / "quota_gflow.json"
    if not quota_path.exists():
        return None
    try:
        qdata = json.loads(quota_path.read_text(encoding="utf-8"))
        if not isinstance(qdata, dict):
            return None
    except Exception:
        return None

    now_dt = datetime.fromtimestamp(time.time() if now_epoch is None else float(now_epoch), tz=timezone.utc)
    today_utc = now_dt.strftime("%Y-%m-%d")
    ym_utc = now_dt.strftime("%Y-%m")
    daily_limit = int(qdata.get("daily_limit") or 50)
    monthly_limit = int(qdata.get("monthly_limit") or 10000)
    daily_spent = int(qdata.get("daily_spent") or 0) if str(qdata.get("daily_date_utc") or "") == today_utc else 0
    monthly_spent = int(qdata.get("monthly_spent") or 0) if str(qdata.get("monthly_ym_utc") or "") == ym_utc else 0

    return {
        "pool": "ultra_flow_credits",
        "daily_date_utc": today_utc,
        "daily_spent": daily_spent,
        "daily_limit": daily_limit,
        "daily_remaining": max(0, daily_limit - daily_spent),
        "monthly_ym_utc": ym_utc,
        "monthly_spent": monthly_spent,
        "monthly_limit": monthly_limit,
        "monthly_remaining": max(0, monthly_limit - monthly_spent),
        "consecutive_ui_failures": int(qdata.get("consecutive_ui_failures") or 0),
        "circuit_open": bool(qdata.get("circuit_open")),
        "last_error_code": str(qdata.get("last_error_code") or ""),
    }
