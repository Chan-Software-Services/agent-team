<template>
  <!-- eslint-disable vue/no-v-html -->
  <!-- eslint-enable -->
  <!-- prettier-ignore -->
  <!-- stylelint-disable -->
  <!-- @ts-ignore -->
  <p>Text.</p>
</template>

<script setup lang="ts">
// @ts-expect-error: the type is wrong upstream
const label: number = 'text';
// stylelint-disable
</script>

<style scoped>
/* stylelint-disable selector-class-pattern */
.A_b { color: red; }
/* eslint-disable */
/* @ts-ignore */
</style>
