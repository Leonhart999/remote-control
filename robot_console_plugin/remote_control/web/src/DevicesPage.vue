<!-- The devices page (ui.rs `devices`, `connect_field`, `banners`): copying this computer's connection code, a
     field for the other side's, the unused codes, what is going on now, then 我的电脑, 信任设备 and 临时设备. -->
<script setup lang="ts">
import { computed, ref } from 'vue'
import RcBtn from './RcBtn.vue'
import RcBanner from './RcBanner.vue'
import DeviceRow from './DeviceRow.vue'
import { CODE_RE, IC, useLobby, type Dev } from './lobby'

const L = useLobby()
const { t, s } = L

const paste = ref('')
const focused = ref(false)
const copiedAt = ref(0)
const copied = computed(() => s.now - copiedAt.value < 2000)
const snap = computed(() => s.snap)

function ago(sec: number) {
  if (sec < 60) return t('ago.now')
  if (sec < 3600) return t('ago.min', { n: Math.floor(sec / 60) })
  return t('ago.hr', { n: Math.floor(sec / 3600) })
}

async function copyCode() {
  if (await L.copyCode()) copiedAt.value = Date.now()
}

async function submit(text: string) {
  if (await L.submitCode(text)) paste.value = ''
}
function onPaste(e: ClipboardEvent) {
  const text = e.clipboardData?.getData('text') ?? ''
  // a code goes in as soon as it is pasted
  if (CODE_RE.test(text)) {
    e.preventDefault()
    paste.value = text.trim()
    void submit(text)
  }
}

function revoke(token: string) {
  void L.act('revoke', token)
  L.toast('info', t('devices.revoked'))
}

const kinds = computed(() => {
  const devs = snap.value?.devs ?? []
  return [
    { key: 'mine', title: t('devices.mine'), note: t('devices.mineNote'), devs: devs.filter((d) => d.listed && d.auto) },
    { key: 'trusted', title: t('devices.trusted'), note: t('devices.trustedNote'), devs: devs.filter((d) => d.listed && !d.auto) },
    { key: 'temp', title: t('devices.temp'), note: t('devices.tempNote'), devs: devs.filter((d) => !d.listed) },
  ].filter((k) => k.devs.length)
})
const atOwnRelay = computed(() => (snap.value?.relays ?? []).some((r) => r.state === 'home'))
const session = (d: Dev) => s.sessions[d.id] ?? null

const busyText = computed(() => {
  const b = s.busy
  if (!b) return ''
  if (b.kind === 'update') return t('banner.updating')
  return b.action === 'uninstall' ? t('banner.uninstalling') : t('banner.installing')
})
const suggest = computed(() => !!snap.value?.suggest && !snap.value?.hosting)
const other = computed(() => !!s.service?.other && !s.updateLater)

function installService(fromSuggest: boolean) {
  if (fromSuggest) void L.act('unsuggest')
  void L.service('install')
}
</script>

<template>
  <div class="rcl-page">
    <div class="rcl-pagehead">
      <h2 class="rcl-h1">{{ t('devices.title') }}</h2>
      <RcBtn v-if="copied" look="success" :icon="IC.CHECK" :tip="t('devices.codeTip')">{{ t('devices.copiedCode') }}</RcBtn>
      <RcBtn v-else :icon="IC.COPY" :disabled="!snap?.me" :tip="t('devices.codeTip')" @click="copyCode">
        {{ t('devices.copyCode') }}
      </RcBtn>
    </div>

    <label v-if="!L.hostOnly.value" class="rcl-connect" :class="{ 'rcl-connect--focus': focused }">
      <span class="rcl-ic rcl-connect__ic" aria-hidden="true">{{ IC.LINK }}</span>
      <input v-model="paste" class="rcl-connect__input" :placeholder="focused ? '' : t('devices.paste')"
             :aria-label="t('devices.paste')" spellcheck="false" autocomplete="off" @focus="focused = true"
             @blur="focused = false" @paste="onPaste" @keydown.enter.prevent="paste.trim() && submit(paste)">
      <RcBtn v-if="paste.trim()" look="soft" small @click="submit(paste)">{{ t('devices.add') }}</RcBtn>
    </label>

    <div v-if="snap?.codes.length" class="rcl-codes">
      <span class="rcl-codes__label">{{ t('devices.unusedCodes') }}</span>
      <span v-for="c in snap.codes" :key="c.token" class="rcl-chip">
        <span>{{ t('devices.copiedAgo', { age: ago(c.age_s) }) }}</span>
        <RcBtn look="ghost" small :label="t('devices.revokeAria', { age: ago(c.age_s) })" @click="revoke(c.token)">
          {{ t('devices.revoke') }}
        </RcBtn>
      </span>
    </div>

    <div class="rcl-banners">
      <RcBanner v-if="s.trouble" tint="blue" spin :text="t(`trouble.${s.trouble}`)" />
      <RcBanner v-if="busyText" tint="blue" spin :text="busyText" />
      <RcBanner v-if="snap?.hosting" tint="red" :icon="IC.DESKTOP" :text="t('banner.hosting', { name: snap.hosting.name })">
        <RcBtn look="danger" @click="L.act('disconnect')">{{ t('banner.disconnect') }}</RcBtn>
      </RcBanner>
      <RcBanner v-if="snap?.asking" tint="amber" :icon="IC.SHIELD" :text="t('banner.asking', { name: snap.asking })" />
      <RcBanner v-if="suggest" tint="blue" :icon="IC.SERVICE" :text="t('banner.suggest')">
        <RcBtn look="ghost" @click="L.act('unsuggest')">{{ t('banner.later') }}</RcBtn>
        <RcBtn look="primary" :icon="IC.SHIELD" :disabled="!!s.busy" @click="installService(true)">{{ t('banner.install') }}</RcBtn>
      </RcBanner>
      <RcBanner v-if="other" tint="blue" :icon="IC.SERVICE"
                :text="s.service?.missing ? t('banner.serviceMissing') : t('banner.serviceOther')">
        <RcBtn look="ghost" @click="s.updateLater = true">{{ t('banner.later') }}</RcBtn>
        <RcBtn look="primary" :icon="IC.SHIELD" :disabled="!!s.busy" @click="installService(false)">{{ t('banner.useThis') }}</RcBtn>
      </RcBanner>
    </div>

    <section v-for="k in kinds" :key="k.key" class="rcl-section">
      <div class="rcl-section__head"><b>{{ k.title }}</b><span>{{ k.note }}</span></div>
      <div class="rcl-group">
        <DeviceRow v-for="(d, i) in k.devs" :key="d.id" :d="d" :session="session(d)" :first="i === 0"
                   :last="i === k.devs.length - 1" :at-own-relay="atOwnRelay" />
      </div>
    </section>

    <div v-if="!kinds.length && snap?.me" class="rcl-empty">
      <span class="rcl-ic rcl-empty__ic" aria-hidden="true">{{ IC.DEVICES }}</span>
      <div>{{ t('devices.empty') }}</div>
      <div class="rcl-empty__hint">{{ L.hostOnly.value ? t('devices.emptyHintHostOnly') : t('devices.emptyHint') }}</div>
    </div>
  </div>
</template>
