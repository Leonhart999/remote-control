<!-- The settings page (ui.rs `settings`): 本机, 网络与发现 with the network check, 自建中转, 后台服务, AI 集成, 关于. -->
<script setup lang="ts">
import { computed, nextTick, onMounted, reactive, ref, watch } from 'vue'
import { ElSwitch } from 'element-plus'
import RcBtn from './RcBtn.vue'
import RcItem from './RcItem.vue'
import NetCheck from './NetCheck.vue'
import RelaysSection from './RelaysSection.vue'
import { IC, useLobby, type Target } from './lobby'

const L = useLobby()
const { t, s, nc, upd, skill } = L
const snap = computed(() => s.snap)

// ------------------------------------------------ jumps from elsewhere (a highlighted card, scrolled to)
const selfCard = ref<HTMLElement | null>(null)
const netCard = ref<HTMLElement | null>(null)
const relayCard = ref<HTMLElement | null>(null)
const nameField = ref<HTMLInputElement | null>(null)
const lit = (target: Target) => !!s.jump && s.jump.target === target && s.now - s.jump.at < 1100

function applyJump() {
  const j = s.jump
  if (!j || Date.now() - j.at > 1000) return
  const el = { name: selfCard, netcheck: netCard, relays: relayCard }[j.target].value
  el?.scrollIntoView({ block: j.target === 'relays' ? 'center' : 'start', behavior: 'smooth' })
  if (j.target === 'name') nameField.value?.focus()
}
watch(() => s.jump?.at, () => nextTick(applyJump))

// ------------------------------------------------ device name
const name = ref('')
const editing = ref(false)
const savedAt = ref(0)
watch(() => snap.value?.set_name, (v) => {
  if (!editing.value) name.value = v ?? ''
}, { immediate: true })
function saveName() {
  editing.value = false
  const v = name.value.replace(/[\t\r\n]/g, ' ').trim()
  name.value = v
  if (v !== (snap.value?.set_name ?? '')) {
    void L.act('set-name', v)
    savedAt.value = Date.now()
  }
}

// ------------------------------------------------ switches: shown as changed until the snapshot catches up
const pending = reactive<Record<string, { v: boolean; at: number }>>({})
type Key = 'public' | 'lan' | 'boot' | 'lock' | 'awake'
function value(key: Key) {
  const p = pending[key]
  const cur = !!snap.value?.[key]
  if (p && p.v !== cur && Date.now() - p.at < 6000) return p.v
  return cur
}
function flip(key: Key, v: boolean) {
  pending[key] = { v, at: Date.now() }
  void L.act('set', key, v ? '1' : '0')
}

const languages = computed(() => [
  { p: 'auto', label: t('settings.langAuto') }, { p: 'zh', label: '简体中文' }, { p: 'en', label: 'English' },
])

// ------------------------------------------------ network check line
const checkDesc = computed(() => (nc.fixing ? t('settings.checkFixing', { what: nc.fixing })
  : nc.running ? t('settings.checkRunning') : t('settings.checkDesc')))

// ------------------------------------------------ background service (title and line under it)
const svc = computed(() => {
  const v = s.service
  const installed = !!v?.installed
  const running = !!snap.value?.service
  const k = (title: string, desc: string) => ({ title: t(`settings.svc.${title}`), desc: t(`settings.svc.${desc}`) })
  if (installed && running) {
    if (v?.missing) return k('runningMissing', 'runningMissingDesc')
    if (v?.other) return k('runningOther', 'useThisDesc')
    return k('running', 'runningDesc')
  }
  if (installed) {
    if (v?.missing) return k('installedMissing', 'installedMissingDesc')
    if (v?.other) return k('installedOther', 'useThisDesc')
    return k('installedStopped', 'installDesc')
  }
  return k('missing', 'installDesc')
})
const serviceBusy = computed(() => (s.busy?.kind === 'service' ? s.busy.action : null))
const switches = computed(() => [
  { key: 'boot' as Key, icon: IC.POWER, title: t('settings.boot'), desc: t('settings.bootDesc') },
  { key: 'lock' as Key, icon: IC.LOCK, title: t('settings.lock'), desc: t('settings.lockDesc') },
  { key: 'awake' as Key, icon: IC.BOLT, title: t('settings.awake'), desc: t('settings.awakeDesc') },
])

