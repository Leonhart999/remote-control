<!-- The lobby (ui.rs `App::ui` and `left`): this computer and the page switch on the left, a page on the right,
     toasts at the top of the page. The look follows the console (glass surfaces, its colour tokens and fonts); the
     layout, texts and behaviour follow the Remote Control window. -->
<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import DevicesPage from './DevicesPage.vue'
import SettingsPage from './SettingsPage.vue'
import { IC, createLobby, provideLobby, shortHost } from './lobby'
import type { Job, Kit } from './shared/kit'

const props = defineProps<{ kit: Kit }>()
const L = createLobby(props.kit)
provideLobby(L)
const { t, s } = L
defineExpose({ jobFinished: (j: Job) => L.jobFinished(j) })

const hovered = ref<number | null>(null)
const content = ref<HTMLElement | null>(null)
let tick: ReturnType<typeof setInterval> | null = null

const me = computed(() => {
  const snap = s.snap
  if (!snap?.me) return { dot: 'gone', text: t('me.starting') }
  return { dot: 'ok', text: snap.host_only ? t('me.hostOnly') : t('me.online') }
})
const RELAY_STATE: Record<string, string> = { home: 'ok', temp: 'ok', fail: 'warn' }
const relayState = (st: string) => (['home', 'temp', 'fail', 'idle'].includes(st) ? st : 'other')

const typing = () => {
  const el = document.activeElement as HTMLElement | null
  return !!el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.isContentEditable)
}
/** Ctrl+V with no text field focused: a connection code goes in (ui.rs `paste_anywhere`) */
function onPaste(e: ClipboardEvent) {
  if (typing() || L.hostOnly.value || !content.value?.isConnected) return
  const text = e.clipboardData?.getData('text') ?? ''
  if (text.trim()) {
    e.preventDefault()
    void L.submitCode(text)
  }
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape' && !typing() && s.page === 'settings' && !document.querySelector('.el-overlay')) L.setPage('devices')
}

function setPage(page: 'devices' | 'settings') {
  L.setPage(page)
  content.value?.scrollTo({ top: 0 })
}

onMounted(() => {
  void L.start()
  document.addEventListener('paste', onPaste)
  document.addEventListener('keydown', onKey)
  tick = setInterval(() => {
    s.now = Date.now()
    L.tickToasts(0.1, hovered.value)
  }, 100)
})
onUnmounted(() => {
  L.stop()
  document.removeEventListener('paste', onPaste)
  document.removeEventListener('keydown', onKey)
  if (tick) clearInterval(tick)
})
</script>

