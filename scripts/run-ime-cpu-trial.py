#!/usr/bin/env python3
"""Run one opt-in IME QA command with baseline or bounded, low-priority CPU load."""

import argparse
import ctypes
import datetime
import fcntl
import hashlib
import json
import os
import select
import signal
import subprocess
import sys
import time
from pathlib import Path


def worker(owner, deadline, duty):
    os.nice(10)
    block = bytes(256 * 1024)
    while os.getppid() == owner and time.monotonic() < deadline:
        busy_until = time.monotonic() + 0.012 * duty
        while time.monotonic() < busy_until:
            hashlib.sha256(block).digest()
        if select.select([0], [], [], 0.012 * (1 - duty))[0]:
            if os.read(0, 1) != b"s":  # EOF if the supervisor dies.
                break
            os.write(1, f"{time.process_time_ns()}\n".encode("ascii"))


class MacCPUTicks:
    """Mach HOST_CPU_LOAD_INFO reports aggregate user, system, idle and nice ticks."""

    def __init__(self):
        self.lib = None
        if sys.platform == "darwin":
            self.lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
            self.lib.mach_host_self.restype = ctypes.c_uint
            self.host = self.lib.mach_host_self()

    def read(self):
        if self.lib is None:
            return None
        ticks = (ctypes.c_uint * 4)()
        count = ctypes.c_uint(4)
        status = self.lib.host_statistics(self.host, 3, ticks, ctypes.byref(count))
        return tuple(ticks) if status == 0 and count.value == 4 else None


def system_busy_percent(before, after):
    if before is None or after is None:
        return None
    delta = [(end - start) % (1 << 32) for start, end in zip(before, after)]
    total = sum(delta)
    return round(100 * (total - delta[2]) / total, 2) if total else None


def sample_workers(workers):
    for child in workers:
        child.stdin.write(b"s")
        child.stdin.flush()
    readings = []
    deadline = time.monotonic() + 2
    for child in workers:
        if not select.select([child.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
            raise RuntimeError("CPU worker sampling timed out")
        line = child.stdout.readline()
        if not line:
            raise RuntimeError("CPU worker exited before its sample")
        readings.append(int(line))
    return readings


def stop_command(command):
    if command is None or command.poll() is not None:
        return
    # This process group was created specifically for the supplied command.
    try:
        os.killpg(command.pid, signal.SIGTERM)
        command.wait(timeout=1)
    except ProcessLookupError:
        pass
    except subprocess.TimeoutExpired:
        try:
            os.killpg(command.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        command.wait()


def cleanup_workers(workers):
    for child in workers:
        try:
            child.stdin.close()
        except BrokenPipeError:
            pass
    for child in workers:
        try:
            child.wait(timeout=1)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
        child.stdout.close()


def run(args, output):
    command = None
    workers = []
    cores = os.cpu_count() or 1
    worker_count = min(2, max(1, cores // 4)) if args.mode == "load" else 0
    duty = min(1.0, cores / (4 * worker_count)) if worker_count else 0
    report = {
        "started_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "mode": args.mode, "command": Path(args.command[0]).name, "timeout_s": args.timeout,
        "logical_cpus": cores, "worker_count": worker_count, "worker_nice_increment": 10,
        "worker_duty_fraction": duty, "worker_pids": [], "samples": [],
    }
    owner = os.getppid()
    interrupted = []
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda number, _frame: interrupted.append(number))
    exit_code = 125
    try:
        watchdog = time.monotonic() + args.timeout + 7
        for _ in range(worker_count):
            child = subprocess.Popen(
                [sys.executable, str(Path(__file__).resolve()), "_worker",
                 str(os.getpid()), str(watchdog), str(duty)],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True,
            )
            workers.append(child)
            report["worker_pids"].append(child.pid)
        sample_workers(workers)
        time.sleep(0.5)  # Give both arms equal pre-roll before starting the QA command.
        begin_cpu = sample_workers(workers)
        host = MacCPUTicks()
        begin_ticks = previous_ticks = host.read()
        start = time.monotonic()
        report["trial_start_unix_s"] = time.time()
        report["trial_start_monotonic_s"] = start

        def record(cpu):
            nonlocal previous_ticks
            ticks = host.read()
            elapsed = time.monotonic() - start
            worker_seconds = [(value - first) / 1e9 for value, first in zip(cpu, begin_cpu)]
            row = {"elapsed_s": round(elapsed, 4), "worker_cpu_s": [round(v, 4) for v in worker_seconds],
                   "system_busy_pct_since_previous": system_busy_percent(previous_ticks, ticks)}
            report["samples"].append(row)
            previous_ticks = ticks
            report["system_busy_pct"] = system_busy_percent(begin_ticks, ticks)
            report["worker_cpu_cores_mean"] = round(sum(worker_seconds) / elapsed, 3) if elapsed else 0

        record(begin_cpu)
        next_sample = start + 0.5
        while True:
            if interrupted or os.getppid() != owner:
                sig = interrupted[0] if interrupted else signal.SIGHUP
                report["outcome"] = "interrupted" if interrupted else "parent-exited"
                exit_code = 128 + sig
                break
            if command is None:
                command = subprocess.Popen(args.command, start_new_session=True)
            result = command.poll()
            if result is not None:
                report["command_returncode"] = result
                report["outcome"] = "command-exited"
                exit_code = result if result >= 0 else 128 - result
                break
            now = time.monotonic()
            if now >= start + args.timeout:
                report["outcome"] = "timeout"
                exit_code = 124
                break
            if now >= next_sample:
                record(sample_workers(workers))
                next_sample = time.monotonic() + 0.5
            else:
                time.sleep(min(0.05, next_sample - now, start + args.timeout - now))
        record(sample_workers(workers))
    except (OSError, ValueError, RuntimeError) as error:
        report["outcome"] = "harness-error"
        report["error"] = str(error)
        exit_code = 125
    finally:
        try:
            stop_command(command)
        finally:
            cleanup_workers(workers)
        report["wrapper_exit_code"] = exit_code
        json.dump(report, output, indent=2, allow_nan=False)
        output.write("\n")
    return exit_code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("baseline", "load"), required=True)
    parser.add_argument("--timeout", type=int, default=90, help="QA time limit in seconds (1–180)")
    parser.add_argument("--output", type=Path, required=True, help="new JSON report file")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="-- executable [arguments...]")
    args = parser.parse_args()
    if not 1 <= args.timeout <= 180:
        parser.error("--timeout must be 1–180 seconds")
    if len(args.command) < 2 or args.command[0] != "--":
        parser.error("supply one command after --")
    args.command = args.command[1:]
    try:
        # Lock this runner without creating or writing a lock file. Concurrent
        # baseline and load runs would invalidate both measurements.
        with open(__file__, "rb") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                parser.exit(125, "Another CPU trial is using this runner.\n")
            with args.output.open("x", encoding="utf-8") as output:
                return run(args, output)
    except OSError as error:
        parser.exit(125, f"Cannot create QA report: {error}\n")


if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "_worker":
        worker(int(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]))
    else:
        sys.exit(main())
