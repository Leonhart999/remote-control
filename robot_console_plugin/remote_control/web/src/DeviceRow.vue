<!-- One device (ui.rs `row`, `row_menu`, `sub_line`): its picture (what it is to this computer, a dot for its
     status), its name and what is going on, its buttons and the ··· menu. Double-click: control it. -->
<script setup lang="ts">
import { computed, nextTick, onUnmounted, ref, watch } from 'vue'
import { ElMessageBox } from 'element-plus'
import { RC } from './shared/sdk'
import RcBtn from './RcBtn.vue'
import { IC, useLobby, type Dev, type Session } from './lobby'

const props = defineProps<{ d: Dev; session: Session | null; first: boolean; last: boolean; atOwnRelay: boolean }>()
const L = useLobby()
const { t, s } = L

const online = computed(() => props.d.status === 'online')
const unreachable = computed(() => props.d.status === 'unreachable')
const asked = computed(() => props.d.ask === 'in')
const whyOpen = ref(false)
const menuOpen = ref(false)
const renaming = ref(false)
const newName = ref('')
const nameInput = ref<HTMLInputElement | null>(null)
const root = ref<HTMLElement | null>(null)

const picture = computed(() => (!props.d.listed ? 'temp' : props.d.auto ? 'mine' : 'trusted'))
const dot = computed(() => (props.session ? 'accent' : online.value ? 'ok' : unreachable.value ? 'warn' : 'gone'))
const lit = computed(() => {
  const h = s.highlight
  return !!h && h.id === props.d.id && s.now - h.at < 1100
})

/** The line under the name: text, colour, spinner (ui.rs `sub_line`) */
const sub = computed((): { text: string; tone: 'dim' | 'warn' | 'link'; busy: boolean } => {
  const d = props.d
  if (d.ask === 'in') return { text: t('sub.askIn'), tone: 'warn', busy: false }
  const ss = props.session
  if (ss) {
    if (ss.state === 'connecting') return { text: t('sub.connecting'), tone: 'dim', busy: true }
    if (ss.state === 'waiting') {
      const left = Math.max(0, 30 - Math.floor(s.now / 1000 - ss.since))
      return { text: left > 0 ? t('sub.waiting', { s: left }) : t('sub.waitingLong'), tone: 'dim', busy: true }
    }
    if (ss.state === 'connected') return { text: t('sub.controlling'), tone: 'link', busy: false }
    return { text: t('sub.paused'), tone: 'warn', busy: false }
  }
  if (d.ask === 'out') return { text: t('sub.waitAccept'), tone: 'dim', busy: true }
  const via = d.listed ? '' : d.met === 'code' ? t('sub.viaCode') : d.met === 'lan' ? t('sub.viaLan') : ''
  switch (d.status) {
    case 'online': {
      const way = ['', t('sub.direct'), t('sub.relay'), t('sub.public')][d.path] ?? ''
      return { text: t('sub.online', { ms: Math.max(1, d.rtt_ms).toFixed(0) }) + way + via, tone: 'dim', busy: false }
    }
    case 'checking': return { text: t('sub.connecting') + via, tone: 'dim', busy: true }
    case 'offline': return { text: t('sub.offline') + via, tone: 'dim', busy: false }
    case 'unreachable': return { text: t('sub.unreachable') + via, tone: 'warn', busy: false }
    default: return { text: t(`sub.refused.${d.refused && d.refused <= 5 ? d.refused : 1}`) + via, tone: 'warn', busy: false }
  }
})

const lang = computed(() => RC().i18n.locale.value)

function dblclick(e: MouseEvent) {
  if ((e.target as HTMLElement).closest('.rcl-row__acts')) return
  if (online.value && !L.hostOnly.value && !props.session && !asked.value && !renaming.value) void L.control(props.d)
}

function startRename() {
  menuOpen.value = false
  renaming.value = true
  newName.value = props.d.name
  void nextTick(() => {
    nameInput.value?.focus()
    nameInput.value?.select()
  })
}
function endRename(save: boolean) {
  if (!renaming.value) return
  renaming.value = false
  const name = newName.value.replace(/[\t\r\n]/g, ' ').trim()
  if (save && name && name !== props.d.name) void L.act('rename', props.d.id, name)
}

async function confirmRemove() {
  menuOpen.value = false
  try {
    await ElMessageBox.confirm(t('confirm.body'), t('confirm.title', { name: props.d.name }), {
      confirmButtonText: t('confirm.remove'), cancelButtonText: t('confirm.cancel'), type: 'warning',
      confirmButtonClass: 'el-button--danger', appendTo: document.body,
    })
  } catch {
    return
  }
  await L.remove(props.d)
}

function checkNetwork() {
  whyOpen.value = false
  L.jumpSettings('netcheck')
  void L.startCheck()
}

function outside(e: MouseEvent) {
  if (menuOpen.value && root.value && !(e.target as HTMLElement).closest('.rcl-menu, .rcl-row__more')) menuOpen.value = false
}
watch(menuOpen, (open) => {
  if (open) document.addEventListener('mousedown', outside)
  else document.removeEventListener('mousedown', outside)
})
onUnmounted(() => document.removeEventListener('mousedown', outside))
</script>

