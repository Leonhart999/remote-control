<!-- One line of a settings card (ui.rs `Item`): an icon, a dot or a spinner, a title with a line under it, the
     controls on the right. -->
<script setup lang="ts">
defineProps<{
  icon?: string
  dot?: string
  spin?: boolean
  title: string
  desc?: string
  descTone?: 'dim' | 'warn'
  suffix?: string
  suffixTone?: 'dim' | 'warn'
  first?: boolean
  disabled?: boolean
  mono?: boolean
}>()
</script>

<template>
  <div class="rcl-item" :class="{ 'rcl-item--first': first, 'rcl-item--off': disabled }">
    <span class="rcl-item__lead" aria-hidden="true">
      <span v-if="spin" class="rcl-spin" />
      <span v-else-if="dot" class="rcl-dot" :class="`rcl-dot--${dot}`" />
      <span v-else-if="icon" class="rcl-ic">{{ icon }}</span>
    </span>
    <div class="rcl-item__text">
      <div class="rcl-item__title" :class="{ mono }">{{ title }}</div>
      <div v-if="desc || suffix" class="rcl-item__desc">
        <span :class="{ 'rcl-warn-text': descTone === 'warn' }">{{ desc }}</span><span v-if="suffix"
          :class="{ 'rcl-warn-text': suffixTone === 'warn' }">{{ suffix }}</span>
      </div>
      <slot name="below" />
    </div>
    <div class="rcl-item__right">
      <slot />
    </div>
  </div>
</template>
