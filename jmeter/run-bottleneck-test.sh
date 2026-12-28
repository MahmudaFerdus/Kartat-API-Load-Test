#!/usr/bin/env bash
# ==============================================================================
# Bottleneck & Stress-to-Failure Test Runner
# ==============================================================================
# Overrides .env load settings with an aggressive unthrottled concurrency ramp
# (default: 1 -> 150 concurrent users over 240s, then 60s peak hold = 300s total)
# to force the server past saturation and reveal:
#   1. Maximum Throughput (TPS saturation plateau)
#   2. Latency Knee (where queueing explodes)
#   3. Failure / Breaking Point (HTTP 500/502/504 or 30s timeouts)
#
# Credentials & BASE_URL are still loaded from .env.
# Override any setting via CLI:
#   ./run-bottleneck-test.sh -Jnum_threads=200 -Jramp_time=180 -Jduration=240
# ==============================================================================
set -euo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# JVM tuning for the load generator
export JVM_ARGS="${JVM_ARGS:--Xms1g -Xmx2g -XX:+UseG1GC -XX:+ParallelRefProcEnabled}"

if [[ -z "${JAVA_HOME:-}" && -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" ]]; then
  export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
fi

if [[ -n "${JMETER_HOME:-}" && -x "${JMETER_HOME}/bin/jmeter" ]]; then
  JMETER="${JMETER_HOME}/bin/jmeter"
elif command -v jmeter >/dev/null 2>&1; then
  JMETER="$(command -v jmeter)"
elif [[ -x "${HOME}/apache-jmeter-5.6.3/bin/jmeter" ]]; then
  JMETER="${HOME}/apache-jmeter-5.6.3/bin/jmeter"
elif compgen -G "${HOME}/apache-jmeter*/bin/jmeter" >/dev/null 2>&1; then
  JMETER="$(ls -d ${HOME}/apache-jmeter*/bin/jmeter | head -n 1)"
elif [[ -x "/opt/homebrew/bin/jmeter" ]]; then
  JMETER="/opt/homebrew/bin/jmeter"
elif [[ -x "/usr/local/bin/jmeter" ]]; then
  JMETER="/usr/local/bin/jmeter"
else
  echo "Error: JMeter is not installed or not in PATH." >&2
  echo "" >&2
  echo "To install JMeter on macOS using Homebrew, run:" >&2
  echo "  brew install jmeter" >&2
  echo "" >&2
  echo "If already installed manually, set JMETER_HOME:" >&2
  echo "  export JMETER_HOME=/path/to/apache-jmeter-5.x" >&2
  exit 1
fi

ENV_FILE=""
if [[ -f .env ]]; then
  ENV_FILE=".env"
elif [[ -f ../.env ]]; then
  ENV_FILE="../.env"
elif [[ -f secrets.properties ]]; then
  ENV_FILE="secrets.properties"
else
  echo "Warning: No .env or secrets.properties file found." >&2
  echo "Copy .env.example to .env and configure credentials before running:" >&2
  echo "  cp .env.example .env" >&2
fi

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p results
n=0
while true; do
  if [[ "${n}" -eq 0 ]]; then
    out="results/bottleneck-${stamp}"
  else
    out="results/bottleneck-${stamp}-${n}"
  fi
  if mkdir "${out}" 2>/dev/null; then
    break
  fi
  n=$((n + 1))
  if [[ "${n}" -ge 100 ]]; then
    echo "Could not create a new results folder for ${stamp}." >&2
    exit 1
  fi
done

args=(
  -n
  -t kartat-gateway-purchase.jmx
  -q results-format.properties
)

if [[ -n "${ENV_FILE}" ]]; then
  args+=(-q "${ENV_FILE}")
fi

# Stress-to-failure profile (overrides .env load settings; respects .env timeouts; CLI "$@" still wins)
STRESS_THREADS="${STRESS_THREADS:-150}"
STRESS_RAMP="${STRESS_RAMP:-240}"
STRESS_DURATION="${STRESS_DURATION:-300}"

args+=(
  -JloadShape=open
  -JLOAD_SHAPE=open
  -JenablePurchaseThrottle=false
  -JENABLE_PURCHASE_THROTTLE=false
  -JtotalPurchases=0
  -JTOTAL_PURCHASES=0
  -Jnum_threads="${STRESS_THREADS}"
  -JNUM_THREADS="${STRESS_THREADS}"
  -Jramp_time="${STRESS_RAMP}"
  -JRAMP_TIME="${STRESS_RAMP}"
  -Jduration="${STRESS_DURATION}"
  -JDURATION="${STRESS_DURATION}"
  -JthreadGroupDuration="${STRESS_DURATION}"
  -JTHREAD_GROUP_DURATION="${STRESS_DURATION}"
  -l "${out}/results.jtl"
  -j "${out}/jmeter.log"
  -e
  -o "${out}/dashboard"
)

echo "=============================================================================="
echo " Starting Bottleneck Stress-to-Failure Test"
echo " Profile:             1 -> ${STRESS_THREADS} users over ${STRESS_RAMP}s (total ${STRESS_DURATION}s)"
echo " Throttle:            OFF (unthrottled max pressure)"
echo " Results Directory:   ${out}"
echo " Config File:         ${ENV_FILE:-None (using plan defaults)} (credentials/URL/timeouts)"
echo "=============================================================================="
echo "Tip: Run ./server-monitor.sh on the target server during this test to capture"
echo "real-time CPU, RAM, and load average correlation."
echo "=============================================================================="

cleanup() {
  trap - EXIT INT TERM
  if command -v python3 >/dev/null 2>&1; then
    python3 generate-summary.py "${out}" || true
  elif command -v python >/dev/null 2>&1; then
    python generate-summary.py "${out}" || true
  fi
}
trap cleanup EXIT INT TERM

set +e
"${JMETER}" "${args[@]}" "$@"
RC=$?
set -e

exit "${RC}"
