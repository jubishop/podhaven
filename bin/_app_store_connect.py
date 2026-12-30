"""A small client for Apple's App Store Connect API, which the ios-app bundle's release commands share.

Each request carries an ES256 token signed with the API key that ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID name,
through openssl, so the client needs nothing beyond Python's standard library; no request uses an Apple ID. A token
goes only to Apple's origin, or to the loopback origin ASC_API_URL names, as for a local fake. The functions below
find the build a TestFlight group's testers have, list an app's builds with their expiry and installs, clear the way for
Beta App Review, wait for an upload to finish processing, set What to Test, add a build to its group, submit it for Beta
App Review, manage and invite the group's testers, and bring an App Store version to App Review. Each step can run again
safely, which is how a rerun of a release resumes.
"""

import base64
from dataclasses import dataclass
import http.client
import json
import os
from pathlib import Path
import subprocess
import time
import urllib.error
from urllib.parse import urlencode, urlsplit
import urllib.request

ORIGIN = "https://api.appstoreconnect.apple.com"
LOOPBACK = ("127.0.0.1", "localhost", "::1")
KEY_VARIABLES = ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID")
# Apple refuses a token that expires more than 20 minutes after it is issued; one is reused for 10.
TOKEN_SECONDS = 15 * 60
TOKEN_REUSE_SECONDS = 10 * 60
REQUEST_SECONDS = 120
TRANSIENT = (429, 500, 502, 503, 504)
RETRY_DELAYS = (1, 4)
# For a few minutes after a build finishes processing, App Store Connect answers 404 to adding it to a group, as if
# the build did not exist: on 2026-12-11 it refused one 66 and 76 seconds after its upload and accepted it at 223.
GROUP_ADD_SECONDS = 15 * 60
# The Beta App Review states of a build that review has, or has passed, and of one that is under review.
SUBMITTED_BETA = ("WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "BETA_APPROVED", "READY_FOR_BETA_TESTING",
                  "IN_BETA_TESTING")
REVIEWING_BETA = ("WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW")
# An internal group's testers see a processed build without review.
AVAILABLE_INTERNAL = ("READY_FOR_BETA_TESTING", "IN_BETA_TESTING")
# Apple's refusal to invite a tester while no group of theirs has a build they can install: before its first build,
# after every build expired, or, in an external group, until Beta App Review approves one.
NO_INSTALLABLE_BUILDS = "STATE_ERROR.TESTER_INVITE.NO_INSTALLABLE_BUILDS"
# App Store version states: those a submission may edit, those whose review it may cancel, those already submitted,
# the live one, and the review submission states that are still open.
EDITABLE = ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY")
CANCELLABLE = ("READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW", "WAITING_FOR_EXPORT_COMPLIANCE",
               "PENDING_APPLE_RELEASE", "PENDING_DEVELOPER_RELEASE")
SUBMITTED = ("WAITING_FOR_REVIEW", "IN_REVIEW", "ACCEPTED", "PENDING_APPLE_RELEASE", "PROCESSING_FOR_DISTRIBUTION",
             "READY_FOR_DISTRIBUTION")
# Those of a submitted version that a person must settle in App Store Connect first.
UNSETTLED = ("REJECTED", "METADATA_REJECTED", "INVALID_BINARY", "WAITING_FOR_EXPORT_COMPLIANCE")
LIVE = "READY_FOR_DISTRIBUTION"
FINISHED = (LIVE, "REPLACED_WITH_NEW_VERSION")
OPEN_REVIEWS = "READY_FOR_REVIEW,WAITING_FOR_REVIEW,IN_REVIEW,UNRESOLVED_ISSUES,CANCELING,COMPLETING"
STATE_TRIES = 12
# Apple refuses every request until someone accepts its new agreement, and says only that one is missing or expired.
AGREEMENT_REMEDY = (" The Apple Developer account's holder must accept the latest agreement at "
                    "https://developer.apple.com/account first.")


class Failure(RuntimeError):
    """A failure that a release command reports in one message before it exits 1."""


class Unready(Failure):
    """A failure that only whoever ran the command can settle, such as uncommitted changes, so it needs no fix."""


class Held(Failure):
    """A build or request that Apple holds up until a person acts in App Store Connect or their Apple account, such as
    a build it rejected. bin/appstore leaves it to whoever releases; bin/testflight files it as it does other
    failures."""


class AppleError(Failure):
    """A request App Store Connect refused, with the HTTP status and Apple's error codes it answered."""

    def __init__(self, message, status, codes=()):
        super().__init__(message)
        self.status, self.codes = status, codes


class AgreementMissing(AppleError, Held):
    """A request refused until the account's holder accepts Apple's agreement."""


@dataclass(frozen=True)
class Credentials:
    key_path: Path
    key_id: str
    issuer_id: str


def credentials(environ=None):
    """Read the API key from ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID, failing before any request without it."""
    environ = os.environ if environ is None else environ
    missing = [name for name in KEY_VARIABLES if not environ.get(name)]
    if missing:
        raise Failure("Set " + ", ".join(missing) + " to the App Store Connect API key's .p8 file, key ID, and "
                      "issuer ID; every request uses the API key.")
    path = Path(environ["ASC_KEY_PATH"]).expanduser().resolve()
    if not path.is_file():
        raise Failure(f"ASC_KEY_PATH names no file: {path}")
    return Credentials(path, environ["ASC_KEY_ID"], environ["ASC_ISSUER_ID"])


