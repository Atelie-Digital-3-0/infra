#!/usr/bin/env python3
"""Align the existing local Postgres role with the configured infra .env."""

from __future__ import annotations

import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def read_env(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
            if line.split("=", 1)[1].strip().startswith('"'):
                value = value.replace("\\n", "\n").replace('\\"', '"').replace("\\\\", "\\")
        values[key.strip()] = value
    return values


def quote_identifier(value: str) -> str:
    return '"' + value.replace('"', '""') + '"'


def quote_literal(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def main() -> None:
    config = read_env(ROOT / ".env")
    required = ("DATABASE_NAME", "DATABASE_USERNAME", "DATABASE_PASSWORD")
    missing = [key for key in required if not config.get(key)]
    if missing:
        raise SystemExit("Missing required infra .env settings: " + ", ".join(missing))

    role = config["DATABASE_USERNAME"]
    sql = f"ALTER ROLE {quote_identifier(role)} WITH PASSWORD {quote_literal(config['DATABASE_PASSWORD'])};\n"
    command = [
        "docker", "compose", "--env-file", ".env", "-f", "compose.yml",
        "exec", "-T", "postgres", "psql", "-v", "ON_ERROR_STOP=1",
        "-U", role, "-d", config["DATABASE_NAME"],
    ]
    subprocess.run(command, cwd=ROOT, input=sql, text=True, check=True)
    print(f"Updated local PostgreSQL password for role {role} without changing data.")

    core_root = ROOT.parent / "Atelie-Digital"
    subprocess.run(
        [
            "docker", "compose", "--env-file", ".env", "-f", "compose.yml",
            "restart", "atelie-core", "nginx",
        ],
        cwd=core_root,
        check=True,
    )


if __name__ == "__main__":
    main()
