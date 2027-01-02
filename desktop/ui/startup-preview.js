(() => {
  const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
  let activeDialog

  function open(scenario = 'create', { onCreate, onExit, allowKeychainMigration = false, allowRemember = false } = {}) {
    if (!['create', 'unlock', 'auto-unlock-failure'].includes(scenario)) {
      throw new RangeError('Unknown startup preview scenario')
    }
    if (activeDialog?.open) activeDialog.close()

    const creating = scenario === 'create'
    const actualCreation = creating && Boolean(onCreate)
    const samplePassword = creating ? null : Array.from(crypto.getRandomValues(new Uint8Array(12)), byte => byte.toString(16).padStart(2, '0')).join('')
    const dialog = document.createElement('dialog')
    dialog.className = 'unlock-surface startup-preview'
    dialog.setAttribute('aria-labelledby', 'startup-preview-title')
    dialog.innerHTML = `
      <form novalidate autocomplete="off">
        <header class="sheet-heading">
          <span class="sheet-symbol startup-shield" aria-hidden="true"></span>
          <div>
            <h2 id="startup-preview-title">${creating ? '创建本机资料' : '解锁 PocketSSH'}</h2>
            <p>本机资料与云端同步共用加密密码</p>
          </div>
        </header>
        <p class="startup-mode-label">${actualCreation ? '本机加密工作区' : '隔离预览 · 请仅使用样本资料'}</p>
        <p>${creating ? '请输入现有同步密码；尚未配置同步时，可在此设置。主机、SSH 凭据与 S3 密钥将加密保存在本机。' : '输入统一加密密码后，本次运行无需再次解锁。'}</p>
        <label>统一加密密码<input name="password" type="password" placeholder="至少 6 个字符" autocomplete="new-password" autofocus></label>
        ${creating ? '' : '<button type="button" data-sample-password>填入随机样本密码</button>'}
        ${creating ? '<label>确认密码<input name="confirmation" type="password" placeholder="再次输入相同密码" autocomplete="new-password"></label>' : ''}
        ${actualCreation && !allowRemember ? '' : `<label class="check-row"><input name="remember" type="checkbox" ${creating ? 'checked' : ''}>在本机保存密码，自动解锁</label>
        <p class="preview-note">未保存时，每次启动输入一次。保存后，密码单独存放在仅当前用户可读的本机文件中。</p>
        ${creating && !actualCreation ? `
          <label class="check-row"><input name="migrate" type="checkbox" checked>迁移旧钥匙串资料</label>
          <p class="preview-note">仅首次迁移需要钥匙串授权；原件保留。取消迁移将建立空白本机资料，可之后通过云端同步恢复。</p>
        ` : ''}`}
        ${actualCreation && allowKeychainMigration ? '<label class="check-row"><input name="migrate" type="checkbox">迁移旧钥匙串资料</label>' : ''}
        <p class="startup-preview-error" role="alert" hidden></p>
        <div class="actions native-actions">
          <button type="button" data-exit>退出</button>
          <button type="submit" class="primary-button">${creating ? '创建并解锁' : '解锁'}</button>
        </div>
      </form>
      <section class="startup-preview-step" aria-labelledby="startup-preview-step-title" hidden>
        <h2 id="startup-preview-step-title" tabindex="-1"></h2>
        <p></p>
        <div class="actions native-actions">
          <button type="button" data-cancel>取消授权</button>
          <button type="button" data-continue class="primary-button"></button>
        </div>
      </section>
    `

    const form = dialog.querySelector('form')
    const { password, confirmation, migrate, remember } = form.elements
    const error = form.querySelector('[role="alert"]')
    const step = dialog.querySelector('section')
    const stepTitle = step.querySelector('h2')
    const cancel = step.querySelector('[data-cancel]')
    const proceed = step.querySelector('[data-continue]')
    let authorizing = false
    let creatingArchive = false

    function showError(message) {
      error.textContent = message
      error.hidden = !message
    }

    function showStep(title, message, needsAuthorization) {
      authorizing = needsAuthorization
      stepTitle.textContent = title
      step.querySelector('p').textContent = message
      cancel.hidden = !needsAuthorization
      proceed.textContent = needsAuthorization ? '允许' : '关闭预览'
      form.hidden = true
      step.hidden = false
      stepTitle.focus()
    }

    function clearPasswords() {
      password.value = ''
      if (confirmation) confirmation.value = ''
    }

    function complete() {
      clearPasswords()
      showStep('已解锁样本', '隔离预览已完成。', false)
    }

    function cancelAuthorization() {
      authorizing = false
      step.hidden = true
      form.hidden = false
      showError('解锁或迁移失败：已取消模拟钥匙串授权。')
      password.focus()
    }

    form.addEventListener('submit', async event => {
      event.preventDefault()
      if (form.hidden || creatingArchive) return
      if (Array.from(segmenter.segment(password.value)).length < 6) {
        showError('请输入至少 6 个字符的统一加密密码')
      } else if (creating && password.value !== confirmation.value) {
        showError('两次输入的密码不一致')
      } else if (actualCreation) {
        const submit = form.querySelector('[type=submit]')
        const exit = form.querySelector('[data-exit]')
        creatingArchive = true
        submit.disabled = exit.disabled = true
        showError('')
        try {
          await onCreate(password.value, dialog, Boolean(migrate?.checked), remember?.checked)
        } catch (creationError) {
          showError(String(creationError))
          clearPasswords()
          password.focus()
        } finally {
          creatingArchive = false
          submit.disabled = exit.disabled = false
        }
      } else if (!creating && password.value !== samplePassword) {
        showError('解锁或迁移失败：样本密码不正确。')
      } else if (migrate?.checked) {
        showError('')
        showStep('模拟钥匙串授权', '允许迁移隔离样本中的旧钥匙串资料？', true)
      } else {
        complete()
      }
    })

    const fillSample = form.querySelector('[data-sample-password]')
    if (fillSample) fillSample.onclick = () => { password.value = samplePassword; password.focus() }
    form.querySelector('[data-exit]').onclick = () => onExit ? onExit() : dialog.close()
    cancel.onclick = cancelAuthorization
    proceed.onclick = () => authorizing ? complete() : dialog.close()
    dialog.addEventListener('cancel', event => {
      if (actualCreation) {
        event.preventDefault()
        if (!creatingArchive) onExit?.()
        return
      }
      if (!authorizing) return
      event.preventDefault()
      cancelAuthorization()
    })
    dialog.addEventListener('close', () => {
      clearPasswords()
      dialog.remove()
      if (activeDialog === dialog) activeDialog = undefined
    })

    if (scenario === 'auto-unlock-failure') {
      showError('自动解锁失败，请输入统一加密密码重试。')
    }

    const unmountLocale = window.PocketSSHLocalizationPreview?.mountTemplate('startup-preview', dialog)
    dialog.addEventListener('close', () => unmountLocale?.(), { once: true })
    activeDialog = dialog
    document.body.append(dialog)
    dialog.showModal()
    password.focus()
    return dialog
  }

  window.PocketSSHStartupPreview = Object.freeze({ open })
})()