def _base64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def _raw_signature(der):
    """Turn openssl's DER ECDSA signature, a sequence of two integers, into the 64 bytes r || s that ES256 takes."""
    def integer(at):
        if der[at] != 0x02:
            raise ValueError("expected an integer")
        length = der[at + 1]
        value = der[at + 2:at + 2 + length].lstrip(b"\0")
        if len(value) > 32:
            raise ValueError("expected a P-256 integer")
        return value.rjust(32, b"\0"), at + 2 + length

    if len(der) < 8 or der[0] != 0x30 or der[1] >= 0x80:
        raise ValueError("expected a DER sequence")
    first, at = integer(2)
    second, _ = integer(at)
    return first + second


def token(found, now):
    """Sign a token for App Store Connect with the API key's P-256 private key."""
    header = {"alg": "ES256", "kid": found.key_id, "typ": "JWT"}
    claims = {"iss": found.issuer_id, "iat": now, "exp": now + TOKEN_SECONDS, "aud": "appstoreconnect-v1"}
    signing_input = b".".join(_base64(json.dumps(part, separators=(",", ":")).encode()) for part in (header, claims))
    try:
        result = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(found.key_path)], input=signing_input,
                                capture_output=True, timeout=60)
        if result.returncode:
            raise ValueError(result.stderr.decode(errors="replace").strip().splitlines()[-1:] or "no details")
        signature = _raw_signature(result.stdout)
    except (OSError, subprocess.TimeoutExpired, ValueError, IndexError) as error:
        raise Failure(f"openssl could not sign an App Store Connect token with {found.key_path}: {error}") from None
    return (signing_input + b"." + _base64(signature)).decode()


def _problems(errors, resource=None):
    """Yield each error's title and detail, then those of the errors behind it, which its meta.associatedErrors maps
    from the path of each resource at fault."""
    for error in errors:
        yield ": ".join(part for part in (resource, error.get("title"), error.get("detail")) if part)
        for path, behind in ((error.get("meta") or {}).get("associatedErrors") or {}).items():
            yield from _problems(behind, path)


def problem(text):
    """Apple's error documents list a title and detail for each problem; anything else is reported as text."""
    try:
        errors = json.loads(text).get("errors")
        if errors:
            found = "; ".join(_problems(errors))
            return found + (AGREEMENT_REMEDY if "agreement" in found.lower() else "")
    except (ValueError, AttributeError, TypeError):
        pass
    return text[:500] or "no details"


def problem_codes(text):
    """The code of each problem that one of Apple's error documents lists, or none for anything else."""
    try:
        return tuple(error["code"] for error in json.loads(text)["errors"] if error.get("code"))
    except (ValueError, AttributeError, TypeError, KeyError):
        return ()


class Client:
    """Requests to App Store Connect, each with a fresh enough token, so a long wait never outlives one."""

    def __init__(self, found, origin=None):
        self.credentials = found
        self.origin = (origin or os.environ.get("ASC_API_URL") or ORIGIN).rstrip("/")
        parts = urlsplit(self.origin)
        if self.origin != ORIGIN and not (parts.scheme in ("http", "https") and parts.hostname in LOOPBACK):
            raise Failure(f"ASC_API_URL must be {ORIGIN} or a loopback URL, not {self.origin}.")
        self.token, self.issued = None, 0

    def authorization(self):
        now = int(time.time())
        if not self.token or now - self.issued >= TOKEN_REUSE_SECONDS:
            self.token, self.issued = token(self.credentials, now), now
        return "Bearer " + self.token

    def request(self, method, path, body=None, params=None):
        """Send a request, where path may also be a full API URL such as a list's link to its next page."""
        url = path if "://" in path else self.origin + path
        if params:
            url += ("&" if "?" in url else "?") + urlencode(params)
        if not url.startswith(self.origin + "/"):
            raise Failure(f"Refusing to send an App Store Connect token to {urlsplit(url).netloc}.")
        headers = {"Authorization": self.authorization(), "Accept": "application/json"}
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        where = f"App Store Connect {method} {urlsplit(url).path}"
        # A read that Apple refuses for a moment, or whose connection is lost, is retried, so a long wait outlasts it; a
        # change is never repeated.
        for delay in (*RETRY_DELAYS, None) if method == "GET" else (None,):
            try:
                try:
                    with urllib.request.urlopen(urllib.request.Request(url, data=data, method=method, headers=headers),
                                                timeout=REQUEST_SECONDS) as response:
                        text = response.read().decode()
                    break
                except urllib.error.HTTPError as error:
                    # The connection can be lost during this read too.
                    answer = error.read().decode(errors="replace")
                    why = problem(answer)
                    refusal = AgreementMissing if why.endswith(AGREEMENT_REMEDY) else AppleError
                    failure = refusal(f"{where} failed with {error.code}: {why}", error.code, problem_codes(answer))
                    transient = error.code in TRANSIENT
            except http.client.IncompleteRead:
                failure, transient = Failure(f"{where} failed: the connection closed partway through the answer"), True
            except (OSError, http.client.HTTPException) as error:
                failure, transient = Failure(f"{where} failed: {getattr(error, 'reason', error)}"), True
            if delay is None or not transient:
                raise failure
            time.sleep(delay)
        try:
            return json.loads(text) if text.strip() else None
        except ValueError:
            raise Failure(f"{where} returned no JSON: {text[:200]}") from None

    def get(self, path, params=None):
        return self.request("GET", path, params=params)

    def post(self, path, body):
        return self.request("POST", path, body)

    def patch(self, path, body):
        return self.request("PATCH", path, body)

    def delete(self, path, body=None):
        return self.request("DELETE", path, body)

    def pages(self, path, params=None):
        """Yield each page of a list, following Apple's links to the next one."""
        following = path
        while following:
            page = self.get(following, params) or {}
            params = None
            yield page
            following = (page.get("links") or {}).get("next")

    def every(self, path, params=None):
        """Return every resource of a list and every resource its pages include."""
        data, included = [], []
        for page in self.pages(path, params):
            data += page.get("data") or []
            included += page.get("included") or []
        return data, included


