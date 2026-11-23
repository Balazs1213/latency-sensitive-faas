#!/usr/bin/env bash
# Switch the configurator to one measured configuration (image + prewarm mode) and record it.
# Usage: tools/measure/use_config.sh <baseline|off|one|full|adaptive|proactive|follow> [run_dir]
set -euo pipefail

NS=configurator
DEPLOY=deploy/lsf-configurator-deployment
CONTAINER=lsf-configurator
BASELINE_IMAGE=${BASELINE_IMAGE:-lsf-configurator:baseline}
# The dev image is tagged with the last commit that changed the framework code (run inside the repository)
DEV_IMAGE=${DEV_IMAGE:-lsf-configurator:dev-$(git log -1 --format=%h -- lsf-configurator)}
# Capacity model with the measured component runtimes: set MEASURED_CAPACITY=true before the command
MEASURED=${MEASURED_CAPACITY:-false}
# Rate forecast in the rate following: set RATE_FORECAST=true before the command
FORECAST=${RATE_FORECAST:-false}
# Backup layout away from unavailable nodes: set BACKUP_LAYOUT=cold before the command (default off)
BACKUP=${BACKUP_LAYOUT:-off}
# Spare pods of the active layout: set SPARE_PODS=single|all (and SPARE_POD_COUNT) before the command (default off)
SPARE=${SPARE_PODS:-off}
SPARE_COUNT=${SPARE_POD_COUNT:-1}
# Fast failover on a node loss (node check in every tick, backup switch not held by the cooldown): set FAST_FAILOVER=true
FAST=${FAST_FAILOVER:-false}

config=${1:?"usage: use_config.sh <baseline|off|one|full|adaptive|proactive|follow> [run_dir]"}
run_dir=${2:-}

# Set the image, the prewarm mode and the proactive switch factor (always all three, so no
# setting is left over from the previous configuration), then wait until the new configurator pod runs
apply() {
  kubectl set image -n "$NS" "$DEPLOY" "$CONTAINER=$1" >/dev/null
  kubectl set env -n "$NS" "$DEPLOY" PREWARM_MODE="$2" SWITCH_RATE_FACTOR="$3" MEASURED_CAPACITY="$MEASURED" RATE_FORECAST="$FORECAST" BACKUP_LAYOUT="$BACKUP" SPARE_PODS="$SPARE" SPARE_POD_COUNT="$SPARE_COUNT" FAST_FAILOVER="$FAST" >/dev/null
  kubectl rollout status -n "$NS" "$DEPLOY" --timeout=400s
}

case "$config" in
  baseline)
    # The baseline image cannot remove standby deployments itself: clean up in off mode first
    apply "$DEV_IMAGE" off 0
    echo "Waiting 60 s for the off-mode cleanup..."
    sleep 60
    apply "$BASELINE_IMAGE" off 0
    ;;
  off|one|full|adaptive)
    apply "$DEV_IMAGE" "$config" 0
    ;;
  proactive)
    # Warm standby (full) plus switching on the arrival rate
    apply "$DEV_IMAGE" full 1.0
    ;;
  follow)
    # Standby pods follow the arrival rate (instead of full's fixed replicas), plus switching on the arrival rate
    apply "$DEV_IMAGE" follow 1.0
    ;;
  *)
    echo "unknown config: $config" >&2
    exit 1
    ;;
esac

echo "Waiting 60 s for the standby layouts to settle..."
sleep 60

# Record what is running now
summary() {
  echo "config: $config"
  echo "time:   $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "image:  $(kubectl get -n "$NS" "$DEPLOY" -o jsonpath='{.spec.template.spec.containers[0].image}')"
  echo "digest: $(kubectl get pods -n "$NS" -l app=lsf-configurator --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{.items[-1:].status.containerStatuses[0].imageID}')"
  echo "env:"
  kubectl set env -n "$NS" "$DEPLOY" --list | grep -E "PREWARM|BOOST|SWITCH|MEASURED|FORECAST|BACKUP|SPARE|FAST|TARGET_|MCPU|METRIC|TICK" | sed 's/^/  /'
  echo "knative services:"
  kubectl get ksvc -n application --no-headers | awk '{print "  " $1 "  ready=" $5}'
  echo "pods:"
  kubectl get pods -n application --no-headers | grep -v Terminating | awk '{print "  " $1 "  " $3}'
}

if [ -n "$run_dir" ]; then
  mkdir -p "$run_dir"
  summary | tee "$run_dir/config.txt"
else
  summary
fi