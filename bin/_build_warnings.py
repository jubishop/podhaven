"""Keep a build's warning failing PodHaven's own checks until it is fixed.

A later build that keeps an earlier one's output wouldn't print the warning again, so bin/_swift_phases.py and
bin/_sentry_smoke.py start such a build's folder over, as bin/check-ios does for its own builds."""

from contextlib import contextmanager
import shutil

import _ios_app as app


@contextmanager
def start_over_after_a_warning(builds, log):
    """Around a build in the folder builds, with its output in log: first remove the folder when an earlier build there
    printed a warning, then mark the folder when this one does, however it ends. bin/check-ios uses the same mark."""
    mark = app.warned(builds)
    if mark.exists():
        if builds.exists():
            shutil.rmtree(builds)
        mark.unlink()
    try:
        yield
    finally:
        # Marked before the log is read, so a stop meanwhile can't lose a warning.
        mark.parent.mkdir(parents=True, exist_ok=True)
        mark.touch()
        if not log.exists() or not app.build_warning_lines(log.read_text(errors="replace")):
            mark.unlink()
