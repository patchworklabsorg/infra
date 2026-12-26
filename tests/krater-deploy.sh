# Runs the CI deploy command and the follow script of Krater against a fake systemd: which release is in
# source-rev when each step runs, and which one stays. tests/krater-weft.nix runs it.
#   krater-deploy.sh <staging's deploy command> <production's follow script>
set -euo pipefail
old=$(printf 'a%.0s' {1..40})
new=$(printf 'b%.0s' {1..40})
T=$(mktemp -d)
mkdir "$T/bin" "$T/state"
export T old new
export PATH="$T/bin:$PATH"

# WORKER: ok | stopped | failed | crash (each run lives for two polls) | old (never restarts)
#   | deactivating (at the first look, then ok) | dead (deactivating, and never comes back)
cat > "$T/bin/systemctl" <<'F'
case "$*" in
  "start "*-build) echo "build $(cat "$T/state/source-rev")" >> "$T/log"; exit "${BUILD:-0}" ;;
  "start "*-backup) echo "backup $(cat "$T/state/source-rev")" >> "$T/log"; exit "${BACKUP:-0}" ;;
  "restart "*-web)
    echo "web $(cat "$T/state/source-rev")" >> "$T/log"
    touch "$T/restarted"
    [ "$(cat "$T/state/source-rev")" != "${BADWEB:-}" ] ;;
  "show --property ActiveState "*) case "$WORKER" in
      stopped) echo inactive ;;
      failed) echo failed ;;
      deactivating | dead) echo deactivating ;;
      *) echo active ;;
    esac ;;
  "show --property ActiveEnterTimestamp "*) echo "2026-01-01 00:00:00 UTC" ;;
  "show --property InvocationID "*-web) echo web ;;
  "show --property InvocationID "*-worker)
    if [ ! -e "$T/restarted" ] || [[ $WORKER =~ ^(old|stopped|failed|dead)$ ]]; then echo first
    elif [ "$WORKER" = crash ]; then echo "run$(($(wc -l < "$T/polls") / 3))"
    else echo second; fi ;;
  "is-active "*-web) echo active ;;
  "is-active "*-worker)
    if [[ $WORKER =~ ^(stopped|failed|dead)$ ]]; then echo inactive; exit 3; fi
    echo poll >> "$T/polls"
    [ "$WORKER" != crash ] || [ $(($(wc -l < "$T/polls") % 3)) != 0 ] || exit 3
    echo active ;;
  *) echo "fake systemctl: $*" >&2; exit 64 ;;
esac
F
cat > "$T/bin/git" <<'F'
printf '%s\trefs/heads/x\n' "$new"
F
cat > "$T/bin/curl" <<'F'
case "$*" in
  */check-runs*) echo '{"total_count":1,"check_runs":[{"name":"image","status":"completed","conclusion":"success"}]}' ;;
  */compare/*) echo '{"status":"identical"}' ;;
  */healthz/worker) echo '{"last_heartbeat":"2026-01-01T00:01:00Z"}' ;;
esac
F
echo exit 0 > "$T/bin/sleep"
for f in "$T"/bin/*; do
  sed -i "1i #!$BASH" "$f"
  chmod +x "$f"
done

sed -E -e 's#/run/wrappers/bin/sudo /run/current-system/sw/bin/systemctl|/nix/store/[^ ]*/bin/systemctl#systemctl#g' \
  -e "s#/var/lib/krater/#$T/state/#g" -e 's/--wait 600/--wait 1/' "$1" > "$T/deploy"
sed -E -e 's#/nix/store/[^ ]*/bin/systemctl#systemctl#g' -e "s#/var/lib/krater-prod/#$T/state/#g" "$2" > "$T/follow"
if grep -E '/run/(wrappers|current-system)|/var/lib/' "$T/deploy" "$T/follow"; then exit 1; fi

# run <name> <deploy|follow> <wanted exit code> <wanted source-rev> <wanted steps>. Settings are in the environment.
run() {
  echo "krater-deploy: $1"
  echo "$old" > "$T/state/source-rev"
  rm -f "$T/log" "$T/polls" "$T/restarted" "$T/state/follow-failed-rev"
  touch "$T/log" "$T/polls"
  code=0
  SSH_ORIGINAL_COMMAND=$new "$BASH" "$T/$2" || code=$?
  steps=$(sed -e "s/$old/old/" -e "s/$new/new/" "$T/log" | paste -sd, -)
  if [ "$code" != "$3" ] || [ "$(cat "$T/state/source-rev")" != "$4" ] || [ "$steps" != "$5" ]; then
    echo "$1: exit $code (want $3), steps $steps (want $5), source-rev $(cat "$T/state/source-rev")" >&2
    exit 1
  fi
}

WORKER=ok run "a good release stays" deploy 0 "$new" "build new,web new"
WORKER=ok BUILD=1 run "a failed build restarts nothing" deploy 1 "$old" "build new"
WORKER=ok BADWEB=$new run "a portal that does not start goes back" deploy 1 "$old" "build new,web new,web old"
WORKER=crash run "a worker that crashes goes back" deploy 1 "$old" "build new,web new,web old"
WORKER=old run "a worker that stays on the old release goes back" deploy 1 "$old" "build new,web new,web old"
WORKER=stopped run "a worker that an admin stopped does not count" deploy 0 "$new" "build new,web new"
WORKER=failed run "nor does one whose stop failed" deploy 0 "$new" "build new,web new"
WORKER=deactivating run "a worker between two runs counts" deploy 0 "$new" "build new,web new"
WORKER=dead run "and goes back when it does not return" deploy 1 "$old" "build new,web new,web old"

WORKER=ok run "follow dumps before it changes source-rev" follow 0 "$new" "backup old,build new,web new"
WORKER=ok BACKUP=1 run "a failed dump changes nothing" follow 1 "$old" "backup old"
grep -qx "$new 1" "$T/state/follow-failed-rev"
WORKER=ok BADWEB=$new run "follow goes back too" follow 1 "$old" "backup old,build new,web new,web old"
WORKER=stopped run "follow leaves a stopped worker out" follow 0 "$new" "backup old,build new,web new"
WORKER=dead run "follow goes back when the worker does not return" follow 1 "$old" "backup old,build new,web new,web old"
touch "$T/state/skip-backup"
WORKER=ok BUILD=1 run "a failed build keeps skip-backup" follow 1 "$old" "build new"
test -e "$T/state/skip-backup"
WORKER=ok run "skip-backup skips one dump" follow 0 "$new" "build new,web new"
test ! -e "$T/state/skip-backup"

# One deploy at a time.
exec 9< "$T/state/source-rev"
flock 9
WORKER=ok run "the CI deploy waits, then gives up" deploy 1 "$old" ""
WORKER=ok run "follow leaves a running deploy alone" follow 0 "$old" ""
