#!/usr/bin/env python3
"""Start MuMuPlayer Pro's Android Device and wait until its ADB is ready."""

import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time


DEFAULT_MUMU_APP = Path("/Applications/MuMuPlayer Pro.app")
DEFAULT_TIMEOUT_SECONDS = 180


def sdk_directory():
    candidates = [
        os.environ.get("ANDROID_HOME"),
        os.environ.get("ANDROID_SDK_ROOT"),
        str(Path.home() / "Library/Android/sdk"),
        str(Path.home() / "Android/Sdk"),
    ]
    for candidate in candidates:
        if candidate and (Path(candidate) / "platform-tools/adb").is_file():
            return Path(candidate)
    raise RuntimeError("找不到 Android SDK 的 adb，请通过 ANDROID_HOME 指定 SDK 路径")


def parse_device_info(output):
    try:
        payload = json.loads(output)
    except json.JSONDecodeError as error:
        raise RuntimeError("MuMu 没有返回有效的设备信息") from error
    if not isinstance(payload, dict) or payload.get("errcode") != 0:
        detail = payload.get("message", "未知错误") if isinstance(payload, dict) else "未知错误"
        raise RuntimeError(f"读取 MuMu 设备信息失败：{detail}")

    device = payload.get("return")
    if not isinstance(device, dict):
        raise RuntimeError("MuMu 返回的设备信息不完整")
    port = device.get("adb_port")
    if isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535:
        raise RuntimeError("MuMu 没有返回有效的 ADB 端口")
    if not isinstance(device.get("state"), str):
        raise RuntimeError("MuMu 没有返回有效的设备状态")
    return device


def adb_device_state(output, serial):
    for line in output.splitlines():
        fields = line.split()
        if len(fields) >= 2 and fields[0] == serial:
            return fields[1]
    return None


def read_device_info(mumutool, index):
    try:
        result = subprocess.run(
            [str(mumutool), "info", str(index)],
            check=False,
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(f"无法读取 MuMu 设备信息：{error}") from error
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or "命令失败"
        raise RuntimeError(f"读取 MuMu 设备信息失败：{detail}")
    return parse_device_info(result.stdout)


def run_adb(adb, *arguments, timeout=10):
    try:
        return subprocess.run(
            [str(adb), *arguments],
            check=False,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(f"ADB 命令失败：{error}") from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--index",
        default="0",
        help="MuMu Android Device 序号（默认 0）",
    )
    parser.add_argument(
        "--mumu-app",
        type=Path,
        default=Path(os.environ.get("MUMU_APP_PATH", DEFAULT_MUMU_APP)),
        help="MuMuPlayer Pro.app 路径",
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=DEFAULT_TIMEOUT_SECONDS,
        help="等待 MuMu 与 Android 开机完成的秒数",
    )
    parser.add_argument("--dry-run", action="store_true", help="只显示将执行的步骤")
    args = parser.parse_args()

    try:
        if sys.platform != "darwin":
            raise RuntimeError("此启动脚本面向 macOS 上的 MuMuPlayer Pro")
        if args.timeout <= 0:
            raise RuntimeError("--timeout 必须大于 0")

        app = args.mumu_app.expanduser()
        mumutool = app / "Contents/MacOS/mumutool"
        if not app.is_dir() or not mumutool.is_file():
            raise RuntimeError(f"找不到 MuMuPlayer Pro 或 mumutool：{app}")

        adb = sdk_directory() / "platform-tools/adb"
        open_command = ["open", "-g", "-a", str(app)]
        if args.dry_run:
            print(shlex.join(open_command))
            print(shlex.join([str(mumutool), "info", args.index]))
            print(shlex.join([str(mumutool), "open", args.index]))
            print(f"adb connect 127.0.0.1:<MuMu 设备 {args.index} 返回的 ADB 端口>")
            print("等待 sys.boot_completed 返回 1，再运行 Flutter。")
            return 0

        subprocess.run(open_command, check=True, timeout=30)
        deadline = time.monotonic() + args.timeout
        info = None
        last_error = "MuMu 管理器尚未就绪"
        while time.monotonic() < deadline:
            try:
                info = read_device_info(mumutool, args.index)
                break
            except RuntimeError as error:
                last_error = str(error)
                time.sleep(1)
        if info is None:
            raise RuntimeError(f"等待 MuMu 管理器超时：{last_error}")

        if info["state"].lower() != "running":
            print(f"正在启动 MuMu Android Device {args.index}…", flush=True)
            result = subprocess.run(
                [str(mumutool), "open", args.index],
                check=False,
                capture_output=True,
                text=True,
                timeout=min(args.timeout, 60),
            )
            if result.returncode != 0:
                detail = result.stderr.strip() or result.stdout.strip() or "启动命令失败"
                raise RuntimeError(f"启动 MuMu Android Device 失败：{detail}")

        serial = None
        last_connect = 0.0
        while time.monotonic() < deadline:
            try:
                info = read_device_info(mumutool, args.index)
                next_serial = f"127.0.0.1:{info['adb_port']}"
                if next_serial != serial:
                    serial = next_serial
                    last_connect = 0.0

                if info["state"].lower() == "running":
                    if time.monotonic() - last_connect >= 3:
                        run_adb(adb, "connect", serial)
                        last_connect = time.monotonic()
                    state = adb_device_state(run_adb(adb, "devices").stdout, serial)
                    if state == "device":
                        boot = run_adb(
                            adb,
                            "-s",
                            serial,
                            "shell",
                            "getprop",
                            "sys.boot_completed",
                        )
                        if boot.returncode == 0 and boot.stdout.strip() == "1":
                            print(f"MuMu 已就绪，ADB 设备为 {serial}。")
                            print(f"运行应用：.fvm/flutter_sdk/bin/flutter run -d {serial}")
                            return 0
            except RuntimeError as error:
                last_error = str(error)
            time.sleep(1)

        raise RuntimeError(f"等待 MuMu ADB 就绪超时：{last_error}")
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        print(f"启动失败：{error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
