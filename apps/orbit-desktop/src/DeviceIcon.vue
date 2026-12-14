<script setup lang="ts">
import { computed } from 'vue'
import {
  IconBrandAppleFilled,
  IconDeviceDesktop,
  IconDeviceIpadHorizontal,
  IconDeviceMobile,
  IconDevices,
  IconKeyFilled,
} from '@tabler/icons-vue'
import { deviceLabels, type DeviceIconKind } from './deviceKind'
import android from './assets/android-mark.svg'
import linux from './assets/linux.svg'

const props = defineProps<{ kind: DeviceIconKind; manager?: boolean }>()
const label = computed(() => (props.manager ? '管理端 · ' : '') + deviceLabels[props.kind])
</script>

<template>
  <span class="device-icon" role="img" :aria-label="label" :title="label">
    <IconBrandAppleFilled v-if="kind === 'mac'" class="apple" />
    <svg v-else-if="kind === 'windows'" viewBox="0 0 24 24" fill="#0879E8">
      <path d="M2.2 2.2h9v9h-9zM12.8 2.2h9v9h-9zM2.2 12.8h9v9h-9zM12.8 12.8h9v9h-9z" />
    </svg>
    <img v-else-if="kind === 'linux'" :src="linux" alt="" draggable="false" />
    <IconDeviceMobile v-else-if="kind === 'iphone'" />
    <IconDeviceIpadHorizontal v-else-if="kind === 'ipad'" />
    <img v-else-if="kind === 'android'" :src="android" alt="" draggable="false" />
    <span v-else-if="kind === 'androidTablet'" class="android-tablet">
      <img :src="android" alt="" draggable="false" />
    </span>
    <IconDeviceDesktop v-else-if="kind === 'computer'" />
    <IconDevices v-else />
    <IconKeyFilled v-if="manager" class="manager-key" />
  </span>
</template>

<style scoped>
.device-icon {
  display: inline-grid;
  grid-template: 100% / 100%;
  place-items: center;
  position: relative;
  flex: none;
  width: 23px;
  height: 23px;
  color: var(--text);
}
.apple {
  color: #000;
}
.dark .apple {
  color: #fff;
}
.device-icon > svg,
.device-icon > img {
  width: 100%;
  height: 100%;
}
.android-tablet {
  display: grid;
  place-items: center;
  width: 22px;
  height: 17px;
  border: 1.75px solid currentColor;
  border-radius: 3px;
}
.android-tablet img {
  width: 12px;
  height: 12px;
}
.device-icon > .manager-key {
  position: absolute;
  right: -4px;
  bottom: -3px;
  width: 13px;
  height: 13px;
  border-radius: 50%;
  background: var(--card);
}
</style>
