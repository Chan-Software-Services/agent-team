<template>
  <form @submit="save" />
</template>

<script lang="ts">
export default class Outer {
  inner() {}
}
</script>

<script setup lang="ts">
interface Props {
  title: string;
}

const total = 1;

function save() {}
</script>

<style>
form {
  color: red;
}
</style>
