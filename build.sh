#!/usr/bin/env bash

# ─── Vars ────────────────────────────────────────────────────────────────────────
SCM=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY
SHA="$GITHUB_SHA"
BRANCH=$GITHUB_HEAD_REF
ARTIFACT_NAME="${14:-${ARTIFACT_NAME:-artifact.zip}}"
PIPELINE_VERSION="${GITHUB_ACTION_REF:-main}"
FAIL_ON_UNSTABLE="${16:-${FAIL_ON_UNSTABLE:-true}}"

if [ "$BRANCH" == "" ]; then
    BRANCH=$(echo $GITHUB_REF | sed 's/refs\/heads\///');
fi;

if [ "$GITHUB_EVENT_NAME" = "pull_request" ]; then
  SHA=$(jq -r .pull_request.head.sha "$GITHUB_EVENT_PATH")
fi


USERNAME="$1"
PASSWORD="$2"

# ─── Helpers ─────────────────────────────────────────────────────────────────────
RED='\033[0;31m' 
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Colour

# info "some message"  — blue, for general progress updates
info() {
  echo -e "${BLUE}INFO:${NC} $*"
}

# success "some message"  — green, for successful completion
success() {
  echo -e "${GREEN}SUCCESS:${NC} $*"
}

# warn "some message"  — yellow, non-fatal warning
warn() {
  echo -e "${YELLOW}WARNING:${NC} $*"
}

# fail "some message"  — red, prints message then exits with code 1
fail() {
  echo -e "${RED}ERROR:${NC} $*" >&2
  exit 1
}

# debug "some message"  — only prints when DEBUG=true is set
debug() {
  if [[ "${DEBUG}" == "true" ]]; then
    echo -e "DEBUG: $*"
  fi
}

# Downloads the artifact and extracts it to archive/. Returns 1 with a message when that fails.
get_artifact() {
    info "Downloading artifact from $artifact ..."
    curl --retry 3 --retry-delay 5 -u "$USERNAME:$PASSWORD" -s -o "$ARTIFACT_NAME" "$artifact"
    [[ $? -ne 0 ]] && { problem="Failed to download artifact from $artifact"; return 1; }
    success "Artifact downloaded to $ARTIFACT_NAME."

    info "Extracting artifact..."
    unzip -q -o "$ARTIFACT_NAME"
    UNZIP_STATUS=$?
    [[ $UNZIP_STATUS -gt 1 ]] && { problem="Artifact extraction failed (exit code $UNZIP_STATUS)."; return 1; }
    success "Artifact extracted to archive/."
}

# Copies the compile errors (zkmake.sarif) and the linter findings (zklint.sarif) to test-results/sarif and shows them
# at their line in the source. Builds with older build tools have no such files.
show_findings() {
    local files=()
    for file in archive/zkmake.sarif archive/zklint.sarif; do
        [ -f "$file" ] && files+=("$file")
    done
    [ ${#files[@]} -eq 0 ] && return 0

    mkdir -p test-results/sarif
    cp "${files[@]}" test-results/sarif/
    success "SARIF files copied to test-results/sarif/."
    python3 "$(dirname "$0")/sarif.py" "${files[@]}" || warn "Could not show the findings."
}

# ─── Login ─────────────────────────────────────────────────────────────────────
info "Logging in to Zeugwerk CI/CD service..."
curl -s --show-error -N \
    -H "Accept: text/x-shell" \
    --form-string "username=$1" \
    --form-string "password=$2" \
    https://api.zeugwerk.dev/index.php/login > response 2>&1

status="$(tail -n1 response)"
bearer_token="$(tail -n2 response | head -n1 | cut -d '=' -f2)"
[[ "$status" != *"HTTP/1.1 200"* ]] && fail "Login failed! Check your USERNAME and PASSWORD."
success "Login successful."

# ─── Logout (runs on any exit) ─────────────────────────────────────────────────
logout() {
    info "Logging out..."
    curl -s --show-error -N \
        -H "Authorization: Bearer $bearer_token" \
        https://api.zeugwerk.dev/index.php/logout 
}
trap logout EXIT

# ─── Request build ─────────────────────────────────────────────────────────────
info "Requesting build (pipeline version: $PIPELINE_VERSION)..."
curl -s --show-error -N \
    -H "Authorization: Bearer $bearer_token" \
    --form-string "scm=$SCM" \
    --form-string "sha=$SHA" \
    --form-string "branch=$BRANCH" \
    --form-string "pipeline-version=$PIPELINE_VERSION" \
    --form-string "tcversion=$3" \
    --form-string "working-directory=$4" \
    --form-string "version=$5" \
    --form-string "skip-build=$6" \
    --form-string "skip-test=$7" \
    --form-string "variant-build=$8" \
    --form-string "variant-test=$9" \
    --form-string "static-analysis=${10}" \
    --form-string "installer=${11}" \
    --form-string "platform=${12}" \
    --form-string "force-checks=${13}" \
    --form-string "installer-name=${15}" \
    --form-string "sarif=true" \
    --form-string "async=true" \
    --form-string "log-stream=true" \
    https://api.zeugwerk.dev/index.php/build > response 2>&1

status="$(tail -n1 response)"
token="$(tail -n2 response | head -n1 | cut -d '=' -f2)"
head -n -4 response
[[ "$status" != *"HTTP/1.1 203"* ]] && fail "Build could not be queued!"

# ─── Poll for result ───────────────────────────────────────────────────────────
while [[ $status == *"HTTP/1.1 203"* ]]; do
    sleep 5

    curl -s --show-error -N \
        -H "Authorization: Bearer $bearer_token" \
        --form-string "async=true" \
        --form-string "log-stream=true" \
        --form-string "token=$token" \
        --form-string "sarif=true" \
        https://api.zeugwerk.dev/index.php/build > response 2>&1

    status="$(tail -n1 response)"
    artifact="$(tail -n2 response | head -n1 | cut -d '=' -f2)"

    tail -n +14 response | head -n -2 | grep -v '^[[:space:]]*$' || true

    if [[ "$status" != *"HTTP/1.1 201"* ]] && \
       [[ "$status" != *"HTTP/1.1 202"* ]] && \
       [[ "$status" != *"HTTP/1.1 203"* ]]; then
        # The artifact of a failed build has the compile errors. A problem with it must not hide the result.
        if [[ "$(tail -n2 response | head -n1)" == ARTIFACT=* ]]; then
            get_artifact && show_findings || warn "$problem"
        fi
        fail "Build unsuccessful!"
    fi

    if [[ "$status" = *"HTTP/1.1 201"* ]]; then
        success "Build completed successfully (no artifact)."
        [[ "$status" == *"UNSTABLE"* && "$FAIL_ON_UNSTABLE" == "true" ]] && fail "Build is unstable, e.g. TcUnit tests failed."
        exit 0
    fi

    if [[ "$status" = *"HTTP/1.1 202"* ]]; then
        success "Build completed successfully."

        get_artifact || fail "$problem"
        show_findings

        # zkmake writes the test results to .Zeugwerk/tests, older versions to tests
        if [ -d archive/tests ] || [ -d archive/.Zeugwerk/tests ]; then
            info "Collecting test results..."
            mkdir -p test-results
            find archive/tests archive/.Zeugwerk/tests -name "*.xml" -exec cp {} test-results/ \; 2>/dev/null
            success "Test results copied to test-results/."
        fi

        [[ "$status" == *"UNSTABLE"* && "$FAIL_ON_UNSTABLE" == "true" ]] && fail "Build is unstable, e.g. TcUnit tests failed."
        exit 0
    fi
done

