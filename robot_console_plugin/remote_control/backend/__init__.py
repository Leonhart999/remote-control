"""Remote Control plugin backend (plugin interface v1).

Installs and manages Peteroooooooo/remote-control (remote-control.exe) on the Windows host of this WSL console so
that a phone app or another Windows PC can control this computer. Routes under /api/ext/remote_control/:

  GET  status?refresh=1      host, exe, service, running node (settings, codes), devices, last update check
  POST check_update          read the upstream release manifest
  POST install               job: download, verify (SHA-256) and place remote-control.exe
  POST update                job: remote-control.exe update -y
  POST service {action}      job: install-service / uninstall-service through an elevated (UAC) start
  POST launch                open the Remote Control window on the Windows desktop
  POST code                  issue a connection code (ctl code)
  POST code/revoke {token}   revoke one (ctl revoke)
  PUT  config {...}          change settings (remote-control.exe set ...)

Every route (status too: it lists connection codes) is accepted only from a loopback client with a loopback Host
header (DNS rebinding) unless allow_non_local, and only without a foreign Origin header, because the console has
no login. Standard library + FastAPI only.
"""
import asyncio
import json
import os
import time

from fastapi import Body, Request

from . import rcwin

STATUS_TTL = 3.0
EXE_TIMEOUT = 8.0
LOOPBACK = {'127.0.0.1', '::1', '::ffff:127.0.0.1', 'localhost'}
LOOPBACK_HOSTS = {'127.0.0.1', 'localhost', '[::1]'}
QUIET_KINDS = ('update', 'service')   # while these run, remote-control.exe is not started for the status
LOBBY_WAIT = 2.5                      # seconds for a lobby started by `code` to come up before the code is issued
CONFIG_SWITCHES = ('public', 'lan', 'boot', 'lock', 'awake')
ACTIVE = ('queued', 'running')


def loopback_host(host):
    """True when a Host header names this computer by a loopback name (any port)."""
    host = (host or '').strip().lower()
    if host.startswith('['):
        name = host.split(']', 1)[0] + ']'
    else:
        name = host.rsplit(':', 1)[0] if host.count(':') == 1 else host
    return name in LOOPBACK_HOSTS


def same_origin(origin, host):
    """True when an Origin header names the same host[:port] as the Host header (or there is no Origin)."""
    if not origin:
        return True
    if origin == 'null':
        return False
    rest = origin.split('://', 1)[-1].split('/', 1)[0].lower()
    return bool(host) and rest == host.lower()


def config_pairs(body):
    """`set` arguments for a PUT config body; raises ValueError with a short reason."""
    if not isinstance(body, dict) or not body:
        raise ValueError('nothing to change')
    unknown = sorted(set(body) - {'name', *CONFIG_SWITCHES})
    if unknown:
        raise ValueError(f'unknown setting {unknown[0]}')
    pairs = []
    if 'name' in body:
        name = body['name']
        if not isinstance(name, str):
            raise ValueError('name must be text')
        name = name.strip()
        if len(name) > 40 or any(ord(c) < 32 or ord(c) == 127 for c in name):
            raise ValueError('name must be at most 40 characters without control characters')
        pairs += ['name', name]
    for key in CONFIG_SWITCHES:
        if key in body:
            if not isinstance(body[key], bool):
                raise ValueError(f'{key} must be true or false')
            pairs += [key, 'on' if body[key] else 'off']
    return pairs


