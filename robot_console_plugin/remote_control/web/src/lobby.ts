// State and actions of the lobby page: the plugin page is a second Remote Control lobby window. It polls the
// node's snapshot as a window (so connection codes and temporary devices live while it is open, as in the
// program's own window), sends the window's requests, and shows the program's messages as toasts. Mirrors
// apps/remote-control/src/lobby/ui.rs (App) and lobby/backend.rs (Backend).
import { computed, inject, provide, reactive, type InjectionKey } from 'vue'
import type { Kit, Job } from './shared/kit'
import { copyText } from './types'

export type Tone = 'ok' | 'info' | 'warn' | 'err'
export type Page = 'devices' | 'settings'
export type Target = 'name' | 'netcheck' | 'relays'

export interface Dev {
  id: string
  listed: boolean
  auto: boolean
  met: string
  status: 'checking' | 'online' | 'offline' | 'unreachable' | 'refused'
  refused: number | null
  rtt_ms: number
  path: number
  on_lan: boolean
  name: string
  ask: 'in' | 'out' | null
}
export interface Snap {
  me: string
  service: boolean
  name: string
  set_name: string
  public: boolean
  lan: boolean
  boot: boolean
  lock: boolean
  awake: boolean
  language: string
  host_only: boolean
  relays: { url: string; state: string }[]
  hosting: { id: string; name: string } | null
  asking: string | null
  notice: { n: string; text: string } | null
  suggest: string | null
  codes: { token: string; age_s: number }[]
  devs: Dev[]
}
export interface Session { state: 'connecting' | 'waiting' | 'connected' | 'paused'; since: number }
export interface ServiceInfo { installed: boolean; running: boolean; other: boolean; missing: boolean }
export interface Note { id: number; tone: Tone; key: string; params: Record<string, unknown> }
export interface LobbyAnswer {
  snap: Snap | null
  trouble: 'starting' | 'service_connecting' | null
  service: ServiceInfo | null
  version: string | null
  sessions: Record<string, Session>
  notes: Note[]
  seq: number
  busy: { kind: 'service'; action: 'install' | 'uninstall' } | { kind: 'update' } | null
  fetched_at: number
}
export interface Toast {
  id: number
  tone: Tone
  text: string
  undo?: () => void
  commit?: () => void
  life: number
  shown: number
  closing: boolean
  acted: boolean
}

const POLL_MS = 1200
const HIDDEN_POLL_MS = 4000
const TOAST_LIFE = 4.5
const TOAST_UNDO_LIFE = 8
const TOASTS_MAX = 3

/** Base58 connection code (rc_ident text.rs): `rc1` + Base58, at least ~60 characters for a real one */
export const CODE_RE = /(?:^|[^A-Za-z0-9])(rc1[1-9A-HJ-NP-Za-km-z]{50,})/

