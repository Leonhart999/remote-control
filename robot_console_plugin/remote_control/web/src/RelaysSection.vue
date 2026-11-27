<!-- 设置 → 自建中转 (ui.rs `relays`): the relays this computer owns, tried top to bottom, with their latency; a relay
     code pasted under them adds one; each can be set as primary or removed (with 撤回). -->
<script setup lang="ts">
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from 'vue'
import RcBtn from './RcBtn.vue'
import RcItem from './RcItem.vue'
import { IC, hostOf, useLobby } from './lobby'

defineProps<{ lit: boolean }>()
const L = useLobby()
const { t, s } = L

const PROBE_EVERY = 5000
const probes = ref<Record<string, number | null>>({})
const probing = ref(false)
const adding = ref(false)
const code = ref('')
const claiming = ref(false)
const field = ref<HTMLInputElement | null>(null)
let timer: ReturnType<typeof setTimeout> | null = null
let alive = true

const relays = computed(() => L.relays.value)
const urls = computed(() => relays.value.map((r) => r.url).join('\n'))

const STATE: Record<string, { key: string; dot: string }> = {
  home: { key: 'home', dot: 'ok' }, temp: { key: 'temp', dot: 'ok' }, fail: { key: 'fail', dot: 'warn' },
  idle: { key: 'idle', dot: 'gone' },
}
const state = (st: string) => STATE[st] ?? { key: 'other', dot: 'gone' }

function suffix(url: string, st: string): { text: string; tone: 'dim' | 'warn' } | null {
  if (!(url in probes.value)) return { text: t('settings.relayTesting'), tone: 'dim' }
  const ms = probes.value[url]
  if (ms == null) return st === 'fail' ? null : { text: t('settings.relayTimeout'), tone: 'warn' }
  return { text: t('settings.relayMs', { ms: Math.max(1, ms) }), tone: ms >= 200 ? 'warn' : 'dim' }
}

async function probe() {
  if (timer) clearTimeout(timer)
  timer = null
  if (!relays.value.length || document.visibilityState !== 'visible') {
    if (alive) timer = setTimeout(probe, PROBE_EVERY)
    return
  }
  probing.value = true
  try {
    probes.value = (await L.kit.request<{ results: Record<string, number | null> }>('GET', '/relays/probe')).results
  } catch {
    // keep the last results
  } finally {
    probing.value = false
    if (alive) timer = setTimeout(probe, PROBE_EVERY)
  }
}
watch(urls, () => {
  probes.value = {}
  void probe()
})

function primary(url: string, st: string) {
  const host = hostOf(url)
  void L.act('relay-use', url)
  L.toast('ok', (s.snap?.codes.length ?? 0) && st !== 'temp' ? t('toast.relayPrimaryVoid', { host })
    : t('toast.relayPrimary', { host }))
}

function startAdding() {
  adding.value = true
  void nextTick(() => field.value?.focus())
}
function cancelAdding() {
  adding.value = false
  code.value = ''
}
async function claim() {
  const text = code.value.replace(/[\t\r\n]/g, ' ').trim()
  if (!text || claiming.value) return
  claiming.value = true
  try {
    const url = await L.request('relay-claim', text)
    L.toast('ok', t('toast.relayAdded', { host: hostOf(url) }))
    cancelAdding()
  } catch (e) {
    L.toast('err', L.errText(e))
  } finally {
    claiming.value = false
    void L.poll()
  }
}

onMounted(probe)
onUnmounted(() => {
  alive = false
  if (timer) clearTimeout(timer)
})
</script>

<template>
  <section class="rcl-section">
    <div class="rcl-section__head">
      <b>{{ t('settings.relays') }}</b><span>{{ t('settings.relaysNote') }}</span>
      <button v-if="relays.length" type="button" class="rcl-iconbtn rcl-iconbtn--small rcl-section__right"
              :disabled="probing" :aria-label="t('settings.relayRetest')" :title="t('settings.relayRetest')" @click="probe">
        <span class="rcl-ic" aria-hidden="true">{{ IC.REFRESH }}</span>
      </button>
    </div>
    <div class="rcl-group" :class="{ 'rcl-group--lit': lit }">
      <RcItem v-for="(r, i) in relays" :key="r.url" :dot="state(r.state).dot" :title="hostOf(r.url)" mono
              :desc="t(`settings.relayState.${state(r.state).key}`)" :desc-tone="r.state === 'fail' ? 'warn' : 'dim'"
              :suffix="suffix(r.url, r.state)?.text" :suffix-tone="suffix(r.url, r.state)?.tone" :first="i === 0">
        <RcBtn v-if="i !== 0" look="ghost" :label="t('settings.relayPrimaryAria', { host: hostOf(r.url) })"
               :tip="t('settings.relayPrimaryTip')" @click="primary(r.url, r.state)">{{ t('settings.relayPrimary') }}</RcBtn>
        <button type="button" class="rcl-iconbtn rcl-iconbtn--danger" :aria-label="t('settings.relayRemove', { host: hostOf(r.url) })"
                :title="t('settings.relayRemove', { host: hostOf(r.url) })" @click="L.removeRelay(r.url, hostOf(r.url))">
          <span class="rcl-ic" aria-hidden="true">{{ IC.DEL }}</span>
        </button>
      </RcItem>
      <div v-if="adding" class="rcl-relayadd" :class="{ 'rcl-relayadd--first': !relays.length }">
        <span class="rcl-ic rcl-relayadd__ic" aria-hidden="true">{{ IC.SERVER }}</span>
        <div class="rcl-relayadd__body">
          <div class="rcl-relayadd__row">
            <input ref="field" v-model="code" class="rcl-field rcl-grow" :disabled="claiming" :placeholder="t('settings.relayPaste')"
                   :aria-label="t('settings.relayPaste')" spellcheck="false" autocomplete="off"
                   @keydown.enter.prevent="claim" @keydown.esc.prevent="cancelAdding">
            <RcBtn look="ghost" @click="cancelAdding">{{ t('settings.relayCancel') }}</RcBtn>
            <RcBtn v-if="claiming" disabled>{{ t('settings.relayAdding') }}</RcBtn>
            <RcBtn v-else look="primary" :disabled="!code.trim()" @click="claim">{{ t('settings.relayAddBtn') }}</RcBtn>
          </div>
          <div class="rcl-hint">{{ t('settings.relayHint') }}</div>
        </div>
      </div>
      <button v-else type="button" class="rcl-addline" :class="{ 'rcl-addline--first': !relays.length }" @click="startAdding">
        <span class="rcl-ic" aria-hidden="true">{{ IC.PLUS }}</span>{{ t('settings.relayAdd') }}
      </button>
    </div>
  </section>
</template>
