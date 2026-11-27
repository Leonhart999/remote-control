<!-- Remote Control page. Until remote-control.exe is there: why it cannot be used here, or its installation.
     Then the lobby: the Remote Control window rebuilt in the console (Lobby.vue). -->
<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { ElButton } from 'element-plus'
import { RC } from './shared/sdk'
import { ACTIVE, makeKit, provideKit, type Job } from './shared/kit'
import { useJobs } from './shared/useJobs'
import JobList from './shared/JobList.vue'
import Lobby from './Lobby.vue'
import type { Status } from './types'

const kit = makeKit('remote_control')
provideKit(kit)
const { t } = kit
const { GlassPanel } = RC().ui
const { jobs, refresh: refreshJobs, onFinished } = useJobs(kit)

const status = ref<Status | null>(null)
const loadError = ref('')
const loading = ref(false)
const installing = ref(false)
const lobby = ref<InstanceType<typeof Lobby> | null>(null)

const ready = computed(() => !!status.value?.host.ok && !!status.value.exe.path)
const installJobs = computed(() => jobs.value.filter((j) => j.kind === 'install')
  .map((j) => ({ ...j, title: t('jobs.kind.install') })))
const installBusy = computed(() => installJobs.value.some((j) => ACTIVE.includes(j.state)))

async function load() {
  if (loading.value) return
  loading.value = true
  try {
    status.value = await kit.request<Status>('GET', '/status', undefined, 60000)
    loadError.value = ''
  } catch (e) {
    loadError.value = kit.errorText(e)
  } finally {
    loading.value = false
  }
}

async function install() {
  installing.value = true
  try {
    await kit.request('POST', '/install')
    await refreshJobs()
  } catch (e) {
    loadError.value = kit.errorText(e)
  } finally {
    installing.value = false
  }
}

const phaseText = (j: Job) => (j.phase ? t(`jobs.phase.${j.phase}`) : '')

onFinished((j) => {
  if (j.kind === 'install') void load()
  else lobby.value?.jobFinished(j)
})
const onJobs = () => void refreshJobs()
onMounted(() => {
  void load()
  window.addEventListener('rcl-jobs', onJobs)
})
onUnmounted(() => window.removeEventListener('rcl-jobs', onJobs))
</script>

<template>
  <div class="rc-page">
    <Lobby v-if="ready" ref="lobby" :kit="kit" />
    <template v-else>
      <GlassPanel v-if="status && !status.host.ok" :title="t('title')">
        <div class="rc-note">{{ t(`host.${status.host.reason}`) }}</div>
      </GlassPanel>
      <GlassPanel v-else-if="status" :title="t('install.title')">
        <p class="rc-lead">{{ t('install.lead') }}</p>
        <p v-if="status.exe.setting_invalid" class="rc-note">{{ t('install.settingInvalid') }}</p>
        <div class="rc-kv"><span>{{ t('install.folder') }}</span><span class="mono rc-path">{{ status.install_dir || '–' }}</span></div>
        <div class="rc-actions">
          <ElButton type="primary" :loading="installing || installBusy" :disabled="!status.install_dir" @click="install">
            {{ t('install.start') }}
          </ElButton>
          <ElButton :loading="loading" @click="load">{{ t('refresh') }}</ElButton>
        </div>
        <p class="rc-hint">{{ t('install.hint') }}</p>
        <p class="rc-hint">{{ t('install.elsewhere') }}</p>
      </GlassPanel>
      <div v-if="loadError" class="rc-note">{{ loadError }}</div>
      <JobList v-if="installJobs.length" :jobs="installJobs" :phase-text="phaseText" :cancellable="() => true"
               @changed="refreshJobs" />
    </template>
  </div>
</template>

<style scoped>
.rc-page { display: flex; flex-direction: column; gap: 14px; }
.rc-lead { margin: 0 0 12px; color: var(--ink); }
.rc-hint { margin: 8px 0 0; color: var(--ink-2); font-size: 12px; }
.rc-note {
  padding: 10px 12px; border-radius: 10px; border: 1px solid var(--note-edge); background: var(--note-bg);
  color: var(--note-ink); font-size: 13px;
}
.rc-kv { display: flex; gap: 12px; align-items: baseline; margin-bottom: 12px; font-size: 13px; color: var(--ink-2); }
.rc-path { color: var(--ink); overflow-wrap: anywhere; min-width: 0; }
.rc-actions { display: flex; gap: 8px; }
</style>
