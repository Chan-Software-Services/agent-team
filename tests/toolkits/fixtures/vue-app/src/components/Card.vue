<script setup>
import ActionButton from "./ActionButton.vue";
import CardTitle from "./CardTitle.vue";
</script>

<template>
  <article class="card">
    <CardTitle />
    <ActionButton label="Save" />
    <ActionButton label="Cancel" />
  </article>
</template>

<style scoped>
.card {
  position: absolute;
  left: 40px;
  top: 20px;
  width: 320px;
  height: 200px;
  background: #eef;
}

.card > .title,
.card > .action {
  position: absolute;
  margin: 0;
}

.card > .title {
  left: 20px;
  top: 20px;
  width: 280px;
  height: 40px;
}

.card > .action {
  top: 140px;
  width: 120px;
  height: 40px;
}

.card > .action:nth-of-type(1) {
  left: 20px;
}

.card > .action:nth-of-type(2) {
  left: 160px;
}
</style>