<template>
  <div ref="root" class="rcl-rowwrap" :class="{ 'rcl-rowwrap--first': first, 'rcl-rowwrap--last': last }">
    <div class="rcl-row" :class="{ 'rcl-row--asked': asked, 'rcl-row--lit': lit }" @dblclick="dblclick">
      <div class="rcl-avatar" :class="`rcl-avatar--${picture}`" aria-hidden="true">
        <span class="rcl-ic">{{ IC.DESKTOP }}</span>
        <span class="rcl-avatar__dot" :class="`rcl-dot--${dot}`" />
      </div>
      <div class="rcl-row__text">
        <input v-if="renaming" ref="nameInput" v-model="newName" class="rcl-field rcl-row__rename" maxlength="40"
               @keydown.enter.prevent="endRename(true)" @keydown.esc.prevent="endRename(false)" @blur="endRename(true)">
        <div v-else class="rcl-row__name">{{ d.name }}</div>
        <div class="rcl-row__sub" :class="`rcl-tone--${sub.tone}`">
          <span v-if="sub.busy" class="rcl-spin rcl-spin--small" aria-hidden="true" />
          <span class="rcl-ellipsis">{{ sub.text }}</span>
        </div>
      </div>
      <div class="rcl-row__acts">
        <template v-if="asked">
          <RcBtn look="ghost" :label="t('row.declineAria', { name: d.name })" @click="L.act('refuse', d.id)">{{ t('row.decline') }}</RcBtn>
          <RcBtn look="primary" :label="t('row.agreeAria', { name: d.name })" @click="L.remembered(d, 'agree')">{{ t('row.agree') }}</RcBtn>
        </template>
        <template v-else>
          <template v-if="!d.listed && d.ask === null">
            <RcBtn look="ghost" :icon="IC.ADD" :label="t('row.rememberAria', { name: d.name })"
                   @click="L.remembered(d, 'remember')">{{ t('row.remember') }}</RcBtn>
          </template>
          <template v-else-if="!d.listed && d.ask === 'out' && !session">
            <RcBtn look="ghost" :label="t('row.cancelRememberAria', { name: d.name })"
                   @click="L.act('cancel-remember', d.id)">{{ t('row.cancel') }}</RcBtn>
          </template>
          <RcBtn v-if="session && (session.state === 'connecting' || session.state === 'waiting')" look="ghost"
                 :label="t('row.cancelControlAria', { name: d.name })" @click="L.cancelControl(d)">{{ t('row.cancel') }}</RcBtn>
          <RcBtn v-else-if="!session && unreachable" look="ghost" :label="t('row.whyAria', { name: d.name })"
                 @click="whyOpen = !whyOpen">{{ t('row.why') }}</RcBtn>
          <RcBtn v-else-if="!session && !L.hostOnly.value" look="soft" :disabled="!online"
                 :label="t('row.controlAria', { name: d.name })" @click="L.control(d)">{{ t('row.control') }}</RcBtn>
        </template>
        <div class="rcl-row__menuwrap">
          <button type="button" class="rcl-iconbtn rcl-row__more" :aria-label="t('row.more', { name: d.name })"
                  :title="t('row.more', { name: d.name })" :aria-expanded="menuOpen" @click="menuOpen = !menuOpen">
            <span class="rcl-ic" aria-hidden="true">{{ IC.MORE }}</span>
          </button>
          <div v-if="menuOpen" class="rcl-menu" role="menu">
            <button v-if="!L.hostOnly.value" type="button" role="menuitem" class="rcl-menu__item" :disabled="!online"
                    @click="menuOpen = false; L.terminal(d, lang)">
              <span class="rcl-ic">{{ IC.TERM }}</span>{{ t('menu.terminal') }}
            </button>
            <template v-if="d.listed">
              <button type="button" role="menuitem" class="rcl-menu__item" @click="startRename">
                <span class="rcl-ic">{{ IC.RENAME }}</span>{{ t('menu.rename') }}
              </button>
              <div class="rcl-menu__sep" />
              <div class="rcl-menu__head">{{ t('menu.whenControlling') }}</div>
              <button v-for="opt in [true, false]" :key="String(opt)" type="button" role="menuitemradio"
                      class="rcl-menu__item" :aria-checked="d.auto === opt"
                      @click="menuOpen = false; L.setAuto(d, opt)">
                <span class="rcl-ic" />{{ opt ? t('devices.mine') : t('devices.trusted') }}
                <span class="rcl-menu__subtext">{{ opt ? t('menu.auto') : t('menu.ask') }}</span>
                <span v-if="d.auto === opt" class="rcl-ic rcl-menu__tick">{{ IC.CHECK }}</span>
              </button>
            </template>
            <div v-if="d.listed || !L.hostOnly.value" class="rcl-menu__sep" />
            <button type="button" role="menuitem" class="rcl-menu__item rcl-menu__item--danger" @click="confirmRemove">
              <span class="rcl-ic">{{ IC.DEL }}</span>{{ t('menu.remove') }}
            </button>
          </div>
        </div>
      </div>
    </div>
    <div v-if="whyOpen && unreachable" class="rcl-why">
      <p>{{ atOwnRelay ? t('row.whyOwn') : t('row.whyOther') }}</p>
      <div class="rcl-why__acts">
        <RcBtn @click="L.act('retry', d.id)">{{ t('row.retry') }}</RcBtn>
        <RcBtn look="primary" :icon="IC.BOLT" @click="checkNetwork">{{ t('row.checkNetwork') }}</RcBtn>
        <RcBtn @click="whyOpen = false; L.jumpSettings('relays')">{{ t('row.toSettings') }}</RcBtn>
      </div>
    </div>
  </div>
</template>
