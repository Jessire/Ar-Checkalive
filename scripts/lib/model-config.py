#!/usr/bin/env python3
"""Validate the requested model list and carry each model's public relay state."""

import json
import os
import re
import sys
from pathlib import Path


PROTOCOLS = ("claude", "gpt", "gemini")
MODEL_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,127}")
PHASES = {"probing", "keepalive", "config_error", "done"}


def load_config():
    raw_config = os.environ.get("ANYROUTER_MODELS", "").strip()
    if raw_config:
        config = json.loads(raw_config)
    else:
        config_path = Path(os.environ["MODEL_CONFIG_FILE"])
        config = json.loads(config_path.read_text(encoding="utf-8"))
    if not isinstance(config, dict) or set(config) - set(PROTOCOLS):
        raise ValueError("Invalid model protocol")
    for protocol, models in config.items():
        if not isinstance(models, list):
            raise ValueError("Models must be a list")
        if len(set(models)) != len(models):
            raise ValueError("Duplicate model")
        for model in models:
            if not isinstance(model, str) or not MODEL_PATTERN.fullmatch(model):
                raise ValueError("Invalid model ID")
            if not model.startswith(f"{protocol}-"):
                raise ValueError("Model ID does not match protocol")
    return config


def read_states():
    raw_states = os.environ.get("MODEL_STATES", "").strip() or "[]"
    states = json.loads(raw_states)
    if not isinstance(states, list):
        raise ValueError("Invalid relay state")
    by_model = {}
    for item in states:
        if not isinstance(item, dict) or set(item) != {"protocol", "model", "phase", "notified"}:
            raise ValueError("Invalid relay fields")
        protocol, model = item["protocol"], item["model"]
        if protocol not in PROTOCOLS or not isinstance(model, str):
            raise ValueError("Invalid relay model")
        if item["phase"] not in PHASES or type(item["notified"]) is not bool:
            raise ValueError("Invalid relay phase")
        key = (protocol, model)
        if key in by_model:
            raise ValueError("Duplicate relay state")
        by_model[key] = item
    return by_model


def write_plan(directory):
    config = load_config()
    states = read_states()
    directory = Path(directory)
    rows = []
    for protocol in PROTOCOLS:
        for model in config.get(protocol, []):
            saved = states.pop((protocol, model), {})
            phase = saved.get("phase", "probing")
            notified = str(saved.get("notified", False)).lower()
            rows.append(f"{protocol}\t{model}\t{phase}\t{notified}\n")
    if states:
        raise ValueError("Relay state contains an unselected model")
    directory.joinpath("models.json").write_text(json.dumps(config), encoding="utf-8")
    directory.joinpath("plan.tsv").write_text("".join(rows), encoding="utf-8")


def print_config():
    print(json.dumps(load_config(), separators=(",", ":")))


def make_snapshot(directory):
    directory = Path(directory)
    states = []
    for index, row in enumerate(directory.joinpath("plan.tsv").read_text(encoding="utf-8").splitlines()):
        protocol, model, _, _ = row.split("\t")
        values = dict(line.split("=", 1) for line in directory.joinpath(f"{index}.state").read_text(encoding="utf-8").splitlines())
        if values.get("model") != model or values.get("phase") not in PHASES:
            raise ValueError("Worker state does not match selected model")
        if values.get("notified") not in {"true", "false"}:
            raise ValueError("Invalid notification state")
        states.append({
            "protocol": protocol,
            "model": model,
            "phase": values["phase"],
            "notified": values["notified"] == "true",
        })
    print(json.dumps(states, separators=(",", ":")))
    return all(state["phase"] in {"config_error", "done"} for state in states)


def main():
    command = sys.argv[1]
    directory = sys.argv[2] if len(sys.argv) > 2 else ""
    if command == "validate":
        print_config()
        return 0
    if command == "plan":
        write_plan(directory)
        return 0
    if command == "snapshot" and directory:
        return 3 if make_snapshot(directory) else 0
    raise ValueError("Unknown command")


if __name__ == "__main__":
    try:
        result = main()
    except (ValueError, TypeError, KeyError, OSError):
        print("模型清单或接力状态无效, 请检查协议、完整模型 ID 和 JSON 格式.", file=sys.stderr)
        result = 2
    raise SystemExit(result)
