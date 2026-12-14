<script setup lang="ts">
import { computed } from 'vue'
import { diffRows } from './gitChanges'

const props = defineProps<{ text: string }>()
const view = computed(() => diffRows(props.text))
</script>

<template>
  <div class="diff-view" tabindex="0" aria-label="代码差异">
    <div v-if="view.clipped" class="limit">仅预览前 {{ view.rows.length }} 行</div>
    <pre :class="{ numbered: view.numbered }"><span
      v-for="(row, index) in view.rows"
      :key="index"
      :class="row.kind"
      :data-number="row.number"
    >{{ row.line || ' ' }}</span></pre>
  </div>
</template>

<style scoped>
.diff-view {
  flex: 1;
  min-height: 0;
  overflow: auto;
  user-select: text;
}
.limit {
  position: sticky;
  left: 0;
  padding: 6px 14px;
  color: var(--second);
  font-size: 12px;
  background: var(--side);
}
pre {
  margin: 0;
  padding: 8px 0 20px;
  width: max-content;
  min-width: 100%;
  font:
    12px/1.7 Menlo,
    Consolas,
    monospace;
  tab-size: 4;
}
span {
  display: block;
  padding: 0 12px;
}
.numbered span:not(.hunk, .meta)::before {
  content: attr(data-number);
  display: inline-block;
  width: 5ch;
  text-align: right;
  padding-right: 10px;
  color: var(--dim);
  user-select: none;
}
.meta {
  color: var(--dim);
}
.hunk {
  margin: 4px 0;
  color: var(--on-text);
  background: var(--on);
}
.add,
.del {
  color: var(--ink);
}
.add {
  background: color-mix(in srgb, var(--green) 15%, transparent);
  box-shadow: inset 2px 0 var(--green);
}
.del {
  background: color-mix(in srgb, var(--red) 15%, transparent);
  box-shadow: inset 2px 0 var(--red);
}
</style>