export function createLobby(kit: Kit) {
  const { t } = kit
  const s = reactive({
    snap: null as Snap | null,
    trouble: null as LobbyAnswer['trouble'],
    service: null as ServiceInfo | null,
    version: null as string | null,
    sessions: {} as Record<string, Session>,
    busy: null as LobbyAnswer['busy'],
    loaded: false,
    error: '',
    window: '',
    seq: 0,
    // `#/ext/remote_control/main?page=settings` opens the settings page
    page: (new URLSearchParams(location.hash.split('?')[1] ?? '').get('page') === 'settings' ? 'settings' : 'devices') as Page,
    jump: null as { target: Target; at: number } | null,
    highlight: null as { id: string; at: number } | null,
    toasts: [] as Toast[],
    seenNotice: '',
    hiddenRelays: [] as string[],
    updateLater: false,
    serviceWasRunning: false,
    now: Date.now(),
  })
  let nextId = 1
  let timer: ReturnType<typeof setTimeout> | null = null
  let alive = false
  let polling = false

  const hostOnly = computed(() => !!s.snap?.host_only)
  const relays = computed(() => (s.snap?.relays ?? []).filter((r) => !s.hiddenRelays.includes(r.url)))

  // ------------------------------------------------------------ toasts (ui.rs `toasts`)

  function push(tone: Tone, text: string, undo?: { undo: () => void; commit: () => void }) {
    const open = s.toasts.filter((x) => !x.closing)
    if (open.length >= TOASTS_MAX) closeToast(open[0])
    s.toasts.push({ id: nextId++, tone, text, undo: undo?.undo, commit: undo?.commit, life: undo ? TOAST_UNDO_LIFE : TOAST_LIFE,
      shown: 0, closing: false, acted: false })
  }
  const toast = (tone: Tone, text: string) => push(tone, text)
  function closeToast(x: Toast) {
    if (x.closing) return
    x.closing = true
    setTimeout(() => {
      const i = s.toasts.indexOf(x)
      if (i >= 0) s.toasts.splice(i, 1)
      // gone without 撤回: the deletion is carried out now
      if (!x.acted && x.commit) x.commit()
    }, 220)
  }
  function undoToast(x: Toast) {
    x.acted = true
    x.undo?.()
    closeToast(x)
  }
  function tickToasts(dt: number, hovered: number | null) {
    for (const x of s.toasts) {
      if (x.closing) continue
      if (x.id !== hovered) x.shown += dt
      if (x.shown >= x.life) closeToast(x)
    }
  }
  /** On leaving the page the pending deletions go out (ui.rs `flush_undoables`) */
  function flushUndoables() {
    for (const x of s.toasts) {
      if (!x.acted && x.commit) {
        x.acted = true
        x.commit()
      }
    }
  }

  const errText = (e: unknown) => kit.errorText(e)

  // ------------------------------------------------------------ node requests

  async function request(...args: string[]): Promise<string> {
    const out = await kit.request<{ answer: string }>('POST', '/node', { args }, 60000)
    return out.answer
  }
  /** b.act: fire and forget, errors as toasts */
  async function act(...args: string[]) {
    try {
      await request(...args)
    } catch (e) {
      toast('err', errText(e))
    }
    void poll()
  }

  // ------------------------------------------------------------ polling

  function noteText(n: Note) {
    return t(`notes.${n.key}`, n.params)
  }

  function takeNotices(a: LobbyAnswer) {
    for (const n of a.notes) toast(n.tone, noteText(n))
    const notice = a.snap?.notice
    if (notice && notice.n !== s.seenNotice) {
      s.seenNotice = notice.n
      void request('dismiss', notice.n).catch(() => undefined)
      const text = notice.text
      const remembered = text.includes('互相记住') || text.includes('remembered each other')
      const msg = remembered && !text.includes('我的电脑') && !text.includes('My Devices')
        ? t('toast.noticeHint', { text }) : text
      toast(remembered ? 'ok' : 'warn', msg)
    }
  }

  async function poll() {
    if (polling || !alive) return
    polling = true
    if (timer) clearTimeout(timer)
    timer = null
    try {
      const visible = document.visibilityState === 'visible'
      const q = new URLSearchParams({ since: String(s.seq) })
      if (visible && s.window) q.set('window', s.window)
      const a = await kit.request<LobbyAnswer>('GET', `/lobby?${q}`, undefined, 30000)
      if (!alive) return
      s.loaded = true
      s.error = ''
      if (a.snap || !a.busy) s.snap = a.snap
      s.trouble = a.trouble
      s.service = a.service ?? s.service
      s.version = a.version ?? s.version
      s.sessions = a.sessions
      s.busy = a.busy
      s.seq = Math.max(s.seq, a.seq)
      takeNotices(a)
    } catch (e) {
      if (alive) s.error = errText(e)
    } finally {
      polling = false
      if (alive) timer = setTimeout(poll, document.visibilityState === 'visible' ? POLL_MS : HIDDEN_POLL_MS)
    }
  }

  function closedBeacon() {
    if (!s.window) return
    const body = JSON.stringify({ window: s.window })
    // the page may be going away: keepalive lets the request finish
    void fetch(`${kit.base}/lobby/closed`, { method: 'POST', body, keepalive: true,
      headers: { 'Content-Type': 'application/json' } }).catch(() => undefined)
  }

  function onVisibility() {
    if (document.visibilityState === 'hidden') closedBeacon()
    void poll()
  }

  async function start() {
    alive = true
    document.addEventListener('visibilitychange', onVisibility)
    window.addEventListener('pagehide', closedBeacon)
    try {
      s.window = (await kit.request<{ window: string }>('POST', '/lobby/window')).window
    } catch {
      s.window = ''
    }
    void pollCheck()
    await poll()
  }

  function stop() {
    alive = false
    if (timer) clearTimeout(timer)
    if (ncTimer) clearTimeout(ncTimer)
    document.removeEventListener('visibilitychange', onVisibility)
    window.removeEventListener('pagehide', closedBeacon)
    flushUndoables()
    closedBeacon()
  }

  // ------------------------------------------------------------ navigation

  function setPage(page: Page) {
    s.page = page
  }
  function jumpSettings(target: Target) {
    s.page = 'settings'
    s.jump = { target, at: Date.now() }
  }
  function highlightDev(id: string) {
    s.highlight = { id, at: Date.now() }
  }

  // ------------------------------------------------------------ the window's actions

  async function submitCode(text: string): Promise<boolean> {
    const m = CODE_RE.exec(text)
    const line = m ? m[1] : text.split(/\s+/).filter(Boolean).join(' ')
    if (!line) return false
    try {
      const id = (await request('paste', line)).trim()
      s.page = 'devices'
      await poll()
      const d = s.snap?.devs.find((x) => x.id === id)
      if (d) highlightDev(d.id)
      toast('ok', d ? (d.status === 'online' ? t('toast.addedOnline', { name: d.name }) : t('toast.addedFinding', { name: d.name }))
        : t('toast.submitted'))
      return true
    } catch (e) {
      toast('err', errText(e))
      return false
    }
  }

  async function copyCode(): Promise<boolean> {
    try {
      const code = await request('code')
      await copyText(code)
      void poll()
      return true
    } catch (e) {
      toast('err', errText(e))
      return false
    }
  }

  async function control(d: Dev) {
    try {
      await kit.request('POST', `/control/${d.id}`, { name: d.name })
    } catch (e) {
      toast('err', errText(e))
    }
    void poll()
  }
  async function cancelControl(d: Dev) {
    try {
      await kit.request('POST', `/control/${d.id}/cancel`)
    } catch (e) {
      toast('err', errText(e))
    }
    void poll()
  }
  async function terminal(d: Dev, lang: string) {
    try {
      await kit.request('POST', `/terminal/${d.id}`, { lang })
    } catch (e) {
      toast('err', t('toast.terminalFailed', { e: errText(e) }))
    }
  }
  async function remembered(d: Dev, verb: 'agree' | 'remember') {
    try {
      const answer = await request(verb, d.id)
      if (verb === 'agree' || answer === 'both') {
        highlightDev(d.id)
        toast('ok', t('toast.remembered', { name: d.name }))
      }
    } catch (e) {
      toast('err', errText(e))
    }
    void poll()
  }
  async function setAuto(d: Dev, auto: boolean) {
    if (d.auto === auto) return
    await act('auto', d.id, auto ? '1' : '0')
    highlightDev(d.id)
    toast('ok', auto ? t('toast.autoOn', { name: d.name }) : t('toast.autoOff', { name: d.name }))
  }
  async function remove(d: Dev) {
    const there = d.status === 'online' || d.status === 'unreachable'
    await act('remove', d.id)
    toast('ok', there ? t('toast.removedThere', { name: d.name }) : t('toast.removedLater', { name: d.name }))
  }
  function removeRelay(url: string, host: string) {
    // hidden at once, carried out when its toast is gone unless 撤回 was clicked (ui.rs `undoable`)
    s.hiddenRelays.push(url)
    const unhide = () => {
      s.hiddenRelays = s.hiddenRelays.filter((u) => u !== url)
    }
    push('info', t('toast.relayRemoved', { host }), {
      undo: unhide,
      commit: () => {
        void act('relay-remove', url).finally(unhide)
      },
    })
  }

  async function service(action: 'install' | 'uninstall') {
    try {
      s.serviceWasRunning = !!s.service?.running
      await kit.request('POST', '/service', { action })
      window.dispatchEvent(new CustomEvent('rcl-jobs'))
    } catch (e) {
      const key = action === 'install' ? 'toast.serviceInstallFailed' : 'toast.serviceUninstallFailed'
      toast('err', t(key, { e: errText(e) }))
    }
    void poll()
  }

  function serviceJob(job: Job) {
    if (job.kind === 'service') {
      const install = job.params?.action === 'install'
      if (job.state === 'succeeded') {
        toast('ok', install ? (s.serviceWasRunning ? t('toast.serviceSwitched') : t('toast.serviceInstalled'))
          : t('toast.serviceUninstalled'))
      } else if (job.state === 'failed' && job.error) {
        const e = kit.codedText(job.error)
        toast('err', install ? t('toast.serviceInstallFailed', { e }) : t('toast.serviceUninstallFailed', { e }))
      }
    }
    void poll()
  }

  // ------------------------------------------------------------ network check (ui.rs `NetCheck`)

  const nc = reactive({
    running: false,
    fixing: null as string | null,
    report: null as Report | null,
    error: '',
    showRaw: false,
    lastFix: 0,
  })
  let ncTimer: ReturnType<typeof setTimeout> | null = null

  function fixText(r: FixDone) {
    if (r.text) return r.text
    return t({ uac_cancelled: 'settings.uacCancelled', fixed: 'settings.fixed' }[r.key ?? ''] ?? 'settings.fixFailed')
  }

  async function pollCheck() {
    if (ncTimer) clearTimeout(ncTimer)
    ncTimer = null
    try {
      const d = await kit.request<DoctorAnswer>('GET', '/doctor')
      nc.running = d.running
      nc.fixing = d.fixing
      if (d.report) nc.report = d.report
      nc.error = d.error ?? ''
      if (d.fix_done && d.fix_done.at > nc.lastFix) {
        if (nc.lastFix) toast(d.fix_done.ok ? 'ok' : 'warn', fixText(d.fix_done))
        nc.lastFix = d.fix_done.at
      }
    } catch (e) {
      nc.error = errText(e)
      nc.running = false
    }
    if (alive && (nc.running || nc.fixing)) ncTimer = setTimeout(pollCheck, 700)
  }

  async function startCheck() {
    try {
      nc.running = true
      await kit.request('POST', '/doctor')
    } catch (e) {
      nc.running = false
      toast('err', errText(e))
      return
    }
    void pollCheck()
  }

  const label = (a: FixAction) => (RCLocale() === 'en' ? a.label_en : a.label_zh)

  async function open(target: string) {
    try {
      await kit.request('POST', '/open', { target })
    } catch (e) {
      toast('err', errText(e))
    }
  }

  /** ui.rs `handle_doctor_action` */
  async function doctorAction(a: FixAction) {
    switch (a.kind) {
      case 'enable_public':
        await act('set', 'public', '1')
        toast('ok', t('toast.enabledPublic'))
        return startCheck()
      case 'enable_lan':
        await act('set', 'lan', '1')
        toast('ok', t('toast.enabledLan'))
        return startCheck()
      case 'enable_ipv6':
      case 'allow_firewall':
      case 'set_private':
        if (nc.fixing || !a.fix) return
        try {
          nc.lastFix = nc.lastFix || 1
          nc.fixing = label(a)
          await kit.request('POST', '/doctor/fix', { fix: a.fix, label: label(a) })
        } catch (e) {
          nc.fixing = null
          toast('warn', errText(e))
          return
        }
        return pollCheck()
      case 'copy':
        await copyText(a.text ?? '')
        return toast('ok', t('toast.copiedText', { text: a.text ?? '' }))
      case 'open_url':
        return open(a.url ?? '')
      case 'open_adapters':
        return open('ncpa.cpl')
      case 'open_network_settings':
        return open('ms-settings:network-status')
      case 'jump_relays':
        return jumpSettings('relays')
    }
  }

  // ------------------------------------------------------------ About: updates (ui.rs `SelfUpdate`)

  const upd = reactive({
    phase: 'idle' as 'idle' | 'checking' | 'uptodate' | 'available' | 'updating' | 'error',
    version: '',
    note: '',
    error: '',
  })

  async function checkUpdate() {
    upd.phase = 'checking'
    try {
      const out = await kit.request<{ latest: { version: string; update_available: boolean; notes?: string } | null }>(
        'POST', '/check_update', undefined, 60000)
      const l = out.latest
      if (l && l.update_available) {
        upd.phase = 'available'
        upd.version = l.version
        upd.note = (l.notes ?? '').split('\n')[0].trim()
      } else {
        upd.phase = 'uptodate'
      }
    } catch (e) {
      upd.phase = 'error'
      upd.error = errText(e)
    }
  }

  async function updateNow() {
    if (Object.keys(s.sessions).length || s.snap?.hosting || s.snap?.asking) {
      toast('warn', t('toast.activeSession'))
      return
    }
    try {
      await kit.request('POST', '/update')
      upd.phase = 'updating'
      window.dispatchEvent(new CustomEvent('rcl-jobs'))
    } catch (e) {
      upd.phase = 'error'
      upd.error = errText(e)
    }
  }

  function jobFinished(job: Job) {
    if (job.kind === 'update') {
      if (job.state === 'succeeded') {
        upd.phase = 'uptodate'
        const after = (job.result as { after?: string } | null | undefined)?.after
        toast('ok', after ? t('toast.updated', { v: after }) : t('settings.aboutUpToDate'))
      } else if (job.state === 'failed') {
        upd.phase = 'error'
        upd.error = job.error ? kit.codedText(job.error) : ''
        toast('err', t('settings.aboutError', { e: upd.error }))
      } else {
        upd.phase = 'idle'
      }
      void poll()
      return
    }
    serviceJob(job)
  }

  // ------------------------------------------------------------ AI skill (ui.rs settings, term.rs)

  const skill = reactive({ state: '' as '' | 'not_installed' | 'installed' | 'outdated' })
  async function loadSkill() {
    try {
      skill.state = (await kit.request<{ state: typeof skill.state }>('GET', '/skill')).state
    } catch {
      skill.state = ''
    }
  }
  async function changeSkill(action: 'install' | 'update' | 'uninstall') {
    try {
      const out = await kit.request<{ state: typeof skill.state; where: string[] }>(
        'POST', '/skill', { action: action === 'uninstall' ? 'uninstall' : 'install' })
      skill.state = out.state
      if (action === 'install') toast('ok', t('toast.skillInstalled', { where: out.where.join(t('toast.whereJoin')) }))
      else toast('ok', action === 'update' ? t('toast.skillUpdated') : t('toast.skillUninstalled'))
    } catch (e) {
      const key = { install: 'skillInstallFailed', update: 'skillUpdateFailed', uninstall: 'skillUninstallFailed' }[action]
      toast('err', t(`toast.${key}`, { e: errText(e) }))
    }
  }

  return {
    s, hostOnly, relays, kit, t, nc, upd, skill,
    start, stop, poll, request, act, toast, push, closeToast, undoToast, tickToasts,
    setPage, jumpSettings, highlightDev, submitCode, copyCode, control, cancelControl, terminal, remembered,
    setAuto, remove, removeRelay, service, serviceJob, jobFinished, errText,
    startCheck, pollCheck, doctorAction, label, checkUpdate, updateNow, loadSkill, changeSkill,
  }
}

