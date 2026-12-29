<template>
  <section class="panel"><slot /></section>
</template>

<style scoped>
.panel :deep(.row:not(.last)) {
  margin-left: 13px;
}
</style>
