---
name: js-pwsh-bridge
description: "Read when a Claude Code session whose only tools are the JavaScript REPL and Poll needs live pwsh objects from JavaScript - calling methods and reading properties of objects in the Pwsh MCP session without serialising them, letting pwsh code assign JavaScript globals through $js, or letting pwsh code (a background job included) call a JavaScript function and wait for its result with Invoke-JsFunction. Covers loading Scripts/JsPwshBridge.js, the pwsh global it defines, handles versus lazy chains, the $js write-back, pwsh.expose and the pump script that answers Invoke-JsFunction, and what still crosses as a copy. Not for sessions that call mcp__Pwsh__Exec directly as a tool, which need no bridge."
---

# JsPwshBridge: live pwsh objects in the JavaScript REPL

In a REPL-only session every pwsh call is `tools.mcp__Pwsh__Exec` from JavaScript
and returns text. JsPwshBridge keeps the objects in the pwsh session and gives
JavaScript a proxy for each, so nothing is flattened to JSON unless asked.

Two files in the PwrAgent module's `Scripts` directory:

| File | Side |
|---|---|
| `JsPwshBridge.js` | defines the JavaScript global `pwsh` |
| `Invoke-JsPwshBridge.ps1` | answers one request per call; found through `Get-Module PwrAgent -ListAvailable` |

## Loading

The REPL has no `eval`, `import` or `require`. Find the file with
`tools.mcp__Pwsh__Exec({code: "Join-Path (Get-Module PwrAgent -ListAvailable | Select-Object -First 1).ModuleBase 'Scripts' 'JsPwshBridge.js'"})`
(the parameter is `code`, not `command`). Read it and send its
text as the code of one REPL call. `pwsh` then lasts until the REPL context
restarts; `typeof pwsh` tells whether it is still there.

## Handles and lazy chains

```js
const proc = await pwsh.ref('Get-Process -Id $PID');     // handle: {$id, $type, $text}
await proc.ProcessName;                                   // string
await proc.StartTime.AddDays(1).ToString('yyyy-MM-dd');   // one round trip for the whole chain
const started = await proc.StartTime;                     // still a DateTime, as a handle
await pwsh.type('datetime').Now.Subtract(started).TotalSeconds;   // statics; handles as arguments
const files = await pwsh.refs('Get-ChildItem').$items();  // array of handles, one round trip
```

- Nothing runs until `await`. A chain of property reads, method calls and `[n]`
  indexes is sent as one request, so build the whole chain, then await.
- A string, bool or number comes back as a JavaScript value. Everything else
  (dates, enums, collections, any object) comes back as a handle to the live
  object, and the same object answers the next chain.
- `pwsh.ref(expr)` follows pwsh: one output is that object, several are an
  array. `pwsh.refs(expr)` is always an array.
- `pwsh.var(name)` is `$global:name`; `pwsh.type(name)` is `[name]`.
- On any handle or chain: `$set(name, value)` assigns a property, `$at(key)`
  indexes by a non-numeric key, `$items()` enumerates, `$json(depth)` returns a
  JSON **copy** for when the data itself is wanted in JavaScript.
- A failed chain rejects with the pwsh error text.

## `$js` is the JavaScript global object, seen from pwsh

```js
await pwsh.run('$js.newest = Get-ChildItem | Sort-Object LastWriteTime | Select-Object -Last 1');
await newest.FullName;                  // pwsh assigned a JavaScript global
await pwsh.set('limits', {cpu: 4});     // JavaScript value (or handle) -> $js.limits
```

- pwsh cannot call into the REPL, so a `$js.name = value` assignment is
  delivered with the next bridge request. `pwsh.run` ends with one; after pwsh
  code that ran some other way, `await pwsh.sync()`.
- pwsh does not see JavaScript globals by itself. Only what `pwsh.set` sent, or
  pwsh assigned, is in `$js`.
