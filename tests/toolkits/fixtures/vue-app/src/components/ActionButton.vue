<script setup>
defineProps({ label: { type: String, required: true } });
</script>

<template>
  <button class="action" type="button">{{ label }}</button>
</template>
