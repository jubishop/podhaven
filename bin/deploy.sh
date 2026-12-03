#!/bin/bash
set -euo pipefail

# Archive and upload PodHaven, then distribute it to Everyone in TestFlight, or change or list Everyone's testers.
#
# Usage:
#   bin/testflight                          # Generated notes; ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID name the API key
#   bin/testflight --notes "What changed"   # Use these notes instead of generated ones
#   bin/testflight --distribute-only        # Distribute the newest uploaded build with its tag's notes
#   bin/testflight --add-tester EMAIL       # Also --remove-tester EMAIL and --testers

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT="$PROJECT_DIR/PodHaven.xcodeproj"
SCHEME="PodHaven"
EXPORT_OPTIONS="$PROJECT_DIR/ExportOptions.plist"

# Parse arguments
API_KEY_PATH="${ASC_KEY_PATH:-}"
API_KEY_ID="${ASC_KEY_ID:-}"
API_ISSUER_ID="${ASC_ISSUER_ID:-}"
FORCE=false
DISTRIBUTE_ONLY=false
TESTFLIGHT_NOTES=""
NOTES_GIVEN=false
ADD_TESTERS=""
REMOVE_TESTERS=""
LIST_TESTERS=false
TESTFLIGHT_BASE_PATH=""
APPSTORE_RELEASE=""
ORIGINAL_ARGS=("$@")
NEXT_TESTFLIGHT_VERSION_PATH=""
# The newest RELEASES_KEPT tags' folders under build/release keep their archive and logs.
RELEASES="$PROJECT_DIR/build/release"
RELEASES_KEPT=3

