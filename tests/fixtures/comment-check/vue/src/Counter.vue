<!-- The counter and its button. -->
<template>
  <div class="counter">
    <!-- The sign,
         not the value. -->
    <span>{{ count > 0 ? 'a' : 'b' }}</span>
    <!-- The button writes through the store. -->
    <button @click="add">+</button>
  </div>
</template>

<script setup lang="ts">
// The store owns the count.
import { count, store } from "./store";

/**
 * Adds one.
 */
function add(): void {
  store.add(1 as number); /* and saves */
}
</script>

<style scoped>
/* The button sits beside the sign. */
.counter {
  display: flex;
}
</style>