@dataclass(frozen=True)
class Waiting:
    """How a step waits: sleep and log, the processing timeout and poll interval in seconds."""
    sleep: object
    log: object
    timeout: float
    interval: float


def duration(seconds):
    seconds = round(seconds)
    if seconds % 60:
        return f"{seconds} seconds"
    return "1 minute" if seconds == 60 else f"{seconds // 60} minutes"


def related(resource, name):
    return ((resource.get("relationships") or {}).get(name) or {}).get("data") or {}


def find(included, kind, identifier):
    return next((item for item in included if item.get("type") == kind and item.get("id") == identifier), None)


def version_key(text):
    """Order versions of one to three numbers, so 2 equals 2.0.0."""
    numbers = [int(part) for part in str(text).split(".")]
    return tuple(numbers + [0] * (3 - len(numbers)))


# Apps and TestFlight groups


@dataclass(frozen=True)
class App:
    id: str
    name: str
    locale: str


def find_app(client, bundle_id):
    found = client.get("/v1/apps", {"filter[bundleId]": bundle_id, "fields[apps]": "bundleId,name,primaryLocale"})
    for app in (found or {}).get("data") or []:
        attributes = app.get("attributes") or {}
        if attributes.get("bundleId") == bundle_id:
            return App(app["id"], attributes.get("name") or bundle_id, attributes.get("primaryLocale") or "en-US")
    raise Failure(f"No App Store Connect app has the bundle ID {bundle_id}.")


@dataclass(frozen=True)
class Group:
    id: str
    name: str
    internal: bool
    all_builds: bool

    @property
    def kind(self):
        return "internal" if self.internal else "external"


def find_group(client, app, name):
    """The app's TestFlight group with this name, whose kind App Store Connect records."""
    data, _ = client.every(f"/v1/apps/{app.id}/betaGroups", {
        "fields[betaGroups]": "name,isInternalGroup,hasAccessToAllBuilds", "limit": "200"})
    named = [group for group in data if (group.get("attributes") or {}).get("name") == name]
    if len(named) != 1:
        raise Failure(f'Expected one TestFlight group named "{name}" in App Store Connect, but found {len(named)}. '
                      "Create it in TestFlight, or correct the testflightGroup setting.")
    attributes = named[0]["attributes"]
    return Group(named[0]["id"], name, bool(attributes.get("isInternalGroup")),
                 bool(attributes.get("hasAccessToAllBuilds")))


# Builds and their TestFlight states


@dataclass(frozen=True)
class Build:
    id: str
    number: int
    expired: bool
    external: str
    internal: str
    version: str = ""
    submitted: str = ""
    processing: str = ""
    uploaded: str = ""
    expires: str = ""

    def state(self, group):
        return self.internal if group.internal else self.external

    def label(self, version=None):
        return f"{version or self.version} ({self.number})"


BETA_FIELDS = {"include": "buildBetaDetail", "fields[builds]": "version,expired,buildBetaDetail",
               "fields[buildBetaDetails]": "externalBuildState,internalBuildState"}


def _build(resource, included):
    attributes = resource.get("attributes") or {}
    detail = find(included, "buildBetaDetails", related(resource, "buildBetaDetail").get("id")) or {}
    states = detail.get("attributes") or {}
    version = find(included, "preReleaseVersions", related(resource, "preReleaseVersion").get("id")) or {}
    review = find(included, "betaAppReviewSubmissions", related(resource, "betaAppReviewSubmission").get("id")) or {}
    number = str(attributes.get("version") or "")
    return Build(resource["id"], int(number) if number.isdigit() else 0, bool(attributes.get("expired")),
                 states.get("externalBuildState") or "", states.get("internalBuildState") or "",
                 (version.get("attributes") or {}).get("version") or "",
                 (review.get("attributes") or {}).get("submittedDate") or "", attributes.get("processingState") or "",
                 attributes.get("uploadedDate") or "", attributes.get("expirationDate") or "")


def builds(client, filters, fields=BETA_FIELDS):
    """Yield every iOS build that matches the filters, page by page."""
    for page in client.pages("/v1/builds", {**filters, "filter[preReleaseVersion.platform]": "IOS", **fields}):
        for resource in page.get("data") or []:
            yield _build(resource, page.get("included") or [])


def refreshed(client, build_id):
    found = client.get(f"/v1/builds/{build_id}", BETA_FIELDS)
    return _build(found["data"], found.get("included") or [])


def newest_builds(client, app):
    """Yield every iOS build of the app, the newest upload first, with when Apple got it and when it expires."""
    return builds(client, {"filter[app]": app.id, "sort": "-uploadedDate", "limit": "50"}, {
        "include": "preReleaseVersion", "fields[preReleaseVersions]": "version",
        "fields[builds]": "version,expired,processingState,uploadedDate,expirationDate,preReleaseVersion"})


def installs(client, build_id):
    """How many times testers have installed the build from TestFlight."""
    usage = client.get(f"/v1/builds/{build_id}/metrics/betaBuildUsages") or {}
    return sum(int((point.get("values") or {}).get("installCount") or 0)
               for metric in usage.get("data") or [] for point in metric.get("dataPoints") or [])


