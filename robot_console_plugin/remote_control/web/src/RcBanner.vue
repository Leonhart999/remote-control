<!-- A banner above the device list (ui.rs `banner`): what is going on now, with its buttons. -->
<script setup lang="ts">
defineProps<{ tint: 'red' | 'blue' | 'amber'; icon?: string; spin?: boolean; text: string }>()
</script>

<template>
  <div class="rcl-banner" :class="`rcl-banner--${tint}`" role="status">
    <span class="rcl-banner__lead" aria-hidden="true">
      <span v-if="spin" class="rcl-spin" />
      <span v-else class="rcl-ic">{{ icon }}</span>
    </span>
    <span class="rcl-banner__text">{{ text }}</span>
    <span class="rcl-banner__acts"><slot /></span>
  </div>
</template>
