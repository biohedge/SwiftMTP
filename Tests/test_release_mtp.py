import os
from pathlib import Path
import subprocess
import unittest


def interface(name, owner):
    return (f"+-o {name}@0  <class IOUSBHostInterface, id 1>\n"
            f"  +-o {owner}  <class AppleUSBHostInterfaceUserClient, id 2>\n")


busy = interface("DBI MTP", "ptpcamerad")
camera = interface("Camera", "ptpcamerad")


def signals(before, after=""):
    script = (Path(__file__).parents[1] / "SwiftMTP/Services/ReleaseMTP.sh").read_text()
    # Подменяем все обращения к USB и launchd, включая повторную проверку.
    script = script.replace("/usr/sbin/ioreg -r -c IOUSBHostInterface -w0 -d2", 'echo "$usb"')
    script = script.replace("/bin/launchctl", "echo").replace("/bin/sleep 0.3", 'usb="$next"')
    if "launchctl" in script or "ioreg" in script:
        raise AssertionError("Не все системные вызовы заменены")
    output = subprocess.check_output(["/bin/sh", "-c", script], text=True,
                                     env={"usb": before, "next": after})
    return output.splitlines()


class ReleaseMTP(unittest.TestCase):
    def test_no_conflict(self):
        for usb in ("", camera, busy + camera, camera + busy, interface("DBI MTP", "SwiftMTP")):
            self.assertEqual(signals(usb), [])

    def test_release(self):
        service = f"gui/{os.getuid()}/com.apple.ptpcamerad"
        term = f"kill SIGTERM {service}"
        self.assertEqual(signals(busy), [term])
        self.assertEqual(signals(busy, camera), [term])
        self.assertEqual(signals(busy, busy), [term, f"kill SIGKILL {service}"])


if __name__ == "__main__":
    unittest.main()
