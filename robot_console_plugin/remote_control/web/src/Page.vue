<!-- Remote Control page: install remote-control.exe on the Windows host of this WSL console, keep it online
     (window or background service), pair a phone with a connection code (QR), list devices, change settings. -->
<script setup lang="ts">
import { computed, onMounted, onUnmounted, reactive, ref, watch } from 'vue'
import {
  ElButton, ElEmpty, ElInput, ElMessage, ElMessageBox, ElSwitch, ElTable, ElTableColumn,
} from 'element-plus'
import { encode } from 'uqr'
import { RC } from './shared/sdk'
import { ACTIVE, makeKit, provideKit, type Job } from './shared/kit'
import { useJobs } from './shared/useJobs'
import JobList from './shared/JobList.vue'

interface Latest { version: string; checked_at: number; update_available: boolean }
interface Code { token: string; code: string; expires_at: number | null; used: boolean }
interface Device {
  id: string
  name: string
  status: string
  rtt_ms: number | null
  my_computer: boolean | null
  listed: boolean | null
  asking: 'in' | 'out' | null
}
interface NodeSettings { public: boolean; lan: boolean; boot: boolean; lock: boolean; awake: boolean; host_only: boolean; language: string }
interface Status {
  host: { ok: boolean; reason: 'not_wsl' | 'interop_off' | null }
  exe: { path: string | null; source: string | null; version: string | null; setting_invalid: boolean }
  install_dir: string | null
  service: { installed: boolean; running: boolean; state: string | null } | null
  node: {
    id: string
    service: boolean
    name: string
    custom_name: string
    settings: NodeSettings
    relays: { url: string; state: string }[]
    codes: Code[]
  } | null
  id: string | null
  devices: Device[]
  latest: Latest | null
  jobs_active: string[]
}
interface IssuedCode { token: string | null; code: string; expires_at: number | null }

const kit = makeKit('remote_control')
provideKit(kit)
const { t } = kit
const { GlassPanel, InfoTip } = RC().ui
const { jobs, refresh: refreshJobs, onFinished } = useJobs(kit)

const status = ref<Status | null>(null)
const loadError = ref('')
const loading = ref(false)
const acting = ref('')
const issued = ref<IssuedCode | null>(null)
const issuedAt = ref(0)        // ms; a status fetched before this cannot know the code yet
const statusAt = ref(0)
const now = ref(Date.now() / 1000)
const form = reactive({ name: '', lan: true, public: true, boot: true, lock: true, awake: true })
const formBase = ref('')

const exeReady = computed(() => !!status.value?.host.ok && !!status.value.exe.path)
const node = computed(() => status.value?.node ?? null)
const service = computed(() => status.value?.service ?? null)
const myId = computed(() => node.value?.id ?? status.value?.id ?? '')
const busyKinds = computed(() => new Set(jobs.value.filter((j) => ACTIVE.includes(j.state)).map((j) => j.kind)))
const formDirty = computed(() => JSON.stringify(form) !== formBase.value)
const onlineCount = computed(() => status.value?.devices.filter((d) => d.status === 'online').length ?? 0)

const serviceState = computed(() => {
  const s = service.value
  if (!s?.installed) return 'missing'
  return s.running ? 'running' : 'stopped'
})

// Codes the node still knows, newest first; the one just issued is shown with its QR code above them
const otherCodes = computed(() =>
  (node.value?.codes ?? [])
    .filter((c) => c.code !== issued.value?.code && !(c.expires_at && c.expires_at <= now.value))
    .sort((a, b) => (b.expires_at ?? 0) - (a.expires_at ?? 0)),
)

const qr = computed(() => {
  if (!issued.value?.code) return null
  try {
    const q = encode(issued.value.code, { ecc: 'L', border: 2 })
    let d = ''
    q.data.forEach((row, y) => row.forEach((on, x) => { if (on) d += `M${x} ${y}h1v1h-1z` }))
    return { size: q.size, path: d }
  } catch {
    return null
  }
})

const shownJobs = computed(() => jobs.value.map((j) => ({ ...j, title: jobTitle(j) })))

