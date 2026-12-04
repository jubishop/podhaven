"""Install the real local gate with disposable platform and suite commands."""

from pathlib import Path
import shutil
import sys

import fake_caffeinate
from test_test_all import FAKE as PLATFORM_FAKE, GATE, SMOKES, make_container, write_package_pins, write_suite_files

FAKE = PLATFORM_FAKE.replace("base / 'events'", "base / 'gate-events'")

ROOT = Path(__file__).resolve().parents[2]


def install_gate(repo, commands):
    """Return a disposable HOME; run the gate with it so its validation slots and My Mac test lock stay out of
    the real ones."""
    for name in GATE:
        shutil.copy2(ROOT / "bin" / name, repo / "bin" / name)
    commands.mkdir(exist_ok=True)
    for path in (commands / "xcodebuild", commands / "xcrun", commands / "sw_vers",
                 repo / "bin/check", repo / "bin/lint-swift-format", *(repo / "bin" / smoke for smoke in SMOKES)):
        path.write_text(f"#!{sys.executable}\n" + FAKE)
        path.chmod(0o755)
    fake_caffeinate.install(commands)
    (repo / ".gitignore").write_text(".cache/\n.build/\n")
    write_package_pins(repo)
    write_suite_files(repo)
    home = commands.parent / "home"
    home.mkdir(exist_ok=True)
    make_container(home, "test-host")
    return home
