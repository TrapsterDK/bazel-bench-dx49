"""Counts the remote cache calls in a --remote_grpc_log file.

Output (tab-separated): repo_calls repo_get_action_result repo_find_missing repo_read calls
  repo_*  calls made for the remote repo contents cache: their request metadata
          has an action id that is not an action digest and no action mnemonic
  calls   every logged call

The log is a sequence of length-delimited LogEntry protos
(src/main/protobuf/remote_execution_log.proto): field 1 is the RequestMetadata
(field 2 action_id, field 5 action_mnemonic), field 3 the method name.
"""

import re
import sys

HEX = re.compile(rb"^[0-9a-f]{64}$")


def varint(b, i):
    r = s = 0
    while True:
        c = b[i]
        i += 1
        r |= (c & 0x7F) << s
        s += 7
        if c < 0x80:
            return r, i


def fields(b):
    i = 0
    while i < len(b):
        key, i = varint(b, i)
        num, wt = key >> 3, key & 7
        if wt == 0:
            v, i = varint(b, i)
        elif wt == 1:
            v, i = b[i : i + 8], i + 8
        elif wt == 2:
            n, i = varint(b, i)
            v, i = b[i : i + n], i + n
        elif wt == 5:
            v, i = b[i : i + 4], i + 4
        else:
            raise ValueError(f"wire type {wt}")
        yield num, v


def main(path):
    with open(path, "rb") as f:
        data = f.read()
    i = total = 0
    repo = {}
    while i < len(data):
        n, i = varint(data, i)
        entry, i = data[i : i + n], i + n
        method = action_id = mnemonic = b""
        for num, v in fields(entry):
            if num == 3:
                method = v
            elif num == 1:
                for mnum, mv in fields(v):
                    if mnum == 2:
                        action_id = mv
                    elif mnum == 5:
                        mnemonic = mv
        total += 1
        if action_id and not mnemonic and not HEX.match(action_id):
            name = method.decode().rsplit("/", 1)[-1]
            repo[name] = repo.get(name, 0) + 1
    print(
        f"{sum(repo.values())}\t{repo.get('GetActionResult', 0)}\t"
        f"{repo.get('FindMissingBlobs', 0)}\t{repo.get('Read', 0)}\t{total}"
    )


if __name__ == "__main__":
    main(sys.argv[1])
