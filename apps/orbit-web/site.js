const $ = (selector) => document.querySelector(selector)
const $$ = (selector) => Array.from(document.querySelectorAll(selector))

const menu = $('.menu')
const navigation = $('#navigation')
function setMenu(open) {
  menu.setAttribute('aria-expanded', open)
  menu.setAttribute('aria-label', open ? '关闭导航' : '展开导航')
  menu.querySelector('use').setAttribute('href', open ? '#x' : '#menu')
  navigation.classList.toggle('open', open)
}
menu.addEventListener('click', () => setMenu(!navigation.classList.contains('open')))
document.addEventListener('click', (event) => {
  if (!menu.contains(event.target) && navigation.classList.contains('open')) setMenu(false)
})
document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && navigation.classList.contains('open')) {
    setMenu(false)
    menu.focus()
  }
})

const links = $$('nav a, .nav-actions .start').sort((a, b) =>
  $(a.hash).compareDocumentPosition($(b.hash)) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)
const sections = links.map(link => $(link.hash))
function updateNavigation() {
  // At the bottom the FAQ can be shorter than the viewport.
  const atEnd = $('footer').getBoundingClientRect().bottom <= innerHeight + 1
  const active = atEnd ? sections.at(-1) : sections.find(section =>
    section.getBoundingClientRect().bottom > innerHeight * .32)
  for (const link of links) {
    if (active && link.hash === '#' + active.id) link.setAttribute('aria-current', 'location')
    else link.removeAttribute('aria-current')
  }
}
let sectionObserver
function trackSections() {
  sectionObserver?.disconnect()
  const inset = Math.round(innerHeight * .32)
  sectionObserver = new IntersectionObserver(updateNavigation, {
    rootMargin: '-' + (inset - 1) + 'px 0px -' + (innerHeight - inset - 1) + 'px 0px',
  })
  sections.forEach(section => sectionObserver.observe(section))
}
trackSections()
window.addEventListener('resize', trackSections)
new IntersectionObserver(updateNavigation, { threshold: 1 }).observe($('footer'))

for (const button of $$('[data-guide]')) {
  button.addEventListener('click', () => {
    $('#guide').showModal()
  })
}
for (const dialog of $$('dialog')) {
  dialog.addEventListener('click', event => {
    if (event.target !== dialog) return
    const bounds = dialog.getBoundingClientRect()
    if (event.clientX < bounds.left || event.clientX > bounds.right ||
        event.clientY < bounds.top || event.clientY > bounds.bottom) dialog.close()
  })
}

// The project tree on PC expands under Mac. Tablet and phone show compact
// rows in the same order, with the connection used by that particular client.
const hostRows = $$('.machine-list .host')
for (const list of $$('[data-hosts]')) {
  for (const source of hostRows) {
    const row = source.cloneNode(true)
    if (list.dataset.hosts === 'remote') row.querySelector('small').textContent = 'Tailscale'
    if (list.matches('.desktop-hosts') && row.dataset.system !== 'mac') {
      list.parentElement.querySelector('.settings').before(row)
    } else list.append(row)
  }
}

// The stage, guided tour and zoom view share the same HTML for each client.
const choices = $$('[data-view]')
const agents = $$('[data-agent]')
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
// The stage contains the default Codex example. Antigravity has a different
// conversation in the same project, shared across the three device layouts.
const terminalChat = {
  assistant: 'Antigravity',
  topic: '调整终端配色',
  recent: '优化分栏布局',
  older: '检查快捷键',
  task: '把终端文字调亮一点，保留深色背景。',
  plan: '我会保留现有背景色，只把终端的文字调亮。',
  result: '终端文字已调亮，原来的深色背景保持不变。',
  source: 'TerminalPane.vue',
  file: 'TerminalPane.vue',
  action: '检查终端配色',
  count: '1',
  added: '+5',
  removed: '−1',
}
const defaultChat = Object.fromEntries(Object.keys(terminalChat).map(key =>
  [key, $('.stage [data-' + key + ']').textContent]))
let chat = defaultChat
function renderChat(parent, sample = chat) {
  for (const [key, value] of Object.entries(sample)) {
    for (const node of parent.querySelectorAll('[data-' + key + ']')) node.textContent = value
  }
}
function renderTerminalChanges(frame, sample) {
  frame.querySelector('.snippet pre').replaceWith($('#terminal-code').content.cloneNode(true))
  frame.querySelector('.inspector pre').replaceWith($('#terminal-patch').content.cloneNode(true))
  frame.querySelector('.file:not(.selected)').remove()
  frame.querySelector('.file ins').textContent = sample.added
  frame.querySelector('.file del').textContent = sample.removed
}
let current = 0
function showDevice(target, name, sample = chat) {
  const original = $('.stage [data-device="' + name + '"]')
  const frame = document.createElement('div')
  frame.className = original.className
  for (const part of original.children) frame.append(part.cloneNode(true))
  if (sample === terminalChat) {
    renderChat(frame, sample)
    if (name === 'pc') renderTerminalChanges(frame, sample)
  }
  const active = frame.querySelector('.host[data-system="mac"] img[alt="' + sample.assistant + '"]')
  active.classList.add('chosen-agent')
  for (const icon of frame.querySelectorAll('[data-agent-icon]')) icon.src = active.src
  target.replaceChildren(frame)
}
function select(index) {
  current = index
  const name = choices[index].dataset.view
  for (const button of choices) button.setAttribute('aria-pressed', button.dataset.view === name)
  for (const story of $$('[data-story]')) story.hidden = story.dataset.story !== name
  renderChat($('.tour-description'))
  $('#tour-status').textContent = chat.assistant + '，' + $('[data-story]:not([hidden])').innerText
  showDevice($('.viewer .focus-device'), name)
}
select(0)
function chooseAgent(agent) {
  chat = agent === 'antigravity' ? terminalChat : defaultChat
  for (const button of agents) button.setAttribute('aria-pressed', button.dataset.agent === agent)
}
for (const button of agents) {
  button.addEventListener('click', () => {
    chooseAgent(button.dataset.agent)
    select(current)
  })
}
choices.forEach((button, index) => button.addEventListener('click', () => select(index)))
for (const link of $$('[data-device]')) {
  link.addEventListener('click', () => {
    chooseAgent('codex')
    select(choices.findIndex(button => button.dataset.view === link.dataset.device))
  })
}
const zoom = $('#zoom')
$('.expand').addEventListener('click', () => {
  const name = choices[current].dataset.view
  showDevice($('#zoom .focus-device'), name)
  zoom.setAttribute('aria-label', choices[current].textContent + ' 界面大图')
  zoom.showModal()
  const scroll = $('.zoom-scroll')
  scroll.scrollLeft = (scroll.scrollWidth - scroll.clientWidth) / 2
  scroll.scrollTop = 0
})
$('.zoom-scroll').addEventListener('click', (event) => {
  if (!event.target.closest('.device')) zoom.close()
})
