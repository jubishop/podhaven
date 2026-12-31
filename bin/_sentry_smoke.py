"""Shared command, Sentry API, probe build, evidence, and script-loading helpers for the bin/sentry-*-smoke commands."""

import argparse
from datetime import datetime, timedelta, timezone
import hashlib
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time
import uuid

from _build_warnings import start_over_after_a_warning
import _ios_app as app
import _ios_stops as stops
import _sentry_api
from _worktrees import derived_data, package_folder

ROOT = Path(__file__).resolve().parents[1]
RETAINED_RUNS = 3
RUN_NAME = re.compile(r"[0-9a-f]{32}")
# A build for any iOS Simulator needs none. A generic destination builds every architecture in ARCHS, so the builds set
# ARCHS to Apple silicon's, the only one Xcode 27 runs on.
DESTINATION = "generic/platform=iOS Simulator"
# How many of a failed build's errors a smoke prints.
SHOWN_ERRORS = 20
# How dsymutil warns that the output a build kept names a module that the compilation cache has since dropped.
DROPPED_OBJECT = re.compile(r"warning: (?:failed to load CAS object: |.*llvmcas://\w+: No such file or directory$)")


def run_smoke(main):
    """Run a smoke's main(). The first Ctrl-C, SIGTERM, or closed terminal stops it with its cleanup done, such as a
    build's by start_over_after_a_warning(), and later ones don't cut that short."""
    stops.catch()
    try:
        main()
    except KeyboardInterrupt:
        print(f"bin/{Path(sys.argv[0]).name} stopped before it finished.", file=sys.stderr)
        sys.exit(130)


def command(*args, **kwargs):
    return subprocess.check_output(args, cwd=ROOT, text=True, **kwargs).strip()


def load(name, path):
    loader = SourceFileLoader(name, str(path))
    module = module_from_spec(spec_from_loader(name, loader))
    loader.exec_module(module)
    return module


def search_logs(query, fields):
    """Return the last hour's logs that match the query, up to 1000, or fail if Sentry searched only a sample."""
    end = datetime.now(timezone.utc)
    return _sentry_api.search_logs("artisanal-software/podhaven", (end - timedelta(hours=1)).isoformat(),
                                   end.isoformat(), query, fields)


def arguments(description):
    parser = argparse.ArgumentParser(description=description)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--device", help="Available iOS Simulator UDID, never a physical device")
    mode.add_argument("--build-only", action="store_true",
                      help="Only build the probe: install and launch nothing, and contact no Sentry service")
    parser.add_argument("--evidence", type=Path, metavar="FOLDER",
                        help="With --build-only, a new folder for the build's log and result bundle")
    args = parser.parse_args()
    if args.evidence and not args.build_only:
        parser.error("--evidence needs --build-only")
    return args


def prepare(output, *, bundle, integration):
    project = json.loads(command("plutil", "-convert", "json", "-o", "-",
                                 str(ROOT / "PodHaven.xcodeproj/project.pbxproj")))
    objects = project["objects"]
    root = objects[project["rootObject"]]
    root["projectDirPath"] = str(ROOT)
    objects[root["mainGroup"]]["path"] = str(ROOT)
    objects[root["mainGroup"]]["sourceTree"] = "<absolute>"
    target_id, target = next((key, value) for key, value in objects.items()
                            if value.get("isa") == "PBXNativeTarget" and value.get("name") == "PodHaven")
    root["targets"] = [target_id]
    target["dependencies"] = []
    target["buildPhases"] = [key for key in target["buildPhases"]
                             if objects[key]["isa"] != "PBXCopyFilesBuildPhase"]
    for value in objects.values():
        if value.get("isa") == "XCLocalSwiftPackageReference":
            value["relativePath"] = str(ROOT / value["relativePath"])
        if value.get("isa") == "PBXFileSystemSynchronizedBuildFileExceptionSet" and value.get("target") == target_id:
            value["membershipExceptions"].append("PodHavenApp.swift")
        # The PodHaven scheme's pre-action writes the commit to Generated.xcconfig, which a checkout lacks until Xcode
        # first builds that scheme; the probe's build sets the commit itself.
        if (value.get("isa") == "XCBuildConfiguration"
                and objects.get(value.get("baseConfigurationReference"), {}).get("path") == "Generated.xcconfig"):
            del value["baseConfigurationReference"]
    group = "644000000000000000000001"
    objects[group] = {"isa": "PBXFileSystemSynchronizedRootGroup", "sourceTree": "<absolute>",
                      "path": str(ROOT / "bin/integration" / integration)}
    objects[root["mainGroup"]]["children"].append(group)
    target["fileSystemSynchronizedGroups"].append(group)
    for key in objects[target["buildConfigurationList"]]["buildConfigurations"]:
        settings = objects[key]["buildSettings"]
        settings["PRODUCT_BUNDLE_IDENTIFIER"] = bundle
        settings["CODE_SIGN_ENTITLEMENTS"] = ""
        settings["INFOPLIST_KEY_CFBundleDisplayName"] = "PodHaven Hang Probe"
    path = output / "HangProbe.xcodeproj"
    path.mkdir(parents=True, exist_ok=True)
    (path / "project.pbxproj").write_bytes(plistlib.dumps(project))
    resolved = path / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    resolved.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / "PodHaven.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", resolved)
    return path


