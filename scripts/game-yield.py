#!/usr/bin/env python3
"""Keep agent builds off the P-cores while a game runs.

The agent services (tailscode-server, which was claude-bridge, opencode-serve, omp-bridge) run every compile, test and
benchmark their sessions start, and the mac's agents build here over SSH. Their cgroups are CPUWeight=idle, so the scheduler already
prefers anything else, but a full-width cargo or swift build still shares physical cores
(SMT siblings), cache and clocks with the game. While any Steam launch (a `reaper SteamLaunch`
process, which every Steam and non-Steam shortcut game runs under) is alive, this confines
those services and every remote (SSH) login session to the E-cores; when the last one exits it hands them every CPU again.

The user manager is not delegated the cpuset controller, so instead of AllowedCPUs this sets
the CPU affinity of every thread in those services' cgroups and re-applies it each poll, which
also catches new processes; children inherit it anyway. No service is restarted. Afterwards
only threads still pinned to exactly the E-cores get every CPU back, so a deliberate affinity
set by anything else survives. Build tools started anywhere else (a terminal, a script) are
caught by name, and their children inherit it. GAME_YIELD_UNITS overrides the unit list, and
GAME_YIELD_ALWAYS=1 keeps them on the E-cores whether or not a game runs.
"""

from __future__ import annotations

import os
import signal
import sys
import time

DEFAULT_UNITS = ("tailscode-server.service", "claude-bridge.service", "opencode-serve.service", "omp-bridge.service")
POLL_SECONDS = 3.0
GAME_MARKER = b"SteamLaunch"
BUILD_TOOLS = frozenset({
    "cargo", "rustc", "swift", "swiftc", "swift-frontend", "swift-build", "swift-driver",
    "cc1", "cc1plus", "clang", "clang++", "ld", "ld.lld", "lld", "mold", "ninja", "make",
    "cmake", "xtool", "go", "zig",
})


def _read(path: str) -> bytes:
    """Reads a /proc or sysfs file as bytes; empty when it is gone or unreadable."""
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return b""


def _cpu_list(path: str) -> set[int]:
    """Parses a sysfs CPU list such as "16-27" into a set, or an empty set when absent."""
    cpus: set[int] = set()
    for part in filter(None, _read(path).decode().strip().split(",")):
        first, _, last = part.partition("-")
        cpus.update(range(int(first), int(last or first) + 1))
    return cpus


def _game_running() -> bool:
    """True when any process's argv carries Steam's launch marker."""
    for entry in os.listdir("/proc"):
        if entry.isdigit() and GAME_MARKER in _read(f"/proc/{entry}/cmdline").split(b"\0"):
            return True
    return False


def _remote_session_scopes() -> list[str]:
    """Names the scope of every remote (SSH) logind session, read from /run/systemd/sessions."""
    scopes: list[str] = []
    for entry in os.listdir("/run/systemd/sessions"):
        if not entry.endswith(".ref") and b"\nREMOTE=1\n" in _read(f"/run/systemd/sessions/{entry}"):
            scopes.append(f"session-{entry}.scope")
    return scopes


def _unit_threads(units: tuple[str, ...]) -> list[int]:
    """Lists every thread of a known build tool, and every thread under the units' cgroups in
    app.slice and under remote session scopes."""
    user_slice = f"/sys/fs/cgroup/user.slice/user-{os.getuid()}.slice"
    app_slice = f"{user_slice}/user@{os.getuid()}.service/app.slice"
    roots = [f"{app_slice}/{unit}" for unit in units]
    roots += [f"{user_slice}/{scope}" for scope in _remote_session_scopes()]
    pids: set[int] = set()
    for entry in os.listdir("/proc"):
        if entry.isdigit() and _read(f"/proc/{entry}/comm").decode(errors="replace").strip() in BUILD_TOOLS:
            pids.add(int(entry))
    tids: list[int] = []
    for pid in pids:
        try:
            tids.extend(int(t) for t in os.listdir(f"/proc/{pid}/task"))
        except OSError:
            pass
    for top in roots:
        for root, _, _ in os.walk(top):
            for pid in _read(f"{root}/cgroup.procs").split():
                try:
                    tids.extend(int(t) for t in os.listdir(f"/proc/{int(pid)}/task"))
                except OSError:
                    pass
    return tids


def _pin(units: tuple[str, ...], cpus: set[int], only_from: set[int] | None = None) -> None:
    """Sets each unit thread's affinity to cpus, or only for threads currently on only_from."""
    for tid in _unit_threads(units):
        try:
            if only_from is None or os.sched_getaffinity(tid) == only_from:
                os.sched_setaffinity(tid, cpus)
        except OSError:
            pass


def main() -> int:
    units = tuple(os.environ.get("GAME_YIELD_UNITS", "").split()) or DEFAULT_UNITS
    always = os.environ.get("GAME_YIELD_ALWAYS") == "1"
    e_cores = _cpu_list("/sys/devices/cpu_atom/cpus")
    every_cpu = _cpu_list("/sys/devices/system/cpu/online")
    if not e_cores:
        print("no E-cores on this CPU; nothing to do", flush=True)
        signal.pause()
        return 0

    confined = False

    def release(*_: object) -> None:
        _pin(units, every_cpu, only_from=e_cores)
        sys.exit(0)

    signal.signal(signal.SIGTERM, release)
    signal.signal(signal.SIGINT, release)
    _pin(units, every_cpu, only_from=e_cores)
    while True:
        gaming = always or _game_running()
        if gaming:
            _pin(units, e_cores)
        elif confined:
            _pin(units, every_cpu, only_from=e_cores)
        if gaming != confined:
            confined = gaming
            print(("always" if always else "game running") + ": agent builds on E-cores" if gaming else "no game: agent builds on all CPUs", flush=True)
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    sys.exit(main())