<template>
  <div class="rcl">
    <aside class="rcl-pane">
      <button type="button" class="rcl-me" :aria-label="t('me.nameAria')" :title="t('me.nameTip')"
              @click="L.jumpSettings('name')">
        <span class="rcl-me__av" aria-hidden="true"><span class="rcl-ic">{{ IC.DESKTOP }}</span></span>
        <span class="rcl-me__text">
          <span class="rcl-me__name">{{ s.snap?.name || '…' }}</span>
          <span class="rcl-me__state"><span class="rcl-dot" :class="`rcl-dot--${me.dot}`" />{{ me.text }}</span>
        </span>
      </button>
      <nav class="rcl-nav">
        <button type="button" class="rcl-nav__item" :class="{ 'rcl-nav__item--on': s.page === 'devices' }"
                :aria-current="s.page === 'devices' ? 'page' : undefined" @click="setPage('devices')">
          <span class="rcl-ic" aria-hidden="true">{{ IC.DEVICES }}</span>{{ t('nav.devices') }}
          <span class="rcl-nav__count mono">{{ s.snap?.devs.length ?? 0 }}</span>
        </button>
        <button type="button" class="rcl-nav__item" :class="{ 'rcl-nav__item--on': s.page === 'settings' }"
                :aria-current="s.page === 'settings' ? 'page' : undefined" @click="setPage('settings')">
          <span class="rcl-ic" aria-hidden="true">{{ IC.GEAR }}</span>{{ t('nav.settings') }}
        </button>
      </nav>
      <button v-if="L.relays.value.length" type="button" class="rcl-relaycard" :aria-label="t('relayCard.tip')"
              :title="t('relayCard.tip')" @click="L.jumpSettings('relays')">
        <span class="rcl-relaycard__head"><span>{{ t('relayCard.title') }}</span><span class="rcl-relaycard__manage">{{
          t('relayCard.manage') }}</span></span>
        <span v-for="r in L.relays.value" :key="r.url" class="rcl-relaycard__row">
          <span class="rcl-dot" :class="`rcl-dot--${RELAY_STATE[r.state] ?? 'gone'}`" />
          <span class="rcl-ellipsis">{{ shortHost(r.url) }}</span>
          <span class="rcl-relaycard__state">{{ t(`relayCard.state.${relayState(r.state)}`) }}</span>
        </span>
      </button>
    </aside>

    <main ref="content" class="rcl-content">
      <div v-if="s.error && !s.loaded" class="rcl-loaderr">{{ s.error }}</div>
      <Transition name="rcl-fade" mode="out-in">
        <DevicesPage v-if="s.page === 'devices'" key="devices" />
        <SettingsPage v-else key="settings" />
      </Transition>
    </main>

    <div class="rcl-toasts" aria-live="polite">
      <TransitionGroup name="rcl-toast">
        <div v-for="x in s.toasts.filter((y) => !y.closing)" :key="x.id" class="rcl-toast"
             @mouseenter="hovered = x.id" @mouseleave="hovered = null">
          <span class="rcl-ic" :class="`rcl-tone-ic--${x.tone}`" aria-hidden="true">{{
            { ok: IC.OK, info: IC.INFO, warn: IC.WARN, err: IC.ERR }[x.tone] }}</span>
          <span class="rcl-toast__text">{{ x.text }}</span>
          <button v-if="x.undo" type="button" class="rcl-toast__undo" @click="L.undoToast(x)">{{ t('toast.undo') }}</button>
          <button type="button" class="rcl-iconbtn rcl-iconbtn--small" :aria-label="t('toast.close')" :title="t('toast.close')"
                  @click="L.closeToast(x)"><span class="rcl-ic" aria-hidden="true">{{ IC.CLOSE }}</span></button>
        </div>
      </TransitionGroup>
    </div>
  </div>
</template>

