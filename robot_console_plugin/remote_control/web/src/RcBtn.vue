<!-- A button of the lobby (ui.rs `Btn`): normal, primary (filled accent), soft (accent tint: 控制), ghost (no fill
     until hovered), danger, link; small: the 22 px pill used inside chips. -->
<script setup lang="ts">
defineProps<{
  look?: 'normal' | 'primary' | 'soft' | 'ghost' | 'danger' | 'link' | 'success'
  icon?: string
  small?: boolean
  disabled?: boolean
  label?: string
  tip?: string
}>()
defineEmits<{ click: [MouseEvent] }>()
</script>

<template>
  <button type="button" class="rcl-btn" :class="[`rcl-btn--${look ?? 'normal'}`, { 'rcl-btn--small': small }]"
          :disabled="disabled" :aria-label="label" :title="tip" @click="$emit('click', $event)">
    <span v-if="icon" class="rcl-ic rcl-btn__ic" aria-hidden="true">{{ icon }}</span>
    <span class="rcl-btn__text"><slot /></span>
  </button>
</template>
