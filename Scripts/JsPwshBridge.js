// The JavaScript half of JsPwshBridge: defines the global `pwsh` in Claude Code's JavaScript REPL.
// The REPL cannot eval a file, so load this by sending the file's text as the code of one REPL call.
// Exec can append a session notice after the output, so only the first line of a reply is read.
// A handle is not thenable (await returns it as is); a chain of member accesses on it is, and runs when awaited.
// pump() answers Invoke-JsFunction calls from pwsh; a REPL script only keeps making tool calls while it is awaited, so pump() must be the awaited last statement of its own REPL call.
// Requests and replies are files in one directory, so answering costs no pwsh call and a waiting foreground call cannot block it.
// The pwsh half is Invoke-JsPwshBridge.ps1 beside this file; skills/js-pwsh-bridge describes both.
(() => {
    const REF = Symbol("pwshRef"), LAZY = Symbol("pwshLazy");
    let pendingRelease = [], scriptPath, pumpState = null;
    const exposed = {};
    const registry = typeof FinalizationRegistry !== "undefined" ? new FinalizationRegistry((id) => (pendingRelease.push(id))) : null;
    const exec = (input) => (tools.mcp__Pwsh__Exec(input));
    const firstLine = (text) => (String(text).split(`
`)[0].trim());
    const okName = (n) => {
      if (!/^[A-Za-z_]\w*$/.test(n))
        throw new Error("bad variable name: " + n);
      return n;
    };
    const bridgeScript = () => (scriptPath || (scriptPath = exec({ code: "Join-Path (Get-Module PwrAgent -ListAvailable | Select-Object -First 1).ModuleBase 'Scripts' 'Invoke-JsPwshBridge.ps1'" }).then((s) => (firstLine(s)))));
    const unwrap = (r) => {
      switch (r.t) {
        case "null":
          return null;
        case "val":
          return r.v;
        case "json":
          return r.v === "" || r.v == null ? null : JSON.parse(r.v);
        case "items":
          return r.items.map(unwrap);
        case "ref":
          return handle(r);
        default:
          throw new Error("pwsh: " + (r.message || JSON.stringify(r)));
      }
    };
    const toWire = async (a) => {
      if (a != null && a[LAZY])
        a = await a;
      if (a != null && a[REF] !== undefined)
        return { ref: a[REF], v: null };
      return { ref: null, v: a === undefined ? null : a };
    };
    async function send(root, steps, action = "resolve", depth = 6, assign = []) {
      const wireSteps = [];
      for (const s of steps) {
        const args = [];
        for (const a of s.args || []) {
          args.push(await toWire(a));
        }
        wireSteps.push({ op: s.op, name: s.name || "", args });
      }
      const wireAssign = [];
      for (const a of assign) {
        wireAssign.push({ name: okName(a.name), value: await toWire(a.value) });
      }
      const release = pendingRelease;
      pendingRelease = [];
      const req = { release, assign: wireAssign, root: { ref: root.ref == null ? null : root.ref, expr: root.expr || "", array: !!root.array }, steps: wireSteps, action, depth };
      const out = await exec({ file: await bridgeScript(), arguments: { Request: JSON.stringify(req) }, full: true });
      const r = typeof out === "string" ? JSON.parse(firstLine(out)) : out;
      for (const w of r.writes || []) {
        globalThis[w.name] = unwrap(w.value);
      }
      return unwrap(r);
    }
    function lazy(root, steps) {
      return new Proxy(function() {}, {
        get(_, prop) {
          if (prop === LAZY)
            return true;
          if (typeof prop === "symbol")
            return;
          switch (prop) {
            case "then":
              return (res, rej) => (send(root, steps).then(res, rej));
            case "$json":
              return (depth = 6) => (send(root, steps, "json", depth));
            case "$items":
              return () => (send(root, steps, "items"));
            case "$set":
              return (name, value) => (send(root, [...steps, { op: "set", name, args: [value] }], "none"));
            case "$at":
              return (key) => (lazy(root, [...steps, { op: "index", args: [key] }]));
            case "toJSON":
              return () => ("[lazy pwsh chain]");
          }
          if (/^\d+$/.test(prop))
            return lazy(root, [...steps, { op: "index", args: [Number(prop)] }]);
          return lazy(root, [...steps, { op: "get", name: prop }]);
        },
        apply(_, __, args) {
          const last = steps[steps.length - 1];
          if (!last || last.op !== "get")
            throw new Error("pwsh: nothing to call here");
          return lazy(root, [...steps.slice(0, -1), { op: "call", name: last.name, args }]);
        }
      });
    }
    function handle(r) {
      const meta = { $id: r.id, $type: r.type, $text: r.text };
      if (r.count !== undefined)
        meta.$count = r.count;
      const root = { ref: r.id };
      const proxy = new Proxy(meta, {
        get(target, prop) {
          if (prop === REF)
            return r.id;
          if (typeof prop === "symbol" || prop === "then")
            return;
          if (prop in target)
            return target[prop];
          if (prop === "toJSON")
            return () => (({ ...target }));
          if (prop === "$release")
            return () => {
              pendingRelease.push(r.id);
            };
          return lazy(root, [])[prop];
        }
      });
      root.keep = proxy;
      if (registry)
        registry.register(proxy, r.id);
      return proxy;
    }
    const sync = () => (send({}, [], "none"));
    const openChannel = (directory) => {
      const target = directory ? "'" + String(directory).replace(/'/g, "''") + "'" : '(Join-Path ([IO.Path]::GetTempPath()) "JsPwshBridge-$PID")';
      return exec({ code: "$channel = " + target + "; $null = New-Item -ItemType Directory -Force -Path $channel; Get-ChildItem -LiteralPath $channel -Filter '*.json*' | Remove-Item; [AppDomain]::CurrentDomain.SetData('JsPwshBridge.channel', $channel); $channel" }).then((s) => (firstLine(s)));
    };
    async function answer(state, requestPath) {
      let id = /req-(\w+)\.json$/.exec(requestPath)[1], reply;
      try {
        const request = JSON.parse(await file(requestPath).text());
        const fn = Object.prototype.hasOwnProperty.call(exposed, request.name) ? exposed[request.name] : null;
        if (!fn)
          throw new Error("no function named '" + request.name + "' is exposed");
        const value = await fn(...request.args || []);
        reply = { id, error: null, value: value === undefined ? null : value };
      } catch (e) {
        reply = { id, error: String(e && e.message || e), value: null };
      }
      await write(state.directory + "/rep-" + id + ".json", JSON.stringify(reply));
      state.served++;
    }
    async function pump(options = {}) {
      if (pumpState && !pumpState.ended)
        throw new Error("pwsh: the pump is already running");
      const state = pumpState = { directory: await openChannel(options.directory), polls: 0, served: 0, stop: false, ended: false };
      const intervalMs = options.intervalMs || 40;
      const taken = new Map;
      try {
        while (!state.stop) {
          const found = (await tools.Glob({ pattern: "req-*.json", path: state.directory })).filenames || [];
          state.polls++;
          for (const known of [...taken.keys()]) {
            if (!found.includes(known))
              taken.delete(known);
          }
          for (const requestPath of found) {
            if (!taken.has(requestPath))
              taken.set(requestPath, answer(state, requestPath));
          }
          await sleep(intervalMs);
        }
        await Promise.all([...taken.values()]);
      } finally {
        state.ended = true;
      }
      return state;
    }
    globalThis.pwsh = {
      ref: (expr) => (lazy({ expr }, [])),
      refs: (expr) => (lazy({ expr, array: true }, [])),
      var: (name) => (lazy({ expr: "$global:" + okName(name) }, [])),
      type: (name) => (lazy({ expr: "[" + name + "]" }, [])),
      set: (name, value) => (send({}, [], "none", 6, [{ name, value }])),
      sync,
      async run(code, opts = {}) {
        const out = await exec({ code, ...opts });
        await sync();
        return out;
      },
      async job(name, code) {
        await sync();
        return exec({ code: "$js = [AppDomain]::CurrentDomain.GetData('JsPwshBridge.js'); " + code, background: true, name: okName(name) });
      },
      async wait(name, timeoutSeconds = 30) {
        const report = await tools.mcp__Pwsh__Wait({ name, timeoutSeconds });
        await sync();
        return report;
      },
      expose(name, fn) {
        if (typeof fn !== "function")
          throw new Error("pwsh: expose needs a function");
        exposed[okName(name)] = fn;
      },
      pump,
      stopPump() {
        if (pumpState)
          pumpState.stop = true;
      },
      pumpState: () => (pumpState)
    };
  })();