function jobTitle(j: Job) {
  if (j.kind === 'service') {
    const action = String(j.params?.action ?? '')
    if (action === 'install' || action === 'uninstall') return t(`jobs.serviceAction.${action}`)
  }
  return ['install', 'update', 'service'].includes(j.kind) ? t(`jobs.kind.${j.kind}`) : j.title || j.kind
}

const phaseText = (j: Job) => (j.phase ? t(`jobs.phase.${j.phase}`) : '')
// An update or a service change runs on in Windows once started: stopping the job would only hide it
const cancellable = (j: Job) => j.kind === 'install'

function expiryText(c: { expires_at: number | null; used?: boolean }) {
  if (c.used) return t('pair.used')
  if (!c.expires_at) return ''
  const left = c.expires_at - now.value
  if (left <= 0) return t('pair.expired')
  if (left < 60) return t('pair.expiresSoon')
  return t('pair.expiresIn', { min: Math.floor(left / 60) })
}

const shortId = (id: string) => (id.length > 16 ? `${id.slice(0, 10)}…${id.slice(-6)}` : id)

function syncForm(s: Status | null) {
  const n = s?.node
  if (!n) return
  form.name = n.custom_name
  form.lan = n.settings.lan
  form.public = n.settings.public
  form.boot = n.settings.boot
  form.lock = n.settings.lock
  form.awake = n.settings.awake
  formBase.value = JSON.stringify(form)
}

async function load(refresh = false) {
  if (loading.value) return
  loading.value = true
  try {
    const started = Date.now()
    const s = await kit.request<Status>('GET', refresh ? '/status?refresh=1' : '/status', undefined, 30000)
    statusAt.value = started
    const keepEdits = formDirty.value && status.value?.node
    status.value = s
    loadError.value = ''
    if (!keepEdits) syncForm(s)
  } catch (e) {
    loadError.value = kit.errorText(e)
  } finally {
    loading.value = false
  }
}

async function act<T>(key: string, fn: () => Promise<T>): Promise<T | undefined> {
  acting.value = key
  try {
    return await fn()
  } catch (e) {
    ElMessage.error(kit.errorText(e))
    return undefined
  } finally {
    acting.value = ''
  }
}

async function confirm(title: string, body: string, danger = false) {
  try {
    await ElMessageBox.confirm(body, title, {
      confirmButtonText: t('local.ok'),
      cancelButtonText: t('local.cancel'),
      type: danger ? 'warning' : 'info',
      appendTo: document.body,
    })
    return true
  } catch {
    return false
  }
}

async function startJob(key: string, path: string, body?: unknown) {
  const job = await act(key, () => kit.request<Job>('POST', path, body))
  if (job) await refreshJobs()
}

const install = () => startJob('install', '/install')

async function update() {
  if (!(await confirm(t('local.updateConfirmTitle'), t('local.updateConfirm')))) return
  await startJob('update', '/update')
}

async function serviceAction(action: 'install' | 'uninstall') {
  const ok = action === 'install'
    ? await confirm(t('local.serviceConfirmTitle'), t('local.serviceConfirm'))
    : await confirm(t('local.uninstallConfirmTitle'), t('local.uninstallConfirm'), true)
  if (ok) await startJob(`service-${action}`, '/service', { action })
}

async function checkUpdate() {
  const out = await act('check', () => kit.request<{ latest: Latest }>('POST', '/check_update', undefined, 60000))
  if (out && status.value) {
    status.value.latest = out.latest
    if (!out.latest.update_available) ElMessage.success(t('local.upToDate'))
  }
}

async function openWindow() {
  const out = await act('launch', () => kit.request('POST', '/launch', undefined, 20000))
  if (out) {
    ElMessage.success(t('local.windowOpened'))
    setTimeout(() => load(true), 2500)
  }
}

async function generate() {
  const out = await act('code', () => kit.request<IssuedCode>('POST', '/code', undefined, 40000))
  if (out) {
    issued.value = out
    issuedAt.value = Date.now()
    load(true)
  }
}

async function revoke(token: string | null) {
  if (!token) return
  const out = await act(`revoke-${token}`, () => kit.request('POST', '/code/revoke', { token }))
  if (out) {
    if (issued.value?.token === token) issued.value = null
    ElMessage.success(t('pair.revoked'))
    load(true)
  }
}