<style>
/* All classes carry the rcl- prefix; colours come from the console's tokens (light and dark). */
.rcl {
  --rcl-card: rgba(var(--tint-rgb), 0.045);
  --rcl-veil: rgba(var(--tint-rgb), 0.07);
  --rcl-veil-2: rgba(var(--tint-rgb), 0.11);
  --rcl-link: color-mix(in srgb, var(--accent) 78%, var(--ink));
  --rcl-trusted: var(--accent-2);
  --rcl-warn-ink: color-mix(in srgb, var(--warn) 75%, var(--deepen));
  --rcl-bad-ink: color-mix(in srgb, var(--bad) 80%, var(--deepen));
  position: relative;
  display: grid;
  grid-template-columns: 236px minmax(0, 1fr);
  height: calc(100vh - 152px);
  min-height: 520px;
  border: 1px solid var(--glass-edge);
  border-radius: var(--radius);
  background: var(--glass);
  backdrop-filter: var(--blur);
  box-shadow: var(--shadow);
  overflow: hidden;
  font-family: var(--font-ui);
  color: var(--ink);
  font-size: 14px;
}
.rcl-ic {
  font-family: 'Segoe Fluent Icons', 'Segoe MDL2 Assets';
  font-style: normal;
  font-weight: normal;
  line-height: 1;
  display: inline-flex;
  align-items: center;
  justify-content: center;
}
.rcl .mono { font-family: var(--font-mono); font-variant-numeric: tabular-nums; }
.rcl-ellipsis { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.rcl-faint { color: var(--ink-3); font-size: 12px; }
.rcl-hint { color: var(--ink-2); font-size: 12px; }
.rcl-warn-text { color: var(--rcl-warn-ink); }
.rcl-ok-text { color: var(--ok); }
.rcl-link-text { color: var(--rcl-link); }

/* ---------------- side pane */
.rcl-pane {
  display: flex;
  flex-direction: column;
  gap: 2px;
  padding: 10px 12px 14px;
  background: rgba(var(--tint-rgb), 0.035);
  border-right: 1px solid var(--hairline);
  min-height: 0;
}
.rcl-me {
  display: flex; align-items: center; gap: 12px; height: 58px; padding: 0 8px; margin-bottom: 10px;
  border: 0; border-radius: 8px; background: transparent; color: inherit; cursor: pointer; text-align: left;
  font: inherit; transition: background 0.14s;
}
.rcl-me:hover { background: var(--rcl-veil); }
.rcl-me__av {
  flex: none; width: 40px; height: 40px; border-radius: 10px; display: grid; place-items: center;
  background: rgba(var(--accent-rgb), 0.16); color: var(--rcl-link); font-size: 20px;
}
.rcl-me__text { display: flex; flex-direction: column; gap: 3px; min-width: 0; }
.rcl-me__name { font-size: 16px; font-weight: 700; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.rcl-me__state { display: flex; align-items: center; gap: 6px; font-size: 12px; color: var(--ink-2); }
.rcl-nav { display: flex; flex-direction: column; gap: 2px; }
.rcl-nav__item {
  position: relative; display: flex; align-items: center; gap: 12px; height: 36px; padding: 0 12px 0 12px;
  border: 0; border-radius: 6px; background: transparent; color: var(--ink); font: inherit; font-size: 14px;
  cursor: pointer; text-align: left; transition: background 0.14s;
}
.rcl-nav__item .rcl-ic { width: 16px; font-size: 16px; color: var(--ink-2); }
.rcl-nav__item:hover { background: var(--rcl-veil); }
.rcl-nav__item--on { background: var(--rcl-veil-2); }
.rcl-nav__item--on .rcl-ic { color: var(--ink); }
.rcl-nav__item--on::before {
  content: ''; position: absolute; left: 0; top: 50%; width: 3px; height: 16px; margin-top: -8px;
  border-radius: 2px; background: var(--accent);
}
.rcl-nav__count { margin-left: auto; font-size: 12px; color: var(--ink-2); }
.rcl-relaycard {
  margin-top: auto; display: flex; flex-direction: column; gap: 0; padding: 8px 0 8px;
  border: 0; border-radius: 8px; background: transparent; color: inherit; font: inherit; cursor: pointer;
  text-align: left; transition: background 0.14s;
}
.rcl-relaycard:hover { background: var(--rcl-veil); }
.rcl-relaycard__head { display: flex; justify-content: space-between; padding: 0 8px 4px; font-size: 12px; color: var(--ink-2); }
.rcl-relaycard__manage { font-size: 11px; color: var(--rcl-link); opacity: 0; transition: opacity 0.14s; }
.rcl-relaycard:hover .rcl-relaycard__manage { opacity: 1; }
.rcl-relaycard__row { display: flex; align-items: center; gap: 8px; height: 22px; padding: 0 8px; font-size: 12px; }
.rcl-relaycard__row .rcl-dot { margin-left: 4px; }
.rcl-relaycard__state { margin-left: auto; color: var(--ink-2); white-space: nowrap; }

/* ---------------- dots and spinners */
.rcl-dot { flex: none; width: 7px; height: 7px; border-radius: 50%; background: var(--idle); display: inline-block; }
.rcl-dot--ok { background: var(--ok); }
.rcl-dot--warn { background: var(--warn); }
.rcl-dot--accent { background: var(--accent); }
.rcl-dot--gone { background: var(--idle); opacity: 0.7; }
.rcl-spin {
  display: inline-block; width: 14px; height: 14px; border-radius: 50%; flex: none;
  border: 2px solid rgba(var(--tint-rgb), 0.15); border-top-color: var(--accent);
  animation: rcl-spin 0.8s linear infinite;
}
.rcl-spin--small { width: 10px; height: 10px; border-width: 1.5px; }
@keyframes rcl-spin { to { transform: rotate(360deg); } }

/* ---------------- content */
.rcl-content { position: relative; min-width: 0; overflow-y: auto; padding: 21px 27px 16px; scrollbar-width: thin; }
.rcl-page { display: flex; flex-direction: column; gap: 0; max-width: 1100px; }
.rcl-pagehead { display: flex; align-items: center; justify-content: space-between; gap: 12px; min-height: 32px; margin-bottom: 14px; }
.rcl-h1 { margin: 0; font-size: 22px; font-weight: 700; letter-spacing: 0.01em; }
.rcl-loaderr { margin-bottom: 12px; color: var(--rcl-bad-ink); font-size: 13px; }
.rcl-section { margin-bottom: 12px; }
.rcl-section__head { display: flex; align-items: center; gap: 8px; padding: 0 4px 8px; min-height: 22px; }
.rcl-section__head b { font-size: 13px; font-weight: 700; }
.rcl-section__head span { font-size: 12px; color: var(--ink-2); }
.rcl-section__right { margin-left: auto; }
.rcl-group {
  border: 1px solid var(--hairline); border-radius: 10px; background: var(--rcl-card); overflow: visible;
  transition: background 0.6s, box-shadow 0.6s;
}
.rcl-group--lit { background: rgba(var(--accent-rgb), 0.10); box-shadow: 0 0 0 1.5px rgba(var(--accent-rgb), 0.55); transition: none; }

/* ---------------- buttons */
.rcl-btn {
  display: inline-flex; align-items: center; justify-content: center; gap: 6px; height: 32px; padding: 0 12px;
  border: 1px solid rgba(var(--tint-rgb), 0.10); border-radius: 6px; background: var(--rcl-veil);
  color: var(--ink); font: inherit; font-size: 14px; white-space: nowrap; cursor: pointer; flex: none;
  transition: background 0.12s, border-color 0.12s, color 0.12s;
}
.rcl-btn:hover:not(:disabled) { background: var(--rcl-veil-2); border-color: rgba(var(--tint-rgb), 0.18); }
.rcl-btn:active:not(:disabled) { transform: scale(0.985); }
.rcl-btn:disabled { cursor: default; opacity: 0.45; }
.rcl-btn:focus-visible, .rcl-iconbtn:focus-visible, .rcl-nav__item:focus-visible, .rcl-me:focus-visible,
.rcl-menu__item:focus-visible, .rcl-addline:focus-visible, .rcl-relaycard:focus-visible {
  outline: 2px solid var(--accent); outline-offset: 1px;
}
.rcl-btn__ic { font-size: 14px; }
.rcl-btn--small { height: 22px; padding: 0 8px; border-radius: 11px; font-size: 12px; }
.rcl-btn--small .rcl-btn__ic { font-size: 12px; }
.rcl-btn--primary { background: var(--accent-grad); border-color: transparent; color: #fff; }
.rcl-btn--primary:hover:not(:disabled) { background: var(--accent-grad); border-color: transparent; filter: brightness(1.08); }
.rcl-btn--soft { background: rgba(var(--accent-rgb), 0.16); border-color: transparent; color: var(--rcl-link); }
.rcl-btn--soft:hover:not(:disabled) { background: rgba(var(--accent-rgb), 0.26); border-color: transparent; }
.rcl-btn--soft:disabled { background: var(--rcl-veil); color: var(--ink-2); opacity: 1; }
.rcl-btn--ghost { background: transparent; border-color: transparent; color: var(--ink-2); }
.rcl-btn--ghost:hover:not(:disabled) { background: var(--rcl-veil); border-color: transparent; color: var(--ink); }
.rcl-btn--danger { background: color-mix(in srgb, var(--bad) 16%, transparent); border-color: transparent; color: var(--rcl-bad-ink); }
.rcl-btn--danger:hover:not(:disabled) { background: color-mix(in srgb, var(--bad) 26%, transparent); border-color: transparent; }
.rcl-btn--success { background: color-mix(in srgb, var(--ok) 12%, transparent); border-color: color-mix(in srgb, var(--ok) 30%, transparent); color: var(--ok); cursor: default; }
.rcl-btn--link { background: transparent; border-color: transparent; color: var(--rcl-link); }
.rcl-iconbtn {
  display: inline-grid; place-items: center; width: 32px; height: 32px; flex: none; border: 0; border-radius: 6px;
  background: transparent; color: var(--ink-2); font-size: 16px; cursor: pointer; transition: background 0.12s, color 0.12s;
}
.rcl-iconbtn:hover:not(:disabled) { background: var(--rcl-veil); color: var(--ink); }
.rcl-iconbtn:disabled { opacity: 0.45; cursor: default; }
.rcl-iconbtn--small { width: 24px; height: 24px; font-size: 11px; }
.rcl-iconbtn--danger:hover:not(:disabled) { background: color-mix(in srgb, var(--bad) 16%, transparent); color: var(--rcl-bad-ink); }

/* ---------------- fields */
.rcl-field {
  height: 32px; padding: 0 10px; border: 1px solid rgba(var(--tint-rgb), 0.14); border-radius: 6px;
  background: rgba(var(--tint-rgb), 0.04); color: var(--ink); font: inherit; font-size: 14px; outline: none; min-width: 0;
}
.rcl-field::placeholder { color: var(--ink-3); }
.rcl-field:focus { border-color: var(--accent); box-shadow: 0 0 0 3px rgba(var(--accent-rgb), 0.16); }
.rcl-field--name { width: 170px; }
.rcl-grow { flex: 1; }
.rcl-connect {
  display: flex; align-items: center; gap: 10px; height: 42px; padding: 0 6px 0 14px; margin-bottom: 8px;
  border: 1px solid rgba(var(--tint-rgb), 0.12); border-radius: 8px; background: rgba(var(--tint-rgb), 0.04);
  cursor: text; transition: border-color 0.14s, box-shadow 0.14s;
}
.rcl-connect--focus { border-color: var(--accent); box-shadow: 0 0 0 3px rgba(var(--accent-rgb), 0.16); }
.rcl-connect__ic { font-size: 16px; color: var(--ink-2); }
.rcl-connect--focus .rcl-connect__ic { color: var(--rcl-link); }
.rcl-connect__input { flex: 1; min-width: 60px; height: 100%; border: 0; outline: none; background: transparent; color: var(--ink); font: inherit; font-size: 14px; }
.rcl-connect__input::placeholder { color: var(--ink-3); }

/* ---------------- codes */
.rcl-codes { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; margin-bottom: 6px; }
.rcl-codes__label { font-size: 12px; color: var(--ink-2); }
.rcl-chip { display: inline-flex; align-items: center; gap: 4px; height: 26px; padding: 0 2px 0 10px; border-radius: 13px; background: var(--rcl-veil); font-size: 12px; }

/* ---------------- banners */
.rcl-banners { display: flex; flex-direction: column; gap: 10px; margin: 6px 0 14px; }
.rcl-banners:empty { display: none; }
.rcl-banner {
  display: flex; align-items: center; gap: 12px; min-height: 48px; padding: 8px 9px 8px 14px; border-radius: 8px;
  border: 1px solid; font-size: 14px; animation: rcl-in 0.22s ease-out;
}
.rcl-banner__lead { flex: none; width: 18px; display: grid; place-items: center; font-size: 18px; }
.rcl-banner__text { flex: 1; min-width: 0; overflow-wrap: anywhere; }
.rcl-banner__acts { display: flex; gap: 6px; flex: none; }
.rcl-banner--blue { background: rgba(var(--accent-rgb), 0.10); border-color: rgba(var(--accent-rgb), 0.26); }
.rcl-banner--blue .rcl-banner__lead { color: var(--rcl-link); }
.rcl-banner--red { background: color-mix(in srgb, var(--bad) 12%, transparent); border-color: color-mix(in srgb, var(--bad) 26%, transparent); }
.rcl-banner--red .rcl-banner__lead { color: var(--rcl-bad-ink); }
.rcl-banner--amber { background: var(--note-bg); border-color: var(--note-edge); color: var(--note-ink); }
@keyframes rcl-in { from { opacity: 0; transform: translateY(-4px); } }

/* ---------------- device rows */
.rcl-rowwrap + .rcl-rowwrap .rcl-row::before {
  content: ''; position: absolute; top: 0; left: 62px; right: 0; border-top: 1px solid var(--hairline);
}
.rcl-row {
  position: relative; display: flex; align-items: center; gap: 12px; height: 62px; padding: 0 10px 0 14px;
  transition: background 0.12s; cursor: default;
}
.rcl-rowwrap--first .rcl-row { border-top-left-radius: 10px; border-top-right-radius: 10px; }
.rcl-rowwrap--last .rcl-row { border-bottom-left-radius: 10px; border-bottom-right-radius: 10px; }
.rcl-row:hover { background: rgba(var(--tint-rgb), 0.04); }
.rcl-row--lit { animation: rcl-lit 1.1s ease-out; }
@keyframes rcl-lit { from { background: rgba(var(--accent-rgb), 0.22); } to { background: transparent; } }
.rcl-row--asked { background: color-mix(in srgb, var(--warn) 8%, transparent); }
.rcl-row--asked::after { content: ''; position: absolute; left: 0; top: 10px; bottom: 10px; width: 3px; border-radius: 2px; background: var(--warn); }
.rcl-avatar { position: relative; flex: none; width: 36px; height: 36px; border-radius: 9px; display: grid; place-items: center; font-size: 18px; }
.rcl-avatar--temp { background: var(--rcl-veil-2); color: var(--ink-2); }
.rcl-avatar--mine { background: rgba(var(--accent-rgb), 0.16); color: var(--rcl-link); }
.rcl-avatar--trusted { background: color-mix(in srgb, var(--rcl-trusted) 16%, transparent); color: color-mix(in srgb, var(--rcl-trusted) 70%, var(--ink)); }
.rcl-avatar__dot { position: absolute; right: -3px; bottom: -3px; width: 8px; height: 8px; border-radius: 50%; box-shadow: 0 0 0 2px var(--card-solid); }
.rcl-row__text { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 1px; }
.rcl-row__name { font-size: 15px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.rcl-row__rename { width: 220px; max-width: 100%; height: 26px; margin: -3px 0 -2px -8px; font-size: 15px; }
.rcl-row__sub { display: flex; align-items: center; gap: 7px; font-size: 12px; min-width: 0; }
.rcl-tone--dim { color: var(--ink-2); }
.rcl-tone--warn { color: var(--rcl-warn-ink); }
.rcl-tone--link { color: var(--rcl-link); }
.rcl-row__acts { display: flex; align-items: center; gap: 6px; flex: none; }
.rcl-row__menuwrap { position: relative; }
.rcl-menu {
  position: absolute; right: 0; top: calc(100% + 4px); z-index: 30; width: 236px; padding: 4px;
  border: 1px solid var(--glass-edge); border-radius: 8px; background: var(--glass-strong); backdrop-filter: var(--blur);
  box-shadow: 0 10px 30px rgba(var(--shade-rgb), 0.35); animation: rcl-in 0.12s ease-out;
}
.rcl-menu__item {
  display: flex; align-items: center; gap: 10px; width: 100%; height: 34px; padding: 0 10px 0 8px;
  border: 0; border-radius: 6px; background: transparent; color: var(--ink); font: inherit; font-size: 14px;
  text-align: left; cursor: pointer;
}
.rcl-menu__item .rcl-ic { width: 20px; font-size: 14px; color: var(--ink-2); }
.rcl-menu__item:hover:not(:disabled) { background: var(--rcl-veil); }
.rcl-menu__item:disabled { color: var(--ink-3); cursor: default; }
.rcl-menu__item--danger, .rcl-menu__item--danger .rcl-ic { color: var(--rcl-bad-ink); }
.rcl-menu__item--danger:hover { background: color-mix(in srgb, var(--bad) 14%, transparent) !important; }
.rcl-menu__subtext { font-size: 12px; color: var(--ink-2); }
.rcl-menu__tick { margin-left: auto; color: var(--rcl-link) !important; font-size: 12px !important; }
.rcl-menu__sep { margin: 4px 6px; border-top: 1px solid var(--hairline); }
.rcl-menu__head { padding: 6px 10px 2px; font-size: 12px; color: var(--ink-2); }
.rcl-why { padding: 0 14px 14px 62px; display: flex; flex-direction: column; gap: 8px; }
.rcl-why p { margin: 0; font-size: 13px; color: var(--ink-2); }
.rcl-why__acts { display: flex; gap: 6px; flex-wrap: wrap; }
.rcl-empty { display: flex; flex-direction: column; align-items: center; gap: 4px; margin-top: 56px; text-align: center; }
.rcl-empty__ic { font-size: 40px; color: var(--ink-3); margin-bottom: 4px; }
.rcl-empty__hint { font-size: 12px; color: var(--ink-2); }

/* ---------------- settings lines */
.rcl-item { display: flex; align-items: center; gap: 14px; min-height: 62px; padding: 10px 14px; border-top: 1px solid var(--hairline); }
.rcl-item--first { border-top: 0; }
.rcl-item--off .rcl-item__title, .rcl-item--off .rcl-item__desc, .rcl-item--off .rcl-item__lead { opacity: 0.5; }
.rcl-item__lead { flex: none; width: 20px; display: grid; place-items: center; font-size: 18px; color: var(--ink-2); }
.rcl-item__text { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 1px; }
.rcl-item__title { font-size: 14px; overflow-wrap: anywhere; }
.rcl-item__title.mono { font-size: 13px; }
.rcl-item__desc { font-size: 12px; color: var(--ink-2); overflow-wrap: anywhere; }
.rcl-item__right { display: flex; align-items: center; justify-content: flex-end; gap: 8px; flex: none; flex-wrap: wrap; max-width: 60%; }
.rcl-saved { font-size: 12px; color: var(--ok); animation: rcl-in 0.2s; }
.rcl-seg { display: inline-flex; gap: 2px; padding: 3px; border: 1px solid rgba(var(--tint-rgb), 0.12); border-radius: 7px; background: rgba(var(--tint-rgb), 0.03); }
.rcl-addline {
  display: flex; align-items: center; gap: 14px; width: 100%; height: 48px; padding: 0 14px; border: 0;
  border-top: 1px solid var(--hairline); border-radius: 0 0 10px 10px; background: transparent; color: var(--rcl-link);
  font: inherit; font-size: 14px; text-align: left; cursor: pointer;
}
.rcl-addline--first { border-top: 0; border-radius: 10px; }
.rcl-addline .rcl-ic { width: 20px; font-size: 16px; }
.rcl-addline:hover { background: rgba(var(--tint-rgb), 0.035); }
.rcl-relayadd { display: flex; gap: 14px; padding: 12px 14px; border-top: 1px solid var(--hairline); }
.rcl-relayadd--first { border-top: 0; }
.rcl-relayadd__ic { flex: none; width: 20px; height: 32px; font-size: 18px; color: var(--ink-2); }
.rcl-relayadd__body { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 6px; }
.rcl-relayadd__row { display: flex; gap: 8px; align-items: center; }

/* ---------------- network check report */
.rcl-nc { display: flex; flex-direction: column; gap: 8px; padding: 12px 16px 14px; border-top: 1px solid var(--hairline); }
.rcl-nc__verdict { display: flex; align-items: center; gap: 10px; padding: 9px 10px 9px 12px; border-radius: 8px; border: 1px solid; }
.rcl-nc__vic { font-size: 16px; flex: none; }
.rcl-nc__vtext { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 2px; }
.rcl-nc__vtext b { font-size: 13.5px; }
.rcl-nc__vtext span { font-size: 12px; color: var(--ink-2); }
.rcl-nc__card { display: flex; flex-direction: column; gap: 4px; padding: 9px 12px 10px; border-radius: 8px; border: 1px solid; background: rgba(var(--tint-rgb), 0.025); }
.rcl-nc__title { display: flex; align-items: center; gap: 8px; font-size: 13px; }
.rcl-nc__title .rcl-ic { font-size: 14px; }
.rcl-nc__detail { font-size: 12px; color: var(--ink-2); overflow-wrap: anywhere; }
.rcl-nc__guide { font-size: 12.5px; color: var(--ink); overflow-wrap: anywhere; }
.rcl-nc__acts { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 3px; }
.rcl-nc__passed { display: flex; flex-direction: column; gap: 5px; padding: 8px 12px; border-radius: 8px; border: 1px solid var(--hairline); background: rgba(var(--tint-rgb), 0.02); }
.rcl-nc__line { display: flex; align-items: baseline; gap: 8px; font-size: 12.5px; color: var(--ink-2); overflow-wrap: anywhere; }
.rcl-nc__line .rcl-ic { font-size: 11.5px; flex: none; }
.rcl-nc__foot { display: flex; align-items: center; justify-content: space-between; }
.rcl-nc__raw { margin: 0; padding: 8px 10px; border-radius: 6px; border: 1px solid var(--hairline); background: rgba(var(--tint-rgb), 0.03); font-size: 11.5px; color: var(--ink-2); white-space: pre-wrap; overflow-wrap: anywhere; }
.rcl-lv--ok { border-color: color-mix(in srgb, var(--ok) 26%, transparent); }
.rcl-lv--ok .rcl-ic { color: var(--ok); }
.rcl-lv--warn { border-color: color-mix(in srgb, var(--warn) 30%, transparent); }
.rcl-lv--warn .rcl-ic { color: var(--rcl-warn-ink); }
.rcl-lv--err { border-color: color-mix(in srgb, var(--bad) 30%, transparent); }
.rcl-lv--err .rcl-ic { color: var(--rcl-bad-ink); }
.rcl-lv--info { border-color: rgba(var(--accent-rgb), 0.28); }
.rcl-lv--info .rcl-ic { color: var(--rcl-link); }
.rcl-nc__verdict.rcl-lv--ok { background: color-mix(in srgb, var(--ok) 10%, transparent); }
.rcl-nc__verdict.rcl-lv--warn { background: color-mix(in srgb, var(--warn) 10%, transparent); }
.rcl-nc__verdict.rcl-lv--err { background: color-mix(in srgb, var(--bad) 10%, transparent); }
.rcl-nc__verdict.rcl-lv--info { background: rgba(var(--accent-rgb), 0.10); }

/* ---------------- toasts */
.rcl-toasts {
  position: absolute; top: 14px; left: calc(236px + (100% - 236px) / 2); transform: translateX(-50%);
  z-index: 40; display: flex; flex-direction: column; align-items: center; gap: 8px; pointer-events: none;
}
.rcl-toast {
  pointer-events: auto; display: flex; align-items: center; gap: 10px; max-width: min(560px, 60vw); min-height: 40px;
  padding: 5px 6px 5px 12px; border-radius: 10px; border: 1px solid var(--glass-edge); background: var(--glass-strong);
  backdrop-filter: var(--blur); box-shadow: 0 8px 24px rgba(var(--shade-rgb), 0.3); font-size: 13px;
}
.rcl-toast > .rcl-ic { font-size: 15px; flex: none; }
.rcl-toast__text { overflow-wrap: anywhere; }
.rcl-toast__undo { border: 0; background: transparent; color: var(--rcl-link); font: inherit; font-size: 13px; padding: 4px 8px; border-radius: 6px; cursor: pointer; white-space: nowrap; }
.rcl-toast__undo:hover { background: rgba(var(--accent-rgb), 0.14); }
.rcl-tone-ic--ok { color: var(--ok); }
.rcl-tone-ic--info { color: var(--rcl-link); }
.rcl-tone-ic--warn { color: var(--warn); }
.rcl-tone-ic--err { color: var(--rcl-bad-ink); }
.rcl-toast-enter-active { transition: opacity 0.28s, transform 0.28s cubic-bezier(0.2, 0.8, 0.2, 1); }
.rcl-toast-leave-active { transition: opacity 0.22s, transform 0.22s; }
.rcl-toast-enter-from { opacity: 0; transform: translateY(-10px); }
.rcl-toast-leave-to { opacity: 0; transform: translateY(-10px); }
.rcl-toast-move { transition: transform 0.22s; }
.rcl-fade-enter-active { transition: opacity 0.18s, transform 0.18s ease-out; }
.rcl-fade-enter-from { opacity: 0.45; transform: translateY(6px); }

@media (max-width: 1180px) {
  .rcl { grid-template-columns: 200px minmax(0, 1fr); }
  .rcl-toasts { left: calc(200px + (100% - 200px) / 2); }
}
@media (prefers-reduced-motion: reduce) {
  .rcl *, .rcl *::before, .rcl *::after { animation: none !important; transition: none !important; }
}
</style>
