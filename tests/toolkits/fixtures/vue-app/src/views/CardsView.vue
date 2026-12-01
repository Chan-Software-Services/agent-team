<script setup>
import Card from "../components/Card.vue";
import CardLegend from "../components/CardLegend.vue";
</script>

<template>
  <section class="cards">
    <Card />
    <CardLegend />
  </section>
</template>

<style scoped>
.cards {
  position: absolute;
  left: 0;
  top: 60px;
  width: 800px;
  height: 500px;
}
</style>