async function saveSettings() {
  const body: Record<string, unknown> = {}
  const base = JSON.parse(formBase.value || '{}') as Record<string, unknown>
  for (const [k, v] of Object.entries(form)) if (base[k] !== v) body[k] = k === 'name' ? String(v).trim() : v
  if (!Object.keys(body).length) return
  const s = await act('settings', () => kit.request<Status>('PUT', '/config', body, 30000))
  if (s) {
    status.value = s
    syncForm(s)
    ElMessage.success(t('settings.saved'))
  }
}

async function copy(text: string) {
  try {
    await navigator.clipboard.writeText(text)
  } catch {
    const area = document.createElement('textarea')
    area.value = text
    area.style.position = 'fixed'
    area.style.opacity = '0'
    document.body.appendChild(area)
    area.select()
    document.execCommand('copy')
    area.remove()
  }
  ElMessage.success(t('copied'))
}

onFinished(() => load(true))

// Codes expire and devices come and go: poll while the page is open and visible
let timer: ReturnType<typeof setInterval> | null = null
let clock: ReturnType<typeof setInterval> | null = null
onMounted(() => {
  load()
  timer = setInterval(() => { if (document.visibilityState === 'visible') load() }, 5000)
  clock = setInterval(() => { now.value = Date.now() / 1000 }, 15000)
})
onUnmounted(() => {
  if (timer) clearInterval(timer)
  if (clock) clearInterval(clock)
})

// A code that expired stops being shown as the current one
watch(now, () => {
  if (issued.value?.expires_at && issued.value.expires_at <= now.value) issued.value = null
})
// ... and so does one the program dropped (used, revoked, or voided because its window was closed)
watch(status, (s) => {
  const cur = issued.value
  if (!cur?.token || statusAt.value <= issuedAt.value) return
  if (!s?.node || !s.node.codes.some((c) => c.token === cur.token && !c.used)) issued.value = null
})
</script>

