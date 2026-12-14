// One audio clock drives every HTML element. Scrubbing in either direction
// recreates the same frame without replaying previous transitions.
;(() => {
  const story = document.querySelector('#story')
  const find = selector => story.querySelector(selector)
  const audio = find('audio')
  const slider = find('input')
  const toggle = find('[data-toggle]')
  const mute = find('[data-sound]')
  const subtitles = find('[data-captions]')
  const caption = find('#caption')
  const notice = find('.play-notice')
  const replay = find('[data-replay]')
  const chapters = Array.from(story.querySelectorAll('[data-chapter]'))
  const length = Number(slider.max)
  const shots = Array.from(story.querySelectorAll('.shot'), element => ({
    element, start: Number(element.dataset.start), parts: Array.from(element.querySelectorAll('[data-in]')),
  }))
  const captions = [
    [.45, '在 PC 上，像往常一样，'],
    [3.14, '用 Codex，或是 Antigravity，写代码。'],
    [6.76, '要出门了？打开 Orbit。'],
    [9.47, '用手机，或是平板，或是其他 PC，'],
    [13.14, '连回你的主力电脑。'],
    [15.2, '项目和对话自动同步。'],
    [17.57, '刚才聊到哪儿，就从哪儿继续。'],
    [20.64, '想更快接上手头的工作？'],
    [23.24, 'Orbit 直连你电脑上的 Orbit Core，'],
    [26.22, '直接打开 Codex 和 Antigravity 里'],
    [29.26, '已有的项目和对话。'],
    [31.33, '为了让你在手机上少打几个字，'],
    [34.14, '我们做了快捷提示词轮盘。'],
    [36.84, '轻轻一滑，选一句。'],
    [38.99, '刚截的图，点一下，就能附上。'],
    [42.42, '更多细节，等你体验。'],
    [44.8, ''],
  ]

  // Film continuity is independent of the assistant picked in the manual tour.
  function mountShots() {
    for (const name of ['pc', 'tablet', 'phone']) {
      showDevice(find('.story-' + name), name, defaultChat)
    }
    find('.handoff-platforms').replaceChildren(document.querySelector('.hero .platforms').cloneNode(true))
    for (const square of story.querySelectorAll('[data-detail]')) {
      const template = document.getElementById(square.dataset.detail + '-shot')
      square.append(template.content.cloneNode(true))
    }
    // The screenshot is attached to the same unsent draft as the wheel selection.
    const prompt = dial.querySelector('[data-pick]').textContent
    for (const draft of story.querySelectorAll('[data-draft]')) draft.textContent = prompt
    // This part of the demonstration takes place away from the home Wi-Fi.
    for (const label of handoff.querySelectorAll('.host small')) label.textContent = 'Tailscale'
  }

  const desktop = find('.desk-shot')
  const handoff = find('.handoff-shot')
  const tabletAt = Number(find('.story-tablet').dataset.in)
  const pcAt = Number(find('.story-pc').dataset.in)
  const network = find('.link-shot')
  const dial = find('[data-detail="dial"]')
  const capture = find('[data-detail="capture"]')
  const elapsed = find('.elapsed')
  const phase = (t, start, duration) => Math.max(0, Math.min(1, (t - start) / duration))
  const ease = x => x * x * (3 - 2 * x)
  const put = (element, name, n) => element.style.setProperty('--' + name, n.toFixed(4))
  const clock = seconds => '0:' + String(Math.floor(seconds)).padStart(2, '0')
  let frame
  let lastCaption
  let lastChapter

  function draw(t) {
    const quiet = reducedMotion.matches
    const progress = (start, duration) => quiet ? Number(t >= start) : ease(phase(t, start, duration))
    shots.forEach(({element, start, parts}, index) => {
      const end = shots[index + 1]?.start ?? length
      const visible = t >= start && (t < end || index === shots.length - 1)
      element.hidden = !visible
      if (!visible) return
      const fadeIn = progress(start, .42)
      const fadeOut = end === length || quiet ? 1 : 1 - progress(end - .34, .34)
      put(element, 'fade', fadeIn * fadeOut)
      put(element, 'entrance', progress(start, 1.18))
      put(element, 'p', quiet ? 1 : phase(t, start, end - start))
      for (const part of parts) put(part, 'show', progress(Number(part.dataset.in), .6))

      if (element === desktop) {
        put(element, 'switch', progress(4.3, .56))
      } else if (element === handoff) {
        put(element, 'pair', progress(tabletAt, .88))
        put(element, 'trio', progress(pcAt, 1.03))
        put(element, 'focus', .22 * progress(14.72, .4) * (1 - progress(17.76, .74)))
        put(element, 'log', progress(15.51, .52))
        put(element, 'result', progress(17.58, .6))
      } else if (element === network) {
        put(element, 'unfold', progress(22.04, 1.03))
        put(element, 'next', progress(25.32, .69))
        for (const [line, start] of [['.ingress', 23.24], ['.egress', 25.72]]) {
          const pulse = phase(t, start, 1.6)
          const wire = find(line)
          put(wire, 'pulse', pulse)
          put(wire, 'power', quiet ? 0 : Math.sin(pulse * Math.PI))
        }
      } else if (element.contains(dial)) {
        const still = t < 36.84 ? .4 : t < 37.92 ? .78 : 1
        put(dial, 'progress', quiet ? still : phase(t, 32.65, 6.3))
      } else if (element.contains(capture)) {
        put(capture, 'progress', quiet ? .56 : phase(t, 39.14, 2.82))
      }
    })
    replay.hidden = t < 44.78
    const line = captions.findLast(([time]) => t >= time)?.[1] ?? ''
    if (lastCaption !== line) {
      caption.textContent = line
      lastCaption = line
    }
    const chapter = chapters.findLast(button => t >= Number(button.dataset.chapter))
    if (chapter !== lastChapter) {
      lastChapter?.removeAttribute('aria-current')
      chapter.setAttribute('aria-current', 'step')
      lastChapter = chapter
    }
    slider.value = t
    slider.style.setProperty('--played', (100 * t / length) + '%')
    if (elapsed.textContent !== clock(t)) {
      slider.setAttribute('aria-valuetext', Math.floor(t) + ' 秒，共 ' + length + ' 秒')
      elapsed.textContent = clock(t)
    }
  }

  function tick() {
    draw(Math.min(length, audio.currentTime))
    if (!audio.paused && story.open) frame = requestAnimationFrame(tick)
  }
  function reflectPlayback() {
    const playing = !audio.paused
    toggle.setAttribute('aria-label', playing ? '暂停' : '播放')
    toggle.querySelector('use').setAttribute('href', playing ? '#player-pause-filled' : '#player-play-filled')
    cancelAnimationFrame(frame)
    if (playing) tick()
  }
  function seek(time) {
    const target = Math.min(length, Math.max(0, time))
    audio.currentTime = target
    draw(target)
  }
  async function play() {
    notice.hidden = true
    if (audio.ended || audio.currentTime >= length) seek(0)
    try {
      await audio.play()
    } catch (error) {
      if (error.name === 'AbortError' || !story.open) return
      notice.textContent = error.name === 'NotAllowedError' ? '请点播放按钮开启解说。' : '未能加载配音，仍可拖动进度条查看画面和字幕。'
      notice.hidden = false
    }
  }
  function playPause() {
    if (audio.paused) play()
    else audio.pause()
  }
  function openStory() {
    if (!find('.story-pc').firstElementChild) mountShots()
    story.showModal()
    seek(0)
    play()
  }
  audio.addEventListener('play', reflectPlayback)
  audio.addEventListener('pause', reflectPlayback)
  audio.addEventListener('ended', () => draw(length))
  audio.addEventListener('seeked', () => { if (story.open) draw(audio.currentTime) })
  for (const start of document.querySelectorAll('[data-play-story]')) start.addEventListener('click', openStory)
  find('[data-dismiss]').addEventListener('click', () => story.close())
  story.addEventListener('close', () => {
    cancelAnimationFrame(frame)
    audio.pause()
  })
  document.addEventListener('visibilitychange', () => { if (document.hidden) audio.pause() })
  slider.addEventListener('input', () => seek(slider.valueAsNumber))
  for (const button of chapters) {
    button.addEventListener('click', () => {
      seek(Number(button.dataset.chapter))
      play()
    })
  }
  toggle.addEventListener('click', playPause)
  replay.addEventListener('click', () => {
    seek(0)
    toggle.focus()
    play()
  })
  mute.addEventListener('click', () => {
    audio.muted = !audio.muted
    mute.setAttribute('aria-label', audio.muted ? '取消静音' : '静音')
  })
  subtitles.addEventListener('click', () => {
    caption.hidden = !caption.hidden
    subtitles.setAttribute('aria-pressed', !caption.hidden)
  })
  story.addEventListener('keydown', event => {
    if (event.target === slider || event.ctrlKey || event.metaKey || event.altKey) return
    if (event.key === 'ArrowRight' || event.key === 'ArrowLeft') {
      event.preventDefault()
      seek(audio.currentTime + (event.key === 'ArrowRight' ? 5 : -5))
    } else if (event.code === 'Space' && !event.repeat && !event.target.closest('button')) {
      event.preventDefault()
      playPause()
    }
  })
})()