// ------------------------------------------------ AI skill and About
const skillDesc = computed(() => ({
  installed: t('settings.aiInstalled'), outdated: t('settings.aiOutdated'),
}[skill.state as string] ?? t('settings.aiNotInstalled')))

const aboutDesc = computed(() => {
  switch (upd.phase) {
    case 'checking': return t('settings.aboutChecking')
    case 'uptodate': return t('settings.aboutUpToDate')
    case 'available': return upd.note ? t('settings.aboutAvailableNote', { v: upd.version, note: upd.note })
      : t('settings.aboutAvailable', { v: upd.version })
    case 'updating': return t('settings.aboutUpdating', { v: upd.version })
    case 'error': return t('settings.aboutError', { e: upd.error })
    default: return t('settings.aboutIdle')
  }
})
watch(() => s.busy?.kind, (k) => {
  if (k === 'update') upd.phase = 'updating'
}, { immediate: true })

onMounted(() => {
  void L.loadSkill()
  void nextTick(applyJump)
})
</script>

<template>
  <div class="rcl-page">
    <div class="rcl-pagehead"><h2 class="rcl-h1">{{ t('settings.title') }}</h2></div>

    <section ref="selfCard" class="rcl-section">
      <div class="rcl-section__head"><b>{{ t('settings.thisDevice') }}</b></div>
      <div class="rcl-group" :class="{ 'rcl-group--lit': lit('name') }">
        <RcItem :icon="IC.RENAME" :title="t('settings.deviceName')" :desc="t('settings.deviceNameDesc')" first>
          <span v-if="s.now - savedAt < 1700" class="rcl-saved">{{ t('settings.saved') }}</span>
          <input ref="nameField" v-model="name" class="rcl-field rcl-field--name" maxlength="40" :placeholder="snap?.name"
                 :aria-label="t('settings.deviceName')" @focus="editing = true" @blur="saveName"
                 @keydown.enter.prevent="($event.target as HTMLInputElement).blur()">
        </RcItem>
        <RcItem :icon="IC.GLOBE" :title="t('settings.language')" :desc="t('settings.languageDesc')">
          <div class="rcl-seg" role="radiogroup" :aria-label="t('settings.language')">
            <RcBtn v-for="l in languages" :key="l.p" :look="snap?.language === l.p ? 'soft' : 'ghost'" role="radio"
                   :aria-checked="snap?.language === l.p"
                   @click="snap?.language !== l.p && L.act('set-language', l.p)">{{ l.label }}</RcBtn>
          </div>
        </RcItem>
      </div>
    </section>

    <section ref="netCard" class="rcl-section">
      <div class="rcl-section__head"><b>{{ t('settings.network') }}</b></div>
      <div class="rcl-group" :class="{ 'rcl-group--lit': lit('netcheck') }">
        <RcItem :icon="IC.GLOBE" :title="t('settings.public')" :desc="t('settings.publicDesc')" first>
          <ElSwitch :model-value="value('public')" :aria-label="t('settings.public')"
                    @update:model-value="(v: string | number | boolean) => flip('public', !!v)" />
        </RcItem>
        <RcItem :icon="IC.WIFI" :title="t('settings.lan')" :desc="t('settings.lanDesc')">
          <ElSwitch :model-value="value('lan')" :aria-label="t('settings.lan')"
                    @update:model-value="(v: string | number | boolean) => flip('lan', !!v)" />
        </RcItem>
        <RcItem :icon="IC.BOLT" :spin="nc.running || !!nc.fixing" :title="t('settings.check')" :desc="checkDesc">
          <RcBtn v-if="nc.fixing" disabled>{{ t('settings.btnFixing') }}</RcBtn>
          <RcBtn v-else-if="nc.running" disabled>{{ t('settings.btnChecking') }}</RcBtn>
          <RcBtn v-else-if="nc.report" :icon="IC.REFRESH" @click="L.startCheck()">{{ t('settings.retest') }}</RcBtn>
          <RcBtn v-else look="primary" @click="L.startCheck()">{{ t('settings.run') }}</RcBtn>
        </RcItem>
        <NetCheck v-if="nc.report" :rep="nc.report" :busy="nc.running || !!nc.fixing" />
        <div v-else-if="nc.error && !nc.running" class="rcl-nc"><div class="rcl-warn-text">{{ nc.error }}</div></div>
      </div>
    </section>

    <div ref="relayCard"><RelaysSection :lit="lit('relays')" /></div>

    <section class="rcl-section">
      <div class="rcl-section__head"><b>{{ t('settings.service') }}</b></div>
      <div class="rcl-group">
        <RcItem :icon="IC.SERVICE" :title="svc.title" :desc="svc.desc" first>
          <RcBtn v-if="serviceBusy" disabled>{{ serviceBusy === 'uninstall' ? t('settings.uninstalling') : t('settings.installing') }}</RcBtn>
          <RcBtn v-else-if="!s.service?.installed" look="primary" :icon="IC.SHIELD" @click="L.service('install')">
            {{ t('settings.install') }}</RcBtn>
          <template v-else>
            <RcBtn :icon="IC.SHIELD" @click="L.service('uninstall')">{{ t('settings.uninstall') }}</RcBtn>
            <RcBtn v-if="s.service.other" look="primary" :icon="IC.SHIELD" @click="L.service('install')">
              {{ t('settings.useThis') }}</RcBtn>
          </template>
        </RcItem>
        <RcItem v-for="sw in switches" :key="sw.key" :icon="sw.icon" :title="sw.title"
                :desc="snap?.service ? sw.desc : t('settings.needService')" :disabled="!snap?.service">
          <ElSwitch :model-value="snap?.service ? value(sw.key) : false" :disabled="!snap?.service" :aria-label="sw.title"
                    @update:model-value="(v: string | number | boolean) => flip(sw.key, !!v)" />
        </RcItem>
      </div>
    </section>

    <section v-if="!L.hostOnly.value" class="rcl-section">
      <div class="rcl-section__head"><b>{{ t('settings.ai') }}</b></div>
      <div class="rcl-group">
        <RcItem :icon="IC.BOT" :title="t('settings.aiItem')" :desc="skillDesc" first>
          <RcBtn v-if="skill.state === 'not_installed'" @click="L.changeSkill('install')">{{ t('settings.install') }}</RcBtn>
          <template v-else-if="skill.state">
            <RcBtn v-if="skill.state === 'outdated'" look="primary" @click="L.changeSkill('update')">{{ t('settings.update') }}</RcBtn>
            <RcBtn @click="L.changeSkill('uninstall')">{{ t('settings.uninstall') }}</RcBtn>
          </template>
        </RcItem>
      </div>
    </section>

    <section class="rcl-section">
      <div class="rcl-section__head"><b>{{ t('settings.about') }}</b></div>
      <div class="rcl-group">
        <RcItem :icon="IC.INFO" :title="`Remote Control v${s.version ?? '–'}`" :desc="aboutDesc" first>
          <RcBtn v-if="upd.phase === 'idle'" @click="L.checkUpdate()">{{ t('settings.checkUpdate') }}</RcBtn>
          <RcBtn v-else-if="upd.phase === 'checking'" disabled>{{ t('settings.checkingUpdate') }}</RcBtn>
          <RcBtn v-else-if="upd.phase === 'uptodate'" @click="L.checkUpdate()">{{ t('settings.checkAgain') }}</RcBtn>
          <template v-else-if="upd.phase === 'available'">
            <RcBtn look="primary" @click="L.updateNow()">{{ t('settings.updateNow') }}</RcBtn>
            <RcBtn @click="L.checkUpdate()">{{ t('settings.recheck') }}</RcBtn>
          </template>
          <RcBtn v-else-if="upd.phase === 'updating'" disabled>{{ t('settings.updatingBtn') }}</RcBtn>
          <RcBtn v-else @click="L.checkUpdate()">{{ t('settings.retry') }}</RcBtn>
        </RcItem>
      </div>
    </section>
  </div>
</template>