<template>
  <div class="rmc">
    <div class="rmc-head">
      <p class="rmc-sub">{{ t('subtitle') }}</p>
      <ElButton size="small" :loading="loading" @click="load(true)">{{ t('refresh') }}</ElButton>
    </div>

    <div v-if="loadError && !status" class="rmc-note bad">{{ loadError }}</div>

    <GlassPanel v-if="status && !status.host.ok" :title="t('install.title')">
      <div class="rmc-note">{{ t(`host.${status.host.reason ?? 'not_wsl'}`) }}</div>
    </GlassPanel>

    <template v-else-if="status && !exeReady">
      <GlassPanel :title="t('install.title')">
        <p class="rmc-lead">{{ t('install.lead') }}</p>
        <div v-if="status.exe.setting_invalid" class="rmc-note">{{ t('install.settingInvalid') }}</div>
        <dl class="rmc-facts">
          <dt>{{ t('install.folder') }}</dt>
          <dd class="mono rmc-path">{{ status.install_dir ?? '–' }}</dd>
        </dl>
        <div class="rmc-actions">
          <ElButton
            type="primary" :loading="acting === 'install'" :disabled="busyKinds.has('install')"
            @click="install"
          >
            {{ t('install.start') }}
          </ElButton>
        </div>
        <p class="rmc-hint">{{ t('install.hint') }}</p>
        <p class="rmc-hint">{{ t('install.elsewhere') }}</p>
      </GlassPanel>
      <GlassPanel :title="t('jobs.title')">
        <JobList :jobs="shownJobs" :phase-text="phaseText" :cancellable="cancellable" @changed="refreshJobs" />
      </GlassPanel>
    </template>

    <template v-else-if="status">
      <div class="rmc-grid">
        <GlassPanel :title="t('local.title')" :tip="t('local.serviceTip')">
          <dl class="rmc-facts">
            <dt>{{ t('local.version') }}</dt>
            <dd>
              <span class="mono">{{ status.exe.version ?? '–' }}</span>
              <span v-if="status.latest?.update_available" class="chip warning">
                {{ t('local.latest', { version: status.latest.version }) }}
              </span>
              <span v-else-if="status.latest" class="chip info">{{ t('local.upToDate') }}</span>
            </dd>
            <dt>{{ t('local.service') }}</dt>
            <dd>
              <span
                class="chip"
                :class="{ success: serviceState === 'running', warning: serviceState === 'stopped', info: serviceState === 'missing' }"
              >{{ t(`local.serviceState.${serviceState}`) }}</span>
            </dd>
            <dt>{{ t('local.online') }}</dt>
            <dd>
              <span class="chip" :class="node ? 'success live' : 'danger'">
                {{ t(node ? 'local.onlineState.on' : 'local.onlineState.off') }}
              </span>
            </dd>
            <template v-if="node">
              <dt>{{ t('local.name') }}</dt>
              <dd class="rmc-wrap">{{ node.name }}</dd>
            </template>
            <template v-if="myId">
              <dt>{{ t('local.deviceId') }}</dt>
              <dd>
                <span class="mono" :title="myId">{{ shortId(myId) }}</span>
                <ElButton size="small" text @click="copy(myId)">{{ t('copy') }}</ElButton>
              </dd>
            </template>
            <dt>{{ t('local.path') }}</dt>
            <dd class="mono rmc-path">{{ status.exe.path }}</dd>
          </dl>
          <div v-if="!node" class="rmc-note">{{ t('local.offlineNote') }}</div>
          <div class="rmc-actions">
            <ElButton type="primary" size="small" :loading="acting === 'launch'" @click="openWindow">
              {{ t('local.openWindow') }}
            </ElButton>
            <ElButton
              v-if="status.latest?.update_available" size="small" :loading="acting === 'update'"
              :disabled="busyKinds.has('update') || busyKinds.has('install')" @click="update"
            >
              {{ t('local.update', { version: status.latest.version }) }}
            </ElButton>
            <ElButton v-else size="small" :loading="acting === 'check'" @click="checkUpdate">
              {{ t('local.checkUpdate') }}
            </ElButton>
            <ElButton
              v-if="!service?.installed" size="small" :loading="acting === 'service-install'"
              :disabled="busyKinds.has('service')" @click="serviceAction('install')"
            >
              {{ t('local.installService') }}
            </ElButton>
            <ElButton
              v-else size="small" type="danger" plain :loading="acting === 'service-uninstall'"
              :disabled="busyKinds.has('service')" @click="serviceAction('uninstall')"
            >
              {{ t('local.uninstallService') }}
            </ElButton>
          </div>
        </GlassPanel>

        <GlassPanel :title="t('pair.title')" :tip="t('pair.tip')">
          <ol class="rmc-steps">
            <li>{{ t('pair.step1') }}</li>
            <li>{{ t('pair.step2') }}</li>
            <li>{{ t('pair.step3') }}</li>
          </ol>
          <div v-if="!node" class="rmc-note">{{ t('pair.offline') }}</div>
          <div v-if="issued" class="rmc-code">
            <svg
              v-if="qr" class="rmc-qr" :viewBox="`0 0 ${qr.size} ${qr.size}`" shape-rendering="crispEdges"
              role="img" :aria-label="t('pair.title')"
            >
              <rect :width="qr.size" :height="qr.size" fill="#fff" />
              <path :d="qr.path" fill="#000" />
            </svg>
            <div class="rmc-code-side">
              <div class="rmc-code-text mono">{{ issued.code }}</div>
              <div class="rmc-code-meta">
                <span class="rmc-dim">{{ expiryText(issued) }}</span>
                <ElButton size="small" @click="copy(issued.code)">{{ t('copy') }}</ElButton>
                <ElButton
                  v-if="issued.token" size="small" text :loading="acting === `revoke-${issued.token}`"
                  @click="revoke(issued.token)"
                >
                  {{ t('pair.revoke') }}
                </ElButton>
              </div>
            </div>
          </div>
          <div class="rmc-actions">
            <ElButton
              :type="issued ? 'default' : 'primary'" size="small" :disabled="!node" :loading="acting === 'code'"
              @click="generate"
            >
              {{ t(issued ? 'pair.regenerate' : 'pair.generate') }}
            </ElButton>
          </div>
          <div v-if="otherCodes.length" class="rmc-codes">
            <div class="rmc-label">{{ t('pair.active') }}</div>
            <div v-for="c in otherCodes" :key="c.token" class="rmc-code-row">
              <span class="mono rmc-ellipsis" :title="c.code">{{ c.code }}</span>
              <span class="rmc-dim">{{ expiryText(c) }}</span>
              <ElButton size="small" text :loading="acting === `revoke-${c.token}`" @click="revoke(c.token)">
                {{ t('pair.revoke') }}
              </ElButton>
            </div>
          </div>
        </GlassPanel>
      </div>

      <GlassPanel :title="t('devices.title')" :flush="true">
        <template #extra>
          <span class="mono rmc-dim">{{ onlineCount }}/{{ status.devices.length }} {{ t('devices.online') }}</span>
        </template>
        <ElEmpty v-if="!status.devices.length" :image-size="60" :description="t('devices.empty')" />
        <ElTable v-else :data="status.devices" row-key="id" size="small">
          <ElTableColumn :label="t('devices.name')" min-width="200" show-overflow-tooltip>
            <template #default="{ row }">
              <span class="rmc-name">{{ row.name }}</span>
              <span v-if="row.asking" class="chip warning">{{ t(`devices.asking.${row.asking}`) }}</span>
            </template>
          </ElTableColumn>
          <ElTableColumn :label="t('devices.status')" width="120">
            <template #default="{ row }">
              <span class="chip" :class="row.status === 'online' ? 'success' : 'info'">
                {{ row.status === 'online' ? t('devices.online') : row.status === 'offline' ? t('devices.offline') : row.status }}
              </span>
            </template>
          </ElTableColumn>
          <ElTableColumn :label="t('devices.role')" width="140">
            <template #default="{ row }">
              {{ row.my_computer == null ? '–' : t(row.my_computer ? 'devices.myComputer' : 'devices.trusted') }}
            </template>
          </ElTableColumn>
          <ElTableColumn :label="t('devices.rtt')" width="110" align="right">
            <template #default="{ row }">
              <span class="mono">{{ row.status === 'online' && row.rtt_ms != null ? `${Math.round(row.rtt_ms)} ms` : '–' }}</span>
            </template>
          </ElTableColumn>
          <ElTableColumn label="ID" min-width="170">
            <template #default="{ row }">
              <span class="mono rmc-dim" :title="row.id">{{ shortId(row.id) }}</span>
            </template>
          </ElTableColumn>
        </ElTable>
      </GlassPanel>

      <GlassPanel v-if="node" :title="t('settings.title')" :tip="t('settings.tip')">
        <div class="rmc-form">
          <label class="rmc-field rmc-field-wide">
            <span class="rmc-label">{{ t('settings.name') }}</span>
            <ElInput v-model="form.name" size="small" :maxlength="40" :placeholder="t('settings.namePlaceholder')" />
          </label>
          <div class="rmc-switch">
            <ElSwitch v-model="form.lan" size="small" />
            <span>{{ t('settings.lan') }}</span>
            <InfoTip :content="t('settings.lanHelp')" />
          </div>
          <div class="rmc-switch">
            <ElSwitch v-model="form.public" size="small" />
            <span>{{ t('settings.public') }}</span>
            <InfoTip :content="t('settings.publicHelp')" />
          </div>
          <div v-for="key in (['boot', 'lock', 'awake'] as const)" :key="key" class="rmc-switch">
            <ElSwitch v-model="form[key]" size="small" />
            <span>{{ t(`settings.${key}`) }}</span>
            <span v-if="!service?.installed" class="rmc-dim">（{{ t('settings.needsService') }}）</span>
          </div>
        </div>
        <div class="rmc-actions">
          <ElButton type="primary" size="small" :disabled="!formDirty" :loading="acting === 'settings'" @click="saveSettings">
            {{ t('settings.save') }}
          </ElButton>
        </div>
      </GlassPanel>

      <GlassPanel :title="t('jobs.title')">
        <JobList :jobs="shownJobs" :phase-text="phaseText" :cancellable="cancellable" @changed="refreshJobs">
          <template #result="{ job }">
            <span v-if="job.kind === 'install' && job.result" class="rmc-dim">
              {{ t('jobs.installed', { version: String(job.result.version ?? ''), path: String(job.result.path_win ?? '') }) }}
            </span>
            <span v-else-if="job.kind === 'update' && job.result" class="mono rmc-dim">
              {{ t('jobs.updated', { before: String(job.result.before ?? '–'), after: String(job.result.after ?? '–') }) }}
            </span>
            <span v-else-if="job.kind === 'service'" class="rmc-dim">{{ t('jobs.serviceDone') }}</span>
          </template>
        </JobList>
      </GlassPanel>
    </template>
  </div>
