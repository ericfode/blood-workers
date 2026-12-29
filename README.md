# blood-workers

[![BloodPkg](https://bloodpkg.org/badge/ericfode/blood-workers.svg)](https://bloodpkg.org/pkg/ericfode/blood-workers/)

Runs work in separate processes from a Blood program. If the work hangs, crashes or uses too much memory, only its process ends.

| Package | Use it in | Capabilities |
| --- | --- | --- |
| `worker_pool` | the program that hands out work | Clock, Fs, Net, Process, Random |
| `worker_serve` | the program that does the work | Env, Net, Process, Scheduler |
| `worker_core` | both, through the other two | none |

`worker_trial` is a test program and is not needed by users.

## Add it

Set `REV` to the full 40-character commit ID of this revision. The `v0.2.0` tag uses the earlier pool interface.

```sh
blood pkg add "github:ericfode/blood-workers@$REV" --path pkg/worker_core
blood pkg add "github:ericfode/blood-workers@$REV" --path pkg/worker_pool --caps Clock,Fs,Net,Process,Random
blood pkg add "github:ericfode/blood-workers@$REV" --path pkg/worker_serve --caps Env,Net,Process,Scheduler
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

Give each pool its own `provide` scope. The code that submits work needs only `worker_pool.Pool`. This example runs one request and waits for its result.

```blood
pub fn run() -> worker_pool.Result needs { std.sys.Clock, std.sys.Fs, std.sys.Net, std.sys.Poll, std.sys.Process, std.sys.Random, std.sys.Unix } fails { std.sys.IoError, worker_pool.NotTaken } {
    provide { worker_pool.Pool.Live("/tmp", worker_pool.Options {}) } {
        hello()?
    }
}

priv fn hello() -> worker_pool.Result needs { worker_pool.Pool } fails { std.sys.IoError, worker_pool.NotTaken } {
    let lane = worker_pool.Pool.add(worker_pool.Program { path: "/opt/app/worker" }, worker_core.Terms { size: 1 })
    let sent = worker_pool.Pool.submit(lane, std.bytes.of_str("hello"), 500, 1)?
    loop {
        worker_pool.Pool.turn(1_000)?
        let events = worker_pool.Pool.take_events()
        for event in move events {
            if move event is .Done { ticket, result } {
                if ticket == sent { return result }
            }
        }
    }
}
```

A lane is one program with its own workers and queue. One pool can hold many lanes, and one thread drives them all.

- `turn(wait_ms)` advances every lane and waits up to `wait_ms` for activity. `take_events()` returns all the events queued since the last call, in order. For several requests, process the entire batch and use each ticket to route its result.
- `submit(lane, body, within_ms, tries)` ends in exactly one `Event.Done`: an answer, a refusal by the worker, or a loss (`TimedOut`, `Crashed`, `Cancelled`). The limit counts from `submit`, so it includes the time in the queue. With `tries` above 1 a request whose worker crashed runs again, so use that only for work that may run twice.
- A worker handles one request at a time. A worker that passes the limit is killed, and nothing it sends later is accepted.
- `deploy(lane, program)` starts a full set of new workers beside the old ones. When all are ready, `Event.Switched` arrives and every later request goes to the new version. Requests already running finish on the old one. If the new workers fail to start `start_tries` times, `Event.Refused` arrives and the old version stays. A lane can use twice its size in processes during this time.
- `cancel(ticket)` returns true when it cancels a queued or running request. It queues one `Done` event with `Lost(Cancelled)` and kills the worker if the request is running.
- `retire(lane)` finishes what the lane holds and then stops its workers.
- `shutdown(within_ms)` stops accepting work, gives pending requests up to `within_ms` to finish, then cancels the rest. Call `take_events()` before leaving the scope to collect the final results.
- `watch(fd, name, interest)` adds your own socket to the pool's wait. It comes back as `Event.Ready`.
- `Program.data_limit_bytes` caps the memory a worker can allocate. A worker that goes over it dies, and its request is lost as `Crashed`. The smallest cap is 1 MiB.
- A reply larger than `Options.frame_limit` reaches the caller as a refusal, and the worker lives on.

A worker gets only the environment variables listed in `Program.env` and the pool's connection settings. Give `Program.path` as a full path. Leaving the `Pool.Live` scope releases its workers, sockets, poller and temporary directory, including when a call fails. If the pool's process dies abruptly, its workers stop and the `workers-*` directory can remain under the path passed to `Pool.Live`.

## Driving a lane without processes

A `worker_core.Lane` owns its scheduling state. Its `settle`, `cancel`, `misbehaved`, `exited` and `abort` operations emit commands through `worker_core.Effects`. Supply your own handler or use `worker_core.Effects.Queue` and call `worker_core.Pending.take()` to get the commands in order. Drain them before advancing another lane because worker IDs are local to a lane.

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

Run `./gate.sh` on Linux with Blood 0.0.19 and Clang. The memory limit trial needs a shell that supports `ulimit -d`. macOS rejects that limit.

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
- [blood-views](https://github.com/ericfode/blood-views): derived views that update only what changed
- [blood-spacemolt](https://github.com/ericfode/blood-spacemolt): typed client and fake server for the game SpaceMolt
