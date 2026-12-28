#!/usr/bin/env bash
# ==============================================================================
# Closed-Loop Load Test Runner (Fixed Concurrency / Back-to-Back VU Loop)
# ==============================================================================
# Runs a fixed number of concurrent virtual users (NUM_THREADS from .env or
# -Jnum_threads=N). Each user waits for validate + execute to complete before
# immediately starting the next purchase (no TPS throttle).
#
# Usage:
#   ./run-closed-loop.sh
#   ./run-closed-loop.sh -Jnum_threads=25 -Jramp_time=10 -Jduration=300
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
  echo "Install on macOS with: brew install jmeter" >&2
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
  echo "Copy .env.example to .env and configure credentials before running." >&2
fi

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p results
n=0
while true; do
  if [[ "${n}" -eq 0 ]]; then
    out="results/closed-loop-${stamp}"
  else
    out="results/closed-loop-${stamp}-${n}"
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

# Enforce Closed-Loop mode (fixed concurrency VUs looping back-to-back, no TPS throttle)
args+=(
  -JloadShape=open
  -JLOAD_SHAPE=open
  -JenablePurchaseThrottle=false
  -JENABLE_PURCHASE_THROTTLE=false
  -JtotalPurchases=0
  -JTOTAL_PURCHASES=0
  -l "${out}/results.jtl"
  -j "${out}/jmeter.log"
  -e
  -o "${out}/dashboard"
)

echo "=============================================================================="
echo " Starting CLOSED-LOOP Load Test (Fixed Concurrency / Unthrottled VUs)"
echo " Mode:               Closed-Loop (Throttle OFF -> max throughput for NUM_THREADS)"
echo " Results Directory:  ${out}"
echo " Config File:        ${ENV_FILE:-None (using plan defaults)}"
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
