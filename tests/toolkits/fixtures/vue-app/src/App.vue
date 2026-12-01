<script setup>
import { RouterLink, RouterView } from "vue-router";
</script>

<template>
  <div class="app">
    <nav class="nav">
      <RouterLink to="/">Home</RouterLink>
      <RouterLink to="/cards">Cards</RouterLink>
    </nav>
    <main>
      <RouterView />
    </main>
  </div>
</template>
