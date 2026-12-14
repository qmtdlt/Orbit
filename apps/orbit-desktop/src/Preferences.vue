<script setup lang="ts">
import { ref } from 'vue'
import { preferences as pref, voices, reading, speak, alerts, type Prompt } from './preferences'
import {
  IconChevronRight,
  IconChevronUp,
  IconChevronDown,
  IconPencil,
  IconTrash,
  IconPlus,
  IconBell,
  IconVolume,
  IconMessageCircle,
} from '@tabler/icons-vue'
import { confirmAction } from './confirm'
import QuickPromptTransfer from './QuickPromptTransfer.vue'
const emit = defineEmits<{ open: [page: 'voice' | 'prompts']; insert: [text: string] }>()
defineProps<{ picker?: boolean; page?: 'prefs' | 'voice' | 'prompts' }>()
const item = ref<Prompt>(),
  error = ref('')
function change(p?: Prompt) {
  item.value = p ? { ...p } : { id: crypto.randomUUID(), title: '', text: '' }
}
async function remove(p: Prompt) {
  if (await confirmAction('删除快捷提示词？', p.title, '删除'))
    pref.prompts = pref.prompts.filter((v) => v.id !== p.id)
}
function save() {
  const v = item.value!
  const i = pref.prompts.findIndex((p) => p.id === v.id)
  if (i < 0) pref.prompts.push(v)
  else pref.prompts.splice(i, 1, v)
  item.value = undefined
}
function move(i: number, d: number) {
  const prompts = pref.prompts
  prompts.splice(i + d, 0, ...prompts.splice(i, 1))
}
async function toggle(e: Event) {
  const el = e.target as HTMLInputElement
  error.value = ''
  try {
    await alerts(el.checked)
  } catch (e) {
    el.checked = false
    error.value = String(e)
  }
}
</script>
<template>
  <template v-if="page === 'prefs'">
    <h3><IconMessageCircle />对话</h3>
    <div class="setting-card">
      <label class="setting-line"
        >回复时发送新消息<select v-model="pref.delivery">
          <option value="steer">立刻补充到当前任务</option>
          <option value="queue">排队，下一轮发送</option>
        </select></label
      >
      <button class="setting-line route-row" @click="emit('open', 'prompts')">
        快捷提示词<span class="setting-value">{{ pref.prompts.length }} 条</span><IconChevronRight />
      </button>
    </div>
    <p class="setting-note">Antigravity、斜杠命令和带新设置的消息会自动排队。</p>
    <h3><IconVolume />语音朗读</h3>
    <div class="setting-card">
      <label class="setting-line"
        >自动朗读当前对话的新回复<input type="checkbox" role="switch" v-model="pref.autoRead"
      /></label>
      <button class="setting-line route-row" @click="emit('open', 'voice')">
        语音输入与朗读<span class="setting-value cut"
          >{{ voices.find((v) => v.voiceURI === pref.voice)?.name || '系统默认' }} · {{ pref.rate }}×</span
        ><IconChevronRight />
      </button>
    </div>
    <h3><IconBell />通知</h3>
    <div class="setting-card">
      <label class="setting-line"
        >后台对话完成时通知我<input type="checkbox" role="switch" :checked="pref.alerts" @change="toggle"
      /></label>
      <label class="setting-line"
        ><span class="setting-copy">显示通知详情<small>包含电脑名称、对话标题和回复摘要。</small></span
        ><input type="checkbox" role="switch" :disabled="!pref.alerts" v-model="pref.details"
      /></label>
    </div>
    <p v-if="error" class="alert" role="alert">{{ error }}</p>
  </template>
  <template v-else-if="page === 'voice'">
    <h3>语音输入</h3>
    <div class="setting-card">
      <label class="setting-line"
        >识别方式<select v-model="pref.dictation">
          <option value="auto">优先使用 Core 转写</option>
          <option value="local">仅本机识别</option>
        </select></label
      >
    </div>
    <h3>朗读回复</h3>
    <div class="setting-card">
      <label class="setting-line"
        >自动朗读当前对话的新回复<input type="checkbox" role="switch" v-model="pref.autoRead"
      /></label>
      <label class="setting-line"
        >朗读声音<select v-model="pref.voice">
          <option value="">系统默认</option>
          <option v-for="v in voices" :key="v.voiceURI" :value="v.voiceURI">
            {{ v.name }} · {{ v.lang }}
          </option>
        </select></label
      >
      <div class="setting-line">
        <label for="speech-rate" class="grow">语速</label>
        <input id="speech-rate" type="range" min="0.6" max="2" step=".1" v-model.number="pref.rate" />
        <output class="numeric" for="speech-rate">{{ pref.rate.toFixed(1) }}×</output>
        <button class="secondary" @click="speak('sample', '你好，这是 Orbit 的朗读声音。')">
          {{ reading === 'sample' ? '停止' : '试听' }}
        </button>
      </div>
    </div>
  </template>
  <div v-else :class="{ 'prompt-picker': picker }">
    <template v-if="item">
      <h3>{{ pref.prompts.some((p) => p.id === item?.id) ? '编辑' : '添加' }}提示词</h3>
      <div class="setting-card setting-block">
        <label>名称<input v-model.trim="item.title" maxlength="40" autofocus /></label>
        <label>提示词<textarea rows="6" v-model="item.text" /></label>
      </div>
      <div class="setting-actions">
        <button class="secondary" @click="item = undefined">取消</button
        ><button class="primary" :disabled="!item.title || !item.text.trim()" @click="save">保存</button>
      </div>
    </template>
    <template v-else>
      <QuickPromptTransfer v-if="!picker" />
      <div class="setting-heading">
        <h3>{{ picker ? '插入提示词' : '我的提示词' }}</h3>
        <button class="secondary" @click="change()"><IconPlus />添加</button>
      </div>
      <div v-if="pref.prompts.length" class="setting-card">
        <div class="setting-line" v-for="(p, i) in pref.prompts" :key="p.id">
          <button class="prompt-body" :title="p.text" @click="picker ? emit('insert', p.text) : change(p)">
            <strong class="cut">{{ p.title }}</strong
            ><small class="cut">{{ p.text }}</small>
          </button>
          <div class="prompt-tools">
            <button class="icon" title="编辑" aria-label="编辑" @click="change(p)"><IconPencil /></button>
            <button class="icon" title="上移" aria-label="上移" :disabled="!i" @click="move(i, -1)">
              <IconChevronUp />
            </button>
            <button
              class="icon"
              title="下移"
              aria-label="下移"
              :disabled="i === pref.prompts.length - 1"
              @click="move(i, 1)"
            >
              <IconChevronDown />
            </button>
            <button class="icon danger" title="删除" aria-label="删除" @click="remove(p)">
              <IconTrash />
            </button>
          </div>
        </div>
      </div>
      <div v-else class="setting-card empty-setting">
        <strong>还没有快捷提示词</strong>
        <p>添加常用内容后，可以在对话里快速插入。</p>
      </div>
    </template>
  </div>
</template>
<style scoped>
.prompt-picker :is(.setting-line, .setting-heading, .setting-actions) {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}
.prompt-picker .setting-line {
  border-top: 1px solid var(--line);
  padding: 6px 0;
}
.prompt-picker textarea {
  display: block;
  resize: vertical;
  width: 100%;
  border: 1px solid var(--line);
  border-radius: 9px;
  padding: 10px;
  background: var(--side);
  color: var(--text);
  font: inherit;
  margin-top: 6px;
}
dialog .setting-line button.prompt-body {
  display: block;
  flex: 1;
  min-width: 0;
  text-align: left;
  padding: 3px 5px;
  margin-left: -5px;
}
.prompt-body small.cut {
  white-space: nowrap;
  margin-top: 3px;
}
.prompt-tools {
  display: flex;
}
.prompt-tools .icon {
  width: 28px;
  height: 28px;
}
</style>
