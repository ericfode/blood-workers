# blood-workers

Runs work in separate processes from a Blood program. If the work hangs, crashes or uses too much memory, only its process ends.

| Package | Use it in | Capabilities |
| --- | --- | --- |
| `worker_pool` | the program that hands out work | Clock, Fs, Net, Process, Random |
| `worker_serve` | the program that does the work | Env, Net, Process, Scheduler |
| `worker_core` | both, through the other two | none |

`worker_trial` is a test program and is not needed by users.

## Add it

```sh
blood pkg add github:ericfode/blood-workers@v0.2.0 --path pkg/worker_core
blood pkg add github:ericfode/blood-workers@v0.2.0 --path pkg/worker_pool --caps Clock,Fs,Net,Process,Random
blood pkg add github:ericfode/blood-workers@v0.2.0 --path pkg/worker_serve --caps Env,Net,Process,Scheduler
```

To use a copy in your own workspace, list its folder in `members`, such as `"lib/blood-workers/pkg/*"`, and write the same `caps` on each `Dep`.

## The program that does the work

```blood
pub fn main() -> u8 {
    provide { std.sys.SystemEnv, std.sys.Net.Live, std.sys.Unix.Live, std.sys.SystemProcess, std.tasks.PoolTasks } {
        try {
            worker_serve.run { ask => .Answer(ask.body.clone()) }?
            0
        } catch { worker_serve.Broken.NotAWorker | worker_serve.Broken.Socket(_) => 1 }
    }
}
```

## The program that hands out work

```blood
let pool = worker_pool.Pool.open("/tmp", worker_pool.Options {})?
let lane = pool.add(worker_pool.Program { path: "/opt/app/worker" }, worker_core.Terms { size: 4 })
let events: Vec<worker_pool.Event> = []
let sent = try pool.submit(lane, std.bytes.of_str("hello"), 500, 1)
if sent is .Ok(_) {
    while events.is_empty() { pool.turn(1_000, mut events) ?? () }
}
worker_pool.Pool.close(move pool, 1_000, mut events)
```

A lane is one program with its own workers and queue. One pool can hold many lanes, and one thread drives them all.

- `submit(lane, body, within_ms, tries)` ends in exactly one `Event.Done`: an answer, a refusal by the worker, or a loss (`TimedOut`, `Crashed`, `Cancelled`). The limit counts from `submit`, so it includes the time in the queue. With `tries` above 1 a request whose worker crashed runs again, so use that only for work that may run twice.
- A worker handles one request at a time. A worker that passes the limit is killed, and nothing it sends later is accepted.
- `deploy(lane, program)` starts a full set of new workers beside the old ones. When all are ready, `Event.Switched` arrives and every later request goes to the new version. Requests already running finish on the old one. If the new workers fail to start `start_tries` times, `Event.Refused` arrives and the old version stays. A lane can use twice its size in processes during this time.
- `cancel(ticket, events)` ends a request and kills its worker if it is running.
- `retire(lane)` finishes what the lane holds and then stops its workers.
- `watch(fd, name, interest)` adds your own socket to the pool's wait. It comes back as `Event.Ready`.
- `Program.data_limit_bytes` caps the memory a worker can allocate. A worker that goes over it dies, and its request is lost as `Crashed`. The smallest cap is 1 MiB.
- A reply larger than `Options.frame_limit` reaches the caller as a refusal, and the worker lives on.

A worker gets only the environment variables listed in `Program.env`. Give `Program.path` as a full path. When the pool's process dies, its workers stop, and the `workers-*` folder it made stays in the folder given to `open`.

## Limits and ids

Limits are types, so a wrong number does not compile and a pool never holds one.

| Type | Holds | Used for |
| --- | --- | --- |
| `worker_core.Count` | 1 to 1,000,000 | `size`, `queue`, `start_tries`, `tries` |
| `worker_core.Span` | up to 365 days in milliseconds | `within_ms` |
| `worker_core.Pause` | 1 ms to 365 days | the times in `Terms`, `exit_check_ms` |
| `worker_core.FrameLimit` | 1 KiB to 1 GiB | `frame_limit` |
| `worker_pool.MemoryLimit` | 1 MiB and up | `data_limit_bytes` |

A literal is checked by the compiler. For a number from outside, `worker_core.Count.check(n)` gives an `Option`.

`RequestId`, `WorkerId` and `Version` are separate types, each with its number in `raw`. A `LaneId` belongs to the pool that made it. Using it with another pool stops the caller at that call.

## Workers in other languages

Connect to the Unix socket named in `BLOOD_WORKER_SOCKET`. Each message is a 4-byte length of what follows, a kind byte, an 8-byte number and a body. All numbers are little-endian.

| Kind | Sent by | Number | Body |
| --- | --- | --- | --- |
| 1 hello | worker, first | protocol, `1` | the text in `BLOOD_WORKER_KEY` |
| 2 ask | pool | request | 8 bytes of milliseconds left, then the work |
| 3 answer | worker | request | the result |
| 4 refusal | worker | request | the reason |

Exit when the socket closes.

## Checks

Run `./gate.sh`. It needs Blood 0.0.19 and Clang.

| Promise | Where it is checked |
| --- | --- |
| A worker has at most one request | the `Busy` phase holds one job, and `send` requires an idle worker |
| A request goes only to the live version, before its limit | `send` requires both |
| A new version takes over at one point, with a full set of workers | `take_over` requires it |
| A lane never runs more than `size` workers beside the live ones | `settle` ensures it |
| Nothing overdue is left standing | `settle` ensures it |
| An answer counts only for the request its worker holds, in time | the model |
| Each request ends once, and runs at most `tries` times | the model |
| No bytes or false answers from a worker stop the pool | random events and bytes, and real workers that lie |

The model is the real lane code, run through every order of events in small cases. It also has to catch four unsafe variants.

## Status

Early, like Blood itself. It is tested with Blood 0.0.19 and may need changes for later versions. The interface can change between tags, so pin one.

Bug reports are welcome as issues. Include the Blood version and a small example. For a security problem, use "Report a vulnerability" on the Security tab instead.

MIT license, see [LICENSE](LICENSE).

Other libraries in this set:

- [blood-mcp](https://github.com/ericfode/blood-mcp): Model Context Protocol servers and clients
- [blood-oauth](https://github.com/ericfode/blood-oauth): OAuth 2.1 authorization server
- [blood-passkey](https://github.com/ericfode/blood-passkey): passkey sign-in (WebAuthn)
- [blood-pgkit](https://github.com/ericfode/blood-pgkit): PostgreSQL sessions, transactions with a known outcome, and typed rows
- [blood-js](https://github.com/ericfode/blood-js): JavaScript and TypeScript with time and memory limits
- [blood-views](https://github.com/ericfode/blood-views): derived views that update only what changed
- [blood-spacemolt](https://github.com/ericfode/blood-spacemolt): typed client and fake server for the game SpaceMolt