- `pwsh.set` copies a plain JavaScript value in (objects become
  `PSCustomObject`); a handle passes the live object, not a copy.
- `$js.name` overwrites `globalThis.name` whatever it was. Do not use the name of
  a REPL global (`tools`, `file`, `write`, `pwsh`).
- `$js` exists once the first bridge request has run.

## Long-running jobs

```js
await pwsh.set('target', proc);                       // a handle the job should work on
await pwsh.job('Scan', '$js.progress = 0; ...; $js.progress = 100; $js.target.Id');
await pwsh.sync(); progress;                          // what the job has reported so far
await pwsh.wait('Scan', 60);                          // the Wait tool's report, then a sync
const results = await pwsh.var('ScanResults').$items();   // live objects, not deserialised
```

- `pwsh.job(name, code)` is `Exec background=true`. The job runs in another
  runspace of the same process, so it sees **no** session `$global:` variables
  and no handles, and what it assigns to `$global:` is lost.
- `$js` is the exception: `pwsh.job` hands the job the same table, so
  `$js.name = value` inside a job reaches JavaScript at the next `pwsh.sync()`,
  while the job is still running. That is the progress channel, and
  `pwsh.set` before the start is how a job receives a live object.
- A job started with plain `Exec background=true` has no `$js`.
- The job's output is in `$global:<name>Results` as live objects; reach it with
  `pwsh.var('<name>Results')`. Bridge requests stay fast while a job runs.
- **pwsh-background-jobs** still applies: `Wait` under `100 s and repeated,
  no polling loops, a script runs as `& <path>`.

## pwsh calls JavaScript: `Invoke-JsFunction` and the pump

```js
pwsh.expose('readHead', async (path) => (await file(path).slice(1, 5)));   // REPL call 1
await pwsh.pump();                                                         // REPL call 2: nothing after it
```

```powershell
$head = Invoke-JsFunction readHead $path        # in the session or in a background job
Invoke-JsFunction add 2, 3 -TimeoutSeconds 5
```

- pwsh can only reach functions registered with `pwsh.expose(name, fn)`. `fn`
  may be async; a throw arrives in pwsh as a terminating error.
- `pwsh.pump()` answers the calls. A REPL script can make tool calls only while
  it is still being awaited, so the pump is the **awaited last statement of a
  REPL call of its own**: it becomes a detached script and later REPL calls run
  beside it. Started without `await`, it stops answering when its script ends.
- `pwsh.stopPump()` ends it; `pwsh.pumpState()` gives `{directory, polls,
  served, ended}`. When `ended` is true (or `Invoke-JsFunction` times out),
  start the pump again. A restarted REPL context needs the bridge loaded and the
  functions exposed again first.
- Requests and replies are files in one directory, so the pump makes no pwsh
  calls: a foreground `Exec`, a job and the `Wait` tool can all be waiting on
  JavaScript without blocking it. Calls are answered concurrently, about 0.1 s
  each.
- The directory defaults to a per-process one under the temp path;
  `pwsh.pump({directory})` names another, such as the session scratchpad when
  reads outside it prompt for permission.
- Arguments and the result are JSON **copies** (`-Depth`, default 6). A live
  object reaches a job through `pwsh.set`, not through an argument.
- An exposed function that itself calls pwsh must not be called from foreground
  session code: that `Exec` call holds the session, so the function's own call
  waits for it and both time out. From a job it is fine.

## Cost and lifetime

- Every `await` is one `Exec` call. Looping over a collection with one await per
  property is slow; project in pwsh (`pwsh.ref('... | Select-Object ...')`) or
  take `$json()` of the projection.
- A handle keeps its object alive in `$global:JsPwshBridgeRefs`. It is released
  when JavaScript garbage-collects the handle, or at once with `handle.$release()`.
- After the Pwsh session is reset every handle is dead; after the REPL restarts
  the objects are still referenced in pwsh until that session ends.