const RCLocale = () => (window.RobotConsole.i18n.locale.value === 'en' ? 'en' : 'zh')

export interface FixAction {
  kind: 'enable_public' | 'enable_lan' | 'enable_ipv6' | 'allow_firewall' | 'set_private' | 'copy' | 'open_url'
    | 'open_adapters' | 'open_network_settings' | 'jump_relays'
  label_zh: string
  label_en: string
  admin: boolean
  text?: string
  url?: string
  fix?: string[]
}
export type Level = 'ok' | 'warn' | 'err' | 'info'
export interface ReportItem { id: string; level: Level; title: string; detail: string; guidance: string; actions: FixAction[] }
export interface Report {
  level: Level
  headline: string
  summary: string
  elapsed_ms: number
  items: ReportItem[]
  raw_lines: string[]
  text: string
}
export interface FixDone { ok: boolean; text?: string; key?: string; at: number; label: string }
export interface DoctorAnswer {
  running: boolean
  fixing: string | null
  report: Report | null
  fix_done: FixDone | null
  error: string | null
}

export type Lobby = ReturnType<typeof createLobby>
const KEY: InjectionKey<Lobby> = Symbol('rc-lobby')
export const provideLobby = (l: Lobby) => provide(KEY, l)
export function useLobby(): Lobby {
  const l = inject(KEY)
  if (!l) throw new Error('lobby not provided')
  return l
}