def start_run(output):
    output.mkdir(parents=True, exist_ok=True)
    run = uuid.uuid4().hex
    evidence = output / run
    evidence.mkdir()
    earlier = sorted((path for path in output.iterdir()
                      if path != evidence and RUN_NAME.fullmatch(path.name)
                      and not path.is_symlink() and path.is_dir()),
                     key=lambda path: path.stat().st_mtime_ns, reverse=True)
    for path in earlier[RETAINED_RUNS - 1:]:
        shutil.rmtree(path)
    return run, evidence


def source_state():
    digest = hashlib.sha256(command("git", "diff", "--binary", "HEAD").encode())
    untracked = subprocess.check_output(
        ["git", "ls-files", "--others", "--exclude-standard", "-z"], cwd=ROOT).split(b"\0")
    for name in sorted(filter(None, untracked)):
        path = ROOT / os.fsdecode(name)
        digest.update(name + b"\0" + path.read_bytes())
    return {"revision": command("git", "rev-parse", "HEAD"),
            "gitCommitHash": command("git", "rev-parse", "--short", "HEAD"),
            "cleanCheckout": not command("git", "status", "--porcelain"),
            "sourceDiffSHA256": digest.hexdigest()}


def build(integration, bundle, evidence, commit, *settings):
    """Build the probe in bin/integration/<integration> with its log and result bundle in evidence, and return the
    folder of its products. Fail on a build error or on a warning bin/check-swift-results finds.

    Each probe builds in one DerivedData folder of its own, so its later builds stay incremental, until one prints a
    warning. When a build on kept output warns only of modules that the compilation cache dropped, build once more from
    scratch at once, and judge that build alone."""
    project = prepare(ROOT / ".cache" / f"{integration}-smoke", bundle=bundle, integration=integration)
    checkout = derived_data(ROOT)
    derived = checkout / "SentryProbes" / integration
    log, results = evidence / "build.log", evidence / "build.xcresult"
    while True:
        with start_over_after_a_warning(derived, log), log.open("w") as stream:
            kept = derived.exists()
            status = subprocess.run([
                "xcodebuild", "build", "-hideShellScriptEnvironment", "-project", str(project),
                "-scheme", "PodHaven", "-configuration", "Debug", "-destination", DESTINATION,
                "-derivedDataPath", str(derived), "-skipMacroValidation", "-resultBundlePath", str(results),
                "-clonedSourcePackagesDirPath", str(package_folder(ROOT)),
                "ARCHS=arm64", "CODE_SIGNING_ALLOWED=NO", "GIT_COMMIT_HASH=" + commit,
                # The compilation cache that Xcode's builds of every checkout share, rather than one in each probe's
                # DerivedData, so Xcode's one size limit bounds the probes' cache too.
                "COMPILATION_CACHE_CAS_PATH=" + str(checkout.parent / "CompilationCache.noindex"), *settings,
            ], cwd=ROOT, env={key: value for key, value in os.environ.items() if key != "SDKROOT"},
                # Keeps the build slot its check holds open for xcodebuild, which would otherwise wait for another.
                stdout=stream, stderr=subprocess.STDOUT, close_fds=False).returncode
        text = log.read_text(errors="replace")
        warnings = app.build_warning_lines(text)
        # A warning has the next build start over, so that one keeps nothing and is the last.
        if not (kept and warnings and all(DROPPED_OBJECT.search(line) for line in warnings)):
            break
        print(f"The compilation cache dropped modules that the {integration} probe's kept output names; "
              "building it again from scratch.", flush=True)
        # xcodebuild refuses to replace a result bundle.
        shutil.rmtree(results, ignore_errors=True)
    lines = text.splitlines()
    if status:
        errors = list(dict.fromkeys(line for line in lines if "error:" in line))[:SHOWN_ERRORS]
        raise RuntimeError("\n".join([f"The {integration} probe failed to build; see {log}", *errors]))
    checked = subprocess.run([str(ROOT / "bin/check-swift-results"), str(results),
                              "--build-log", str(log), "--build-only"], cwd=ROOT, text=True, capture_output=True)
    if checked.returncode:
        raise RuntimeError(f"The {integration} probe's build isn't clean; see {log}\n{checked.stderr.strip()}")
    return derived / "Build/Products/Debug-iphonesimulator"