def tested_build(client, app, group):
    """Return the newest build the group's testers have, or None, and the newest build that hasn't reached them
    yet, or None. A build waiting for Beta App Review, or one that expired before approval, never reached them."""
    where = {"filter[app]": app.id} if group.internal and group.all_builds else {"filter[betaGroups]": group.id}
    fields = {"include": "buildBetaDetail,preReleaseVersion,betaAppReviewSubmission",
              "fields[builds]": "version,expired,buildBetaDetail,preReleaseVersion,betaAppReviewSubmission",
              "fields[buildBetaDetails]": "externalBuildState,internalBuildState",
              "fields[preReleaseVersions]": "version", "fields[betaAppReviewSubmissions]": "submittedDate"}
    pending = None
    for build in builds(client, {**where, "filter[expired]": "false", "sort": "-uploadedDate", "limit": "50"},
                        fields):
        if build.state(group) == "IN_BETA_TESTING":
            return build, pending
        pending = pending or build
    return None, pending


def prepare_review(client, app, version, number, expire_waiting, log):
    """Return "ready" when this build can go to Beta App Review once it is processed, or "next-version" when Apple
    is already reviewing an older build of the version, which the release keeps, so it moves to the next patch
    version. Apple reviews one build of a version at a time. With expire_waiting, an older build that still only
    waits for review is expired so this build replaces its submission; without it, such a build is left alone, as a
    check before the archive."""
    found = list(builds(client, {"filter[app]": app.id, "filter[preReleaseVersion.version]": version,
                                 "filter[expired]": "false", "limit": "200"}))
    target = next((build for build in found if build.number == number), None)
    if target and target.external != "READY_FOR_BETA_SUBMISSION":
        return "ready"
    conflicts = [build for build in found if build.number != number and build.external in REVIEWING_BETA]
    if not conflicts:
        return "ready"
    if len(conflicts) > 1 or conflicts[0].number > number:
        raise Failure(f"Cannot replace the Beta App Review submissions of "
                      + "; ".join(f"{build.label(version)}, {build.external}" for build in conflicts)
                      + f". Expected one older build of {version}.")
    older = conflicts[0]

    def next_version():
        log(f"==> Apple is reviewing {older.label(version)}, so this release keeps that review and moves to the next "
            "patch version")
        return "next-version"

    if older.external == "IN_BETA_REVIEW":
        return next_version()
    if not expire_waiting:
        return "ready"
    current = refreshed(client, older.id)
    if current.expired:
        return "ready"
    if current.external == "IN_BETA_REVIEW":
        return next_version()
    if current.external != "WAITING_FOR_BETA_REVIEW":
        raise Failure(f"{older.label(version)} is no longer waiting for Beta App Review but {current.external}. "
                      "Run the release again.")
    log(f"==> Expiring {older.label(version)}, which is waiting for Beta App Review, so that {version} ({number}) "
        "replaces its submission")
    try:
        client.patch(f"/v1/builds/{older.id}", {"data": {"type": "builds", "id": older.id,
                                                         "attributes": {"expired": True}}})
    except AppleError:
        if refreshed(client, older.id).external == "IN_BETA_REVIEW":
            return next_version()
        raise
    expired = refreshed(client, older.id)
    if not expired.expired:
        if expired.external == "IN_BETA_REVIEW":
            return next_version()
        raise Failure(f"App Store Connect has not confirmed that {older.label(version)} expired, so nothing was "
                      "submitted in its place. Run the release again.")
    return "ready"


def processed_build(client, app, version, number, waiting, group=None, retry="bin/testflight --distribute-only"):
    """Wait for Apple to process this exact build, and for TestFlight to process it for the group's testers too,
    and return its resource."""
    label = f"{version} ({number})"
    params = {"filter[app]": app.id, "filter[version]": str(number), "filter[preReleaseVersion.version]": version,
              "filter[preReleaseVersion.platform]": "IOS", "include": "buildBetaDetail", "limit": "1",
              "fields[builds]": "version,processingState,expired,usesNonExemptEncryption,buildAudienceType,"
                                "buildBetaDetail",
              "fields[buildBetaDetails]": "externalBuildState,internalBuildState"}
    waiting.log(f"==> Waiting for App Store Connect to process {label}")
    waited = 0
    while True:
        page = client.get("/v1/builds", params) or {}
        found = (page.get("data") or [None])[0]
        attributes = (found or {}).get("attributes") or {}
        state = attributes.get("processingState")
        if state in ("FAILED", "INVALID"):
            raise Held(f"App Store Connect marked {label} {state}. Check the build's email from Apple and "
                       "TestFlight's Build Uploads.")
        testing = ""
        if found and group:
            testing = _build(found, page.get("included") or []).state(group)
        if found and state == "VALID" and testing != "PROCESSING":
            if attributes.get("expired"):
                raise Held(f"{label} has expired in App Store Connect.")
            # Info.plist's ITSAppUsesNonExemptEncryption answers export compliance.
            if attributes.get("usesNonExemptEncryption") is None:
                raise Held(f"{label} is missing export compliance. Answer it in TestFlight in App Store Connect, "
                           f"then run {retry}.")
            return found
        if waited + waiting.interval > waiting.timeout:
            raise Failure(f"{label} did not finish processing in {duration(waiting.timeout)}. The upload is kept; "
                          f"check TestFlight's Build Uploads in App Store Connect, and while it is still processing, "
                          f"run {retry} to keep waiting. IOS_APP_PROCESSING_TIMEOUT_SECONDS sets a longer wait.")
        waiting.sleep(waiting.interval)
        waited += waiting.interval