/** `relay-a` of `https://relay-a.example.com:7843/`; an address stays whole (ui.rs `short_host`) */
export function shortHost(urls: string) {
  const first = hostOf((urls.split(',')[0] ?? '').trim())
  const m = /^(.*):(\d+)$/.exec(first)
  let h = m && !first.endsWith(']') ? m[1] : first
  h = h.replace(/^\[|\]$/g, '')
  if (/[A-Za-z]/.test(h) && !h.includes(':')) return h.split('.')[0] || h
  return h
}

/** `relay.example.com:7843` of each URL, joined with ` · ` (ui.rs `host_of`) */
export function hostOf(urls: string) {
  return urls.split(',').map((u) => u.trim()).filter(Boolean)
    .map((u) => (u.includes('://') ? u.split('://')[1] : u).split(/[/?]/)[0]).join(' · ')
}

export const IC = {
  // Segoe Fluent Icons (Windows 11) / Segoe MDL2 Assets (Windows 10) code points, as in ui.rs `mod ic`
  DESKTOP: '\uE7F4', COPY: '\uE8C8', LINK: '\uE71B', DEVICES: '\uE772', GEAR: '\uE713', MORE: '\uE712',
  DEL: '\uE74D', RENAME: '\uE8AC', TERM: '\uE756', CHECK: '\uE73E', ADD: '\uE8FA', WARN: '\uE7BA',
  INFO: '\uE946', OK: '\uE930', SHIELD: '\uEA18', CLOSE: '\uE8BB', PLUS: '\uE710', GLOBE: '\uE774',
  WIFI: '\uE701', SERVER: '\uE968', LOCK: '\uE72E', POWER: '\uE7E8', BOT: '\uE99A', SERVICE: '\uE912',
  BOLT: '\uE945', ERR: '\uEA39', REFRESH: '\uE72C',
} as const
