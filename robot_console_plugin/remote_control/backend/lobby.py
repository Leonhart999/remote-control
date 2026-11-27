"""Routes of the lobby page: the plugin page is a second Remote Control lobby window.

The lobby window of remote-control.exe (apps/remote-control/src/lobby) only draws the node's snapshot and sends
it requests over the node's pipe; `remote-control ctl` sends the same requests. So this page shows the same
snapshot and sends the same requests, and does here what the lobby process itself does besides drawing:

  GET  lobby?window=&since=   `ctl snapshot <window>` (this page counts as an open lobby window while it polls),
                              service state, control sessions, messages for the toasts
  POST lobby/window           a window id for this page (`<pid>-c<nonce>`, pid of a running remote-control.exe)
  POST lobby/closed {window}  `ctl lobby-closed <window>` when the page goes away
  POST node {args}            one whitelisted node request (the lobby's buttons)
  POST control/{id} {name}    a control session: `dial`, a session key and its `proof`, then `view --proof-stdin`
  POST control/{id}/cancel    stop a session that is still connecting
  POST terminal/{id} {title}  a terminal window with `remote-control shell <id>`
  POST open {target}          ncpa.cpl, ms-settings:network-status or an http(s) URL on the Windows desktop
  GET  doctor / POST doctor   `remote-control doctor`, parsed into the lobby's cards (doctor.py)
  POST doctor/fix {fix}       an elevated `remote-control fix-net ...` (UAC prompt), then a new check
  GET  relays/probe           latency of the own relays (TCP connect time)
  GET  skill / POST skill     the AI skill files the lobby writes for Claude Code and Codex

When no node runs (no service, no lobby), the page starts the lobby hidden in the tray (`lobby --hidden`, what
Windows starts at logon), so the node is the program's own and the tray icon stays the way back to its window.
"""
import asyncio
import os
import re
import secrets
import time
import urllib.parse

from fastapi import Body, Request

from . import doctor, rcwin

WINDOW_RE = re.compile(r'^\d{1,10}-c[0-9a-z]{4,16}$')
NAME_MAX = 40
TEXT_MAX = 4000
CTL_TIMEOUT = 10.0
CLAIM_TIMEOUT = 45.0
DOCTOR_TIMEOUT = 90.0
FIX_TIMEOUT = 300.0
SERVICE_TTL = 10.0
VERSION_TTL = 60.0
PID_TTL = 60.0
START_EVERY = 20.0        # seconds between two hidden-lobby starts while no node answers
NOTES_KEPT = 30
PROBE_TIMEOUT = 4.0
UAC_MARKER = 'RC_PLUGIN_UAC_DECLINED'
ERROR_CANCELLED = 1223
SWITCHES = ('public', 'lan', 'boot', 'lock', 'awake')
LANGS = ('auto', 'zh', 'en')
SKILL_DIRS = ('.claude', '.agents')


def clean_text(value, limit, allow_empty=False):
    """A one-line text without control characters, or ValueError."""
    if not isinstance(value, str):
        raise ValueError('text expected')
    value = value.replace('\t', ' ').replace('\r', ' ').replace('\n', ' ').strip()
    if len(value) > limit or any(ord(c) < 32 or ord(c) == 127 for c in value):
        raise ValueError(f'at most {limit} characters without control characters')
    if not value and not allow_empty:
        raise ValueError('empty')
    return value


