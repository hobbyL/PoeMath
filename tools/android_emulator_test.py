"""MuMu device discovery and ADB-state regression checks."""

import unittest

if __package__:
    from . import start_android_emulator as launcher
else:
    import start_android_emulator as launcher


class MuMuLauncherTest(unittest.TestCase):
    def test_parse_device_info_returns_state_and_adb_port(self):
        self.assertEqual(
            launcher.parse_device_info(
                '{"errcode":0,"message":"","return":'
                '{"index":0,"state":"running","adb_port":26624}}'
            ),
            {"index": 0, "state": "running", "adb_port": 26624},
        )

    def test_parse_device_info_surfaces_mumu_error(self):
        with self.assertRaisesRegex(RuntimeError, "找不到设备"):
            launcher.parse_device_info(
                '{"errcode":1,"message":"找不到设备","return":null}'
            )

    def test_parse_device_info_rejects_invalid_adb_port(self):
        with self.assertRaisesRegex(RuntimeError, "有效的 ADB 端口"):
            launcher.parse_device_info(
                '{"errcode":0,"message":"","return":'
                '{"state":"running","adb_port":0}}'
            )

    def test_adb_device_state_reads_mumu_serial_only(self):
        output = """List of devices attached
127.0.0.1:26624 device product:emu model:MuMu
emulator-5554 device product:sdk model:Studio
"""
        self.assertEqual(
            launcher.adb_device_state(output, "127.0.0.1:26624"), "device"
        )

    def test_adb_device_state_reports_offline_and_missing_devices(self):
        output = """List of devices attached
127.0.0.1:26624 offline
"""
        self.assertEqual(
            launcher.adb_device_state(output, "127.0.0.1:26624"), "offline"
        )
        self.assertIsNone(launcher.adb_device_state(output, "127.0.0.1:5555"))


if __name__ == "__main__":
    unittest.main()
