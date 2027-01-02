(() => {
  const mounted = new WeakSet()
  const supportsScreenScan = /Mac/.test(navigator.platform)
  const sampleURI = 'otpauth://totp/PocketSSH%3Ademo?secret=PREVIEWONLY'
  const sample = {
    name: 'PocketSSH 示例', issuer: 'PocketSSH 示例', account: 'demo@example.test',
    secret: 'PREVIEWONLY', algorithm: 'SHA256', digits: '6', period: '30',
  }

  function button(label, action) {
    const element = document.createElement('button')
    element.type = 'button'
    element.textContent = label
    element.onclick = action
    return element
  }

  function status(parent, message) {
    const element = document.createElement('p')
    element.className = 'auth-preview-feedback'
    element.setAttribute('role', 'status')
    element.textContent = message
    parent.append(element)
    return element
  }

  function mountEditor(root, profile) {
    const actions = root.querySelector('.preview-actions')
    const uriRow = root.querySelector('.auth-uri')
    if (!actions || !uriRow || mounted.has(uriRow)) return
    mounted.add(uriRow)

    const [screen, image] = actions.querySelectorAll('button')
    const uri = uriRow.querySelector('input')
    const parse = uriRow.querySelector('button')
    const fields = actions.parentElement
    const issuer = fields.querySelector('[data-auth-issuer]')
    const account = fields.querySelector('[data-auth-account]')
    issuer.value = profile?.issuer ?? ''
    account.value = profile?.account ?? ''
    const [algorithm, digits] = fields.querySelectorAll('.form-columns select')
    const targets = {
      name: root.querySelector('[data-preview-name]'), issuer, account,
      secret: fields.querySelector('[data-auth-secret]'),
      algorithm, digits, period: fields.querySelector('input[type=number]'),
    }
    uri.readOnly = true
    targets.secret.readOnly = true
    const label = status(actions.parentElement, '合成预览 · 请使用下方提供的示例数据')
    uriRow.before(label)
    const feedback = status(uriRow.parentElement, '')
    uriRow.after(feedback)

    function report(message, error = false) {
      feedback.classList.toggle('is-error', error)
      feedback.textContent = message
    }

    function importSample() {
      for (const [key, input] of Object.entries(targets)) input.value = sample[key]
      uri.value = ''
      parse.disabled = true
      report('已导入合成示例，请确认服务名称和账号。')
    }

    function chooseSource(title, choices) {
      const picker = document.createElement('dialog')
      picker.className = 'native-sheet auth-preview-picker'
      picker.setAttribute('aria-label', title)
      const heading = document.createElement('h2')
      heading.textContent = title
      picker.append(heading)
      status(picker, '合成预览 · 请选择一个示例')
      const options = document.createElement('div')
      options.className = 'auth-preview-options'
      const valid = button(choices[0], () => {
        picker.close()
        importSample()
      })
      const invalid = button(choices[1], () => {
        picker.close()
        report('请选择只包含一个验证器二维码的图片或选区。', true)
      })
      options.append(valid, invalid, button('取消', () => picker.close()))
      picker.append(options)
      picker.addEventListener('close', () => picker.remove(), { once: true })
      root.append(picker)
      picker.showModal()
    }

    screen.hidden = !supportsScreenScan
    screen.disabled = !supportsScreenScan
    if (supportsScreenScan) {
      screen.onclick = () => chooseSource('识别屏幕选区', ['示例选区 · 含二维码', '示例选区 · 无二维码'])
    }
    image.disabled = false
    image.onclick = () => chooseSource('导入二维码图片', ['示例图片 · 合成二维码', '示例图片 · 无效二维码'])
    const uriExamples = document.createElement('div')
    uriExamples.className = 'auth-preview-options'
    function loadURI(value) {
      uri.value = value
      parse.disabled = false
      report('')
    }
    uriExamples.append(
      button('填入示例链接', () => loadURI(sampleURI)),
      button('填入无效链接', () => loadURI('invalid-preview-link')),
    )
    uriRow.after(uriExamples)
    parse.onclick = () => {
      if (uri.value === sampleURI) importSample()
      else report('无效的验证器链接。', true)
    }
  }

  function mountPanel(root, qrDialog = document.getElementById('auth-qr-preview')) {
    const panel = root.matches('.auth-workspace-preview') ? root : root.querySelector('.auth-workspace-preview')
    if (!panel || mounted.has(panel)) return
    mounted.add(panel)
    const copy = panel.querySelector('.auth-actions button:first-child')
    const code = panel.querySelector('.auth-code')
    const note = panel.querySelector('progress + .preview-note')
    panel.querySelector('.preview-note:last-child').textContent = '合成预览 · 验证码、剩余时间和复制操作均为示例。'
    note.textContent = '剩余 18 秒（示例）'
    code.textContent = '123 456'
    code.setAttribute('aria-label', '示例验证码 123456')
    const feedback = status(panel, '')
    let resetCopy
    copy.disabled = false
    copy.onclick = () => {
      copy.textContent = '已复制（模拟）'
      feedback.textContent = '已模拟复制示例验证码。'
      clearTimeout(resetCopy)
      resetCopy = setTimeout(() => {
        copy.textContent = '复制验证码'
        feedback.textContent = ''
      }, 2000)
    }

    if (!qrDialog) return
    qrDialog.querySelector('.preview-note').textContent = '合成预览 · 此处显示二维码占位。'
    qrDialog.querySelector('[data-dismiss]').onclick = () => qrDialog.close()
    panel.querySelector('[data-preview-qr]').onclick = () => {
      if (!qrDialog.open) qrDialog.showModal()
    }
  }

  function mountSavedEditor(root, profile, invoke) {
    const secret = root.querySelector('[data-auth-secret]')
    const [show, copy] = root.querySelectorAll('.auth-key button')
    const [algorithm, digits] = root.querySelectorAll('.auth-parameters select')
    const period = root.querySelector('.auth-parameters input')
    const issuer = root.querySelector('[data-auth-issuer]')
    const account = root.querySelector('[data-auth-account]')
    const feedback = status(root, '')
    issuer.value = profile?.issuer ?? ''
    account.value = profile?.account ?? ''
    algorithm.value = profile?.algorithm ?? 'SHA1'
    digits.value = profile?.digits ?? 6
    period.value = profile?.period ?? 30
    show.disabled = copy.disabled = false
    show.onclick = () => {
      secret.type = secret.type === 'password' ? 'text' : 'password'
      show.textContent = secret.type === 'password' ? '显示' : '隐藏'
    }
    const mask = () => {
      secret.type = 'password'
      show.textContent = '显示'
    }
    const visibility = () => { if (document.hidden) mask() }
    const dialog = root.closest('dialog')
    window.addEventListener('blur', mask)
    document.addEventListener('visibilitychange', visibility)
    dialog?.addEventListener('close', () => {
      window.removeEventListener('blur', mask)
      document.removeEventListener('visibilitychange', visibility)
      secret.value = ''
      mask()
    }, { once: true })
    copy.onclick = async () => {
      try {
        await navigator.clipboard.writeText(secret.value)
        feedback.textContent = '已复制密钥'
      } catch {
        feedback.textContent = '无法复制密钥'
      }
    }
    const [screenButton, imageButton] = root.querySelectorAll('.preview-actions button')
    screenButton.hidden = !supportsScreenScan
    screenButton.disabled = !supportsScreenScan
    const uriField = root.querySelector('.auth-uri input')
    const uriButton = root.querySelector('.auth-uri button')
    const fileInput = document.createElement('input')
    fileInput.type = 'file'
    fileInput.accept = 'image/png,image/jpeg,image/webp'
    fileInput.hidden = true
    root.append(fileInput)
    const open = () => root.isConnected && root.closest('dialog')?.open
    let importing = false
    function setImportDisabled(disabled) {
      imageButton.disabled = uriButton.disabled = disabled
      screenButton.disabled = disabled || !supportsScreenScan
    }
    async function importQR(read) {
      if (importing || !open()) return
      importing = true
      setImportDisabled(true)
      feedback.textContent = ''
      try {
        const result = await read()
        if (!result || !open()) return
        const { item } = result
        issuer.value = item.issuer
        account.value = item.account
        secret.type = 'password'
        show.textContent = '显示'
        secret.value = item.secret
        algorithm.value = item.algorithm
        digits.value = item.digits
        period.value = item.period
        const name = root.querySelector('[data-preview-name]')
        if (!name.value.trim()) name.value = item.issuer || item.account
        feedback.textContent = '已导入二维码，请确认后保存'
      } catch (error) {
        if (open()) feedback.textContent = String(error)
      } finally {
        importing = false
        setImportDisabled(false)
      }
    }
    uriButton.onclick = () => {
      const uri = uriField.value.trim()
      if (!uri) return
      uriField.value = ''
      return importQR(() => invoke('import_authenticator_uri', { uri }))
    }
    if (supportsScreenScan) {
      screenButton.onclick = () => importQR(() => invoke('scan_authenticator_screen'))
    }
    imageButton.onclick = () => fileInput.click()
    fileInput.onchange = () => {
      const file = fileInput.files[0]
      fileInput.value = ''
      if (!file) return
      if (file.size > 16 * 1024 * 1024) {
        feedback.textContent = '请选择不超过 16 MB 的二维码图片'
        return
      }
      return importQR(async () => {
        const bytes = new Uint8Array(await file.arrayBuffer())
        try {
          return await invoke('import_authenticator_image', bytes)
        } finally {
          bytes.fill(0)
        }
      })
    }

    secret.disabled = Boolean(profile)
    const loaded = profile ? invoke('read_authenticator', { id: profile.id, action: 'edit' }).then(result => {
      if (!secret.isConnected || !root.closest('dialog')?.open) return false
      secret.value = result.secret ?? ''
      secret.disabled = false
      setImportDisabled(false)
      return true
    }).catch(() => {
      if (secret.isConnected) feedback.textContent = '无法读取验证器密钥'
      return false
    }) : Promise.resolve(true)
    setImportDisabled(Boolean(profile))
    return { loaded, draft: () => ({
      id: profile?.id ?? null, name: root.querySelector('[data-preview-name]').value,
      group: root.querySelector('[data-preview-group]').value,
      issuer: issuer.value, account: account.value, secret: secret.value,
      algorithm: algorithm.value, digits: Number(digits.value), period: Number(period.value),
    }) }
  }

  function mountSavedPanel(view, id, invoke) {
    const panel = view.querySelector('.auth-workspace-preview')
    const code = panel.querySelector('.auth-code')
    const progress = panel.querySelector('progress')
    const remaining = progress.nextElementSibling
    const copy = panel.querySelector('.auth-actions button')
    const share = panel.querySelector('[data-preview-qr]')
    const read = action => invoke('read_authenticator', { id, action })
    const feedback = status(panel, '')
    panel.querySelector('.preview-note:nth-last-child(2)').textContent = '验证码由设备时间生成。'
    progress.setAttribute('aria-label', '验证码剩余时间')
    let qrDialog
    function closeQR() {
      if (!qrDialog?.open) return
      const canvas = qrDialog.querySelector('canvas')
      canvas.width = canvas.height = 0
      qrDialog.close()
    }
    share.onclick = async () => {
      if (!active() || qrDialog?.open) return
      const dialog = document.createElement('dialog')
      qrDialog = dialog
      dialog.className = 'native-sheet qr-sheet'
      dialog.setAttribute('aria-label', '验证器二维码')
      const title = document.createElement('h2')
      title.textContent = '验证器二维码'
      const message = status(dialog, '二维码包含密钥，请勿分享。')
      const canvas = document.createElement('canvas')
      canvas.hidden = true
      canvas.setAttribute('role', 'img')
      canvas.setAttribute('aria-label', '验证器二维码')
      dialog.append(title, message, canvas, button('关闭', () => dialog.close()))
      dialog.addEventListener('close', () => {
        canvas.width = 0
        canvas.height = 0
        dialog.remove()
        if (qrDialog === dialog) qrDialog = null
      }, { once: true })
      document.body.append(dialog)
      dialog.showModal()
      try {
        const { width, modules } = await read('qr')
        try {
          if (!dialog.open || !active()) return
          const scale = Math.floor(320 / (width + 8))
          canvas.width = canvas.height = (width + 8) * scale
          const context = canvas.getContext('2d')
          context.fillStyle = '#fff'
          context.fillRect(0, 0, canvas.width, canvas.height)
          context.fillStyle = '#000'
          modules.forEach((dark, index) => {
            if (dark) context.fillRect((index % width + 4) * scale,
              (Math.floor(index / width) + 4) * scale, scale, scale)
          })
          canvas.hidden = false
        } finally {
          modules.fill(0)
        }
      } catch {
        if (dialog.open) message.textContent = '无法生成验证器二维码'
      }
    }
    const copyLabel = copy.textContent
    let resetCopy
    let timer
    let disposed = false
    let generation = 0
    let copying = false
    const active = () => !disposed && !document.hidden && document.hasFocus() &&
      view.isConnected && view.getClientRects().length > 0

    function mask(message = '') {
      code.textContent = '••••••'
      code.setAttribute('aria-label', '验证码已隐藏')
      progress.value = 0
      remaining.textContent = message
      copy.disabled = true
    }

    function resetCopyFeedback() {
      clearTimeout(resetCopy)
      copy.textContent = copyLabel
      feedback.textContent = ''
    }

    copy.onclick = async () => {
      if (!active() || copying) return
      const request = generation
      copying = true
      try {
        const result = await read('copy')
        if (request !== generation || !active()) return
        if (result.code) await navigator.clipboard.writeText(result.code)
        if (request !== generation || !active()) return
        clearTimeout(resetCopy)
        copy.textContent = '已复制'
        feedback.textContent = '已复制验证码'
        resetCopy = setTimeout(resetCopyFeedback, 2000)
      } catch {
        if (request === generation && active()) feedback.textContent = '无法复制验证码'
      } finally {
        copying = false
      }
    }

    async function refresh(request) {
      if (request !== generation || disposed) return
      if (active()) {
        try {
          const result = await read('code')
          if (request !== generation || !active()) return
          code.textContent = result.code.replace(/^(\d{3})(\d+)$/, '$1 $2')
          code.setAttribute('aria-label', '验证码 ' + result.code)
          progress.max = result.period
          progress.value = result.remaining
          remaining.textContent = '剩余 ' + result.remaining + ' 秒'
          copy.disabled = false
        } catch {
          if (request !== generation || !active()) return
          mask('无法读取验证码')
        }
      } else {
        mask()
      }
      timer = setTimeout(() => refresh(request), 1000 - Date.now() % 1000)
    }

    function focusChanged(event) {
      generation++
      clearTimeout(timer)
      mask()
      resetCopyFeedback()
      const leaving = event?.type === 'blur' || event?.type === 'pagehide'
      if (leaving || !active()) closeQR()
      if (!leaving && !document.hidden) {
        const request = generation
        timer = setTimeout(() => refresh(request), 0)
      }
    }

    const focusEvents = ['focus', 'blur', 'pagehide']
    for (const event of focusEvents) window.addEventListener(event, focusChanged)
    document.addEventListener('visibilitychange', focusChanged)
    focusChanged()
    return () => {
      disposed = true
      for (const event of focusEvents) window.removeEventListener(event, focusChanged)
      document.removeEventListener('visibilitychange', focusChanged)
      focusChanged({ type: 'blur' })
    }
  }

  window.PocketSSHAuthenticatorPreview = Object.freeze({ mountEditor, mountPanel, mountSavedEditor, mountSavedPanel })
})()
