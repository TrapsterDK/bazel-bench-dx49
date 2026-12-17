#!/usr/bin/env bash
# Benchmarks the base and patched Bazel binaries (see README.md) on one runner.
#
# Usage: bench.sh BINDIR WORKSPACE OUTDIR SHARD ROUNDS
#   BINDIR     contains base/bazel and patched/bazel
#   WORKSPACE  the workload checkout (protobuf)
#   OUTDIR     receives results.tsv, logs, profiles and gRPC logs
#   SHARD      index of this job, used to rotate the binary order
#   ROUNDS     rounds to run; a round runs every case once per binary
#
# A local bazel-remote on 127.0.0.1:9092 is the remote cache, and every build
# uses the remote repo contents cache. A round, per binary, with an empty local
# repo contents cache:
#   first     fresh output base (fills the local repo contents cache)
#   fresh_ob  another fresh output base, same local repo contents cache
#   restart   same output base as fresh_ob after `shutdown`, a no-op rerun
# Every server is shut down after its build.
set -u

BINDIR=$1 WS=$2 OUT=$3 SHARD=$4 ROUNDS=$5
HERE=$(cd "$(dirname "$0")" && pwd)
ARMS=(base patched)
TARGETS=(//:protobuf //java/core:core //java/util:util)
ROOT=${BENCH_ROOT:-$HOME/b}
mkdir -p "$OUT/logs" "$OUT/profiles" "$OUT/grpc" "$ROOT"
RES=$OUT/results.tsv
[[ -f "$RES" ]] || printf 'shard\tround\tcase\tarm\trc\twall_s\telapsed_s\tfetched\tfetch_s\trepo_calls\trepo_get_action_result\trepo_find_missing\trepo_read\tcalls\tprocesses\n' > "$RES"

COMMON=(
  --color=no --curses=no --noshow_progress
  --repository_cache="$ROOT/repo"
  --java_runtime_version=remotejdk_21 --tool_java_runtime_version=remotejdk_21
  # At v37.0 the protoc version check expects "37.0-dev" and fails against the protoc it builds.
  --@com_google_protobuf//bazel/flags:allow_nonstandard_protoc=true
)

bz() {
  local arm=$1 ob=$2; shift 2
  "$BINDIR/$arm/bazel" --nohome_rc --nosystem_rc --output_user_root="$ROOT/u" \
    --output_base="$ob" "$@"
}

rmtree() {
  chmod -R u+w "$@" 2> /dev/null
  rm -rf "$@"
}

# run ROUND CASE ARM OUTPUT_BASE REPO_CONTENTS_CACHE: one measured build.
run() {
  local r=$1 c=$2 arm=$3 ob=$4 rcc=$5
  local id="${SHARD}_${r}_${c}_${arm}"
  local log="$OUT/logs/$id.log" prof="$OUT/profiles/$id.json.gz" grpc="$OUT/grpc/$id.log"
  local t0=$EPOCHREALTIME
  (cd "$WS" && bz "$arm" "$ob" --experimental_remote_repo_contents_cache build "${COMMON[@]}" \
    --remote_cache=grpc://127.0.0.1:9092 --repo_contents_cache="$rcc" \
    --profile="$prof" --remote_grpc_log="$grpc" "${TARGETS[@]}") > "$log" 2>&1
  local rc=$? t1=$EPOCHREALTIME
  local wall elapsed procs prof_cols grpc_cols
  wall=$(python3 -c "print(f'{$t1 - $t0:.2f}')")
  elapsed=$(grep -a -o 'Elapsed time: [0-9.]*' "$log" | tail -1 | grep -o '[0-9.]*$')
  procs=$(grep -a -m1 ' processes: ' "$log" | sed 's/^INFO: //')
  prof_cols=$(python3 -I "$HERE/profsum.py" "$prof" 2> /dev/null || printf '\t')
  grpc_cols=$(python3 -I "$HERE/grpcsum.py" "$grpc" 2> /dev/null || printf '\t\t\t\t')
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$SHARD" "$r" "$c" "$arm" "$rc" "$wall" \
    "${elapsed:-}" "$prof_cols" "$grpc_cols" "$procs" >> "$RES"
  echo "$(date +%T) shard=$SHARD round=$r $c $arm rc=$rc wall=${wall}s | $prof_cols | $grpc_cols | $procs"
  (cd "$WS" && bz "$arm" "$ob" shutdown) > /dev/null 2>&1
  LAST_LOG=$log
  return "$rc"
}

# round ROUND ARM: the three cases with a fresh local repo contents cache.
round() {
  local r=$1 arm=$2 rcc=$ROOT/rcc ob1=$ROOT/ob1 ob2=$ROOT/ob2 rc=0
  rmtree "$rcc" "$ob1" "$ob2"
  run "$r" first "$arm" "$ob1" "$rcc" || rc=1
  if [[ "$r" != 0 ]]; then
    run "$r" fresh_ob "$arm" "$ob2" "$rcc" || rc=1
    run "$r" restart "$arm" "$ob2" "$rcc" || rc=1
  fi
  rmtree "$rcc" "$ob1" "$ob2"
  sleep 5
  return "$rc"
}

# Downloads every external repository into the repository cache, with retries
# because parallel jobs get rate-limited, so measured builds never download.
prefetch() {
  local ob=$ROOT/obfetch i
  for i in 1 2 3 4 5 6; do
    if (cd "$WS" && bz base "$ob" build --nobuild "${COMMON[@]}" \
        --repo_contents_cache="$ROOT/rccfetch" "${TARGETS[@]}") > "$OUT/logs/prefetch_$i.log" 2>&1; then
      (cd "$WS" && bz base "$ob" shutdown) > /dev/null 2>&1
      rmtree "$ob" "$ROOT/rccfetch"
      return 0
    fi
    grep -a '^ERROR' "$OUT/logs/prefetch_$i.log" | head -3
    sleep $((i * 60))
  done
  return 1
}
prefetch || { echo "prefetch failed"; exit 1; }
[[ -n "${BENCH_PREFETCH_ONLY:-}" ]] && exit 0

# Warm-up: the first binary builds every action and uploads the actions and the
# repos to the remote cache; the second should then only get hits, which checks
# that both share action and repo keys. A failure means the setup is broken.
for arm in "${ARMS[@]}"; do
  round 0 "$arm" || { grep -a -E '^ERROR|error' "$LAST_LOG" | head -20; exit 1; }
done

for r in $(seq "$ROUNDS"); do
  # Alternate which binary goes first by shard and round.
  off=$(( (SHARD + r) % 2 ))
  for i in 0 1; do
    round "$r" "${ARMS[$(( (i + off) % 2 ))]}" || true
  done
done
