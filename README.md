# Benchmark for devhusdk/bazel#49

[devhusdk/bazel#49](https://github.com/devhusdk/bazel/pull/49) keeps remote repo contents cache
hits in memory instead of downloading each one in full into the local repo contents cache. At the
end of a command it shares only the hits whose files were read from disk, and it stores a small
local record of every hit (marker, Tree digest and the files Bazel read) so that another server or
output base can use the hit without asking the remote cache. This repository checks that the cases
that could get slower don't, on GitHub-hosted `ubuntu-22.04` runners.

## Binaries

Both are built from source by the `build` job, cached by SHA and passed to the benchmark jobs as
artifacts. The commits live in [devhusdk/bazel](https://github.com/devhusdk/bazel).

| | commit | contents |
|---|---|---|
| base | `72737386f0` | devhusdk/bazel `main` at the base of #49 |
| patched | `74f58c2b28` | base + #49 |

## Workload

protobuf v37.0: `//:protobuf //java/core:core //java/util:util`, with a local
[bazel-remote](https://github.com/buchgr/bazel-remote) v2.6.4 as the gRPC remote cache and
`--experimental_remote_repo_contents_cache`. A warm-up per binary fills the remote cache with every
action and every cacheable repo, so the measured builds get remote hits for both.

## Cases

Each round runs, per binary and with an empty local repo contents cache:

- `first`: a fresh output base. Repos are remote repo contents cache hits.
- `fresh_ob`: another fresh output base with the local repo contents cache that `first` left, as
  on a CI runner that restores its caches.
- `restart`: the `fresh_ob` output base again after `bazel shutdown`, a no-op rerun.

Every build starts a fresh server, which is shut down afterwards. The binary that goes first
alternates by job and round.

Recorded per build (`results.tsv`): wall time, Bazel's elapsed time, the repos fetched and their
summed fetch time from the profile, the calls made for the remote repo contents cache from
`--remote_grpc_log` (all, `GetActionResult`, `FindMissingBlobs` and ByteStream `Read`), and the
`processes:` line. The `summarize` job reports medians with the interquartile range and the
patched-minus-base difference per job and round. Raw logs, profiles and gRPC logs are uploaded as
artifacts.

## Running

```
gh workflow run bench.yml -R TrapsterDK/bazel-bench-dx49 -f shards=5 -f rounds=2
```

`bench/bench.sh` also runs locally: `bench.sh BINDIR WORKSPACE OUTDIR SHARD ROUNDS`, with
`BINDIR/{base,patched}/bazel` and a bazel-remote listening on `127.0.0.1:9092`.
