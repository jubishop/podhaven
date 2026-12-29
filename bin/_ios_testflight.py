"""bin/testflight, and its alias bin/shipit: release the iOS app to its TestFlight group from this Mac, or change or
list the group's testers. _ios_release.py describes the settings, versions, tags, and lock it shares with
bin/appstore and bin/version."""

import argparse
from datetime import datetime
import os
import re
import subprocess
import sys
import traceback
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import _app_store_connect as asc  # noqa: E402
import _ios_release as rel  # noqa: E402
import _ios_release_issue as release_issue  # noqa: E402

log = rel.log
EMAIL = re.compile(r"[^\s@]+@[^\s@]+\.[^\s@]+")
# What ends a release with a message that says why, as SystemExit does for settings that are missing or wrong. Any other
# exception is a crash.
EXPLAINED = (*rel.FAILURES, OSError, subprocess.CalledProcessError, SystemExit)
RETRY = ("Run bin/testflight again from its commit to retry, or, once main has moved past it, bin/testflight "
         "--distribute-only to distribute it; the next release then lists its commits on Sentry.")
DESCRIPTION = """\
Release the next TestFlight build of the app from a clean origin/main to the TestFlight group that the
testflightGroup setting names, submitting it for Beta App Review when the group is external. For an app with a
server, it first refuses unless production has every server change that the released commit has:

1. An App Store version, such as 1.0, first moves to its TestFlight version, 1.0.1, in a commit of the version
   file alone, pushed straight to main once the release gate passes.
2. llm drafts What to Test from the app changes since the build the group's testers have. In a terminal, use,
   edit, or decline them; --notes replaces them.
3. The release gate passes on the clean commit. For an external group, an older build of the version that still
   waits for Beta App Review is expired; when Apple is already reviewing one, the release moves to the next patch
   version instead.
4. It archives, uploads the debug files to Sentry and confirms that Sentry has DWARF files for the app and its
   extensions, and uploads the build.
5. It tags the commit <tagPrefix><version>b<build> with the notes, lists the build's commits on its Sentry
   release, from after the newest earlier tag whose release lists commits, pushes the tag, creates its GitHub
   release, waits for processing, sets What to Test, adds the build to the group, and invites the group's testers
   whom TestFlight hasn't, such as those added before it had a build.

Running it again on a tagged commit resumes that build's Sentry commits and distribution, without another
upload. A release that fails files a GitHub issue that says why, or comments on the open one about the same
failure, unless you stopped it or only you can settle it, such as by committing changes. The tester options change
or list the group's testers without a release, and may repeat; adding someone already in the group, or removing
someone who isn't, changes nothing."""
EPILOG = """\
Needs ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID for the App Store Connect API key, which every request uses. A
release also needs the sentry CLI and gh signed in, llm unless --notes is given, openssl, and Git access to push to
origin; --distribute-only needs only the key, gh, and Git, and the tester options only the key. Both kinds of release
also need what the repository's own bin/undeployed-change does, if it has one. Processing waits up to two hours;
IOS_APP_PROCESSING_TIMEOUT_SECONDS sets another wait in whole seconds, for bin/appstore too. Only one release command
runs at a time in this clone. Each release's archive and logs stay in .build/xcode/releases/<tag>/, which keeps the
newest three."""