def node_args(args):
    """The ctl fields of one lobby request, checked against what the lobby window sends; ValueError otherwise.
    Requests that hand out secrets (`proof`) or addresses (`dial`, `log`) are not reachable from here."""
    if not isinstance(args, list) or not args or not all(isinstance(a, str) for a in args):
        raise ValueError('args must be a list of strings')
    verb, rest = args[0], args[1:]

    def need(n):
        if len(rest) != n:
            raise ValueError(f'{verb} takes {n} fields')

    def dev(i):
        if not rcwin.ID_RE.fullmatch(rest[i]):
            raise ValueError('bad device id')

    if verb in ('code', 'disconnect', 'unsuggest'):
        need(0)
    elif verb == 'revoke':
        need(1)
        if not rcwin.TOKEN_RE.fullmatch(rest[0]):
            raise ValueError('bad token')
    elif verb == 'dismiss':
        need(1)
        if not re.fullmatch(r'\d{1,20}', rest[0]):
            raise ValueError('bad notice')
    elif verb in ('paste', 'relay-claim'):
        need(1)
        rest = [clean_text(rest[0], TEXT_MAX)]
    elif verb in ('remove', 'remember', 'agree', 'refuse', 'cancel-remember', 'retry'):
        need(1)
        dev(0)
    elif verb == 'rename':
        need(2)
        dev(0)
        rest = [rest[0], clean_text(rest[1], NAME_MAX)]
    elif verb == 'auto':
        need(2)
        dev(0)
        if rest[1] not in ('0', '1'):
            raise ValueError('auto takes 0 or 1')
    elif verb == 'set':
        need(2)
        if rest[0] not in SWITCHES or rest[1] not in ('0', '1'):
            raise ValueError('bad setting')
    elif verb == 'set-name':
        need(1)
        rest = [clean_text(rest[0], NAME_MAX, allow_empty=True)]
    elif verb == 'set-language':
        need(1)
        if rest[0] not in LANGS:
            raise ValueError('bad language')
    elif verb in ('relay-use', 'relay-remove'):
        need(1)
        if not re.fullmatch(r'[A-Za-z0-9:/.\[\],%_~-]{1,2000}', rest[0]):
            raise ValueError('bad relay')
    else:
        raise ValueError(f'unknown request {verb}')
    return [verb, *rest]


def fix_args(fix):
    """The `fix-net` subcommand line for an elevated fix (doctor.rs `run_fix_elevated`); ValueError otherwise."""
    if not isinstance(fix, list) or not fix or not all(isinstance(a, str) for a in fix):
        raise ValueError('fix must be a list of strings')
    sub, rest = fix[0], fix[1:]
    if sub in ('allow-firewall', 'set-private-network'):
        if rest:
            raise ValueError(f'{sub} takes no options')
        return sub
    if sub != 'enable-ipv6':
        raise ValueError('unknown fix')
    line = 'enable-ipv6'
    i = 0
    while i < len(rest):
        if rest[i] == '--adapter' and i + 1 < len(rest):
            name = clean_text(rest[i + 1], 256)
            line += ' --adapter "' + name.replace('"', '\\"') + '"'
            i += 2
        elif rest[i] == '--fix-registry':
            line += ' --fix-registry'
            i += 1
        else:
            raise ValueError('bad enable-ipv6 option')
    return line


def open_target(target):
    """What `open` may start on the desktop (doctor.rs `open_shell_target`)."""
    if target in ('ncpa.cpl', 'ms-settings:network-status'):
        return target
    if isinstance(target, str) and len(target) <= 500 and re.fullmatch(r'https?://[^\s"\'`]+', target):
        return target
    raise ValueError('disallowed target')


def relay_endpoint(urls):
    """(host, port) of the first URL of a relay (comma-separated URLs)."""
    first = (urls or '').split(',')[0].strip()
    u = urllib.parse.urlsplit(first)
    if not u.hostname:
        return None
    return u.hostname, u.port or (443 if u.scheme == 'https' else 80)


