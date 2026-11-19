#!/bin/zsh
# Sourced by build-app.sh and package.sh. Never create or replace identities here.
SIGNING_IDENTITY="${CLARITY_SIGNING_IDENTITY:-${DEVELOPER_ID:-}}"
LOCAL_SIGNING=0
if [[ -z "$SIGNING_IDENTITY" ]]; then
  SIGNING_IDENTITY="$(security find-identity -v -p codesigning | awk '/"Clarity Local Signing"$/ {print $2; exit}')"
  [[ -z "$SIGNING_IDENTITY" ]] || LOCAL_SIGNING=1
elif [[ "$SIGNING_IDENTITY" == "Clarity Local Signing" ]]; then
  SIGNING_IDENTITY="$(security find-identity -v -p codesigning | awk '/"Clarity Local Signing"$/ {print $2; exit}')"
  if [[ -z "$SIGNING_IDENTITY" ]]; then
    echo "Requested Clarity Local Signing identity is unavailable. Run Scripts/setup-local-signing.sh." >&2
    exit 1
  fi
  LOCAL_SIGNING=1
elif security find-identity -v -p codesigning | awk '/"Clarity Local Signing"$/ {print $2}' | /usr/bin/grep -Fqx "$SIGNING_IDENTITY"; then
  LOCAL_SIGNING=1
fi
if [[ -z "$SIGNING_IDENTITY" ]]; then
  # Do not silently break permissions if an existing local certificate is unusable.
  if security find-certificate -c "Clarity Local Signing" >/dev/null 2>&1; then
    echo "Clarity Local Signing exists but is not a valid signing identity. Run Scripts/setup-local-signing.sh." >&2
    exit 1
  fi
  SIGNING_IDENTITY=-
  echo "Warning: ad-hoc signing; TCC permissions may be lost after rebuilding. Run Scripts/setup-local-signing.sh." >&2
fi

clarity_sign() {
  local target="$1"
  local identifier="${2:-}"
  local args=(--force --sign "$SIGNING_IDENTITY")
  [[ -z "$identifier" ]] || args+=(--identifier "$identifier")
  if [[ "$SIGNING_IDENTITY" == - || "$LOCAL_SIGNING" == 1 ]]; then
    args+=(--timestamp=none)
  else
    args+=(--options runtime --timestamp)
  fi
  if [[ "$LOCAL_SIGNING" == 1 && -n "$identifier" ]]; then
    args+=(-r "=designated => identifier \"$identifier\" and certificate leaf = H\"$SIGNING_IDENTITY\"")
  fi
  codesign "${args[@]}" "$target"
  codesign --verify --strict "$target"
}
