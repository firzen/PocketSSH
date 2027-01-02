// The shared editor uses the same message shape on the native clients.
const notify = (type, value) => parent.postMessage({ channel: 'pocketssh-note', type, value }, '*')
window.pocketSSHNoteMessage = ({ type, value }) => {
  if (options?.persistent && type === 'edit') notify('edit', value)
  if (options?.persistent && type === 'save') notify('save', window.notes.snapshot().text)
  if (options?.persistent && type === 'image') notify(type, value)
  if (['ready', 'tableError', 'imageError', 'pickImage'].includes(type)) notify(type, value)
}

let attachmentRequest = 0
const pendingAttachments = new Map()
window.pocketResolveAttachment = id => new Promise((resolve, reject) => {
  const token = ++attachmentRequest
  const timeout = setTimeout(() => {
    pendingAttachments.delete(token)
    reject()
  }, 10000)
  pendingAttachments.set(token, url => {
    clearTimeout(timeout)
    if (url) resolve(url)
    else reject()
  })
  notify('resolve-attachment', { id, token })
})

function localizeEditor(options) {
  document.documentElement.lang = options.locale
  document.querySelector('#format').setAttribute('aria-label', options.toolbarLabel)
}

let options
addEventListener('keydown', event => {
  const windows = navigator.userAgent.includes('Windows')
  const command = windows
    ? event.ctrlKey && !event.altKey && !event.metaKey
    : event.metaKey
  if (!options || event.isComposing || event.keyCode === 229 || !command) return
  const key = event.key.toLowerCase()
  if (windows && (key === 'k' || key === 'tab')) {
    event.preventDefault()
    notify('workspace-navigation', { key, backwards: event.shiftKey })
    return
  }
  if (key !== 'w') return
  event.preventDefault()
  if (!event.repeat) notify('close-tab')
})
addEventListener('message', event => {
  if (event.source !== parent || event.data?.channel !== 'pocketssh-note') return
  const { type, value } = event.data
  if (type === 'start' && !options) {
    options = value
    window.notes.start(options)
    localizeEditor(options)
    for (const tool of ['save']) {
      const control = document.querySelector('[data-tool="' + tool + '"]')
      if (control) control.disabled = !options.persistent
    }
    notify('started', true)
  } else if (type === 'attachment-result') {
    pendingAttachments.get(value.token)?.(value.url)
    pendingAttachments.delete(value.token)
  } else if (type === 'insert-attachment' && options?.persistent) {
    window.notes.image(value)
  } else if ((type === 'save-snapshot' || type === 'sync-snapshot') && options?.persistent) {
    if (type === 'sync-snapshot') document.body.inert = true
    notify('save-snapshot', { token: value, text: window.notes.snapshot().text })
  } else if (type === 'sync-release') {
    document.body.inert = false
  } else if (type === 'export-preview' && options) {
    notify('export-preview', window.notes.snapshot().text)
  } else if (type === 'configure' && options) {
    const languageChanged = options.locale !== value.locale
    options = { ...options, ...value }
    window.notes.configure(options)
    if (languageChanged) localizeEditor(options)
  }
})