def arguments(prog, argv):
    parser = argparse.ArgumentParser(prog=prog, description=DESCRIPTION, epilog=EPILOG,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--notes", metavar="TEXT", help="use TEXT as What to Test instead of drafting it")
    parser.add_argument("--distribute-only", action="store_true",
                        help="skip the build; retry the newest TestFlight tag's push, GitHub release, processing "
                             "wait, notes, group, Beta App Review submission, and invitations to testers TestFlight "
                             "hasn't invited, but not its Sentry commits; the next release lists any that the tag's "
                             "Sentry release lacks")
    parser.add_argument("--add-tester", action="append", default=[], metavar="EMAIL",
                        help="add EMAIL to the group; TestFlight emails them an invitation, or a later release has it "
                             "do so when the group has no build to test yet")
    parser.add_argument("--remove-tester", action="append", default=[], metavar="EMAIL",
                        help="take EMAIL out of the group; they stay on the team and in other groups")
    parser.add_argument("--testers", action="store_true", help="list the group's testers")
    args = parser.parse_args(argv)

    def emails(flag, values):
        # Apple matches tester emails without regard to case.
        found = []
        for value in values:
            email = value.strip().lower()
            if not EMAIL.fullmatch(email):
                parser.error(f'--{flag} needs an email address, such as friend@example.com, not "{value}"')
            if email not in found:
                found.append(email)
        return found

    args.add_tester = emails("add-tester", args.add_tester)
    args.remove_tester = emails("remove-tester", args.remove_tester)
    args.manage = bool(args.add_tester or args.remove_tester or args.testers)
    if args.manage and (args.notes is not None or args.distribute_only):
        parser.error("--add-tester, --remove-tester, and --testers change or list testers without a release; leave "
                     "out --notes and --distribute-only")
    both = next((email for email in args.add_tester if email in args.remove_tester), None)
    if both:
        parser.error(f"both --add-tester and --remove-tester name {both}")
    return args


def manage_testers(args):
    """Remove, then add, then list, so a listing shows the changes. The options never pick a build number, so they
    take no release lock."""
    found = rel.settings(sentry=False)
    client = asc.Client(asc.credentials())
    app = asc.find_app(client, found.bundle_id)
    group = asc.find_group(client, app, found.group)
    for email in args.remove_tester:
        asc.remove_tester(client, group, email, log)
    for email in args.add_tester:
        asc.add_tester(client, app, group, email, log)
    if not args.testers:
        return 0
    testers = asc.group_testers(client, group)
    if not testers:
        log(f'==> "{group.name}" has no testers.')
        return 0
    log(f'==> "{group.name}" has {len(testers)} tester{"" if len(testers) == 1 else "s"}:')
    for tester in testers:
        who = (f"{tester.name} <{tester.email}>" if tester.name else tester.email) if tester.email \
            else f"{tester.name or 'No name'} (no email)"
        joined = "joined through the public link" if tester.invite == "PUBLIC_LINK" else "invited by email"
        log(f"{who}: {tester.state or 'no state'}, {joined}")
    return 0


class Release:
    """One run of a TestFlight release, holding the release lock."""

    def __init__(self, args, found, credentials, waiting):
        self.args, self.found, self.credentials, self.waiting = args, found, credentials, waiting
        self.client = asc.Client(credentials)
        self.advanced = False

    def message_of(self, tag):
        return rel.checked_notes(rel.clean_notes(rel.tag_notes(tag.name)), f"The {tag.name} tag's message")

    def distribute(self, tag, notes):
        """Publish the tag, bring its build to the group, and invite the testers who were waiting for one; False when
        Apple is reviewing an older build of its version."""
        try:
            rel.publish(tag)
            state = asc.distribute(self.client, self.app, self.group, tag.version, tag.build, notes, self.waiting)
            if state == "next-version":
                return False
            log(f'==> {self.app.name} {tag.version} ({tag.build}) is in "{self.group.name}"; {self.group.kind} '
                f"testing: {state}.")
            asc.invite_waiting(self.client, self.app, self.group, log)
        except rel.FAILURES as error:
            if self.args.distribute_only:
                raise
            raise asc.Failure(f"{error}\n{tag.name} is uploaded and tagged. Run bin/testflight --distribute-only "
                              "to retry.") from None
        return True

    def advance(self, version):
        """Move to the next patch version, at most once per run, when Apple is reviewing an older build."""
        if self.advanced:
            raise asc.Failure(f"Apple is also reviewing an older build of {version}, which this run already moved "
                              "to. Check TestFlight in App Store Connect, then run bin/testflight again.")
        self.advanced = True
        following = rel.next_patch(version)
        rel.change_version(self.found, following,
                           f"Apple was reviewing an older build of {version}, so bin/testflight moved to {following}.")

    def review_ready(self, tag, expire_waiting):
        return self.group.internal or asc.prepare_review(self.client, self.app, tag.version, tag.build,
                                                         expire_waiting, log) == "ready"

    def run(self):
        found, args = self.found, self.args
        rel.fetch()
        tags = rel.release_tags(found)
        self.app = asc.find_app(self.client, found.bundle_id)
        self.group = asc.find_group(self.client, self.app, found.group)
        rel.require_github()
        given = None if args.notes is None else rel.checked_notes(rel.clean_notes(args.notes), "--notes")
        if args.distribute_only:
            latest = [tag for tag in tags if tag.testflight][-1:]
            if not latest:
                raise asc.Failure("There is no TestFlight release tag to distribute.")
            tag = latest[0]
            rel.require_uploaded(tag)
            rel.require_deployed(tag.name)
            log(f"==> Distributing {tag.name}")
            if not self.distribute(tag, given or self.message_of(tag)):
                raise asc.Failure(f"Apple is reviewing an older build of {tag.version}, so {tag.name} can't go to "
                                  "Beta App Review. Run bin/testflight without --distribute-only to release the "
                                  "next patch version.")
            return 0

        rel.require_sentry()
        rel.build_secrets(found)  # Fails now, before anything changes, rather than at the archive.
        rel.require_clean()
        unpushed = rel.require_main(found)
        # What HEAD can add to origin/main is an unpushed version change, which can't have been deployed.
        rel.require_deployed(f"origin/{rel.BRANCH}")
        head = rel.git("rev-parse", "HEAD")
        at_head = [tag for tag in rel.release_tags(found, rel.git("tag", "--points-at", "HEAD").split())
                   if tag.testflight]
        resumed = at_head[-1] if at_head else rel.resume_upload(found, tags, head)
        if resumed:
            tags = sorted({*tags, resumed}, key=lambda tag: tag.build)
            log(f"==> This commit is already uploaded as {resumed.name}; resuming its distribution")
            notes = given or self.message_of(resumed)
            rel.list_commits(found, resumed, tags, RETRY)
            if self.distribute(resumed, notes):
                return 0
            self.advance(resumed.version)
        else:
            version = rel.read_version(found)
            notes = given
            if notes is None:
                tested, _ = asc.tested_build(self.client, self.app, self.group)
                if tested is None:
                    raise asc.Failure(f'No build is in testing for "{self.group.name}", so What to Test has no '
                                      "starting point. Pass --notes.")
                base = rel.tag_for_build(found, tags, tested.number,
                                         f'the newest in testing for "{self.group.name}"')
                notes = rel.draft_notes(found, "testflight", self.app.name, base.name, head)
            if unpushed:
                rel.push_version(found)
            target = rel.testflight_version(version)
            if target != version:
                rel.change_version(found, target, f"bin/testflight moved App Store version {version} to its first "
                                                  f"TestFlight version, {target}.")

        while True:
            commit = rel.git("rev-parse", "HEAD")
            version = rel.read_version(found)
            build = rel.next_build(tags)
            tag = rel.Tag(f"{found.tag_prefix}{version}b{build}", version, build)
            log(f"==> Releasing {self.app.name} {version} ({build}) from {commit[:12]} as {tag.name}")
            log(f"What to Test:\n{notes}")
            if not self.review_ready(tag, False):
                self.advance(version)
                continue
            rel.run_gate(found)
            if not self.review_ready(tag, True):
                self.advance(version)
                continue
            rel.archive_and_upload(found, self.credentials, tag, commit, notes)
            rel.tag_upload(tag, commit, notes)
            tags = [*tags, tag]
            rel.list_commits(found, tag, tags, RETRY)
            if self.distribute(tag, notes):
                return 0
            self.advance(version)


def main(prog):
    args = arguments(prog, sys.argv[1:])
    os.chdir(rel.ROOT)
    if args.manage:
        return manage_testers(args)
    started = datetime.now().astimezone()
    try:
        return release(prog, args)
    except asc.Unready:
        raise
    except (Exception, SystemExit) as error:
        track(error, started)
        raise


def set_version():
    """Return the version that the checkout sets, or None when its settings or version file, which may be what stopped
    the release, can't say."""
    try:
        return rel.read_version(rel.settings(sentry=False))
    except (asc.Failure, SystemExit):
        return None


def track(error, started):
    """File the failure as a GitHub issue, a crash with its traceback. Without one, the release still fails with its own
    error."""
    # Not a crash's repr, which can hold the data it failed on, such as the bytes of a buildSecrets file.
    why = error if isinstance(error, EXPLAINED) else \
        f"bin/testflight crashed with {type(error).__name__} ({error}).\n{''.join(traceback.format_exception(error))}"
    try:
        url = release_issue.file("bin/testflight", why, started, rel.STEPS[-1],
                                 rel.git("rev-parse", "--short=12", "HEAD"), set_version())
    except Exception as problem:
        log(f"==> Couldn't file a GitHub issue about this failure: {problem}")
    else:
        log(f"==> This failure is tracked in {url}")


def release(prog, args):
    found = rel.settings(sentry=not args.distribute_only)
    waiting = rel.waiting()
    credentials = asc.credentials()
    with rel.release_lock(f"bin/{prog} in {rel.ROOT}"):
        return Release(args, found, credentials, waiting).run()
