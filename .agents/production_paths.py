"""PodHaven's production code, which ships only through a pull request.

~/AGENTS.md's Kinds of change counts a launchd job's program, with the modules it loads, as production code.
~/.agents/scripts/github/check-production-code reads this module to help an agent choose how a change ships, and the
home repository's direct landings refuse what it names. Without this module, that check leaves the choice to the
repository's instructions, but with it, any file not named here is reported as no production code. So this names the
app's code too, except for the bundle files .project-starter.json lists under production, which the check adds.

bin/testflight and its siblings still push the version changes they make to the project straight to main."""
from pathlib import Path
import subprocess

# The folders that build into the app, and the tests and test helpers in them.
APPLICATION = ("Config/", "PodHaven/", "PodHaven.xcodeproj/", "PodHavenIntents/", "PodHavenKit/", "PodHavenMacros/",
               "PodHavenShare/", "PodHavenWidget/")
APPLICATION_TESTS = ("PodHavenKit/Sources/PodHavenKitTesting/", "PodHavenKit/Tests/", "PodHavenMacros/Tests/")
# The scripts whose build phases write files into the app.
BUILD_PROGRAMS = ("bin/fetch-embedding-model",)
# The program that the com.jubi.podhaven.worktree-cleanup LaunchAgent runs from the primary checkout every hour, then
# the module it loads, which also writes the agent's plist. Name any other module it comes to load here or in LEFT_OUT.
# bin/install-cleanup-agent only installs the agent, so it doesn't count.
CLEANUP_AGENT = ("bin/prune-worktree-caches", "bin/_worktrees.py")
# Modules the agent loads that deliberately don't count. Project Starter manages _knowledge.py, so only a sync changes
# it, and a sync lands directly, since Project Starter's release checks already exercised its files. The manifest's own
# production list, not this, is what sends a managed file through a pull request.
LEFT_OUT = ("bin/_knowledge.py",)


def production_paths(checkout: Path, commit: str) -> set[str]:
    """Return each file at the commit that is production code."""
    listing = subprocess.run(["git", "ls-tree", "-r", "-z", "--name-only", "--full-tree", commit], cwd=checkout,
                             capture_output=True, check=True).stdout
    return {path for path in listing.decode(errors="surrogateescape").split("\0")
            if path in CLEANUP_AGENT + BUILD_PROGRAMS
            or path.startswith(APPLICATION) and not path.startswith(APPLICATION_TESTS)}