def setup(ctx):
    state = {'status': None, 'at': 0.0, 'latest': None}
    lock = asyncio.Lock()
    latest_file = os.path.join(ctx.data_dir, 'latest.json')
    try:
        with open(latest_file, encoding='utf-8') as f:
            state['latest'] = json.load(f)
    except (OSError, ValueError):
        pass

    # ---------------------------------------------------------- helpers

    def guard(request: Request):
        settings = ctx.settings()
        client = request.client.host if request.client else ''
        if not settings.get('allow_non_local') and (
                client not in LOOPBACK or not loopback_host(request.headers.get('host'))):
            raise ctx.error(403, 'not_local')
        if not same_origin(request.headers.get('origin'), request.headers.get('host')):
            raise ctx.error(403, 'cross_origin')

    def need_host():
        if rcwin.interop_state():
            raise ctx.error(409, 'host_unsupported')

    def active_kinds():
        return sorted({j.get('kind') for j in ctx.jobs.list() if j.get('state') in ACTIVE})

    def need_quiet():
        """Starting remote-control.exe while it updates itself (or while the service is being changed) can
        delete the staged new exe; changing routes wait for those jobs."""
        if any(k in QUIET_KINDS for k in active_kinds()):
            raise ctx.error(409, 'busy')

    async def install_dir():
        configured = (ctx.settings().get('install_dir') or '').strip()
        return configured or await rcwin.default_install_dir()

    async def exe():
        found = await rcwin.find_exe(ctx.settings().get('exe_path') or '', await install_dir())
        return found

    async def need_exe():
        need_host()
        found = await exe()
        if not found['wsl']:
            raise ctx.error(409, 'exe_missing')
        return found

    async def call(found, *args, timeout=EXE_TIMEOUT):
        try:
            return await rcwin.run([found['wsl'], *args], timeout)
        except TimeoutError:
            raise ctx.error(504, 'timeout') from None
        except OSError as e:
            raise ctx.error(500, 'exe_failed', detail=str(e)[:400]) from None

    async def quiet(found, *args):
        """(code, stdout, stderr) or None when the call could not run."""
        try:
            return await rcwin.run([found['wsl'], *args], EXE_TIMEOUT)
        except (TimeoutError, OSError):
            return None

    def latest_view():
        latest = state['latest']
        if not latest:
            return None
        current = (state['status'] or {}).get('exe', {}).get('version')
        return {'version': latest['version'], 'checked_at': latest['checked_at'],
                'update_available': bool(current) and rcwin.newer(latest['version'], current)}

    async def build_status():
        reason = rcwin.interop_state()
        out = {
            'host': {'ok': reason is None, 'reason': reason},
            'exe': {'path': None, 'source': None, 'version': None, 'setting_invalid': False},
            'install_dir': None, 'service': None, 'node': None, 'id': None, 'devices': [],
            'latest': None, 'jobs_active': active_kinds(),
        }
        if reason:
            return out
        out['install_dir'] = await install_dir()
        found = await rcwin.find_exe(ctx.settings().get('exe_path') or '', out['install_dir'])
        out['exe'].update(path=found['win'], source=found['source'], setting_invalid=found['setting_invalid'])
        if not found['wsl']:
            return out
        # `id` first: on a computer without a device key yet, each of these calls would create one
        ident = await quiet(found, 'id')
        version, service, peek = await asyncio.gather(
            quiet(found, '--version'), quiet(found, 'service-status'), quiet(found, 'ctl', 'peek'))
        if version and version[0] == 0:
            out['exe']['version'] = rcwin.parse_version(version[1])
        if service and service[0] == 0:
            out['service'] = rcwin.parse_service_status(service[1])
        else:
            out['service'] = {'installed': False, 'running': False, 'state': None}
        snap = rcwin.parse_peek(peek[1]) if peek and peek[0] == 0 else None
        if snap:
            out['node'] = snap['node']
            out['devices'] = snap['devices']
        else:
            devices = await quiet(found, 'devices')
            if devices and devices[0] == 0:
                out['devices'] = rcwin.parse_devices(devices[1])
        if ident and ident[0] == 0:
            out['id'] = rcwin.parse_id(ident[1])
        if out['node'] and not out['id']:
            out['id'] = out['node']['id']
        return out

    async def status(refresh=False):
        async with lock:
            if any(k in QUIET_KINDS for k in active_kinds()):
                if not state['status']:
                    raise ctx.error(409, 'busy')      # nothing cached yet, and the exe must not be started now
            elif refresh or not state['status'] or time.monotonic() - state['at'] > STATUS_TTL:
                if refresh:
                    rcwin.clear_cache()
                state['status'] = await build_status()
                state['at'] = time.monotonic()
            state['status']['latest'] = latest_view()
            state['status']['jobs_active'] = active_kinds()
            return state['status']

    def invalidate():
        state['at'] = 0.0

    async def submit(kind, params, title, target=''):
        """Queues a job. Holds the status lock, so no status probe of the exe is running when an update or a
        service change starts (a probe can delete the updater's staged exe)."""
        busy = {'install': ('install', 'update'), 'update': ('install', 'update', 'service'),
                'service': ('service', 'update')}[kind]
        async with lock:
            if any(k in busy for k in active_kinds()):
                raise ctx.error(409, 'busy')
            invalidate()
            return ctx.jobs.submit(kind, params, title=title, target=target)

    # ---------------------------------------------------------- routes

    @ctx.router.get('/status')
    async def get_status(request: Request, refresh: int = 0):
        guard(request)
        return await status(bool(refresh))

    @ctx.router.post('/check_update')
    async def check_update(request: Request):
        guard(request)
        need_host()
        try:
            manifest = await asyncio.to_thread(rcwin.fetch_manifest, ctx.settings().get('proxy') or '', 20)
        except OSError as e:
            raise ctx.error(502, 'download_failed', detail=str(e)[:400]) from None
        state['latest'] = {'version': manifest['version'], 'checked_at': int(time.time())}
        try:
            tmp = latest_file + '.tmp'
            with open(tmp, 'w', encoding='utf-8') as f:
                json.dump(state['latest'], f)
            os.replace(tmp, latest_file)
        except OSError as e:
            ctx.log.warn(f'cannot save the update check: {e}')
        if not state['status']:
            await status()
        return {'latest': latest_view()}

    @ctx.router.post('/install')
    async def install(request: Request):
        guard(request)
        need_host()
        found = await exe()
        if found['wsl']:
            raise ctx.error(409, 'already_installed', path=found['win'] or found['wsl'])
        folder = await install_dir()
        folder_wsl = rcwin.to_wsl(folder) if folder else None
        if not folder or not folder_wsl:
            raise ctx.error(400, 'bad_request', detail='no install folder (set one in the plugin settings)')
        ctx.log.info(f'installing remote-control.exe into {folder}')
        return await submit('install', {'install_dir_win': folder, 'install_dir_wsl': folder_wsl,
                                  'proxy': ctx.settings().get('proxy') or ''}, 'install', folder)

    @ctx.router.post('/update')
    async def update(request: Request):
        guard(request)
        need_quiet()
        found = await need_exe()
        ctx.log.info(f'updating {found["win"]}')
        return await submit('update', {'exe_wsl': found['wsl'], 'exe_win': found['win']}, 'update', found['win'] or '')

    @ctx.router.post('/service')
    async def service(request: Request, body: dict = Body(default=None)):
        guard(request)
        action = (body or {}).get('action')
        if action not in ('install', 'uninstall'):
            raise ctx.error(400, 'bad_request', detail='action must be install or uninstall')
        need_quiet()
        found = await need_exe()
        ps = rcwin.find_powershell()
        if not ps:
            raise ctx.error(500, 'exe_failed', detail='powershell.exe not found')
        # With a lobby running, the service would start while the lobby holds the device key; the lobby's own
        # Settings page does the handover. Unknown (None) is let through: the job reports what happens.
        if await rcwin.lobby_running():
            raise ctx.error(409, 'lobby_running')
        ctx.log.info(f'{action}-service via an elevated start of {found["win"]}')
        return await submit('service', {'action': action, 'exe_win': found['win'], 'powershell': ps},
                      f'service {action}', found['win'] or '')

    async def open_lobby(found):
        """Starts the lobby; a running one (also in the tray) shows its window instead of a second one."""
        try:
            code, out, err = await rcwin.powershell(f'Start-Process -FilePath {rcwin.ps_quote(found["win"])}', 15)
        except TimeoutError:
            raise ctx.error(504, 'timeout') from None
        except OSError as e:
            raise ctx.error(500, 'launch_failed', detail=str(e)[:400]) from None
        if code != 0:
            raise ctx.error(500, 'launch_failed', detail=rcwin.short(err or out))
        invalidate()

    @ctx.router.post('/launch')
    async def launch(request: Request):
        guard(request)
        need_quiet()
        await open_lobby(await need_exe())
        return {'ok': True}

    @ctx.router.post('/code')
    async def code(request: Request):
        guard(request)
        need_quiet()
        found = await need_exe()
        # A connection code only works while the lobby window is open (closing it voids the codes), and the
        # phone's first connection is confirmed in that window: open it first.
        await open_lobby(found)
        await asyncio.sleep(LOBBY_WAIT)
        rc, out, err = await call(found, 'ctl', 'code')
        text = rcwin.parse_code(out) if rc == 0 else None
        if not text:
            raise ctx.error(409, 'node_offline')
        token = expires = None
        peek = await quiet(found, 'ctl', 'peek')
        snap = rcwin.parse_peek(peek[1]) if peek and peek[0] == 0 else None
        for c in (snap or {}).get('node', {}).get('codes', []):
            if c['code'] == text:
                token, expires = c['token'], c['expires_at']
        if expires is None:
            expires = int(time.time()) + rcwin.CODE_LIFETIME_S
        invalidate()
        ctx.log.info('issued a connection code')
        return {'token': token, 'code': text, 'expires_at': expires}

    @ctx.router.post('/code/revoke')
    async def revoke(request: Request, body: dict = Body(default=None)):
        guard(request)
        token = (body or {}).get('token')
        if not isinstance(token, str) or not rcwin.TOKEN_RE.match(token):
            raise ctx.error(400, 'bad_request', detail='token must be 16 hex digits')
        need_quiet()
        found = await need_exe()
        rc, out, err = await call(found, 'ctl', 'revoke', token)
        if rc != 0 or not rcwin.strip_noise(out).startswith('ok'):
            if rc != 0 and not out.strip():
                raise ctx.error(409, 'node_offline')
            raise ctx.error(500, 'exe_failed', detail=rcwin.short(err or out))
        invalidate()
        return {'ok': True}

    @ctx.router.put('/config')
    async def config(request: Request, body: dict = Body(default=None)):
        guard(request)
        try:
            pairs = config_pairs(body)
        except ValueError as e:
            raise ctx.error(400, 'bad_request', detail=str(e)) from None
        need_quiet()
        found = await need_exe()
        rc, out, err = await call(found, 'set', *pairs, timeout=20)
        if rc != 0:
            raise ctx.error(500, 'set_failed', detail=rcwin.short(err or out))
        ctx.log.info(f'changed settings: {", ".join(pairs[0::2])}')
        return await status(True)