def build_only(integration, bundle, evidence, *settings):
    """Build the probe as its smoke does, without installing or launching it or contacting Sentry.

    The build's log and result bundle go in evidence, a new folder that its caller bounds, or without one, replace those
    of the previous build-only run without one, so these builds never prune a smoke run's evidence."""
    if evidence is None:
        evidence = ROOT / ".cache" / f"{integration}-smoke" / "build"
        if evidence.exists():
            shutil.rmtree(evidence)
    # xcodebuild runs in ROOT, which a relative path may not start from.
    evidence = evidence.absolute()
    evidence.mkdir(parents=True)
    build(integration, bundle, evidence, command("git", "rev-parse", "--short", "HEAD"), *settings)
    print(f"Built the {integration} probe; log: {evidence / 'build.log'}", flush=True)


def log_smoke(description, *, integration, bundle, variable, prefix, count, fetch, verify):
    """Launch the probe in the given Simulator with its run in an environment variable, wait for count logs whose
    messages start with prefix, and check all the run's logs with verify."""
    args = arguments(description)
    if args.build_only:
        build_only(integration, bundle, args.evidence)
        return
    devices = json.loads(command("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    device = next((entry for runtime, entries in devices.items() if ".iOS-" in runtime
                   for entry in entries if entry["udid"] == args.device), None)
    if device is None:
        raise RuntimeError("Only an available iOS Simulator is permitted")
    run, evidence = start_run(ROOT / ".cache" / f"{integration}-smoke")
    source = source_state()
    (evidence / "source.json").write_text(json.dumps(source, indent=2) + "\n")
    app = build(integration, bundle, evidence, source["gitCommitHash"]) / "PodHaven.app"
    if device["state"] != "Booted":
        command("xcrun", "simctl", "boot", args.device)
    command("xcrun", "simctl", "bootstatus", args.device, "-b")
    command("xcrun", "simctl", "install", args.device, str(app))
    command("xcrun", "simctl", "launch", "--terminate-running-process", args.device, bundle,
            env={**os.environ, "SIMCTL_CHILD_" + variable: run})
    try:
        print(f"Controlled run {run}; waiting for {count} {prefix} logs", flush=True)
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            if len(messages(fetch(run), prefix)) >= count:
                break
            time.sleep(5)
        else:
            raise RuntimeError(f"The controlled {prefix} logs did not arrive within 180 seconds")
        time.sleep(10)
        rows = fetch(run)
        (evidence / "logs.json").write_text(json.dumps(rows, indent=2) + "\n")
        result = verify(rows, source, run)
        assert source_state() == source, "Sources changed during the smoke run"
        result.update(run=run, source=source)
        (evidence / "result.json").write_text(json.dumps(result, indent=2) + "\n")
        print(json.dumps(result, indent=2))
        print(f"Verified the remote {prefix} logs, bounds, attribution, and privacy: {evidence}")
    finally:
        subprocess.run(["xcrun", "simctl", "terminate", args.device, bundle], check=False)


def messages(logs, prefix):
    """Return the logs whose messages start with prefix and a space."""
    return [row for row in logs if (row["message"] or "").startswith(prefix + " ")]
