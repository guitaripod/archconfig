#!/usr/bin/env python3
"""Tells Kaiku's chief how often each app was downloaded and what it earned, day by day, from what Libra has saved.

Prints {"apps": {"<number in the App Store>": {"downloads": {"2026-12-01": 10}, "money": {"2026-12-01": 1.5}}}}.
"""

import json
import pathlib
import subprocess
import tomllib
from concurrent.futures import ThreadPoolExecutor

REGISTRY = pathlib.Path.home() / "Dev/midgar/registry/apps"
LIBRA = pathlib.Path.home() / ".cargo/bin/libra"
METRICS = {"downloads": "first-time-downloads", "money": "ledger-money"}


def number_of(app):
    """The number an app has in the App Store."""
    return next((str(store["asc_app_id"]) for store in app.get("store", []) if store.get("asc_app_id")), None)


def by_day(slug, metric):
    """One figure of one app for each of the last 90 days, without the days nobody knows about yet."""
    order = [LIBRA, "explore", slug, "--offline", "--metric", metric, "--range", "90d", "--grain", "day", "--json"]
    told = subprocess.run(order, capture_output=True, text=True, timeout=60)
    if told.returncode:
        return {}
    data = json.loads(told.stdout)["data"]
    series = data["series"][0]["values"] if data["series"] else []
    days = zip((bucket["start"] for bucket in data["buckets"]), series)
    return {day: round(value, 4) for day, value in days if value is not None}


def figures_of(path):
    app = tomllib.loads(path.read_text())
    return number_of(app), {what: by_day(path.stem, metric) for what, metric in METRICS.items()}


with ThreadPoolExecutor(8) as crew:
    apps = {number: figures for number, figures in crew.map(figures_of, sorted(REGISTRY.glob("*.toml"))) if number}
print(json.dumps({"apps": apps}))
