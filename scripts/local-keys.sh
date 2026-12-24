# Sourced by make-app.sh. Gives a local build its crash report and usage keys
# from a file in the home folder, outside every checkout, so they can't be
# committed. What a local build sends is always marked "internal".
# See docs/TELEMETRY.md, "Local builds".

# key_from FILE NAME: prints the value of NAME=value, without quotes. The file
# is only read as text, never run.
key_from() {
  local line name value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    name="${line%%=*}"
    if [[ "$line" == *=* && "$name" == "$2" ]]; then
      value="${line#*=}"
      value="${value#\"}"
      printf '%s' "${value%\"}"
      return 0
    fi
  done < "$1"
  return 0
}

# load_local_keys RELEASE FILE: sets SENTRY_DSN, POSTHOG_KEY and POSTHOG_HOST.
# Does nothing for a release, or when any key is set, so two sets never mix.
load_local_keys() {
  if [[ "$1" == true || ! -r "$2" || -n "${SENTRY_DSN:-}${POSTHOG_KEY:-}${POSTHOG_HOST:-}" ]]; then
    return 0
  fi
  SENTRY_DSN="$(key_from "$2" SENTRY_DSN)"
  POSTHOG_KEY="$(key_from "$2" POSTHOG_KEY)"
  POSTHOG_HOST="$(key_from "$2" POSTHOG_HOST)"
}
