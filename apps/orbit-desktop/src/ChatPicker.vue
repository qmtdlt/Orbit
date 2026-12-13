<script setup lang="ts">
import { ref, computed, onMounted } from 'vue'
import { api, type Tab } from './workspace'
import Preferences from './Preferences.vue'
import Modal from './Modal.vue'
interface Entry {
  name: string
  description?: string
}
interface Catalog {
  plugins?: (Entry & { id: string; title: string })[]
  skills?: Entry[]
  pluginsUnavailable?: boolean
}
const props = defineProps<{ tab: Tab; lease?: string; kind: 'plugins' | 'prompts' }>()
const emit = defineEmits<{ insert: [text: string]; close: [] }>()
const catalog = ref<Catalog>(),
  query = ref(''),
  issue = ref(''),
  loading = ref(false)
async function fetchPlugins() {
  loading.value = true
  issue.value = ''
  try {
    catalog.value = await api(props.tab.host, 'sessions/' + props.tab.session.id + '/plugins', {
      lease: props.lease,
    })
  } catch (e) {
    issue.value = String(e)
  } finally {
    loading.value = false
  }
}
const choices = computed(() => {
  const plugins = (catalog.value?.plugins || []).map((p) => ({
    ...p,
    label: p.title,
    kind: '插件',
    reference: '[$' + p.name + '](plugin://' + p.id + ')',
  }))
  const skills = (catalog.value?.skills || []).map((s) => ({
    ...s,
    label: s.name,
    kind: '技能',
    reference: '$' + s.name,
  }))
  return [...plugins, ...skills].filter((row) =>
    [row.label, row.name, row.description].join(' ').toLowerCase().includes(query.value.trim().toLowerCase()),
  )
})
onMounted(() => {
  if (props.kind === 'plugins') void fetchPlugins()
})
</script>
<template>
  <Modal :title="kind === 'plugins' ? '插件与技能' : '快捷提示词'" @close="emit('close')">
    <Preferences v-if="kind === 'prompts'" picker @insert="emit('insert', $event)" />
    <template v-else>
      <input v-model="query" autofocus placeholder="搜索插件或当前会话的技能" />
      <p v-if="loading">正在读取…</p>
      <button v-else-if="issue || catalog?.pluginsUnavailable" @click="fetchPlugins">
        {{ issue || '插件暂不可用' }} · 重试
      </button>
      <p v-else-if="!choices.length">没有匹配项</p>
      <button
        v-for="p in choices"
        class="item"
        :key="p.reference"
        :title="p.description"
        @click="emit('insert', p.reference)"
      >
        <div class="grow">
          <strong class="cut">{{ p.label }}</strong
          ><small class="cut">{{ p.description }}</small>
        </div>
        <small>{{ p.kind }}</small>
      </button>
    </template>
  </Modal>
</template>
<style scoped>
.item {
  height: auto;
  padding: 10px;
}
.item .grow small {
  max-width: 100%;
  margin-top: 4px;
}
</style>
