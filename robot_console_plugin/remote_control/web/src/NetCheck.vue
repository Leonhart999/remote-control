<!-- The network check's report under its settings line (ui.rs `net_check_panel`): the verdict, cards for the
     problems with their fix buttons, the passed checks in one compact card, and the technical details. -->
<script setup lang="ts">
import { computed } from 'vue'
import RcBtn from './RcBtn.vue'
import { IC, useLobby, type FixAction, type Level, type Report } from './lobby'
import { copyText } from './types'

const props = defineProps<{ rep: Report; busy: boolean }>()
const L = useLobby()
const { t, nc } = L

const levelIcon: Record<Level, string> = { ok: IC.OK, warn: IC.WARN, err: IC.ERR, info: IC.INFO }
const expanded = computed(() => props.rep.items.filter((it) => it.level === 'err' || it.level === 'warn'
  || (it.level === 'info' && (it.guidance || it.actions.length))))
const compact = computed(() => props.rep.items.filter((it) => it.level === 'ok'
  || (it.level === 'info' && !it.guidance && !it.actions.length)))

const DIRECT = ['enable_public', 'enable_lan', 'enable_ipv6', 'allow_firewall', 'set_private']
const look = (a: FixAction) => (DIRECT.includes(a.kind) ? 'primary' : 'normal')
function icon(a: FixAction) {
  if (DIRECT.includes(a.kind)) return a.admin ? IC.SHIELD : undefined
  if (a.kind === 'copy') return IC.COPY
  if (a.kind === 'open_url' || a.kind === 'open_adapters' || a.kind === 'open_network_settings') return IC.LINK
  return undefined
}

async function copyReport() {
  await copyText(props.rep.text)
  L.toast('ok', t('toast.reportCopied'))
}
</script>

<template>
  <div class="rcl-nc">
    <div class="rcl-nc__verdict" :class="`rcl-lv--${rep.level}`">
      <span class="rcl-ic rcl-nc__vic" aria-hidden="true">{{ levelIcon[rep.level] }}</span>
      <div class="rcl-nc__vtext">
        <b>{{ rep.headline }}</b>
        <span v-if="rep.summary">{{ rep.summary }}</span>
      </div>
      <RcBtn look="ghost" :icon="IC.COPY" @click="copyReport">{{ t('settings.copyReport') }}</RcBtn>
    </div>

    <div v-for="(item, i) in expanded" :key="`${item.id}-${i}`" class="rcl-nc__card" :class="`rcl-lv--${item.level}`">
      <div class="rcl-nc__title">
        <span class="rcl-ic" aria-hidden="true">{{ levelIcon[item.level] }}</span><b>{{ item.title }}</b>
      </div>
      <div v-if="item.detail" class="rcl-nc__detail">{{ item.detail }}</div>
      <div v-if="item.guidance" class="rcl-nc__guide">{{ item.guidance }}</div>
      <div v-if="item.actions.length" class="rcl-nc__acts">
        <RcBtn v-for="(a, j) in item.actions" :key="j" :look="look(a)" :icon="icon(a)"
               :disabled="look(a) === 'primary' && busy" @click="L.doctorAction(a)">{{ L.label(a) }}</RcBtn>
      </div>
    </div>

    <div v-if="compact.length" class="rcl-nc__passed">
      <div v-for="(item, i) in compact" :key="`${item.id}-${i}`" class="rcl-nc__line">
        <span class="rcl-ic" :class="item.level === 'ok' ? 'rcl-ok-text' : 'rcl-link-text'" aria-hidden="true">
          {{ item.level === 'ok' ? IC.CHECK : IC.INFO }}</span>
        <span>{{ item.detail ? `${item.title}  ·  ${item.detail}` : item.title }}</span>
      </div>
    </div>

    <div class="rcl-nc__foot">
      <RcBtn look="ghost" @click="nc.showRaw = !nc.showRaw">{{ nc.showRaw ? t('settings.hideRaw') : t('settings.showRaw') }}</RcBtn>
      <span class="rcl-faint mono">{{ t('settings.took', { ms: rep.elapsed_ms }) }}</span>
    </div>
    <pre v-if="nc.showRaw && rep.raw_lines.length" class="rcl-nc__raw mono">{{ rep.raw_lines.join('\n') }}</pre>
  </div>
</template>
