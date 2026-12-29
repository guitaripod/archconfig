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

tailscode-server (1.55.0 and later) places its own work: with "Leave my fast cores free" on it
keeps itself on the E-cores, and with "Use every core while I'm away" it takes every core while
the desktop says nobody is there. This asks it (GET /cores, password from its config.env) on
every poll and follows it: outside a game the server's tree is left to the server, and
everything else here follows its "Leave my fast cores free" switch (on the cores the server's
agents may use while it is on and the person is here, the E-cores plus any fast cores lent;
every core while it is off or they are away). A game confines
everything here too, but the server's tree stays the server's: it keeps its agents to the E-cores
itself and since 1.100.0 leaves out the apps they opened on the desktop, Steam and the game among
them, which this cannot tell apart. Only a server that does not answer leaves it to GAME_YIELD_ALWAYS.

tailscode-server 1.64.0 and later has game mode ("Free my fast cores while I play"): it finds the
Steam launch itself and keeps its own work on the E-cores while one runs. When its /cores answer
carries `game`, that is the one word on whether a game runs, so turning game mode off in the app
turns it off here too; only an older or silent server leaves the look at /proc to this script.

While a game runs the agents' local model servers (llama-swap, ComfyUI; GAME_YIELD_MODEL_UNITS
overrides the list) go on the E-cores too: every agent turn on a local model spends their CPU
threads, so leaving them out let agent work keep the fast cores the switch promised the game.
Outside a game they are never touched, and the game's end hands them every CPU again.
"""

from __future__ import annotations

import base64
import json
import os
import signal
import sys
import time
import urllib.request

SERVER_UNITS = ("tailscode-server.service", "claude-bridge.service")
DEFAULT_UNITS = SERVER_UNITS + ("opencode-serve.service", "omp-bridge.service")
MODEL_UNITS = ("llama-swap.service", "comfyui.service")
SERVER_CONFIG = os.path.expanduser("~/.tailscode-server/config.env")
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


def _server_cores() -> dict | None:
    """The local tailscode-server's own account of its cores, or None when it does not answer
    or is too old to keep the away switch."""
    env: dict[str, str] = {}
    for line in _read(SERVER_CONFIG).decode(errors="replace").splitlines():
        key, _, value = line.removeprefix("export ").partition("=")
        env[key.strip()] = value.strip().strip("'\"")
    password = env.get("BRIDGE_PASSWORD")
    if not password:
        return None
    request = urllib.request.Request(f"http://127.0.0.1:{env.get('BRIDGE_PORT', '4098')}/cores")
    request.add_header("Authorization", "Basic " + base64.b64encode(f"claude:{password}".encode()).decode())
    try:
        with urllib.request.urlopen(request, timeout=1.5) as response:
            cores = json.load(response)
    except (OSError, ValueError):
        return None
    return cores if isinstance(cores, dict) and "away" in cores else None


def _in_server(pid: str) -> bool:
    """True when the process lives in the server's own control group tree."""
    cgroup = _read(f"/proc/{pid}/cgroup").decode(errors="replace")
    return any(f"/{unit}" in cgroup for unit in SERVER_UNITS)


def _unit_threads(units: tuple[str, ...], server: bool | None = None) -> list[int]:
    """Lists every thread of a known build tool, and every thread under the units' cgroups in
    app.slice and under remote session scopes. server=True keeps only the server's tree,
    server=False everything outside it, None both."""
    user_slice = f"/sys/fs/cgroup/user.slice/user-{os.getuid()}.slice"
    app_slice = f"{user_slice}/user@{os.getuid()}.service/app.slice"
    roots = [f"{app_slice}/{unit}" for unit in units if server is None or (unit in SERVER_UNITS) == server]
    if server is not True:
        roots += [f"{user_slice}/{scope}" for scope in _remote_session_scopes()]
    pids: set[int] = set()
    for entry in os.listdir("/proc"):
        if entry.isdigit() and _read(f"/proc/{entry}/comm").decode(errors="replace").strip() in BUILD_TOOLS:
            if server is None or _in_server(entry) == server:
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


def _pin(units: tuple[str, ...], cpus: set[int], only_from: set[int] | None = None, server: bool | None = None) -> None:
    """Sets each unit thread's affinity to cpus, or only for threads currently on only_from."""
    for tid in _unit_threads(units, server):
        try:
            if only_from is None or os.sched_getaffinity(tid) == only_from:
                os.sched_setaffinity(tid, cpus)
        except OSError:
            pass


def main() -> int:
    units = tuple(os.environ.get("GAME_YIELD_UNITS", "").split()) or DEFAULT_UNITS
    always = os.environ.get("GAME_YIELD_ALWAYS") == "1"
    model_units = tuple(os.environ.get("GAME_YIELD_MODEL_UNITS", "").split()) or MODEL_UNITS
    e_cores = _cpu_list("/sys/devices/cpu_atom/cpus")
    every_cpu = _cpu_list("/sys/devices/system/cpu/online")
    if not e_cores:
        print("no E-cores on this CPU; nothing to do", flush=True)
        signal.pause()
        return 0

    confined = False
    lent: set[int] = set()

    def release(*_: object) -> None:
        if lent:
            _pin(units, every_cpu, only_from=lent)
        _pin(units + model_units, every_cpu, only_from=e_cores)
        sys.exit(0)

    signal.signal(signal.SIGTERM, release)
    signal.signal(signal.SIGINT, release)
    _pin(units + model_units, every_cpu, only_from=e_cores)
    said = ""
    was_game = False
    while True:
        server = _server_cores()
        game = bool(server["game"].get("playing")) if server and isinstance(server.get("game"), dict) else _game_running()
        away = bool(server and server.get("yielding") and (server.get("away") or {}).get("isAway"))
        if was_game and not game:
            _pin(model_units, every_cpu, only_from=e_cores)
        if game:
            _pin(units + model_units, e_cores, server=False if server else None)
            state = "game running: agent builds and local models on E-cores"
        elif server is None:
            if always:
                _pin(units, e_cores)
            elif confined:
                _pin(units, every_cpu, only_from=e_cores)
            state = "always: agent builds on E-cores" if always else "no game: agent builds on all CPUs"
        else:
            if set(server.get("agents") or []) >= every_cpu:
                _pin(units, every_cpu, only_from=e_cores, server=True)
            keep_free = bool(server.get("yielding")) and not away
            shared = set(server.get("agents") or []) & every_cpu or e_cores
            if keep_free:
                if lent and lent != shared:
                    _pin(units, shared, only_from=lent, server=False)
                _pin(units, shared, server=False)
                lent = shared
            else:
                _pin(units, every_cpu, only_from=lent or e_cores, server=False)
                _pin(units, every_cpu, only_from=e_cores, server=False)
                lent = set()
            extra = len(shared - e_cores)
            state = (
                f"here: agent builds on E-cores{f' and {extra} lent CPUs' if extra else ''}, as the server's switch says"
                if keep_free
                else "switch off or away: agent builds on all CPUs")
        was_game = game
        confined = game or always or bool(server and server.get("yielding"))
        if state != said:
            said = state
            print(state, flush=True)
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    sys.exit(main())