def set_what_to_test(client, build_id, locale, notes):
    data, _ = client.every(f"/v1/builds/{build_id}/betaBuildLocalizations",
                           {"fields[betaBuildLocalizations]": "locale,whatsNew"})
    existing = next((item for item in data if (item.get("attributes") or {}).get("locale") == locale), None)
    kind = "betaBuildLocalizations"
    if existing:
        client.patch(f"/v1/betaBuildLocalizations/{existing['id']}",
                     {"data": {"type": kind, "id": existing["id"], "attributes": {"whatsNew": notes}}})
    else:
        client.post("/v1/betaBuildLocalizations", {"data": {
            "type": kind, "attributes": {"locale": locale, "whatsNew": notes},
            "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})


def groups_holding(client, build_id):
    data, _ = client.every("/v1/betaGroups", {"filter[builds]": build_id, "fields[betaGroups]": "name",
                                              "limit": "200"})
    return {group["id"] for group in data}


def add_to_group(client, group, build_id, waiting):
    """Add the build to the group, retrying the 404 App Store Connect answers for a few minutes after processing."""
    waiting.log(f'==> Adding the build to "{group.name}"')
    waited = 0
    while True:
        try:
            client.post(f"/v1/betaGroups/{group.id}/relationships/builds",
                        {"data": [{"type": "builds", "id": build_id}]})
            return
        except AppleError as error:
            if error.status != 404:
                raise
            if waited + waiting.interval > GROUP_ADD_SECONDS:
                raise Failure(f'Could not add the build to "{group.name}" in {duration(GROUP_ADD_SECONDS)}: {error} '
                              "Run bin/testflight --distribute-only to retry.") from None
            if not waited:
                waiting.log(f'==> App Store Connect cannot find the build for "{group.name}" yet, as for a few '
                            f"minutes after processing; retrying every {duration(waiting.interval)}")
            waiting.sleep(waiting.interval)
            waited += waiting.interval


def distribute(client, app, group, version, number, notes, waiting):
    """Bring an uploaded build to its group's testers, submitting it for Beta App Review for an external group.

    Return the build's state for the group, or "next-version" when Apple is already reviewing an older build of
    the version, which leaves this build uploaded but unsubmitted."""
    build = processed_build(client, app, version, number, waiting, group)
    waiting.log("==> Setting What to Test")
    set_what_to_test(client, build["id"], app.locale, notes)
    # An internal group with access to all builds gets every build without being asked.
    if not (group.internal and group.all_builds):
        if group.id not in groups_holding(client, build["id"]):
            add_to_group(client, group, build["id"], waiting)
        if group.id not in groups_holding(client, build["id"]):
            raise Failure(f'App Store Connect does not list the build in "{group.name}". Run bin/testflight '
                          "--distribute-only to retry.")
    state = refreshed(client, build["id"])
    if group.internal:
        if state.internal not in AVAILABLE_INTERNAL:
            raise Failure(f'The build is in "{group.name}", but internal testing needs attention: it is '
                          f"{state.internal}. Check TestFlight in App Store Connect.")
        return state.internal
    if state.external == "READY_FOR_BETA_SUBMISSION":
        if prepare_review(client, app, version, number, True, waiting.log) != "ready":
            return "next-version"
        waiting.log("==> Submitting the build for Beta App Review")
        try:
            client.post("/v1/betaAppReviewSubmissions", {"data": {
                "type": "betaAppReviewSubmissions",
                "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
        except AppleError as error:
            if "another build is in review" not in str(error).lower():
                raise
            waiting.log(f"Apple refused the submission: {error}")
            if prepare_review(client, app, version, number, False, waiting.log) != "ready":
                return "next-version"
            raise Failure("Apple still reports another build in Beta App Review. Check TestFlight in App Store "
                          "Connect, then run bin/testflight --distribute-only.") from None
        state = refreshed(client, build["id"])
    if state.external not in SUBMITTED_BETA:
        raise Failure(f'The build is in "{group.name}", but external testing needs attention: it is '
                      f"{state.external}. Check TestFlight in App Store Connect.")
    return state.external


# The group's testers


@dataclass(frozen=True)
class Tester:
    id: str
    email: str
    name: str
    invite: str
    state: str


TESTER_FIELDS = {"fields[betaTesters]": "email,firstName,lastName,inviteType,state"}


def _tester(resource):
    attributes = resource.get("attributes") or {}
    name = " ".join(part for part in (attributes.get("firstName"), attributes.get("lastName")) if part)
    return Tester(resource["id"], attributes.get("email") or "", name, attributes.get("inviteType") or "",
                  attributes.get("state") or "")


def member(found):
    """Apple lists a tester who left, or was removed from the app, as REVOKED."""
    return found is not None and found.state != "REVOKED"


def tester_with_email(client, email, group=None, app=None):
    """The team's tester with this email, or the group's or app's when one is given. Apple ignores case in emails."""
    data, _ = client.every("/v1/betaTesters", {"filter[email]": email,
                                               **({"filter[betaGroups]": group.id} if group else {}),
                                               **({"filter[apps]": app.id} if app else {}),
                                               **TESTER_FIELDS})
    return next((tester for tester in map(_tester, data) if tester.email.lower() == email.lower()), None)


def group_testers(client, group):
    """Every tester in the group, those with an email first."""
    data, _ = client.every(f"/v1/betaGroups/{group.id}/betaTesters", {**TESTER_FIELDS, "limit": "200"})
    return sorted(map(_tester, data), key=lambda tester: (not tester.email,
                                                          (tester.email or tester.name).lower()))


def _join(client, app, group, email, log):
    """Put the email in the group: the person's tester record in this app joins it, or else their record in another
    app if Apple allows that, and anyone else gets a new record in it."""
    own = tester_with_email(client, email, app=app)
    existing = own or tester_with_email(client, email)
    if existing:
        log(f'==> Adding {email}, already a TestFlight tester on the team, to "{group.name}"')
        try:
            client.post(f"/v1/betaGroups/{group.id}/relationships/betaTesters",
                        {"data": [{"type": "betaTesters", "id": existing.id}]})
            return
        except AppleError as error:
            # An internal tester has a record for each app. On 2026-12-25 Apple refused an internal group another
            # app's record with 409, "Tester(s) cannot be assigned", and created the person a record there.
            if own or error.status != 409:
                raise
        log(f"==> App Store Connect refused {email}'s tester record from another app, so creating one in "
            f'"{group.name}"')
    else:
        log(f'==> Adding {email} to "{group.name}"')
    client.post("/v1/betaTesters", {"data": {
        "type": "betaTesters", "attributes": {"email": email},
        "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group.id}]}}}})


def _invite(client, app, tester):
    """Have TestFlight email the tester an invitation."""
    client.post("/v1/betaTesterInvitations", {"data": {"type": "betaTesterInvitations", "relationships": {
        "app": {"data": {"type": "apps", "id": app.id}},
        "betaTester": {"data": {"type": "betaTesters", "id": tester.id}}}}})


def add_tester(client, app, group, email, log):
    """Add the email to the group. When App Store Connect lists the tester as uninvited, this sends TestFlight's
    invitation, or, while the group has no build to install, leaves that to invite_waiting."""
    found = tester_with_email(client, email, group)
    added = not member(found)
    if added:
        _join(client, app, group, email, log)
        found = tester_with_email(client, email, group)
        if not found:
            raise Failure(f'App Store Connect does not list {email} in "{group.name}". Run bin/testflight '
                          f"--add-tester {email} again.")
    if found.state in ("NOT_INVITED", "REVOKED"):
        log(f"==> App Store Connect lists {email} as {found.state}, so sending TestFlight's invitation")
        try:
            _invite(client, app, found)
        except AppleError as error:
            if NO_INSTALLABLE_BUILDS not in error.codes:
                raise
            following = "A release invites them once it has one." if found.state == "NOT_INVITED" else \
                f"Run bin/testflight --add-tester {email} again once it has one."
            log(f'==> {email} is in "{group.name}" but not invited yet, since the group has no build ready to test. '
                + following)
        else:
            log(f'==> {email} is in "{group.name}" and invited to TestFlight.')
    elif added:
        log(f'==> {email} is in "{group.name}"; TestFlight lists them as {found.state}.')
    else:
        log(f'==> {email} is already in "{group.name}" as {found.state}; nothing changed.')


def invite_waiting(client, app, group, log):
    """Invite the group's testers who never were, such as those added before it had a build. Apple lists one who left,
    or was removed from the app, as REVOKED, so only add_tester invites them again. A refusal, as while Beta App Review
    has the group's only build, is logged, since the release is done and the next one tries again."""
    for tester in group_testers(client, group):
        if tester.state != "NOT_INVITED":
            continue
        try:
            _invite(client, app, tester)
        except AppleError as error:
            log(f"==> {tester.email} is still not invited: {error} The next release tries again; to try sooner, run "
                f"bin/testflight --add-tester {tester.email}.")
        else:
            log(f"==> Invited {tester.email}, who had no invitation yet, to TestFlight.")


def remove_tester(client, group, email, log):
    """Take the email out of the group only; the tester stays on the team, in other groups and apps."""
    found = tester_with_email(client, email, group)
    if not member(found):
        log(f'==> {email} is not in "{group.name}"; nothing changed.')
        return
    log(f'==> Removing {email} from "{group.name}"')
    client.delete(f"/v1/betaGroups/{group.id}/relationships/betaTesters",
                  {"data": [{"type": "betaTesters", "id": found.id}]})
    if member(tester_with_email(client, email, group)):
        raise Failure(f'App Store Connect still lists {email} in "{group.name}". Run bin/testflight --remove-tester '
                      f"{email} again.")
    log(f'==> {email} is no longer in "{group.name}".')


# App Store versions and App Review


@dataclass(frozen=True)
class StoreVersion:
    id: str
    version: str
    state: str
    release: str
    build_id: str
    build: str


def _store_version(resource, included):
    attributes = resource.get("attributes") or {}
    build_id = related(resource, "build").get("id") or ""
    build = find(included, "builds", build_id) or {}
    return StoreVersion(resource["id"], attributes.get("versionString") or "", attributes.get("appVersionState") or "",
                        attributes.get("releaseType") or "", build_id,
                        str((build.get("attributes") or {}).get("version") or ""))


STORE_FIELDS = {"include": "build", "fields[appStoreVersions]": "versionString,appVersionState,releaseType,build",
                "fields[builds]": "version"}


def store_versions(client, app):
    data, included = client.every(f"/v1/apps/{app.id}/appStoreVersions",
                                  {"filter[platform]": "IOS", **STORE_FIELDS, "limit": "200"})
    return [_store_version(resource, included) for resource in data]


def store_version(client, version_id):
    found = client.get(f"/v1/appStoreVersions/{version_id}", STORE_FIELDS)
    return _store_version(found["data"], found.get("included") or [])


def live_versions(versions):
    return sorted((version for version in versions if version.state == LIVE), key=lambda found: version_key(
        found.version))


@dataclass(frozen=True)
class Review:
    id: str
    state: str


def open_reviews(client, app):
    data, _ = client.every(f"/v1/apps/{app.id}/reviewSubmissions", {
        "filter[platform]": "IOS", "filter[state]": OPEN_REVIEWS, "fields[reviewSubmissions]": "state,platform"})
    return [Review(review["id"], (review.get("attributes") or {}).get("state") or "") for review in data]


def review_items(client, review_id):
    """The App Store version ID of each of a review submission's items."""
    data, _ = client.every(f"/v1/reviewSubmissions/{review_id}/items", {"include": "appStoreVersion"})
    return [related(item, "appStoreVersion").get("id") or "" for item in data]


def localizations(client, version_id):
    data, _ = client.every(f"/v1/appStoreVersions/{version_id}/appStoreVersionLocalizations",
                           {"fields[appStoreVersionLocalizations]": "locale,whatsNew"})
    return data


def wait_for_version(client, version_id, states, waiting, unsettled=()):
    """Return the version once it is in one of the states. One left in an unsettled state is for a person to settle."""
    for attempt in range(STATE_TRIES):
        found = store_version(client, version_id)
        if found.state in states:
            return found
        waiting.log(f"==> Waiting for Apple to confirm the App Store version's state, now {found.state}")
        if attempt < STATE_TRIES - 1:
            waiting.sleep(waiting.interval / 6)
    raise (Unready if found.state in unsettled else Failure)(
        "Apple has not confirmed the App Store version's state. Run bin/appstore --status to inspect it, then repeat "
        "the same bin/appstore command.")


def verify_release(client, version_id, build_id, notes):
    """Confirm the version's build, automatic release, and What's New text, which the first version has none of."""
    found = store_version(client, version_id)
    if found.build_id != build_id or found.release != "AFTER_APPROVAL":
        raise Failure("The App Store version's build or automatic release doesn't match. No submission was confirmed.")
    if notes is None:
        return
    texts = [(item.get("attributes") or {}).get("whatsNew") for item in localizations(client, version_id)]
    if not texts or any(text != notes for text in texts):
        raise Failure("The App Store version's What's New text doesn't match. No submission was confirmed.")


@dataclass
class Plan:
    """What a submission of a version will do: edit or create target, replacing an older pending version. Apple
    takes no What's New text for the app's first version."""
    target: object
    replacement: object
    review: object
    items: list
    first: bool


def plan_submission(client, app, version, build_number):
    """Check that an App Store version can be submitted with this build, and return how, or None when it already
    has been, failing on anything that a submission must not change on its own, which is for a person to settle."""
    versions = store_versions(client, app)
    matching = [found for found in versions if version_key(found.version) == version_key(version)]
    if len(matching) > 1:
        raise Unready(f"More than one App Store version matches {version}.")
    target = matching[0] if matching else None
    if target and target.state in SUBMITTED:
        if build_number is None or target.build != str(build_number):
            raise Unready(f"App Store {version} is already submitted, with build {target.build or 'none'}; choose "
                          "another version with --release.")
        return None
    if target and target.state not in EDITABLE + ("READY_FOR_REVIEW",):
        raise Unready(f"App Store {version} can't be submitted in state {target.state}.")
    conflicts = [found for found in versions if found.state not in FINISHED and found is not target]
    replacement = None
    if (not target and len(conflicts) == 1 and version_key(conflicts[0].version) < version_key(version)
            and conflicts[0].state in EDITABLE + CANCELLABLE):
        replacement = conflicts[0]
    if conflicts and not replacement:
        raise Unready("Cannot replace the pending App Store versions "
                      + ", ".join(f"{found.version} ({found.state})" for found in conflicts)
                      + ". Expected one older editable version or cancellable submission.")
    if any(version_key(found.version) >= version_key(version) for found in live_versions(versions)):
        raise Unready(f"App Store {version} isn't newer than the live version; choose a higher one with --release.")
    reviews = open_reviews(client, app)
    if len(reviews) > 1:
        raise Unready("More than one App Store review submission is open; resolve them in App Store Connect.")
    review = reviews[0] if reviews else None
    items = review_items(client, review.id) if review else []
    if replacement:
        if review:
            if review.state == "COMPLETING" or items != [replacement.id]:
                raise Unready("The pending review can't be replaced: it is completing or holds other items. "
                              "Resolve it in App Store Connect.")
        elif replacement.state not in EDITABLE:
            raise Unready(f"No cancellable review was found for App Store {replacement.version}. Check App Store "
                          "Connect before retrying.")
    else:
        if review and review.state != "READY_FOR_REVIEW":
            raise Unready(f"An App Store review is already open: {review.state}. Run bin/appstore --status to "
                          "check it.")
        if items and not (target and items == [target.id]):
            raise Unready("The draft review holds other items. Resolve it in App Store Connect before submitting.")
    first = all(found is target or found is replacement for found in versions)
    return Plan(target, replacement, review, items, first)


def replace_version(client, plan, version, waiting):
    """Cancel the older pending version's review, take its build off it, and renumber it as this version."""
    older = plan.replacement
    if plan.review:
        if plan.review.state != "CANCELING":
            waiting.log(f"==> Cancelling the App Store {older.version} review submission")
            client.patch(f"/v1/reviewSubmissions/{plan.review.id}", {"data": {
                "type": "reviewSubmissions", "id": plan.review.id, "attributes": {"canceled": True}}})
        for attempt in range(STATE_TRIES):
            state = ((client.get(f"/v1/reviewSubmissions/{plan.review.id}",
                                 {"fields[reviewSubmissions]": "state"}) or {}).get("data") or {}).get(
                "attributes", {}).get("state")
            if state == "COMPLETE":
                break
            waiting.log(f"==> Waiting for Apple to cancel the earlier review, now {state}")
            if attempt < STATE_TRIES - 1:
                waiting.sleep(waiting.interval / 6)
        else:
            raise Failure("Apple has not confirmed that the earlier review was cancelled. Repeat the same bin/appstore "
                          "command.")
    found = wait_for_version(client, older.id, EDITABLE, waiting)
    if found.version != older.version:
        raise Failure("The pending App Store version changed while being replaced. Check App Store Connect before "
                      "retrying.")
    if found.build_id:
        client.patch(f"/v1/appStoreVersions/{older.id}", {"data": {
            "type": "appStoreVersions", "id": older.id, "relationships": {"build": {"data": None}}}})
        found = store_version(client, older.id)
    if found.build_id or found.state not in EDITABLE:
        raise Failure(f"Apple has not confirmed that the old build left App Store {older.version}. Repeat the same "
                      "bin/appstore command.")
    client.patch(f"/v1/appStoreVersions/{older.id}", {"data": {
        "type": "appStoreVersions", "id": older.id, "attributes": {"versionString": version}}})
    found = store_version(client, older.id)
    if found.version != version or found.build_id or found.state not in EDITABLE:
        raise Failure(f"Apple has not confirmed that the draft became {version}. Repeat the same bin/appstore "
                      "command.")
    waiting.log(f"==> Replaced the App Store {older.version} draft with {version}")
    return found


def review_step(send, path, body):
    """Send a step of a version's submission for review. Apple refuses one with a STATE_ERROR while the version lacks
    something that only App Store Connect takes, such as an answer to the age rating's newest question. Its other
    refusals, such as ENTITY_ERROR for a malformed request, can have the same status, 409, but need a fix."""
    try:
        return send(path, body)
    except AppleError as error:
        if not any(code.startswith("STATE_ERROR") for code in error.codes):
            raise
        raise Unready(str(error)) from None


def submit_version(client, app, version, build, notes, waiting):
    """Submit this App Store version with this processed build and What's New text for automatic release after
    approval, replacing an older version still pending, and return its state."""
    plan = plan_submission(client, app, version, build["attributes"]["version"])
    if plan is None:
        versions = store_versions(client, app)
        target = next(found for found in versions if version_key(found.version) == version_key(version))
        verify_release(client, target.id, build["id"], None if len(versions) == 1 else notes)
        return target.state
    if plan.first:
        waiting.log(f"==> App Store {version} is the app's first version, which takes no What's New text")
    target, review, items = plan.target, plan.review, plan.items
    if plan.replacement:
        target, review, items = replace_version(client, plan, version, waiting), None, []
    if not target:
        waiting.log(f"==> Creating App Store version {version}")
        created = client.post("/v1/appStoreVersions", {"data": {
            "type": "appStoreVersions",
            "attributes": {"versionString": version, "platform": "IOS", "releaseType": "AFTER_APPROVAL"},
            "relationships": {"app": {"data": {"type": "apps", "id": app.id}}}}})
        target = store_version(client, created["data"]["id"])
    if target.state != "READY_FOR_REVIEW":
        texts = localizations(client, target.id)
        if not texts:
            raise Failure("Apple has not supplied the App Store version's localizations. Check App Store Connect, "
                          "then repeat the same bin/appstore command.")
        if target.release != "AFTER_APPROVAL":
            client.patch(f"/v1/appStoreVersions/{target.id}", {"data": {
                "type": "appStoreVersions", "id": target.id, "attributes": {"releaseType": "AFTER_APPROVAL"}}})
        if target.build_id != build["id"]:
            waiting.log(f"==> Selecting build {build['attributes']['version']} for App Store {version}")
            client.patch(f"/v1/appStoreVersions/{target.id}", {"data": {
                "type": "appStoreVersions", "id": target.id,
                "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
        for item in [] if plan.first else texts:
            if (item.get("attributes") or {}).get("whatsNew") != notes:
                client.patch(f"/v1/appStoreVersionLocalizations/{item['id']}", {"data": {
                    "type": "appStoreVersionLocalizations", "id": item["id"], "attributes": {"whatsNew": notes}}})
    verify_release(client, target.id, build["id"], None if plan.first else notes)
    if not review:
        review_id = client.post("/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": {"data": {"type": "apps", "id": app.id}}}}})["data"]["id"]
    else:
        review_id = review.id
    if not items:
        review_step(client.post, "/v1/reviewSubmissionItems", {"data": {
            "type": "reviewSubmissionItems", "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": review_id}},
                "appStoreVersion": {"data": {"type": "appStoreVersions", "id": target.id}}}}})
    wait_for_version(client, target.id, ("READY_FOR_REVIEW",), waiting)
    waiting.log(f"==> Submitting App Store {version} for App Review")
    review_step(client.patch, f"/v1/reviewSubmissions/{review_id}", {"data": {
        "type": "reviewSubmissions", "id": review_id, "attributes": {"submitted": True}}})
    confirmed = wait_for_version(client, target.id, SUBMITTED, waiting, UNSETTLED)
    verify_release(client, target.id, build["id"], None if plan.first else notes)
    return confirmed.state