# Prints a tester flag's email in lowercase, since Apple matches emails without regard to case.
tester_email() {
  local email="$2"
  email="${email#"${email%%[![:space:]]*}"}"
  email="${email%"${email##*[![:space:]]}"}"
  email=$(printf '%s' "$email" | tr '[:upper:]' '[:lower:]')
  if [[ ! "$email" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; then
    echo "error: $1 needs an email address, such as friend@example.com, not \"$2\"." >&2
    return 1
  fi
  printf '%s\n' "$email"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      cat <<'HELP'
Usage: bin/testflight [--distribute-only] [--notes "What changed"] [-f] [API key options]
       bin/testflight [--add-tester EMAIL] [--remove-tester EMAIL] [--testers] [API key options]

Tests, archives, uploads, and distributes the build to the external Everyone group.
TestFlight uploads require a current app version with exactly two dots, such as 2.1.1.
Release versions advance automatically: 2.1 becomes 2.1.1, and 2 becomes 2.0.1.
The version change is committed, fully tested locally, and pushed before deployment.
Without a version change, the commit must already be on origin's copy of the branch.
Fresh archives and uploads require valid full local test evidence for the clean commit.
Fresh archives send their debug files to Sentry and stop before upload if any app binary lacks DWARF there.
Without --notes, llm summarizes the app changes since the newest build in testing for Everyone,
before any version change. In a terminal, it asks to use them, edit them in $VISUAL or $EDITOR, or stop.
The notes are the build's tag message, so distributing a tagged build again reuses them.
If that build is already the one to distribute, the command publishes its missing tag or release and stops.
--notes TEXT: use these "What to Test" notes instead.
Distribution waits for processing and submits for beta review when needed.
Repeating the command retries distribution of the same uploaded commit.
Cancels one older waiting beta review before upload. If Apple has started
review, advances the patch version, validates, and uploads with the same notes.
--distribute-only: distribute the highest-numbered local TestFlight build tag, even after new commits,
         with its tag's notes unless --notes is given. --reuse is an alias.
         Requires a matching upload receipt or published tag.
         Stops if the upload cannot be confirmed; never builds, uploads, or pushes.
-f, --force: allow a branch other than main (a clean working tree is still required).
--api-key PATH --api-key-id ID --api-issuer-id ID: the App Store Connect API key.
Every App Store Connect request uses the API key, from these options or from
ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID; there is no Apple ID login.
-h, --help: show this help.

The tester options change or list Everyone's testers without a release. They repeat and combine,
but not with --notes, --distribute-only, or --force, and need only the API key:
--add-tester EMAIL: add EMAIL to Everyone; TestFlight emails them an invitation.
--remove-tester EMAIL: take EMAIL out of Everyone; they stay on the team and in other groups.
--testers: list Everyone's testers.
Adding someone already in Everyone, or removing someone who isn't, changes nothing.

Processing is checked every 30 seconds for up to two hours. Apple beta review may take longer.
PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS overrides this wait with a positive whole number of seconds,
for bin/appstore too. If processing times out, the upload is preserved. Check Build Uploads in
App Store Connect, then rerun the command; no new upload is needed.
Each upload publishes its Git tag and GitHub release before distribution.
After upload, a failure prints the command that retries without another upload.
Each build's archive and logs stay in build/release/<tag>; the newest three tags' folders are kept.
Only one release command runs at a time in this clone; bin/appstore holds the same lock.
bin/shipit and bin/deploy.sh accept the same options.
App Store uploads use bin/appstore instead.
HELP
      exit 0
      ;;
    --notes)
      if [[ $# -lt 2 || ! "$2" =~ [^[:space:]] || "$2" == --* ]]; then
        echo 'error: --notes requires nonblank text, such as --notes "Fixed playback".' >&2
        exit 1
      fi
      TESTFLIGHT_NOTES="$2"
      NOTES_GIVEN=true
      shift 2
      ;;
    --distribute-only|--reuse)
      DISTRIBUTE_ONLY=true
      shift
      ;;
    --add-tester|--remove-tester)
      if [[ $# -lt 2 ]]; then
        echo "error: $1 needs an email address, such as friend@example.com." >&2
        exit 1
      fi
      email=$(tester_email "$1" "$2") || exit 1
      if [[ "$1" == --add-tester ]]; then
        [[ $'\n'"$ADD_TESTERS" == *$'\n'"$email"$'\n'* ]] || ADD_TESTERS+="$email"$'\n'
      else
        [[ $'\n'"$REMOVE_TESTERS" == *$'\n'"$email"$'\n'* ]] || REMOVE_TESTERS+="$email"$'\n'
      fi
      shift 2
      ;;
    --testers)
      LIST_TESTERS=true
      shift
      ;;
    --appstore-release)
      if [[ "$(basename "$0")" == shipit ]]; then
        echo 'error: shipit is for TestFlight versions. Use bin/appstore --release VERSION --notes TEXT.' >&2
        exit 1
      fi
      if [[ $# -lt 2 || ! "$2" =~ ^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*))?$ ]]; then
        echo 'error: App Store versions must have zero or one dot, such as 2 or 2.1.' >&2
        exit 1
      fi
      APPSTORE_RELEASE="$2"
      shift 2
      ;;
    -f|--force)
      FORCE=true
      shift
      ;;
    --api-key)
      if [[ $# -lt 2 ]]; then echo 'error: --api-key requires a path.' >&2; exit 1; fi
      API_KEY_PATH="$2"
      shift 2
      ;;
    --api-key-id)
      if [[ $# -lt 2 ]]; then echo 'error: --api-key-id requires an ID.' >&2; exit 1; fi
      API_KEY_ID="$2"
      shift 2
      ;;
    --api-issuer-id)
      if [[ $# -lt 2 ]]; then echo 'error: --api-issuer-id requires an ID.' >&2; exit 1; fi
      API_ISSUER_ID="$2"
      shift 2
      ;;
    *)
      echo "error: Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

TESTER_MODE=false
if [[ -n "$ADD_TESTERS$REMOVE_TESTERS" || "$LIST_TESTERS" == true ]]; then
  TESTER_MODE=true
  if [[ "$NOTES_GIVEN" == true || "$DISTRIBUTE_ONLY" == true || "$FORCE" == true || -n "$APPSTORE_RELEASE" ]]; then
    echo 'error: --add-tester, --remove-tester, and --testers change or list testers without a release; leave out --notes, --distribute-only, and --force.' >&2
    exit 1
  fi
  while IFS= read -r email; do
    if [[ -n "$email" ]] && [[ $'\n'"$REMOVE_TESTERS" == *$'\n'"$email"$'\n'* ]]; then
      echo "error: Both --add-tester and --remove-tester name ${email}." >&2
      exit 1
    fi
  done <<< "$ADD_TESTERS"
fi

if [[ "$DISTRIBUTE_ONLY" == true && -n "$APPSTORE_RELEASE" ]]; then
  echo 'error: --distribute-only cannot be combined with --appstore-release.' >&2
  exit 1
fi

if [[ -n "$APPSTORE_RELEASE" && -n "$TESTFLIGHT_NOTES" ]]; then
  echo 'error: App Store uploads cannot distribute to TestFlight with --notes.' >&2
  exit 1
fi

# bin/appstore passes its public notes, which become the upload's tag message.
if [[ -n "$APPSTORE_RELEASE" && ! "${PODHAVEN_APPSTORE_NOTES:-}" =~ [^[:space:]] ]]; then
  echo 'error: App Store uploads need the notes bin/appstore passes; run bin/appstore instead.' >&2
  exit 1
fi

# App Store Connect requests use the API key only: an Apple ID login can ask for a two-factor code.
if [[ -z "$API_KEY_PATH" || -z "$API_KEY_ID" || -z "$API_ISSUER_ID" ]]; then
  echo "error: App Store Connect requests need an API key: set ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID." >&2
  echo "error: Or pass --api-key, --api-key-id, and --api-issuer-id." >&2
  exit 1
fi
if [[ ! -f "$API_KEY_PATH" ]]; then
  echo "error: App Store Connect API key not found: $API_KEY_PATH" >&2
  exit 1
fi
API_KEY_PATH="$(cd "$(dirname "$API_KEY_PATH")" && pwd)/$(basename "$API_KEY_PATH")"
AUTH_FLAGS=(
  -authenticationKeyPath "$API_KEY_PATH"
  -authenticationKeyID "$API_KEY_ID"
  -authenticationKeyIssuerID "$API_ISSUER_ID"
)
export ASC_KEY_PATH="$API_KEY_PATH" ASC_KEY_ID="$API_KEY_ID" ASC_ISSUER_ID="$API_ISSUER_ID"
export FASTLANE_SKIP_UPDATE_CHECK=1 FASTLANE_HIDE_CHANGELOG=1 FASTLANE_OPT_OUT_USAGE=1 FASTLANE_SKIP_DOCS=1

if [[ -z "$APPSTORE_RELEASE" ]] && ! command -v fastlane &>/dev/null; then
  echo 'error: TestFlight requires Fastlane. Install with: brew install fastlane' >&2
  exit 1
fi

# The tester options need neither Git nor the release lock, since they never pick a build number.
if [[ "$TESTER_MODE" == true ]]; then
  cd "$PROJECT_DIR"
  PODHAVEN_TESTERS_ADD="$ADD_TESTERS" PODHAVEN_TESTERS_REMOVE="$REMOVE_TESTERS" PODHAVEN_TESTERS_LIST="$LIST_TESTERS" \
    exec fastlane manage_testers
fi

# Each release picks the next build number from the tags, so only one runs at a time in this clone.
if [[ "${PODHAVEN_RELEASE_LOCK_PID:-}" != "$$" ]]; then
  exec python3 "$SCRIPT_DIR/_release_lock.py" "bin/$(basename "$0") in $PROJECT_DIR" \
    "$BASH" "$0" "${ORIGINAL_ARGS[@]+"${ORIGINAL_ARGS[@]}"}"
fi

run_testflight() {
  if [[ -n "$NEXT_TESTFLIGHT_VERSION_PATH" ]]; then
    : > "$NEXT_TESTFLIGHT_VERSION_PATH"
  fi
  (
    cd "$PROJECT_DIR"
    PODHAVEN_TESTFLIGHT_NOTES="$TESTFLIGHT_NOTES" \
      PODHAVEN_TESTFLIGHT_NEXT_VERSION_PATH="$NEXT_TESTFLIGHT_VERSION_PATH" \
      PODHAVEN_TESTFLIGHT_BASE_PATH="$TESTFLIGHT_BASE_PATH" \
      fastlane distribute_testflight "$@"
  )
}

restart_testflight_if_needed() {
  [[ -s "$NEXT_TESTFLIGHT_VERSION_PATH" ]] || return 0
  local next_version expected_version
  next_version=$(cat "$NEXT_TESTFLIGHT_VERSION_PATH")
  expected_version="${version%.*}.$(( ${version##*.} + 1 ))"
  if [[ "$next_version" != "$expected_version" ]]; then
    echo 'error: TestFlight returned an unexpected replacement version.' >&2
    exit 1
  fi
  if [[ "${PODHAVEN_TESTFLIGHT_PATCH_RETRY:-}" == true ]]; then
    echo 'error: This run already advanced the patch version. Another review is active; retry after checking App Store Connect.' >&2
    exit 1
  fi
  echo "==> Preserving the active beta review and starting TestFlight ${next_version} with the same notes..."
  # A tag that was never uploaded goes, with its folder; an uploaded build keeps both.
  if [[ -n "${CURRENT_PHASE:-}" && "$UPLOAD_SUCCEEDED" != true ]]; then
    git -C "$PROJECT_DIR" tag -d "$tag"
    rm -rf "$LOG_DIR"
  fi
  trap - EXIT
  rm -f "$NEXT_TESTFLIGHT_VERSION_PATH"
  "$SCRIPT_DIR/version" "$next_version"
  export PODHAVEN_TESTFLIGHT_PATCH_RETRY=true
  local args=("${ORIGINAL_ARGS[@]+"${ORIGINAL_ARGS[@]}"}")
  if [[ "$NOTES_GIVEN" != true ]]; then
    args+=(--notes "$TESTFLIGHT_NOTES")
  fi
  exec "$SCRIPT_DIR/deploy.sh" "${args[@]}"
}

print_upload_retry() {
  if [[ -n "$APPSTORE_RELEASE" ]]; then
    echo "error: ${1} was uploaded. Repeat the bin/appstore command to retry without another upload." >&2
  else
    local retry
    printf -v retry '%q ' "$0" "${ORIGINAL_ARGS[@]+"${ORIGINAL_ARGS[@]}"}"
    echo "error: ${1} was uploaded. Retry with: ${retry% }" >&2
  fi
}

# Publish an uploaded build's tag and GitHub release, skipping whichever already exists.
publish_release() {
  local release_tag="$1" local_tag remote_tag message
  if ! local_tag=$(git -C "$PROJECT_DIR" rev-parse "refs/tags/${release_tag}") \
      || ! remote_tag=$(git -C "$PROJECT_DIR" ls-remote --tags origin "refs/tags/${release_tag}"); then
    echo "error: Could not compare ${release_tag} with origin." >&2
    return 1
  fi
  if [[ "$remote_tag" != "$local_tag"$'\t'"refs/tags/${release_tag}" ]]; then
    echo "==> Pushing ${release_tag} to origin..."
    if ! git -C "$PROJECT_DIR" push origin "$release_tag"; then
      echo "error: Could not push ${release_tag} to origin." >&2
      return 1
    fi
  fi
  if (cd "$PROJECT_DIR" && gh release view "$release_tag" &>/dev/null); then
    return 0
  fi
  echo "==> Creating the ${release_tag} GitHub release..."
  message=$(git -C "$PROJECT_DIR" tag -l --format='%(contents)' "$release_tag")
  if ! (cd "$PROJECT_DIR" && gh release create "$release_tag" --verify-tag --title "$release_tag" --notes "$message"); then
    echo "error: Could not create the ${release_tag} GitHub release." >&2
    return 1
  fi
}

# Chooses notes without --notes. A tagged build has the notes it was uploaded with as its tag message; a new build's
# summarize the app changes since the newest build testers have. When the tagged build is already that one, it
# publishes the tag's missing pieces if asked to, and stops.
choose_testflight_notes() {
  local tagged="$1" publish="$2" base_build
  TESTFLIGHT_BASE_PATH=$(mktemp "/tmp/podhaven-testflight-base.XXXXXX")
  if ! run_testflight base:true; then
    rm -f "$TESTFLIGHT_BASE_PATH"
    exit 1
  fi
  base_build=$(cat "$TESTFLIGHT_BASE_PATH")
  rm -f "$TESTFLIGHT_BASE_PATH"
  TESTFLIGHT_BASE_PATH=""
  if [[ -n "$tagged" && "$base_build" == "${tagged##*b}" ]]; then
    if [[ "$publish" == true ]] && ! publish_release "$tagged"; then
      print_upload_retry "$tagged"
      exit 1
    fi
    echo "==> Build ${base_build} is already in testing for Everyone. Nothing to do."
    exit 0
  fi
  if [[ -n "$tagged" ]]; then
    TESTFLIGHT_NOTES=$(git -C "$PROJECT_DIR" tag -l --format='%(contents)' "$tagged")
    if [[ ! "$TESTFLIGHT_NOTES" =~ [^[:space:]] ]]; then
      echo "error: ${tagged} has no notes in its tag message. Pass --notes." >&2
      exit 1
    fi
    printf '==> Notes from %s:\n\n%s\n\n' "$tagged" "$TESTFLIGHT_NOTES"
    return
  fi
  if [[ -z "$base_build" ]]; then
    echo 'error: No iOS build is in testing for Everyone, so there is no starting point for notes. Pass --notes.' >&2
    exit 1
  fi
  if ! command -v llm &>/dev/null; then
    echo 'error: llm writes the notes and was not found. Install it with: pipx install llm, or pass --notes.' >&2
    exit 1
  fi
  TESTFLIGHT_NOTES=$("$SCRIPT_DIR/release-notes" testflight --since-build "$base_build" --to HEAD)
}

# Preflight: block deploys from non-main branches
branch=$(git -C "$PROJECT_DIR" rev-parse --abbrev-ref HEAD)
if [[ "$branch" != "main" && "$FORCE" != true ]]; then
  echo "error: Not on main branch (on '$branch'). Use -f to deploy anyway." >&2
  exit 1
fi

# Preflight: block deploys from a dirty or incomplete working tree
if [[ -n $(git -C "$PROJECT_DIR" status --porcelain) ]]; then
  echo "error: Uncommitted or untracked changes detected — commit before deploying." >&2
  exit 1
fi

UPLOAD_RECEIPT=$(git -C "$PROJECT_DIR" rev-parse --path-format=absolute --git-path podhaven-last-upload)
release_tags=$(git -C "$PROJECT_DIR" tag -l "v*b*" | sort -t b -k2,2n)
prev_tag=$(printf '%s\n' "$release_tags" | tail -1)

if [[ "$DISTRIBUTE_ONLY" == true ]]; then
  tag=$(printf '%s\n' "$release_tags" | sed -nE '/^v[0-9]+\.[0-9]+\.[0-9]+b[0-9]+$/p' | tail -1)
  if [[ -z "$tag" ]]; then
    echo 'error: No TestFlight build tag found in this checkout.' >&2
    exit 1
  fi
  commit=$(git -C "$PROJECT_DIR" rev-parse --short "${tag}^{commit}")
  if [[ ! -f "$UPLOAD_RECEIPT" || "$(cat "$UPLOAD_RECEIPT")" != "$tag" ]]; then
    remote_tag=$(git -C "$PROJECT_DIR" ls-remote --tags origin "refs/tags/$tag")
    local_tag=$(git -C "$PROJECT_DIR" rev-parse "refs/tags/$tag")
    if [[ "$remote_tag" != "$local_tag"$'\t'"refs/tags/$tag" ]]; then
      echo "error: No completed upload confirmed for ${tag}; expected a matching receipt or published tag." >&2
      exit 1
    fi
  fi
  build="${tag##*b}"
  version="${tag#v}"
  version="${version%b*}"
  if [[ "$NOTES_GIVEN" != true ]]; then
    choose_testflight_notes "$tag" false
  fi
  echo "==> Distributing ${tag} from ${commit} to Everyone..."
  run_testflight "version:$version" "build:$build"
  exit 0
fi

if [[ -z "$prev_tag" ]]; then
  echo 'error: No release tags found, so the next build number is unknown. Fetch them with: git fetch --tags' >&2
  exit 1
fi

# Require xcbeautify for formatted build output
if ! command -v xcbeautify &>/dev/null; then
  echo "error: xcbeautify not found. Install with: brew install xcbeautify" >&2
  exit 1
fi

# Require gh for creating GitHub releases
if ! command -v gh &>/dev/null; then
  echo "error: gh not found. Install with: brew install gh" >&2
  exit 1
fi

# Require an authenticated sentry CLI for associating release commits
if ! command -v sentry &>/dev/null; then
  echo "error: sentry not found. Install it from https://cli.sentry.dev" >&2
  exit 1
fi
# The CLI's response cache can return Sentry state from before this script's writes.
export SENTRY_NO_CACHE=1
if ! sentry auth status &>/dev/null; then
  echo "error: Sentry auth required. Run: sentry auth login" >&2
  exit 1
fi

"$SCRIPT_DIR/test-all" --preflight

UPLOAD_SUCCEEDED=false

# Calculate next build number from git tags
last_build="${prev_tag##*b}"
build=$(( ${last_build:-0} + 1 ))
commit=$(git -C "$PROJECT_DIR" rev-parse --short HEAD)
version=$(xcodebuild -hideShellScriptEnvironment -project "$PROJECT" -scheme "$SCHEME" \
  -showBuildSettings 2>/dev/null \
  | grep '^\s*MARKETING_VERSION' \
  | head -1 \
  | sed 's/.*= //')

if [[ -z "$version" ]]; then
  echo "error: Could not determine MARKETING_VERSION from build settings." >&2
  exit 1
fi

if [[ -n "$APPSTORE_RELEASE" ]]; then
  if [[ "$version" != "$APPSTORE_RELEASE" ]]; then
    echo "error: Current version ${version} does not match App Store release ${APPSTORE_RELEASE}." >&2
    exit 1
  fi
elif [[ "$version" =~ ^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*))?$ ]]; then
  if [[ "$version" == *.* ]]; then
    next_version="${version}.1"
  else
    next_version="${version}.0.1"
  fi
elif [[ ! "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "error: shipit requires a TestFlight version with exactly two dots; current version is ${version}." >&2
  echo 'Set the next TestFlight version with bin/version (for example, 2.1.1), then retry.' >&2
  exit 1
fi

pending_version_push=$(git -C "$PROJECT_DIR" rev-parse --path-format=absolute --git-path podhaven-version-push)
# A version change below pushes HEAD; otherwise other clones and the release tag need it on origin already.
if [[ -z "${next_version:-}" && ! -f "$pending_version_push" ]]; then
  remote_branch="$branch"
  if [[ "$branch" == HEAD ]]; then
    remote_branch=main
  fi
  if ! git -C "$PROJECT_DIR" fetch --quiet origin "+refs/heads/${remote_branch}:refs/remotes/origin/${remote_branch}"; then
    echo "error: Could not fetch origin/${remote_branch} to confirm that it has ${commit}." >&2
    echo "error: If origin lacks it, push it with: git push origin HEAD:${remote_branch}" >&2
    exit 1
  fi
  if ! git -C "$PROJECT_DIR" merge-base --is-ancestor HEAD "refs/remotes/origin/${remote_branch}"; then
    echo "error: ${commit} is not on origin/${remote_branch}. Push it with: git push origin HEAD:${remote_branch}" >&2
    exit 1
  fi
fi

if [[ -z "$APPSTORE_RELEASE" && "$NOTES_GIVEN" != true ]]; then
  # Without a version change, a TestFlight tag at HEAD is the build this run distributes.
  tagged=""
  if [[ -z "${next_version:-}" && "$prev_tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+b[0-9]+$
        && "$(git -C "$PROJECT_DIR" rev-parse "${prev_tag}^{commit}")" == "$(git -C "$PROJECT_DIR" rev-parse HEAD)" ]]; then
    tagged="$prev_tag"
  fi
  choose_testflight_notes "$tagged" true
fi

if [[ -n "${next_version:-}" ]]; then
  echo "==> Starting TestFlight version ${next_version}..."
  "$SCRIPT_DIR/version" "$next_version"
  version="$next_version"
  commit=$(git -C "$PROJECT_DIR" rev-parse --short HEAD)
fi

if [[ -f "$pending_version_push" ]]; then
  echo "==> Retrying the version push before deployment..."
  "$SCRIPT_DIR/version" "$version"
fi

if [[ -n "$TESTFLIGHT_NOTES" ]]; then
  NEXT_TESTFLIGHT_VERSION_PATH=$(mktemp "/tmp/podhaven-testflight-version.XXXXXX")
  review_build="$build"
  if [[ -n "$prev_tag" && "$(git -C "$PROJECT_DIR" rev-parse "${prev_tag}^{commit}")" == "$(git -C "$PROJECT_DIR" rev-parse HEAD)" ]]; then
    review_build="${prev_tag##*b}"
  fi
  run_testflight preflight:true "version:$version" "build:$review_build"
  restart_testflight_if_needed
fi

tag="v${version}b${build}"

prev_tag_commit=$(git -C "$PROJECT_DIR" rev-parse "${prev_tag}^{commit}" 2>/dev/null || true)
head_commit=$(git -C "$PROJECT_DIR" rev-parse HEAD)

if [[ -n "$prev_tag" && "$prev_tag_commit" == "$head_commit" ]]; then
  # Latest tag points at HEAD — recover from a prior interrupted deploy.
  remote_exists=false
  if [[ -n "$(git -C "$PROJECT_DIR" ls-remote --tags origin "$prev_tag")" ]]; then
    remote_exists=true
  fi

  if [[ "$remote_exists" == true || ( -f "$UPLOAD_RECEIPT" && "$(cat "$UPLOAD_RECEIPT")" == "$prev_tag" ) ]]; then
    UPLOAD_SUCCEEDED=true
  fi

  # App Store uploads publish last, so a pushed tag leaves at most its GitHub release to finish.
  if [[ -z "$TESTFLIGHT_NOTES" && "$remote_exists" == true ]]; then
    if ! publish_release "$prev_tag"; then
      print_upload_retry "$prev_tag"
      exit 1
    fi
    echo "==> ${prev_tag} is fully deployed. Nothing else to do."
    exit 0
  fi

  # Reuse the tagged build for a retry or distribution after an upload-only run.
  tag="$prev_tag"
  build="${prev_tag##*b}"
  version="${prev_tag#v}"
  version="${version%b*}"
  echo "==> Reusing ${tag}..."
else
  "$SCRIPT_DIR/test-all" --ensure --revision "$head_commit"

  if git -C "$PROJECT_DIR" diff --quiet "${prev_tag}..HEAD"; then
    echo "error: No changes to deploy since ${prev_tag}." >&2
    exit 1
  fi

  # The tag message is the release notes, kept verbatim so a later distribution reuses them exactly.
  tag_message="$TESTFLIGHT_NOTES"
  if [[ -n "$APPSTORE_RELEASE" ]]; then
    tag_message="$PODHAVEN_APPSTORE_NOTES"
  fi
  echo "==> Tagging ${tag} (${prev_tag}..HEAD) with its notes..."
  git -C "$PROJECT_DIR" tag -a "$tag" --cleanup=verbatim -m "$tag_message"
fi

echo "==> Build ${build} (${tag}) from ${commit}"

# The tag's folder for its archive and logs; a fresh archive starts it over.
LOG_DIR="$RELEASES/$tag"
ARCHIVE_PATH="$LOG_DIR/PodHaven.xcarchive"
if [[ "$UPLOAD_SUCCEEDED" != true ]]; then
  rm -rf "$LOG_DIR"
fi
mkdir -p "$LOG_DIR"
echo "==> Logs and archive: $LOG_DIR"

# Removes all but the newest RELEASES_KEPT tags' folders. The build is already uploaded, so a failure here only
# leaves more output behind.
prune_releases() {
  local folder name names="" old
  for folder in "$RELEASES"/v*b*; do
    name="${folder##*/}"
    if [[ -d "$folder" && "$name" =~ ^v[0-9]+(\.[0-9]+){0,2}b[0-9]+$ ]]; then
      names+="$name"$'\n'
    fi
  done
  old=$(printf '%s' "$names" | sort -t b -k2,2n -k1,1 \
    | awk -v keep="$RELEASES_KEPT" '{ names[NR] = $0 } END { for (i = 1; i <= NR - keep; i++) print names[i] }')
  [[ -n "$old" ]] || return 0
  while IFS= read -r name; do
    rm -rf "${RELEASES:?}/$name" || echo "warning: Could not remove ${RELEASES}/${name}." >&2
  done <<< "$old"
  echo "==> Removed the output of ${old//$'\n'/, }; build/release keeps the newest ${RELEASES_KEPT} releases."
}

# On exit: report a failure and roll back an unuploaded tag, keeping the tag's folder for its logs.
DEPLOY_SUCCEEDED=false
CURRENT_PHASE=""
CURRENT_LOG=""
on_exit() {
  local exit_code=$?
  if [[ -n "$NEXT_TESTFLIGHT_VERSION_PATH" ]]; then
    rm -f "$NEXT_TESTFLIGHT_VERSION_PATH"
  fi
  if [[ "$DEPLOY_SUCCEEDED" != true ]]; then
    {
      echo ""
      if [[ -n "$CURRENT_PHASE" ]]; then
        echo "error: Deploy failed during: ${CURRENT_PHASE} (exit ${exit_code})"
      else
        echo "error: Deploy failed (exit ${exit_code})."
      fi
      if [[ -n "$CURRENT_LOG" && -f "$CURRENT_LOG" ]]; then
        echo "==> Log: ${CURRENT_LOG}"
      fi
      if [[ -n "${LOG_DIR:-}" ]]; then
        echo "==> All logs and artifacts: ${LOG_DIR}"
      fi
      if [[ "$UPLOAD_SUCCEEDED" == true ]]; then
        print_upload_retry "$tag"
      else
        echo "error: Rolling back local tag ${tag}..."
      fi
    } >&2
    if [[ "$UPLOAD_SUCCEEDED" != true ]]; then
      git -C "$PROJECT_DIR" tag -d "$tag" 2>/dev/null
    fi
  else
    echo "==> Done. Tagged ${commit} as ${tag}"
  fi
}
trap on_exit EXIT

# Run an xcodebuild pipeline so its exit code (not tee/xcbeautify's) drives failure.
# xcbeautify can swallow xcodebuild's stderr; PIPESTATUS[0] preserves the real status.
run_xcodebuild() {
  local phase="$1"
  local log="$2"
  shift 2
  CURRENT_PHASE="$phase"
  CURRENT_LOG="$log"
  mkdir -p "$(dirname "$log")"
  local xcodebuild_command
  xcodebuild_command=$(command -v xcodebuild)
  local tool_path="$PATH"
  if [[ "$phase" == upload ]]; then
    # Apple's rsync starts a child through PATH that must use the same Apple options.
    tool_path="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
  fi
  # Suspend errexit so PIPESTATUS survives for inspection. `|| true` would reset it,
  # because PIPESTATUS reflects the *most recently executed* pipeline (i.e. `true`).
  set +e
  PATH="$tool_path" "$xcodebuild_command" -hideShellScriptEnvironment "$@" 2>&1 | tee "$log" | xcbeautify
  local status=${PIPESTATUS[0]}
  set -e
  if (( status != 0 )); then
    exit "$status"
  fi
}

if [[ "$UPLOAD_SUCCEEDED" != true ]]; then
  CURRENT_PHASE="full local validation"
  "$SCRIPT_DIR/test-all" --ensure --revision "$head_commit"

  if [[ -n "$TESTFLIGHT_NOTES" ]]; then
    CURRENT_PHASE="TestFlight review preparation"
    run_testflight prepare:true "version:$version" "build:$build"
    restart_testflight_if_needed
  fi

  # Archive
  echo "==> Archiving..."
  BUILD_LOG="$LOG_DIR/xcodebuild-archive.log"
  run_xcodebuild "archive" "$BUILD_LOG" \
    archive \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE_PATH" \
    -skipMacroValidation \
    -allowProvisioningUpdates \
    "${AUTH_FLAGS[@]+"${AUTH_FLAGS[@]}"}" \
    CURRENT_PROJECT_VERSION="$build"

  CURRENT_PHASE="verify local validation before upload"
  "$SCRIPT_DIR/test-all" --verify --revision "$head_commit"

  # Without each binary's DWARF dSYM, Sentry crash frames lack file, line, and local function names.
  CURRENT_PHASE="Sentry debug symbols"
  echo "==> Uploading debug symbols to Sentry..."
  SENTRY_ORG=artisanal-software SENTRY_PROJECT=podhaven \
    sentry debug-files upload "$ARCHIVE_PATH" --wait
  app="$ARCHIVE_PATH/Products/Applications/PodHaven.app"
  binaries=("$app/PodHaven")
  for extension in "$app"/PlugIns/*.appex; do
    binaries+=("$extension/$(basename "$extension" .appex)")
  done
  debug_ids=$(dwarfdump --uuid "${binaries[@]}" | awk '$1 == "UUID:" { print tolower($2) }')
  for debug_id in $debug_ids; do
    if ! sentry api "projects/artisanal-software/podhaven/files/dsyms/?query=${debug_id}" | python3 -c '
import json, sys
sys.exit(not any(file["debugId"] == sys.argv[1] and file["data"].get("type") == "dbg"
                 and "debug" in file["data"].get("features", []) for file in json.load(sys.stdin)))
' "$debug_id"; then
      echo "error: Sentry lists no DWARF debug file for ${debug_id}." >&2
      exit 1
    fi
  done

  # Export and upload
  echo "==> Uploading to App Store Connect..."
  UPLOAD_LOG="$LOG_DIR/xcodebuild-upload.log"
  run_xcodebuild "upload" "$UPLOAD_LOG" \
    -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    -allowProvisioningUpdates \
    "${AUTH_FLAGS[@]+"${AUTH_FLAGS[@]}"}"

  UPLOAD_SUCCEEDED=true
  printf '%s\n' "$tag" > "${UPLOAD_RECEIPT}.tmp"
  mv "${UPLOAD_RECEIPT}.tmp" "$UPLOAD_RECEIPT"
  prune_releases
fi

# Resolving Sentry issues in a commit needs releases that list their commits.
CURRENT_PHASE="Sentry release commits"
sentry_release="artisanal-software/com.artisanalsoftware.PodHaven@${version}+${build}"
release_base=$(printf '%s\n' "$release_tags" | awk -v tag="$tag" 'NF && $0 != tag' | tail -1)
echo "==> Associating commits with Sentry release ${sentry_release#*/}..."
sentry release create "$sentry_release" --project podhaven >/dev/null
if [[ -n "$release_base" ]]; then
  sentry release set-commits "$sentry_release" --from "$release_base"
else
  sentry release set-commits "$sentry_release" --local
fi

CURRENT_PHASE="release publication"
publish_release "$tag" || exit 1

if [[ -n "$TESTFLIGHT_NOTES" ]]; then
  CURRENT_PHASE="TestFlight distribution"
  CURRENT_LOG="$LOG_DIR/testflight.log"
  echo '==> Waiting for processing and submitting to Everyone...'
  run_testflight "version:$version" "build:$build" 2>&1 | tee "$CURRENT_LOG"
  restart_testflight_if_needed
fi

# Signal success — the EXIT trap handles the rest.
DEPLOY_SUCCEEDED=true