</template>

<style scoped>
.rmc {
  display: flex;
  flex-direction: column;
  gap: 14px;
  min-width: 0;
}
.rmc-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
}
.rmc-sub {
  margin: 4px 0 0;
  min-width: 0;
  font-size: 13px;
  color: var(--ink-2);
}
.rmc-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(380px, 1fr));
  gap: 14px;
  min-width: 0;
}
.rmc-lead {
  margin: 0 0 12px;
  color: var(--ink);
  line-height: 1.6;
}
.rmc-hint {
  margin: 8px 0 0;
  font-size: 12.5px;
  color: var(--ink-3);
  line-height: 1.5;
}
.rmc-facts {
  display: grid;
  grid-template-columns: max-content minmax(0, 1fr);
  gap: 8px 14px;
  margin: 0;
  font-size: 13px;
}
.rmc-facts dt {
  color: var(--ink-3);
}
.rmc-facts dd {
  margin: 0;
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
  min-width: 0;
  color: var(--ink);
}
.rmc-path,
.rmc-wrap {
  overflow-wrap: anywhere;
  min-width: 0;
}
.rmc-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-top: 14px;
}
.rmc-actions .el-button + .el-button {
  margin-left: 0;
}
.rmc-note {
  margin-top: 12px;
  padding: 10px 12px;
  border-radius: 10px;
  border: 1px solid var(--note-edge);
  background: var(--note-bg);
  color: var(--note-ink);
  font-size: 13px;
  line-height: 1.55;
}
.rmc-note.bad {
  margin-top: 0;
  color: color-mix(in srgb, var(--bad) 80%, var(--ink));
}
.rmc-steps {
  margin: 0;
  padding-left: 20px;
  font-size: 13px;
  line-height: 1.6;
  color: var(--ink-2);
}
.rmc-code {
  display: flex;
  flex-wrap: wrap;
  gap: 14px;
  margin-top: 14px;
  align-items: flex-start;
}
.rmc-qr {
  width: 168px;
  height: 168px;
  flex: none;
  border-radius: 8px;
  border: 1px solid var(--hairline);
}
.rmc-code-side {
  flex: 1 1 200px;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.rmc-code-text {
  padding: 8px 10px;
  border: 1px solid var(--hairline);
  border-radius: 8px;
  font-size: 12px;
  line-height: 1.5;
  color: var(--ink);
  overflow-wrap: anywhere;
  max-height: 120px;
  overflow: auto;
  user-select: all;
}
.rmc-code-meta {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8px;
}
.rmc-code-meta .el-button + .el-button {
  margin-left: 0;
}
.rmc-codes {
  margin-top: 14px;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.rmc-code-row {
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto auto;
  align-items: center;
  gap: 8px;
  font-size: 12.5px;
}
.rmc-ellipsis {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  color: var(--ink-2);
}
.rmc-label {
  font-size: 12.5px;
  color: var(--ink-3);
}
.rmc-dim {
  font-size: 12.5px;
  color: var(--ink-3);
}
.rmc-name {
  margin-right: 6px;
  color: var(--ink);
}
.rmc-form {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(260px, 1fr));
  gap: 12px 18px;
  align-items: center;
}
.rmc-field {
  display: flex;
  flex-direction: column;
  gap: 6px;
  min-width: 0;
}
.rmc-field-wide {
  grid-column: 1 / -1;
  max-width: 420px;
}
.rmc-switch {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 13px;
  color: var(--ink);
  min-width: 0;
}
</style>
