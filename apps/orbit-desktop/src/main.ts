import { createApp } from 'vue'
import App from './App.vue'
import './style.css'

document.documentElement.dataset.os = navigator.platform.startsWith('Mac') ? 'mac' : 'win'
createApp(App).mount('#app')
