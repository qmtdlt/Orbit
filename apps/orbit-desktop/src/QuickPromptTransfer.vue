<script setup lang="ts">
import { onBeforeUnmount, ref, shallowRef } from 'vue'
import { confirmAction } from './confirm'
import { currentPeer, promptPeers, pullPrompts } from './quickPromptPull'
import { localKey, roster } from './space'
import { preferences, replacePrompts } from './preferences'
import { notify } from './workspace'

const source = ref('')
const pending = shallowRef<AbortController>()
const issue = ref('')
function cancel() {
  pending.value?.abort()
  pending.value = undefined
}
onBeforeUnmount(cancel)
async function pull() {
  const root = roster.value?.root
  const key = localKey.value
  const peer = source.value
  const member = root && currentPeer(root, key, peer)
  if (!root || !member || pending.value) return
  const controller = new AbortController()
  pending.value = controller
  issue.value = ''
  try {
    const items = await pullPrompts(root, key, peer, controller.signal)
    if (controller.signal.aborted || !currentPeer(root, key, peer)) return
    const accepted = await confirmAction(
      '替换本机快捷提示词？',
      '使用「' + member.name + '」的 ' + items.length + ' 条替换本机 ' + preferences.prompts.length +
        ' 条。仅保留替换前的这份备份，之后两端独立编辑。',
      '备份并替换',
    )
    if (!accepted || controller.signal.aborted) return
    if (!currentPeer(root, key, peer)) throw Error('工作空间已变化，请重新选择设备')
    replacePrompts(items)
    source.value = ''
    notify('已拉取 ' + items.length + ' 条快捷提示词')
  } catch (e) {
    if (!controller.signal.aborted) issue.value = e instanceof Error ? e.message : String(e)
  } finally {
    if (pending.value === controller) pending.value = undefined
  }
}
async function restore() {
  const backup = preferences.promptBackup
  if (!backup || pending.value) return
  issue.value = ''
  if (
    await confirmAction(
      '恢复上一次备份？',
      '用备份中的 ' + backup.length + ' 条替换本机 ' + preferences.prompts.length + ' 条。当前列表会成为新的备份。',
      '恢复备份',
    )
  ) {
    try {
      replacePrompts(backup)
      notify('已恢复快捷提示词')
    } catch (e) {
      issue.value = String(e)
    }
  }
}
</script>

<template>
  <h3>从其他设备拉取</h3>
  <div class="setting-card">
    <div class="setting-line">
      <label class="grow" for="prompt-source">来源设备</label>
      <select id="prompt-source" v-model="source" :disabled="!!pending || !promptPeers.length" @change="issue = ''">
        <option disabled value="">请选择设备</option>
        <option v-for="peer in promptPeers" :key="peer.key" :value="peer.key">{{ peer.name }}</option>
      </select>
      <button v-if="pending" class="secondary" @click="cancel">取消拉取</button>
      <button v-else class="secondary" :disabled="!promptPeers.some((m) => m.key === source)" @click="pull">
        拉取一次
      </button>
    </div>
    <div v-if="preferences.promptBackup" class="setting-line">
      <span>上一次备份 · {{ preferences.promptBackup.length }} 条</span>
      <button class="secondary" :disabled="!!pending" @click="restore">恢复备份</button>
    </div>
  </div>
  <p v-if="issue" class="alert" role="alert">{{ issue }}</p>
  <p v-else-if="pending" class="setting-note" role="status">请在来源设备打开 Orbit 并允许本次拉取，最多等待 90 秒。</p>
  <p v-else-if="!promptPeers.length" class="setting-note">请先在「设备与授权」将另一台设备加入同一工作空间。</p>
  <p v-else class="setting-note">确认后备份并替换本机列表。每次可选不同来源，后续修改仅保存在本机。</p>
</template>