def setup_lobby(ctx, h):
    """h: the helpers of backend/__init__.py (guard, need_host, need_quiet, exe, active_jobs, invalidate)."""
    st = {
        'snap': None, 'trouble': None, 'service': None, 'service_at': float('-inf'),
        'version': None, 'version_at': float('-inf'), 'pid': None, 'pid_at': float('-inf'),
        'started_at': float('-inf'), 'sessions': {}, 'notes': [], 'seq': 0,
        'doctor': {'running': False, 'fixing': None, 'report': None, 'gen': 0, 'fix_done': None, 'error': None},
        'home': None,
    }
    tasks = set()

    def spawn(coro):
        t = asyncio.create_task(coro)
        tasks.add(t)
        t.add_done_callback(tasks.discard)
        return t

    def note(tone, key, **params):
        st['seq'] += 1
        st['notes'].append({'id': st['seq'], 'tone': tone, 'key': key, 'params': params})
        del st['notes'][:-NOTES_KEPT]

    async def found_exe():
        h.need_host()
        found = await h.exe()
        if not found['wsl']:
            raise ctx.error(409, 'exe_missing')
        return found

    async def ctl(found, args, timeout=CTL_TIMEOUT):
        """('ok', body) / ('err', text) of one request; ('off', '') when no node runs."""
        try:
            rc, out, err = await rcwin.run([found['wsl'], 'ctl', '--', *args], timeout)
        except TimeoutError:
            raise ctx.error(504, 'timeout') from None
        except OSError as e:
            raise ctx.error(500, 'exe_failed', detail=str(e)[:400]) from None
        answer = rcwin.ctl_answer(out)
        if answer:
            return answer
        return ('off', rcwin.short(err or out)) if rc != 0 else ('err', rcwin.short(out) or 'unexpected reply')

    async def ctl_ok(found, args, timeout=CTL_TIMEOUT):
        kind, body = await ctl(found, args, timeout)
        if kind == 'off':
            raise ctx.error(409, 'node_offline')
        if kind == 'err':
            raise ctx.error(409, 'node_error', detail=body)
        return body

    async def service_state(found, force=False):
        now = time.monotonic()
        if not force and st['service'] is not None and now - st['service_at'] < SERVICE_TTL:
            return st['service']
        try:
            rc, out, _ = await rcwin.run([found['wsl'], 'service-status'], CTL_TIMEOUT)
        except (TimeoutError, OSError):
            return st['service']
        base = rcwin.parse_service_status(out if rc == 0 else '')
        cmd = rcwin.parse_service_command(out) if base['installed'] else None
        other = bool(cmd) and not rcwin.same_windows_path(cmd, found['win'])
        missing = False
        if cmd:
            wsl = rcwin.to_wsl(cmd)
            missing = bool(wsl) and not await asyncio.to_thread(os.path.isfile, wsl)
        st['service'] = {'installed': base['installed'], 'running': base['running'], 'other': other,
                         'missing': missing}
        st['service_at'] = time.monotonic()
        return st['service']

    async def version(found):
        now = time.monotonic()
        if st['version'] and now - st['version_at'] < VERSION_TTL:
            return st['version']
        try:
            rc, out, _ = await rcwin.run([found['wsl'], '--version'], CTL_TIMEOUT)
            st['version'] = rcwin.parse_version(out) if rc == 0 else st['version']
        except (TimeoutError, OSError):
            pass
        st['version_at'] = now
        return st['version']

    async def start_hidden_lobby(found):
        """No node answers and no service runs: start the lobby in the tray, as Windows does at logon."""
        now = time.monotonic()
        if now - st['started_at'] < START_EVERY:
            return
        st['started_at'] = now
        procs = await rcwin.processes()
        if procs and any(not w or w[0] == 'lobby' for _, w in ((p, rcwin.command_words(c)) for p, c in procs if c)):
            return            # a lobby runs (starting up, or its node failed): starting another only shows it
        ctx.log.info('no node answers: starting the Remote Control lobby hidden in the tray')
        try:
            await rcwin.powershell(f'Start-Process -FilePath {rcwin.ps_quote(found["win"])} '
                                   "-ArgumentList 'lobby','--hidden'", 15)
        except (OSError, TimeoutError) as e:
            ctx.log.warn(f'cannot start the lobby: {e}')

    def busy():
        for j in h.active_jobs():
            if j.get('kind') == 'service':
                return {'kind': 'service', 'action': (j.get('params') or {}).get('action')}
            if j.get('kind') == 'update':
                return {'kind': 'update'}
        return None

    def sessions_view():
        return {i: {'state': s['state'], 'since': s['since']} for i, s in st['sessions'].items()}

    def lobby_view(since):
        return {'snap': st['snap'], 'trouble': st['trouble'], 'service': st['service'], 'version': st['version'],
                'sessions': sessions_view(), 'notes': [n for n in st['notes'] if n['id'] > since],
                'seq': st['seq'], 'busy': busy(), 'fetched_at': time.time()}

    # ---------------------------------------------------------------- snapshot

    @ctx.router.get('/lobby')
    async def get_lobby(request: Request, window: str = '', since: int = 0):
        h.guard(request)
        if window and not WINDOW_RE.fullmatch(window):
            raise ctx.error(400, 'bad_request', detail='bad window id')
        if busy():
            # the updater or the service setup owns the exe now: show the last snapshot, start nothing
            return lobby_view(since)
        found = await found_exe()
        answer, service, _ = await asyncio.gather(
            ctl(found, ['snapshot', window] if window else ['peek']), service_state(found), version(found))
        snap = rcwin.parse_snapshot('ok\t' + answer[1]) if answer[0] == 'ok' else None
        if snap:
            st['snap'], st['trouble'] = snap, None
        else:
            st['snap'] = None
            service = await service_state(found, force=True)
            if service and service['running']:
                st['trouble'] = 'service_connecting'
            else:
                st['trouble'] = 'starting'
                await start_hidden_lobby(found)
        return lobby_view(since)

    @ctx.router.post('/lobby/window')
    async def new_window(request: Request):
        h.guard(request)
        found = await found_exe()
        now = time.monotonic()
        if not st['pid'] or now - st['pid_at'] > PID_TTL:
            procs = await rcwin.processes() or []
            # The node checks that the process named by an older window id is still alive before it treats
            # a new id as the lobby opened again; a running remote-control.exe keeps both windows apart.
            lobbies = [p for p, c in procs if c and (not rcwin.command_words(c)
                                                     or rcwin.command_words(c)[0] == 'lobby')]
            st['pid'] = (lobbies or [p for p, _ in procs] or [0])[0]
            st['pid_at'] = now
        del found
        return {'window': f'{st["pid"]}-c{secrets.token_hex(4)}'}

    @ctx.router.post('/lobby/closed')
    async def window_closed(request: Request, body: dict = Body(default=None)):
        h.guard(request)
        window = (body or {}).get('window', '')
        if not isinstance(window, str) or not WINDOW_RE.fullmatch(window):
            raise ctx.error(400, 'bad_request', detail='bad window id')
        if busy():
            return {'ok': True}
        found = await found_exe()
        await ctl(found, ['lobby-closed', window])
        return {'ok': True}

    @ctx.router.post('/node')
    async def node_request(request: Request, body: dict = Body(default=None)):
        h.guard(request)
        h.need_quiet()
        try:
            args = node_args((body or {}).get('args'))
        except ValueError as e:
            raise ctx.error(400, 'bad_request', detail=str(e)) from None
        found = await found_exe()
        answer = await ctl_ok(found, args, CLAIM_TIMEOUT if args[0] == 'relay-claim' else CTL_TIMEOUT)
        if args[0] in ('set', 'set-name', 'set-language', 'relay-claim', 'relay-use', 'relay-remove'):
            h.invalidate()
        if args[0] not in ('code', 'dismiss', 'revoke'):
            ctx.log.info(f'lobby request {args[0]}')
        return {'answer': answer.strip()}

    # ---------------------------------------------------------------- control sessions

    async def find_view_pids(id):
        procs = await rcwin.processes() or []
        return [p for p, c in procs if c and rcwin.command_words(c)[:2] == ['view', id]]

    async def run_session(found, id, name):
        """lobby/backend.rs `session`: `view` with a session key of its own and the node's proof for it,
        following its `@status` lines."""
        s = st['sessions'][id]
        log_path = os.path.join(ctx.data_dir, f'session-{id[:10]}.log')
        try:
            dial = rcwin.parse_dial(await ctl_ok(found, ['dial', id]))
            seed = secrets.token_bytes(32)
            proof = (await ctl_ok(found, ['proof', rcwin.ed25519_public(seed).hex()])).strip()
            if s['cancelled']:
                return
            argv = [found['wsl'], 'view', id, '--name', name, '--proof-stdin']
            for a in dial['addrs']:
                argv += ['--addr', a]
            for v in dial['via']:
                argv += ['--via', v]
            for r in dial['own']:
                argv += ['--relay', r]
            if not dial['public']:
                argv.append('--no-public')
            ctx.log.info(f'control session to {id[:10]}')
            with open(log_path, 'wb') as log:
                proc = await asyncio.create_subprocess_exec(
                    *argv, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=log,
                    start_new_session=True)
                s['proc'] = proc
                proc.stdin.write(f'{seed.hex()}\n{proof}\n'.encode())
                await proc.stdin.drain()
                proc.stdin.close()
                del seed
                ending = None
                async for raw in proc.stdout:
                    line = raw.decode('utf-8', 'replace').rstrip('\r\n')
                    log.write((line + '\n').encode())
                    if not line.startswith('@status '):
                        continue
                    word, _, text = line[8:].partition('\t')
                    if word in ('connecting', 'waiting', 'paused'):
                        s['state'], s['since'] = word, time.time()
                    elif word in ('connected', 'resumed'):
                        s['state'], s['since'] = 'connected', time.time()
                    elif word == 'failed':
                        ending = ('err', text)
                    elif word == 'closed':
                        ending = ('ok', text)
                        if text and not s['cancelled']:
                            note('warn', 'disconnected', name=name, text=text)
                code = await proc.wait()
            ctx.log.info(f'control session to {id[:10]} ended ({code})')
            if s['cancelled']:
                return
            if ending and ending[0] == 'err':
                note('err', 'control_failed', name=name, text=ending[1])
            elif ending is None and code != 0:
                note('err', 'session_crashed', name=name, code=code, log=log_path)
        except Exception as e:          # noqa: BLE001 - every failure is what the user is told
            if not s['cancelled']:
                detail = getattr(e, 'detail', None)        # ctx.error: HTTPException(detail={code, params})
                if isinstance(detail, dict):
                    code = str(detail.get('code', ''))
                    text = (detail.get('params') or {}).get('detail')
                    if text:
                        note('err', 'control_failed', name=name, text=text)
                    else:
                        note('err', 'control_failed_code', name=name, code=code.rsplit('.', 1)[-1])
                else:
                    note('err', 'control_failed', name=name, text=str(e) or type(e).__name__)
        finally:
            st['sessions'].pop(id, None)

    @ctx.router.post('/control/{id}')
    async def control(request: Request, id: str, body: dict = Body(default=None)):
        h.guard(request)
        h.need_quiet()
        if not rcwin.ID_RE.fullmatch(id):
            raise ctx.error(400, 'bad_request', detail='bad device id')
        try:
            name = clean_text((body or {}).get('name', ''), 80, allow_empty=True)
        except ValueError as e:
            raise ctx.error(400, 'bad_request', detail=str(e)) from None
        found = await found_exe()
        if id in st['sessions']:
            return {'ok': True}
        st['sessions'][id] = {'name': name, 'state': 'connecting', 'since': time.time(), 'cancelled': False,
                              'proc': None}
        spawn(run_session(found, id, name))
        return {'ok': True}

    @ctx.router.post('/control/{id}/cancel')
    async def cancel_control(request: Request, id: str):
        h.guard(request)
        if not rcwin.ID_RE.fullmatch(id):
            raise ctx.error(400, 'bad_request', detail='bad device id')
        s = st['sessions'].get(id)
        if not s:
            return {'ok': True}
        s['cancelled'] = True
        pids = await find_view_pids(id)
        if pids:
            await rcwin.powershell('Stop-Process -Force -Id ' + ','.join(str(p) for p in pids), 15)
        proc = s.get('proc')
        if proc and proc.returncode is None:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
        return {'ok': True}

    @ctx.router.post('/terminal/{id}')
    async def terminal(request: Request, id: str, body: dict = Body(default=None)):
        """term.rs `open_window`: Windows Terminal with `remote-control shell <id>`, else a console window."""
        h.guard(request)
        if not rcwin.ID_RE.fullmatch(id):
            raise ctx.error(400, 'bad_request', detail='bad device id')
        title = 'Terminal' if (body or {}).get('lang') == 'en' else '终端'
        found = await found_exe()
        exe = rcwin.ps_quote(found['win'])
        wt_args = ', '.join(rcwin.ps_quote(a) for a in
                            ['-w', 'new', 'new-tab', '--title', title, 'cmd.exe', '/d', '/c', 'start',
                             '"remote control"', '/wait', '/b'])
        script = (f'$exe = {exe}; '
                  f'try {{ Start-Process -FilePath wt.exe -ArgumentList @({wt_args}, (\'"\' + $exe + \'"\'), '
                  f"'shell', {rcwin.ps_quote(id)}) -ErrorAction Stop }} "
                  f"catch {{ Start-Process -FilePath $exe -ArgumentList 'shell', {rcwin.ps_quote(id)} }}")
        try:
            rc, out, err = await rcwin.powershell(script, 20)
        except (OSError, TimeoutError) as e:
            raise ctx.error(500, 'launch_failed', detail=str(e)[:400]) from None
        if rc != 0:
            raise ctx.error(500, 'launch_failed', detail=rcwin.short(err or out))
        return {'ok': True}

    @ctx.router.post('/open')
    async def open_on_desktop(request: Request, body: dict = Body(default=None)):
        h.guard(request)
        h.need_host()
        try:
            target = open_target((body or {}).get('target'))
        except ValueError as e:
            raise ctx.error(400, 'bad_request', detail=str(e)) from None
        try:
            rc, out, err = await rcwin.powershell(f'Start-Process {rcwin.ps_quote(target)}', 15)
        except (OSError, TimeoutError) as e:
            raise ctx.error(500, 'launch_failed', detail=str(e)[:400]) from None
        if rc != 0:
            raise ctx.error(500, 'launch_failed', detail=rcwin.short(err or out))
        return {'ok': True}

    # ---------------------------------------------------------------- network check

    async def run_doctor(found):
        d = st['doctor']
        d['gen'] += 1
        gen = d['gen']
        d['running'], d['error'] = True, None
        try:
            rc, out, err = await rcwin.run([found['wsl'], 'doctor'], DOCTOR_TIMEOUT)
            report = doctor.parse_report(out)
            if gen == d['gen']:
                if report:
                    d['report'] = report
                else:
                    d['error'] = rcwin.short(err or out) or f'exit {rc}'
        except (TimeoutError, OSError) as e:
            if gen == d['gen']:
                d['error'] = str(e)[:400]
        finally:
            if gen == d['gen']:
                d['running'] = False

    def doctor_view():
        d = st['doctor']
        return {k: d[k] for k in ('running', 'fixing', 'report', 'fix_done', 'error')}

    @ctx.router.get('/doctor')
    async def get_doctor(request: Request):
        h.guard(request)
        return doctor_view()

    @ctx.router.post('/doctor')
    async def start_doctor(request: Request):
        h.guard(request)
        h.need_quiet()
        found = await found_exe()
        if not st['doctor']['running']:
            spawn(run_doctor(found))
            await asyncio.sleep(0)
        return doctor_view()

    async def run_fix(found, line, label):
        d = st['doctor']
        tag = secrets.token_hex(4)
        script = rcwin.ps_script(
            f"$r = Join-Path $env:TEMP 'rc-fix-net-plugin-{tag}.log'; Remove-Item $r -ErrorAction SilentlyContinue; "
            f"$a = 'fix-net --report \"' + $r + '\" ' + {rcwin.ps_quote(line)}; "
            'try { '
            f'$p = Start-Process -FilePath {rcwin.ps_quote(found["win"])} -ArgumentList $a '
            '-Verb RunAs -Wait -PassThru -WindowStyle Hidden; $code = $p.ExitCode '
            '} catch { '
            '$e = $_.Exception; '
            'while ($e -and -not ($e -is [System.ComponentModel.Win32Exception])) { $e = $e.InnerException }; '
            f'if ($e -and $e.NativeErrorCode -eq {ERROR_CANCELLED}) {{ Write-Output {rcwin.ps_quote(UAC_MARKER)}; exit 3 }}; '
            '[Console]::Error.WriteLine($_.Exception.Message); exit 1 }; '
            '$out = Get-Content $r -Raw -ErrorAction SilentlyContinue; Remove-Item $r -ErrorAction SilentlyContinue; '
            "Write-Output ('code:' + $code); Write-Output $out")
        ps = rcwin.find_powershell()
        result = None
        try:
            if not ps:
                raise OSError('powershell.exe not found')
            rc, out, err = await rcwin.run([ps, '-NoProfile', '-NonInteractive', '-Command', script], FIX_TIMEOUT)
            text = rcwin.strip_noise(out)
            if UAC_MARKER in text:
                result = {'ok': False, 'key': 'uac_cancelled'}
            else:
                m = re.search(r'^code:(-?\d+)', text, re.M)
                code = int(m.group(1)) if m else rc
                ok_line = next((ln[4:] for ln in text.splitlines() if ln.startswith('OK: ')), None)
                err_line = next((ln[7:] for ln in reversed(text.splitlines()) if ln.startswith('Error: ')), None)
                if code == 0 and rc == 0:
                    result = {'ok': True, 'text': ok_line} if ok_line else {'ok': True, 'key': 'fixed'}
                else:
                    result = ({'ok': False, 'text': err_line} if err_line else
                              {'ok': False, 'text': rcwin.short(err)} if err.strip() else
                              {'ok': False, 'key': 'fix_failed'})
        except (TimeoutError, OSError) as e:
            result = {'ok': False, 'text': str(e)[:400]}
        finally:
            d['fixing'] = None
            d['fix_done'] = {**(result or {'ok': False, 'key': 'fix_failed'}), 'at': time.time(), 'label': label}
        ctx.log.info(f'network fix {line.split()[0]}: {"ok" if d["fix_done"]["ok"] else "failed"}')
        if d['fix_done']['ok']:
            await run_doctor(found)

    @ctx.router.post('/doctor/fix')
    async def doctor_fix(request: Request, body: dict = Body(default=None)):
        h.guard(request)
        h.need_quiet()
        try:
            line = fix_args((body or {}).get('fix'))
            label = clean_text((body or {}).get('label', ''), 80, allow_empty=True)
        except ValueError as e:
            raise ctx.error(400, 'bad_request', detail=str(e)) from None
        found = await found_exe()
        d = st['doctor']
        if d['fixing']:
            raise ctx.error(409, 'busy')
        d['fixing'] = label or line.split()[0]
        spawn(run_fix(found, line, label))
        return doctor_view()

    # ---------------------------------------------------------------- relays

    # Measured on Windows, where the node runs: WSL's NAT network has no IPv6, and a relay may be IPv6-only.
    PROBE_SCRIPT = (
        "foreach ($t in $Targets) { $h, $p = $t -split '\\|'; $ms = ''; "
        'try { foreach ($a in [Net.Dns]::GetHostAddresses($h)) { '
        '$c = New-Object Net.Sockets.TcpClient($a.AddressFamily); $sw = [Diagnostics.Stopwatch]::StartNew(); '
        f'try {{ $ok = $c.ConnectAsync($a, [int]$p).Wait({int(PROBE_TIMEOUT * 1000)}) }} catch {{ $ok = $false }}; '
        '$sw.Stop(); $c.Close(); if ($ok) { $ms = $sw.ElapsedMilliseconds; break } } } catch { }; '
        "Write-Output ('r:' + $t + ':' + $ms) }")

    @ctx.router.get('/relays/probe')
    async def probe_relays(request: Request):
        h.guard(request)
        relays = [r['url'] for r in (st['snap'] or {}).get('relays', [])]
        targets = {}
        for url in relays:
            ep = relay_endpoint(url)
            if ep:
                targets[f'{ep[0]}|{ep[1]}'] = url
        results = {u: None for u in relays}
        if targets:
            listed = ','.join(rcwin.ps_quote(k) for k in targets)
            try:
                rc, out, _ = await rcwin.powershell(f'$Targets = @({listed}); ' + PROBE_SCRIPT,
                                                    10 + PROBE_TIMEOUT * len(targets))
            except (OSError, TimeoutError):
                rc, out = 1, ''
            for line in rcwin.strip_noise(out).splitlines():
                if line.startswith('r:'):
                    key, _, ms = line[2:].rpartition(':')
                    if key in targets and ms.strip().isdigit():
                        results[targets[key]] = int(ms)
        return {'results': results}

    # ---------------------------------------------------------------- AI skill (term.rs)

    skill_template = None

    def template():
        nonlocal skill_template
        if skill_template is None:
            with open(os.path.join(os.path.dirname(__file__), 'skill.md'), encoding='utf-8', newline='') as f:
                skill_template = f.read()
        return skill_template

    async def home_dirs():
        if not st['home']:
            try:
                rc, out, _ = await rcwin.powershell('Write-Output $env:USERPROFILE', 15)
            except (OSError, TimeoutError):
                rc, out = 1, ''
            lines = [ln.strip() for ln in rcwin.strip_noise(out).splitlines() if ln.strip()]
            home = rcwin.to_wsl(lines[-1]) if rc == 0 and lines else None
            if not home:
                raise ctx.error(500, 'exe_failed', detail='user home folder not found')
            st['home'] = home
        return [(d, os.path.join(st['home'], d, 'skills', 'remote-control')) for d in SKILL_DIRS]

    def skill_state_in(dirs, expected):
        any_exists, all_match = False, True
        for _, d in dirs:
            try:
                with open(os.path.join(d, 'SKILL.md'), encoding='utf-8', newline='') as f:
                    any_exists = True
                    all_match &= f.read() == expected
            except FileNotFoundError:
                all_match = False
            except (OSError, UnicodeDecodeError):
                any_exists, all_match = True, False
        return 'not_installed' if not any_exists else 'installed' if all_match else 'outdated'

    @ctx.router.get('/skill')
    async def get_skill(request: Request):
        h.guard(request)
        found = await found_exe()
        dirs = await home_dirs()
        expected = template().replace('{exe}', found['win'])
        return {'state': await asyncio.to_thread(skill_state_in, dirs, expected)}

    @ctx.router.post('/skill')
    async def change_skill(request: Request, body: dict = Body(default=None)):
        h.guard(request)
        action = (body or {}).get('action')
        if action not in ('install', 'uninstall'):
            raise ctx.error(400, 'bad_request', detail='action must be install or uninstall')
        found = await found_exe()
        dirs = await home_dirs()
        expected = template().replace('{exe}', found['win'])

        def apply():
            done = []
            for name, d in dirs:
                if action == 'install':
                    os.makedirs(d, exist_ok=True)
                    with open(os.path.join(d, 'SKILL.md'), 'w', encoding='utf-8', newline='') as f:
                        f.write(expected)
                    done.append(f'~\\{name}\\skills')
                else:
                    try:
                        os.remove(os.path.join(d, 'SKILL.md'))
                    except FileNotFoundError:
                        pass
                    try:
                        os.rmdir(d)
                    except OSError:
                        pass
            return done

        try:
            done = await asyncio.to_thread(apply)
        except OSError as e:
            raise ctx.error(500, 'skill_failed', detail=str(e)[:400]) from None
        ctx.log.info(f'AI skill {action}')
        return {'state': await asyncio.to_thread(skill_state_in, dirs, expected), 'where': done}

    def shutdown():
        for t in list(tasks):
            t.cancel()

    ctx.on_shutdown(shutdown)
