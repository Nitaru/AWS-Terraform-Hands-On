#!/usr/bin/env bash
# Can an alarm actually publish to its SNS topic? Forces one alarm to ALARM with set-alarm-state (a real notification through
# the real topic and key, nothing broken), then reads CloudWatch's own alarm history: "Successfully executed action" passes,
# "Failed to execute action" fails. That failure is what hid a KMS key problem for eleven days (README, Alarm test): the alarms
# changed state correctly and every other test passed, but no notification ever left CloudWatch.
# Then sets the alarm back to OK and checks that notification too. Run it after any change to the topic, its key or the alarms.
# Needs the stack up. Whether an email arrives also needs a confirmed subscription (alarm_email); this checks the publish only.
#
#   ALARM_NAME=tfdemo-cpu-high scripts/test-alarm-delivery.sh
set -uo pipefail
export AWS_PAGER=""
ALARM=${ALARM_NAME:-tfdemo-cpu-high}   # idle CPU keeps it OK, so it does not fight the forced state
WAIT_S=${WAIT_S:-90}

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# Latest action result for $ALARM since $1: prints "ok", "failed: <summary>" or nothing yet.
action_result() {
  aws cloudwatch describe-alarm-history --alarm-name "$ALARM" --history-item-type Action --start-date "$1" \
    --query 'AlarmHistoryItems[].HistorySummary' --output text 2>/dev/null | tr '\t' '\n' | awk '
      /^Failed to execute action/ { print "failed: " $0; exit }
      /^Successfully executed action/ { print "ok"; exit }'
}
check() {   # check <state>: force it, then wait for the action result
  local state=$1 t0 result
  t0=$(now)
  aws cloudwatch set-alarm-state --alarm-name "$ALARM" --state-value "$state" \
    --state-reason "delivery test (scripts/test-alarm-delivery.sh), not a real $state" || { echo "FAIL: could not set $ALARM to $state"; return 1; }
  for _ in $(seq 1 "$WAIT_S"); do
    result=$(action_result "$t0")
    case $result in
      ok) echo "  ok    $state notification published by CloudWatch"; return 0 ;;
      failed*) echo "  FAIL  $state notification: ${result#failed: }"; return 1 ;;
    esac
    sleep 1
  done
  echo "  FAIL  no action recorded for $state within ${WAIT_S}s (does the alarm have actions for that state?)"; return 1
}

aws cloudwatch describe-alarms --alarm-names "$ALARM" --query 'MetricAlarms[0].AlarmName' --output text 2>/dev/null | grep -qx "$ALARM" \
  || { echo "no alarm named $ALARM: is the stack up?"; exit 2; }
echo "alarm delivery test on $ALARM"
rc=0
check ALARM || rc=1
check OK || rc=1
[ $rc = 0 ] && echo "passed: CloudWatch published both notifications to the topic" || echo "failed"
exit $rc
