<script setup>
const key = "Saved";
</script>

<template>
  <span class="key">{{ key }}</span>
  <span class="note">Changes are saved at once.</span>
</template>

<style scoped>
.key,
.note {
  position: absolute;
  left: 400px;
  width: 200px;
  height: 30px;
}

.key {
  top: 20px;
}

.note {
  top: 60px;
}
</style>
