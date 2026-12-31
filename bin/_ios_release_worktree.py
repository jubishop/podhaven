"""Release from a temporary worktree, so that nothing done meanwhile in the checkout a release started from reaches it.

A release can take hours, and every session on a Mac shares a repository's primary checkout, so a commit, a pull, or an
edit there used to stop one, or could change what it checked and shipped. bin/testflight and bin/appstore therefore run
themselves again, whole, from a worktree of the commit they started at, and bin/refresh-testflight runs bin/version and
bin/testflight from one of origin/main.

What a fresh worktree lacks stays with the checkout the release started from, which rel.STARTED_FROM names there: the
release's archives and logs, the evidence of a gate that runs bin/check-ios, and a buildSecrets file with a relative
path. Any other file that Git ignores is missing, so a build that needs one must make it.
"""

from contextlib import contextmanager
import shutil
import subprocess
import sys

import _app_store_connect as asc
import _checks
import _ios_app as app
import _ios_release as rel
import _ios_slots as slots
import _ios_stops as stops

# More than the release command gives its own gate to clean up.
STOP_SECONDS = rel.TOOL_STOP_SECONDS + 60
EVIDENCE = app.XCODE_OUTPUT / "check"


def remove(worktree):
    shutil.rmtree(worktree, ignore_errors=True)
    if f"worktree {worktree}" in rel.git("worktree", "list", "--porcelain").splitlines():
        # Twice, since Git locks a worktree while creating it, so a run killed then leaves it locked.
        rel.git("worktree", "remove", "--force", "--force", str(worktree))


@contextmanager
def worktree_of(revision, worktree):
    """Give the block a clean worktree of the revision there, first removing one that a killed run left. Stops are held
    back in the block, so that none skips the removal, until it releases them."""
    remove(worktree)
    with stops.held():
        try:
            with stops.released():
                # Without the hooks that prepare a checkout for work, such as its knowledge index.
                rel.git(*rel.NO_HOOKS, "worktree", "add", "--quiet", "--detach", str(worktree), revision)
                EVIDENCE.mkdir(parents=True, exist_ok=True)
                link = worktree / EVIDENCE.relative_to(rel.ROOT)
                link.parent.mkdir(parents=True)
                link.symlink_to(EVIDENCE)
            yield
        finally:
            try:
                remove(worktree)
            except asc.Failure as error:
                rel.log(f"Could not remove {worktree}, so the next release will: {error}")


def run_there(worktree, lock, *command, stdin=None):
    """Run a release command of the worktree's. It gets the lock too, so when this process is killed and the command
    runs on, no other release removes the worktree under it."""
    _checks.run_with_cleanup([str(worktree / command[0]), *command[1:]], STOP_SECONDS, cwd=worktree, stdin=stdin,
                             env={**app.environment(), rel.STARTED_FROM_VARIABLE: str(rel.ROOT)},
                             pass_fds=(lock.fileno(),))


def position():
    """The commit this checkout is at, and its branch, if any."""
    return rel.git("rev-parse", "HEAD", "--symbolic-full-name", "HEAD")


def follow(worktree, began):
    """Move this checkout on to a version change that the release committed, as if it had run here, unless something
    else changed this checkout meanwhile."""
    head = rel.git("rev-parse", "HEAD", root=worktree)
    if not rel.git("merge-base", "--is-ancestor", head, "HEAD", check=False).returncode:
        return
    if position() != began or rel.git("merge", "--ff-only", "--quiet", head, check=False).returncode:
        rel.log(f"==> This checkout changed during the release, so it lacks the version change, {head[:12]}. If "
                f"origin/{rel.BRANCH} has it, pull it; otherwise the next release makes it again.")


def restart(name):
    """Run this release command, with its arguments, from a worktree of this checkout's commit, which must hold all of
    its changes, and return its exit status. It has said why when it fails, and filed that."""
    bundle_id = rel.settings(sentry=False).bundle_id
    rel.require_clean()
    began = position()
    folder = slots.directory() / "release"
    folder.mkdir(parents=True, exist_ok=True)
    # A bundle ID can end in .app, which would make the folder look like an app.
    worktree = folder.resolve() / f"{bundle_id}-checkout"
    with rel.release_lock(f"bin/{name} in {rel.ROOT}", folder / f"{bundle_id}.lock") as lock, \
            worktree_of(began.split()[0], worktree):
        try:
            with stops.released():
                run_there(worktree, lock, f"bin/{name}", *sys.argv[1:])
        except subprocess.CalledProcessError as error:
            if error.returncode < 0:
                raise
            return error.returncode
        finally:
            follow(worktree, began)
    return 0
