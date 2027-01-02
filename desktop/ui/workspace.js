const nativeInvoke = window.__TAURI__.core.invoke
const syncWrites = new Set(['save_note', 'change_note', 'duplicate_note', 'save_host', 'delete_host', 'change_group', 'save_authenticator'])
async function invoke(command, args) {
  const result = await nativeInvoke(command, args)
  if (!nativeSettings && (syncWrites.has(command) || (command === 'database_profiles' && ['save', 'delete'].includes(args?.request?.op)))) {
    queueS3Automatic(5000)
  }
  return result
}
const workspaceLocale = window.PocketSSHLocalizationPreview
const localize = workspaceLocale.localize
const nativeSettings = window.__pocketsshSettings
const windowsDesktop = navigator.userAgent.includes('Windows')
const commandModifier = event => windowsDesktop
  ? event.ctrlKey && !event.altKey && !event.metaKey
  : event.metaKey
const terminalWorkspaceShortcut = event => windowsDesktop && commandModifier(event) &&
  event.shiftKey && /^[bfiknrtw]$/i.test(event.key)
if (windowsDesktop) {
  const paths = {
    server: '<rect x="3" y="3" width="18" height="8" rx="2"/><rect x="3" y="13" width="18" height="8" rx="2"/><path d="M6 7h1m-1 10h1m7-10h4m-4 10h4"/>',
    database: '<ellipse cx="12" cy="5.5" rx="7" ry="3"/><path d="M5 5.5v13c0 1.7 3.1 3 7 3s7-1.3 7-3v-13M5 12c0 1.7 3.1 3 7 3s7-1.3 7-3"/>',
    note: '<rect x="4" y="3" width="16" height="18" rx="2"/><path d="M8 8h8m-8 4h8m-8 4h5"/>',
    auth: '<circle cx="12" cy="12" r="9"/><path d="m11 7-2 10m6-10-2 10M8 10h9M7 14h9"/>',
    appearance: '<path d="M12 3a9 9 0 0 0 0 18h1a2 2 0 0 0 1.4-3.4 1.5 1.5 0 0 1 1-2.6H18a3 3 0 0 0 3-3c0-5-4-9-9-9Z"/><path d="M7 11h.1M9 7h.1m4-1h.1m4 3h.1"/>',
    terminal: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="m7 8 4 4-4 4m6 0h4"/>',
    sync: '<path d="M20 5v5h-5M4 19v-5h5m-4-4a7.5 7.5 0 0 1 12.5-4L20 10M4 14l2.5 4A7.5 7.5 0 0 0 19 14"/>',
    about: '<circle cx="12" cy="12" r="9"/><path d="M12 8h.1M12 11v5"/>',
    settings: '<path d="m10 3-.7 2.5-1.7 1-2.5-.7-2 3.4L5 11v2l-1.9 1.8 2 3.4 2.5-.7 1.7 1L10 21h4l.7-2.5 1.7-1 2.5.7 2-3.4L19 13v-2l1.9-1.8-2-3.4-2.5.7-1.7-1L14 3Z"/><circle cx="12" cy="12" r="3"/>',
    close: '<path d="m5 5 14 14m0-14L5 19"/>',
    connected: '<circle cx="12" cy="12" r="8" fill="black" stroke="none"/>',
    disconnected: '<circle cx="12" cy="12" r="8"/>',
    warning: '<path d="M12 3 22 21H2ZM12 9v5m0 3h.1"/>',
  }
  const root = document.documentElement
  for (const [name, path] of Object.entries(paths)) {
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">' + path + '</svg>'
    root.style.setProperty('--symbol-' + name, 'url("data:image/svg+xml,' + encodeURIComponent(svg) + '")')
  }
  root.classList.add('native-symbols')
} else if (/Mac/.test(navigator.platform)) {
  nativeInvoke('workspace_macos_symbols').then(symbols => {
    const root = document.documentElement
    for (const [name, png] of Object.entries(symbols ?? {})) {
      root.style.setProperty('--symbol-' + name, 'url("data:image/png;base64,' + png + '")')
    }
    if (symbols?.server) root.classList.add('native-symbols')
  }).catch(() => {})
}
let aboutPanelMounted = false
const byId = id => document.getElementById(id)
if (windowsDesktop) byId('workspace-search-shortcut').textContent = 'Ctrl+K'
const sessions = new Map()
const input = byId('input')
if (windowsDesktop) document.addEventListener('focusin', event => {
  byId('workspace-search-shortcut').textContent = event.target === input ? 'Ctrl+Shift+K' : 'Ctrl+K'
})
const output = byId('output')
const connectDialog = byId('connect-dialog')
const vaultDialog = byId('vault-dialog')
const hostDialog = byId('host-dialog')
let editingHost = null
let hostWriteInProgress = false
const trustDialog = byId('trust-dialog')
const pasteDialog = byId('paste-dialog')
const sessionDialog = byId('session-dialog')
const sessionMenu = byId('session-menu')
let sessionTarget = null
let replaceTarget = null
let selected = null
let selectedNote = null
let previewProject = null
const previewTabs = new Set()
let pendingPreviewClose = null
let editorCaptureSurface = null
const openNotes = new Map()
let workspaceNotes = []
let savedGroups = []
let groupWritePending = false
let workspacePreviewProjects = []
let workspaceRevision = 0
let trustTarget = null
let pasteTarget = null
let composing = false
let paintedFrame = Symbol()
let workspaceHosts = []
let workspaceUnlocked = false
let workspaceArchiveOpen = false
let workspaceWindowHidden = false
const previewGroups = new Map()
let draggedProject = null
let draggedSession = null
let visibleProjects = []
let selectedHost = null
const collapsedGroups = new Set()
const searchCollapsedGroups = new Set()
const collapsedCategories = new Set()
const searchCollapsedCategories = new Set()
let categoryView = false
const workspaceAuthenticatorRows = new Map()
let workspaceCodeTimer
let workspaceCodeGeneration = 0
let workspaceCodePending = false

function maskWorkspaceCode(code, digits) {
  const mask = '•'.repeat(digits)
  if (code.textContent !== mask) code.textContent = mask
  code.classList.remove('expiring')
}

function workspaceCodesActive() {
  return workspaceArchiveOpen && !workspaceWindowHidden && !document.hidden && document.hasFocus()
}

function scheduleWorkspaceCodes(delay = 0) {
  if (!workspaceAuthenticatorRows.size || !workspaceCodesActive() || workspaceCodePending || workspaceCodeTimer != null) return
  workspaceCodeTimer = setTimeout(refreshWorkspaceCodes, delay)
}

async function refreshWorkspaceCodes() {
  workspaceCodeTimer = null
  if (!workspaceCodesActive()) return
  const generation = workspaceCodeGeneration
  const viewport = byId('hosts').closest('.workspace-tree').getBoundingClientRect()
  const visible = [...workspaceAuthenticatorRows].filter(([, { code, digits }]) => {
    const rect = code.getBoundingClientRect()
    const shown = rect.height > 0 && rect.bottom > viewport.top && rect.top < viewport.bottom
    if (!shown) maskWorkspaceCode(code, digits)
    return shown
  })
  if (!visible.length) return
  workspaceCodePending = true
  try {
    const codes = await invoke('read_authenticator_sidebar_codes', { ids: visible.map(([id]) => id) })
    if (generation !== workspaceCodeGeneration || !workspaceCodesActive()) return
    for (const [id, { code, digits }] of visible) {
      if (workspaceAuthenticatorRows.get(id)?.code !== code) continue
      const current = codes?.[id]
      if (typeof current?.code !== 'string') {
        maskWorkspaceCode(code, digits)
        continue
      }
      if (code.textContent !== current.code) code.textContent = current.code
      code.classList.toggle('expiring', current.remaining <= 5)
    }
  } catch {
    for (const [, { code, digits }] of visible) maskWorkspaceCode(code, digits)
  } finally {
    workspaceCodePending = false
    scheduleWorkspaceCodes(generation === workspaceCodeGeneration ? 1000 - Date.now() % 1000 : 0)
  }
}

function maskWorkspaceCodes() {
  workspaceCodeGeneration++
  clearTimeout(workspaceCodeTimer)
  workspaceCodeTimer = null
  for (const { code, digits } of workspaceAuthenticatorRows.values()) maskWorkspaceCode(code, digits)
}

function activeCollapsedGroups(query) {
  if (categoryView) return query ? searchCollapsedCategories : collapsedCategories
  return query ? searchCollapsedGroups : collapsedGroups
}

function setCategoryView(enabled) {
  categoryView = enabled
  for (const control of document.querySelectorAll('[data-project-view]')) {
    control.setAttribute('aria-pressed', String((control.dataset.projectView === 'category') === enabled))
  }
  byId('group-view').setAttribute('aria-pressed', String(!enabled))
  byId('category-view').setAttribute('aria-pressed', String(enabled))
  renderHosts()
}
const terminalForeground = 0xe5e5e5
const terminalBackground = 0x12151c
function terminalColor(value) {
  if (value === terminalForeground) return 'var(--terminal-foreground)'
  if (value === terminalBackground) return 'var(--terminal)'
  return '#' + Number(value).toString(16).padStart(6, '0')
}

const terminal = (op, id, fields = {}) => invoke('terminal', { op, id, fields })
function failure(error) {
  byId('error').textContent = String(error)
  byId('error').hidden = false
}
function button(label, action) {
  const control = document.createElement('button')
  control.textContent = label
  control.onclick = action
  return control
}
document.addEventListener('click', event => {
  const control = event.target.closest('button[data-dismiss]')
  if (!control || control.onclick || event.defaultPrevented) return
  const dialog = control.closest('dialog')
  if (dialog?.id === control.dataset.dismiss) dialog.close()
})
async function closeNote(id) {
  const note = openNotes.get(id)
  if (note?.persistent) {
    const editor = note.view && draftEditors.get(note.view)
    if (editor && !await editor.flush()) return
    if (openNotes.get(id) !== note) return
  }
  detachNote(id)
}
function detachNote(id) {
  const wasActive = !previewProject && selectedNote === id
  openNotes.get(id)?.unmountLocale?.()
  openNotes.get(id)?.view?.remove()
  openNotes.delete(id)
  if (selectedNote === id) selectedNote = null
  renderTabs()
  const fallback = wasActive && !composing ? byId('tabs').lastElementChild?.firstElementChild : null
  if (fallback) {
    fallback.click()
    focusAfterTabClose()
    return
  }
  renderFrame()
  if (wasActive) focusAfterTabClose()
}
function reorderSession(from, target) {
  const order = [...sessions.values()]
  const source = order.findIndex(session => session.id === from)
  const destination = order.findIndex(session => session.id === target)
  if (source < 0 || destination < 0 || source === destination) return
  order.splice(destination, 0, order.splice(source, 1)[0])
  sessions.clear()
  for (const session of order) sessions.set(session.id, session)
  renderTabs()
}
function renderTabs() {
  const terminals = []
  const notes = []
  const databases = []
  const authenticators = []
  const sidebar = []
  for (const session of sessions.values()) {
    const label = session.nickname || session.title
    const link = button(label, () => select(session.id))
    link.setAttribute('aria-current', String(!previewProject && selectedNote === null && session.id === selected))
    sidebar.push(link)
    const tab = document.createElement('span')
    const close = button('×', () => closeSession(session))
    localize(close, '关闭 {0}', 'aria-label', session.title)
    tab.append(link.cloneNode(true), close)
    tab.firstChild.onclick = () => select(session.id)
    tab.firstChild.oncontextmenu = event => {
      event.preventDefault()
      showSessionActions(session, tab.firstChild)
    }
    tab.firstChild.onkeydown = event => {
      if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) {
        event.preventDefault()
        showSessionActions(session, tab.firstChild)
      }
    }
    tab.dataset.sessionTab = session.id
    tab.dataset.sessionSymbol = sessionSymbol(session.frame)
    tab.draggable = true
    tab.ondragstart = event => {
      draggedSession = session.id
      event.dataTransfer.setData('application/x-pocketssh-session', String(session.id))
      event.dataTransfer.effectAllowed = 'move'
    }
    tab.ondragend = () => { draggedSession = null }
    tab.ondragover = event => {
      if (draggedSession !== null && draggedSession !== session.id) event.preventDefault()
    }
    tab.ondrop = event => {
      if (draggedSession === null) return
      event.preventDefault()
      reorderSession(draggedSession, session.id)
      draggedSession = null
    }
    terminals.push(tab)
  }
  for (const note of openNotes.values()) {
    const wrapper = document.createElement('span')
    const activate = button(note.title, () => activateNote(note.id))
    activate.setAttribute('aria-current', String(!previewProject && note.id === selectedNote))
    const close = button('×', () => closeNote(note.id))
    localize(close, '关闭 {0}', 'aria-label', note.title)
    wrapper.dataset.noteTab = note.id
    wrapper.append(activate, close)
    notes.push(wrapper)
  }
  for (const preview of previewTabs) {
    const wrapper = document.createElement('span')
    wrapper.dataset.previewTab = preview.kind
    const tab = button(preview.title, () => activateProjectPreview(preview))
    tab.setAttribute('aria-current', String(preview === previewProject))
    const close = button('×', () => requestPreviewClose(preview))
    localize(close, '关闭 {0}', 'aria-label', preview.title)
    wrapper.append(tab, close)
    if (preview.kind === 'mysql' || preview.kind === 'postgres') databases.push(wrapper)
    else if (preview.kind === 'auth') authenticators.push(wrapper)
    else notes.push(wrapper)
  }
  const tabs = [...databases, ...terminals, ...authenticators, ...notes]
  const tabList = byId('tabs')
  tabList.replaceChildren(...tabs)
  tabList.querySelector('button[aria-current=true]')?.parentElement.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  byId('session-placeholder').hidden = tabs.length !== 0
  byId('duplicate-current').hidden = Boolean(previewProject) || selectedNote !== null || !sessions.has(selected)
  localize(byId('session-count'), '{0} 个会话', 'textContent', sessions.size + databases.length)
  byId('session-protocol').textContent = previewProject?.kind === 'postgres' ? 'PostgreSQL'
    : previewProject?.kind === 'mysql' ? 'MySQL' : selectedNote !== null ? 'Markdown' : 'SSH · UTF-8'
  byId('sessions').replaceChildren(...sidebar)
}
const previewScrollPositions = new WeakMap()
function mountPreviewView(container, view) {
  const previous = container.firstElementChild
  if (previous === (view ?? null)) return
  if (previous) previewScrollPositions.set(previous, container.scrollTop)
  container.replaceChildren(...(view ? [view] : []))
  if (view) container.scrollTop = previewScrollPositions.get(view) ?? 0
}
function renderFrame() {
  const surface = byId('project-workspace-preview')
  if (previewProject) {
    surface.hidden = false
    const database = Boolean(previewProject.databaseIdentity)
    const authenticator = previewProject.savedAuthenticator
    const label = database ? '数据库工作区' : authenticator ? '验证器' : '界面预览'
    localize(surface, database || authenticator ? label : '项目工作区界面预览', 'aria-label')
    localize(surface.querySelector('.preview-strip > span'), label)
    localize(byId('close-project-workspace'), database ? '关闭连接' : authenticator ? '关闭验证器' : '关闭预览')
  }
  const body = byId('project-workspace-body')
  const sidebar = byId('database-objects')
  const view = previewProject?.view
  const objects = previewProject?.objects
  mountPreviewView(body, view)
  surface.hidden = !previewProject
  if (objects) sidebar.hidden = false
  mountPreviewView(sidebar, objects)
  sidebar.hidden = !objects
  if (previewProject) {
    localize(byId('status'), '')
    for (const id of ['empty', 'terminal', 'note']) byId(id).hidden = true
    return
  }
  const note = openNotes.get(selectedNote)
  byId('note').hidden = !note
  if (note) {
    localize(byId('status'), '')
    byId('empty').hidden = true
    byId('terminal').hidden = true
    if (!note.view) {
      note.view = document.createElement('div')
      note.view.className = 'note-tab-view'
      note.view.append(byId('note-workspace').content.cloneNode(true))
      byId('note-editor-view').append(note.view)
      note.unmountLocale = workspaceLocale.mountTemplate('note-workspace', note.view)
      setupNoteView(note.view, note)
    }
    for (const tab of openNotes.values()) {
      if (tab.view) tab.view.hidden = tab !== note
    }
    return
  }
  const session = sessions.get(selected)
  if (!session) localize(byId('status'), '')
  byId('empty').hidden = Boolean(session)
  byId('terminal').hidden = !session
  if (!session) return
  const frame = session.frame
  localize(byId('status'), frame?.status ?? '连接中')
  renderTransferStatus(session)
  if (frame?.ended) cancelUpload(uploadRuns.get(session.id))
  renderUploadStatus()
  if (paintedFrame === frame) return
  paintedFrame = frame
  const fragment = document.createDocumentFragment()
  let row = 0
  let run = null
  let style = ''
  for (const [y, x, text, foreground, background, bold, underline, wide] of frame?.cells ?? []) {
    if (y > row) {
      fragment.append('\n'.repeat(y - row))
      row = y
      run = null
    }
    const cursor = !frame.hideCursor && y === frame.cursor[0] && x === frame.cursor[1]
    const nextStyle = [foreground, background, bold, underline, cursor].join()
    if (!run || style !== nextStyle) {
      run = document.createElement('span')
      if (foreground !== terminalForeground) run.style.color = terminalColor(foreground)
      if (background !== terminalBackground) run.style.backgroundColor = terminalColor(background)
      if (bold) run.style.fontWeight = 'bold'
      if (underline) run.style.textDecoration = 'underline'
      if (cursor) run.className = 'cursor'
      fragment.append(run)
      style = nextStyle
    }
    run.append(text || (wide ? '  ' : ' '))
  }
  output.replaceChildren(fragment)
  if (!composing && frame?.cursor) {
    input.style.top = (8 + frame.cursor[0] * terminalLineHeight()) + 'px'
    input.style.left = `calc(8px + ${frame.cursor[1]}ch)`
  }
}
function focusTerminal() {
  if (selected !== null && selectedNote === null && !previewProject && !document.querySelector('dialog[open]')) input.focus({ preventScroll: true })
}
function focusAfterTabClose() {
  if (document.querySelector('dialog[open]')) return
  const tabs = byId('tabs')
  if (!tabs.querySelector('[aria-current=true]') && !composing) {
    tabs.lastElementChild?.firstElementChild.click()
  }
  if (previewProject && previewProject.view.contains(document.activeElement)) return
  focusTerminal()
  if (document.activeElement === input) return
  const target = tabs.querySelector('[aria-current=true]') ?? byId('toggle-sidebar')
  target.focus({ preventScroll: true })
}
function select(id) {
  if (composing || !sessions.has(id)) return
  selected = id
  previewProject = null
  selectedNote = null
  renderTabs()
  renderFrame()
  resize()
  focusTerminal()
}
async function closeSession(session) {
  if (!session.frame?.ended && !window.confirm('关闭会话？连接将断开。')) return
  try {
    cancelUpload(uploadRuns.get(session.id))
    await terminal('close', session.id)
    uploadResults.delete(session.id)
    const ids = [...sessions.keys()]
    const index = ids.indexOf(session.id)
    sessions.delete(session.id)
    const wasActive = selected === session.id && selectedNote === null && !previewProject
    if (selected === session.id) selected = ids[index + 1] ?? ids[index - 1] ?? null
    renderTabs()
    renderFrame()
    if (wasActive) focusAfterTabClose()
  } catch (error) { failure(error) }
}

function addSession(id, endpoint, title, replacing, generation) {
  if (workspaceWindowHidden || generation !== workspaceWindowGeneration) {
    terminal('close', id).catch(failure)
    return
  }
  const next = { id, title, endpoint, nickname: replacing?.nickname ?? '', frame: null, size: '' }
  if (replacing && sessions.has(replacing.id)) {
    const ordered = [...sessions.values()].map(session => session.id === replacing.id ? next : session)
    sessions.clear()
    for (const session of ordered) sessions.set(session.id, session)
    cancelUpload(uploadRuns.get(replacing.id))
    uploadResults.delete(replacing.id)
    terminal('close', replacing.id).catch(failure)
  } else sessions.set(id, next)
  select(id)
}
function fillConnect(host, replacing = null) {
  resetConnectForm(host.group)
  const fields = connectForm.elements
  replaceTarget = replacing
  fields.displayName.value = host.name ?? replacing?.title ?? ''
  fields.address.value = host.address
  fields.port.value = host.port
  fields.username.value = host.user ?? host.username
  clearCredentials(fields)
  connectDialog.showModal()
  selectAuthentication('password')
  fields.password.focus()
}
async function openHost(host, replacing = null) {
  if (!host.hasCredential) {
    fillConnect(host, replacing)
    return
  }
  try {
    const generation = workspaceWindowGeneration
    const { id } = await invoke('connect_saved', { id: host.id })
    addSession(id, host, host.name, replacing, generation)
  } catch (error) { failure(error) }
}
function showSessionActions(session, anchor) {
  sessionTarget = session
  sessionMenu.querySelector('[data-session-action="upload"]').disabled =
    session.frame?.status !== '已连接' || session.frame.ended || Boolean(uploadDraft || uploadRuns.has(session.id))
  const box = anchor.getBoundingClientRect()
  sessionMenu.hidden = false
  sessionMenu.style.left = Math.max(4, Math.min(box.left, innerWidth - sessionMenu.offsetWidth - 4)) + 'px'
  sessionMenu.style.top = Math.min(box.bottom + 4, innerHeight - sessionMenu.offsetHeight - 4) + 'px'
  sessionMenu.querySelector('button').focus()
}
function closeSessionMenu() {
  sessionMenu.hidden = true
}
sessionMenu.onkeydown = event => {
  const buttons = [...sessionMenu.querySelectorAll('button:not(:disabled)')]
  if (event.key === 'Escape') {
    event.preventDefault()
    closeSessionMenu()
    focusTerminal()
  } else if (['ArrowUp', 'ArrowDown'].includes(event.key)) {
    event.preventDefault()
    const index = buttons.indexOf(document.activeElement)
    buttons[(index + (event.key === 'ArrowDown' ? 1 : -1) + buttons.length) % buttons.length].focus()
  }
}
document.addEventListener('pointerdown', event => {
  if (!event.target.closest('#session-menu')) closeSessionMenu()
})
for (const control of sessionMenu.querySelectorAll('button[data-session-action]')) {
  control.onclick = () => {
    const session = sessionTarget
    closeSessionMenu()
    if (!session) return
    switch (control.dataset.sessionAction) {
      case 'duplicate': openHost(session.endpoint); break
      case 'reconnect': openHost(session.endpoint, session); break
      case 'rename':
        byId('session-title').textContent = '重命名标签'
        byId('rename-session').elements.nickname.value = session.nickname
        sessionDialog.showModal()
        break
      case 'close': closeSession(session); break
      case 'upload':
        openUpload(session)
        break
    }
  }
}
const uploadPicker = byId('upload-file-picker')
const uploadDialog = byId('upload-preview')
const uploadNative = byId('upload-native-picker')
const uploadSubmit = byId('upload-submit')
const uploadDirectory = byId('upload-directory')
const uploadMessage = uploadDialog.querySelector('.upload-preview-status')
const uploadProgress = byId('upload-progress')
let uploadDraft = null
const uploadRuns = new Map()
const uploadResults = new Map()
let conflictRun = null

function uploadRequest(session, kind, fields = {}) {
  return invoke('sftp_upload', { session: session.id, request: { kind, ...fields } })
}
function renderUploadFiles(names = [...uploadPicker.files].map(file => file.name)) {
  const list = byId('upload-files')
  list.replaceChildren()
  for (const name of names.length ? names : ['尚未选择文件']) {
    const row = document.createElement('li')
    row.classList.toggle('upload-file', names.length > 0)
    row.textContent = name
    list.append(row)
  }
}
function configureUploadSheet(preview) {
  uploadPicker.closest('label').hidden = !preview
  uploadNative.hidden = preview
  uploadNative.disabled = false
  byId('upload-simulate').hidden = !preview
  uploadSubmit.disabled = true
  uploadMessage.hidden = !preview
  uploadMessage.textContent = '界面预览，暂不上传文件。'
}
function openUploadPreview(session) {
  configureUploadSheet(true)
  byId('upload-session-title').textContent = session.endpoint.user + '@' + session.endpoint.address
  uploadPicker.value = ''
  uploadDirectory.value = ''
  renderUploadFiles()
  uploadDialog.showModal()
}
async function openUpload(session) {
  if (uploadDraft || uploadRuns.has(session.id) || session.frame?.status !== '已连接' || session.frame.ended) return
  configureUploadSheet(false)
  const draft = { session, selection: null }
  uploadDraft = draft
  byId('upload-session-title').textContent = session.endpoint.user + '@' + session.endpoint.address
  uploadDirectory.value = ''
  renderUploadFiles([])
  uploadDialog.showModal()
  try {
    const { directory } = await uploadRequest(session, 'directory')
    if (uploadDraft === draft && !uploadDirectory.value) uploadDirectory.value = directory ?? ''
  } catch {}
}
uploadPicker.onchange = () => renderUploadFiles()
async function selectUploadFiles(draft, kind, fields) {
  uploadNative.disabled = true
  uploadSubmit.disabled = true
  uploadMessage.hidden = true
  try {
    const selection = await uploadRequest(draft.session, kind, fields)
    if (!selection) return
    if (uploadDraft !== draft) {
      await uploadRequest(draft.session, 'release', { token: selection.token })
      return
    }
    draft.selection = selection
    renderUploadFiles(selection.names)
  } catch (error) {
    if (uploadDraft !== draft) return
    uploadMessage.textContent = String(error)
    uploadMessage.hidden = false
  } finally {
    if (uploadDraft === draft) {
      uploadNative.disabled = false
      uploadSubmit.disabled = !draft.selection?.names.length
    }
  }
}
uploadNative.onclick = () => {
  if (uploadDraft) void selectUploadFiles(uploadDraft, 'select')
}
window.receiveNativeUploadDrop = ({ token, x, y }) => {
  const session = sessions.get(selected)
  if (!session || document.querySelector('dialog[open]') || workspaceWindowHidden ||
      !document.elementFromPoint(x, y)?.closest('#screen')) return
  void openUpload(session)
  if (uploadDraft?.session === session) void selectUploadFiles(uploadDraft, 'drop', { drop_token: token })
}
uploadDialog.addEventListener('close', () => {
  if (uploadDialog.open) return
  const draft = uploadDraft
  uploadDraft = null
  if (draft?.selection) {
    uploadRequest(draft.session, 'release', { token: draft.selection.token }).catch(() => {})
  }
  uploadPicker.value = ''
  renderUploadFiles([])
})

function renderUploadStatus() {
  const run = uploadRuns.get(selected)
  const result = uploadResults.get(selected)
  uploadProgress.hidden = !run && !result
  if (uploadProgress.hidden) return
  byId('upload-progress-file').textContent = run?.name ?? result.title
  const progress = byId('upload-progress-bytes')
  progress.hidden = !run
  if (run?.progress?.total) {
    progress.max = run.progress.total
    progress.value = run.progress.sent
  } else progress.removeAttribute('value')
  byId('upload-cancel').hidden = !run
  byId('upload-cancel').disabled = Boolean(run?.cancelled)
  byId('upload-details').hidden = !result || Boolean(run)
  if (run?.resolveConflict && selectedNote === null && !previewProject && !workspaceWindowHidden && !conflictRun && !document.querySelector('dialog[open]')) {
    conflictRun = run
    byId('upload-conflict-path').textContent = run.conflictPath
    byId('upload-conflict-apply-batch').checked = false
    uploadConflict.querySelector('.preview-note').hidden = true
    uploadConflict.showModal()
  }
}
function finishUploadConflict(run, choice, apply = false) {
  if (conflictRun === run) {
    conflictRun = null
    uploadConflict.close()
  }
  const resolve = run.resolveConflict
  run.resolveConflict = null
  resolve?.({ choice, apply })
}
function cancelUpload(run) {
  if (!run || run.cancelled) return
  run.cancelled = true
  finishUploadConflict(run, 'cancel')
  uploadRequest(run.session, 'cancel', { token: run.token }).catch(() => {})
  renderUploadStatus()
}
byId('upload-cancel').onclick = () => cancelUpload(uploadRuns.get(selected))
function showUploadResult(result) {
  byId('upload-result-title').textContent = result.title
  byId('upload-result-description').textContent = result.error ?? 'SFTP'
  byId('upload-result-counts').textContent = result.counts
  byId('upload-result-preview').showModal()
}
byId('upload-details').onclick = () => {
  const result = uploadResults.get(selected)
  if (result) showUploadResult(result)
}
async function sendUploadBatch(run, directory) {
  const { session, token, names } = run
  let completed = 0
  let skipped = 0
  let batchChoice
  let error
  try {
    for (const [index, name] of names.entries()) {
      if (run.cancelled) break
      run.name = name
      run.progress = null
      renderUploadStatus()
      const check = await uploadRequest(session, 'check', { token, index, directory })
      if (run.cancelled) break
      directory = check.directory
      let choice
      if (check.exists) {
        if (batchChoice) choice = batchChoice
        else {
          const decision = await new Promise(resolve => {
            run.resolveConflict = resolve
            run.conflictPath = directory.replace(/\/$/, '') + '/' + name
            renderUploadStatus()
          })
          choice = decision.choice
          if (decision.apply) batchChoice = choice
        }
        if (run.cancelled || choice === 'cancel') break
        if (choice === 'skip') {
          skipped++
          continue
        }
      }
      let sending = true
      const timer = setInterval(async () => {
        try {
          const status = await uploadRequest(session, 'status', { token })
          if (!sending || !status.busy) return
          run.progress = status
          renderUploadStatus()
        } catch {}
      }, 200)
      try {
        await uploadRequest(session, 'send', { token, index, overwrite: choice === 'replace' })
        completed++
      } finally {
        sending = false
        clearInterval(timer)
      }
    }
  } catch (failure) {
    if (!run.cancelled) error = String(failure)
  } finally {
    await uploadRequest(session, 'release', { token }).catch(() => {})
    uploadRuns.delete(session.id)
    if (!workspaceWindowHidden && sessions.has(session.id)) {
      const failed = error ? 1 : 0
      const result = {
        title: run.cancelled ? '上传已停止' : error ? '上传失败' : '上传完成',
        error,
        counts: '完成 ' + completed + '，跳过 ' + skipped +
          '，失败 ' + failed + '，未处理 ' + (names.length - completed - skipped - failed)
      }
      uploadResults.set(session.id, result)
      if (selected === session.id && selectedNote === null && !previewProject &&
          !document.querySelector('dialog[open]')) showUploadResult(result)
    }
    renderUploadStatus()
  }
}
uploadSubmit.onclick = () => {
  const draft = uploadDraft
  if (!draft?.selection || uploadRuns.has(draft.session.id)) return
  const directory = uploadDirectory.value.trim()
  uploadDraft = null
  const run = { session: draft.session, ...draft.selection, cancelled: false }
  uploadResults.delete(draft.session.id)
  uploadRuns.set(draft.session.id, run)
  uploadDialog.close()
  void sendUploadBatch(run, directory)
}
byId('rename-session').onsubmit = event => {
  event.preventDefault()
  if (sessionTarget) sessionTarget.nickname = event.currentTarget.elements.nickname.value.trim()
  renderTabs()
  sessionDialog.close()
}
sessionDialog.onclose = () => {
  sessionTarget = null
  focusTerminal()
}
const uploadConflict = byId('upload-conflict-preview')
const uploadExamples = ['/example/reports/summary.md', '/example/reports/details.md']
let uploadSimulation = null

function showUploadConflict() {
  uploadConflict.querySelector('.preview-note').hidden = false
  byId('upload-conflict-path').textContent = uploadExamples[uploadSimulation.index]
  byId('upload-conflict-apply-batch').checked = false
  uploadConflict.showModal()
}
function resolveUploadConflict(choice) {
  const run = uploadSimulation
  if (!run) return
  if (choice !== 'cancel') {
    const remaining = uploadExamples.length - run.index
    const count = byId('upload-conflict-apply-batch').checked ? remaining : 1
    run[choice === 'skip' ? 'skipped' : 'completed'] += count
    run.index += count
  }
  uploadConflict.close()
  if (choice !== 'cancel' && run.index < uploadExamples.length) {
    showUploadConflict()
    return
  }
  byId('upload-result-title').textContent = choice === 'cancel' ? '已取消剩余上传' : '上传预览完成'
  byId('upload-result-description').textContent = '模拟上传结果'
  byId('upload-result-counts').textContent = '完成 ' + run.completed + '，跳过 ' + run.skipped +
    '，失败 0，未处理 ' + (uploadExamples.length - run.index)
  uploadSimulation = null
  byId('upload-result-preview').showModal()
}
byId('upload-simulate').onclick = () => {
  byId('upload-preview').close()
  uploadSimulation = { index: 0, skipped: 0, completed: 0 }
  showUploadConflict()
}
for (const control of uploadConflict.querySelectorAll('[data-upload-choice]')) {
  control.onclick = () => {
    const choice = control.dataset.uploadChoice
    if (conflictRun) {
      if (choice === 'cancel') cancelUpload(conflictRun)
      else finishUploadConflict(conflictRun, choice, byId('upload-conflict-apply-batch').checked)
    } else resolveUploadConflict(choice)
  }
}
uploadConflict.oncancel = event => {
  event.preventDefault()
  if (conflictRun) cancelUpload(conflictRun)
  else resolveUploadConflict('cancel')
}
const transfer = byId('transfer-status')
const transferButton = transfer.querySelector('button')
let zmodemPrompt = null

function zmodemRequest(session, state, action) {
  return invoke('terminal_zmodem', { session: session.id, serial: state.serial, action })
}
function offerZmodem() {
  if (zmodemPrompt || workspaceWindowHidden || document.querySelector('dialog[open]')) return
  const session = [...sessions.values()].find(tab =>
    !tab.frame?.ended && tab.frame?.zmodem?.phase === 'choose' &&
    tab.zmodemPrompted !== tab.frame.zmodem.serial)
  if (!session) return
  const state = session.frame.zmodem
  session.zmodemPrompted = state.serial
  zmodemPrompt = session
  zmodemRequest(session, state, 'choose').catch(error => {
    if (!workspaceWindowHidden && sessions.get(session.id) === session && !session.frame?.ended &&
        session.frame?.zmodem?.serial === state.serial) failure(error)
  }).finally(() => {
    zmodemPrompt = null
    if (selected === session.id && !workspaceWindowHidden && !document.querySelector('dialog[open]')) focusTerminal()
  })
}
function renderTransferStatus(session) {
  const state = session.frame?.zmodem
  const phase = state?.phase ?? 'idle'
  transfer.hidden = phase === 'idle' || state.serial === session.zmodemDismissed
  if (transfer.hidden) return
  const active = phase === 'active'
  const waiting = phase === 'choose'
  const progress = transfer.querySelector('progress')
  localize(transfer.querySelector('span'), waiting ? '等待选择 ZMODEM 文件或目录'
    : active ? 'ZMODEM · ' + (state.name ?? '') : (state.message ?? ''))
  progress.hidden = !active
  const total = Number(state.total) || 0
  const bytes = Number(state.bytes) || 0
  if (total > 0) {
    progress.max = total
    progress.value = Math.min(bytes, total)
  } else progress.removeAttribute('value')
  const count = transfer.querySelector('output')
  if (active) count.textContent = bytes + ' / ' + total + ' B'
  else if (state.completed > 0) localize(count, '已完成 {0} 个文件', 'textContent', state.completed)
  else count.textContent = ''
  transferButton.disabled = phase === 'cancelling' || ((active || waiting) && session.zmodemCancelling === state.serial)
  localize(transferButton, active || waiting || phase === 'cancelling' ? '取消传输' : '关闭')
}
transferButton.onclick = async () => {
  const session = sessions.get(selected)
  const state = session?.frame?.zmodem
  if (!state || state.phase === 'idle' || transferButton.disabled) return
  if (!['choose', 'active', 'cancelling'].includes(state.phase)) {
    session.zmodemDismissed = state.serial
    renderTransferStatus(session)
    focusTerminal()
    return
  }
  session.zmodemCancelling = state.serial
  renderTransferStatus(session)
  try {
    await zmodemRequest(session, state, 'cancel')
  } catch (error) {
    session.zmodemCancelling = null
    if (sessions.get(session.id) === session && !workspaceWindowHidden && !session.frame?.ended) failure(error)
  } finally {
    if (selected === session.id) renderTransferStatus(session)
  }
}
const historyDialog = byId('history-preview')
const historyQuery = byId('history-query')
let historyText = ''
let historyPosition = 0
let historySession = null
let historyRequest = 0
let historyFallback = ''
function renderHistory(delta = 0) {
  const query = historyQuery.value.toLocaleLowerCase()
  const source = historyText.toLocaleLowerCase()
  const matches = []
  if (query) {
    for (let offset = source.indexOf(query); offset !== -1; offset = source.indexOf(query, offset + query.length)) matches.push(offset)
  }
  if (matches.length) historyPosition = (historyPosition + delta + matches.length) % matches.length
  else historyPosition = 0
  byId('history-count').textContent = (matches.length ? historyPosition + 1 : 0) + ' / ' + matches.length
  const output = byId('history-text')
  if (!matches.length) {
    output.textContent = historyText
  } else {
    const offset = matches[historyPosition]
    const match = document.createElement('mark')
    match.textContent = historyText.slice(offset, offset + query.length)
    output.replaceChildren(historyText.slice(0, offset), match, historyText.slice(offset + query.length))
    match.scrollIntoView({ block: 'nearest' })
  }
}
async function loadHistory() {
  const session = historySession
  if (!session) return
  const request = ++historyRequest
  const loading = byId('history-loading')
  const error = byId('history-error')
  loading.hidden = false
  error.hidden = true
  try {
    const result = await terminal('history', session.id)
    if (request !== historyRequest || !historyDialog.open) return
    if (!Array.isArray(result?.lines)) throw Error('历史记录格式无效')
    historyText = result.lines.join(String.fromCharCode(10))
  } catch {
    if (request !== historyRequest || !historyDialog.open) return
    historyText = historyFallback
    error.hidden = false
  } finally {
    if (request === historyRequest && historyDialog.open) {
      loading.hidden = true
      historyPosition = 0
      renderHistory()
    }
  }
}
function openHistory(session) {
  historySession = session
  historyFallback = session.frame?.text ?? output.textContent
  byId('history-title').textContent = session.nickname || session.title
  historyText = ''
  historyPosition = 0
  historyQuery.value = ''
  renderHistory()
  historyDialog.showModal()
  historyQuery.focus()
  loadHistory()
}
byId('history-retry').onclick = () => {
  historyQuery.focus()
  loadHistory()
}
historyQuery.oninput = () => { historyPosition = 0; renderHistory() }
historyDialog.onkeydown = event => {
  if (event.isComposing || event.keyCode === 229) return
  if (event.key === 'Enter' || (commandModifier(event) && event.key.toLowerCase() === 'g')) {
    event.preventDefault()
    renderHistory(event.shiftKey ? -1 : 1)
  }
}
historyDialog.onclose = () => {
  historyRequest++
  historySession = null
  historyFallback = ''
  historyText = ''
  byId('history-text').textContent = ''
  focusTerminal()
}
byId('history-previous').onclick = () => renderHistory(-1)
byId('history-next').onclick = () => renderHistory(1)
function selectHost(host) {
  selectedHost = host.id
  for (const row of byId('workspace-tree').querySelectorAll('button[data-project-row]')) {
    row.setAttribute('aria-current', String(row.dataset.projectRow === selectedHost))
    if (row.dataset.projectRow === selectedHost) row.scrollIntoView({ block: 'nearest' })
  }
}
function clearCredentials(fields) {
  for (const name of ['password', 'passphrase', 'keyFile', 'pem']) {
    const control = fields.namedItem(name)
    if (control) control.value = ''
  }
}
async function credentials(fields) {
  const file = fields.keyFile.files?.[0]
  const password = fields.password.value
  const passphrase = fields.passphrase.value
  const pem = fields.namedItem('pem')?.value.trim() ?? ''
  clearCredentials(fields)
  if ((file?.size ?? new TextEncoder().encode(pem).length) > 1024 * 1024) throw Error('私钥不能超过 1 MiB')
  return { password, passphrase, pem: file ? await file.text() : pem }
}

function editHost(host = null) {
  editingHost = host
  const fields = byId('host-form').elements
  for (const name of ['name', 'address', 'user', 'group']) fields.namedItem(name).value = host?.[name] ?? ''
  fields.port.value = host?.port ?? 22
  clearCredentials(fields)
  fields.credentialMode.value = 'keep'
  byId('saved-credential').hidden = true
  byId('host-dialog-title').textContent = host ? '编辑主机' : '添加主机'
  byId('delete-host').hidden = !host
  byId('host-error').hidden = true
  const options = [...new Set(workspaceHosts.map(item => item.group))].map(group => {
    const option = document.createElement('option')
    option.value = group
    return option
  })
  byId('host-groups').replaceChildren(...options)
  hostDialog.showModal()
}

async function storeHost(command, args) {
  if (hostWriteInProgress) return
  hostWriteInProgress = true
  const controls = [...hostDialog.querySelectorAll('button')]
  for (const control of controls) control.disabled = true
  byId('host-error').hidden = true
  try {
    workspaceHosts = await invoke(command, args)
    renderHosts()
    hostDialog.close()
  } catch (error) {
    byId('host-error').textContent = String(error)
    byId('host-error').hidden = false
  } finally {
    hostWriteInProgress = false
    for (const control of controls) control.disabled = false
  }
}
byId('add-host').onclick = () => editHost()
byId('host-form').elements.credentialMode.onchange = event => {
  byId('saved-credential').hidden = event.target.value !== 'replace'
  if (event.target.value !== 'replace') clearCredentials(byId('host-form').elements)
}
hostDialog.onclose = () => clearCredentials(byId('host-form').elements)
byId('host-form').onsubmit = async event => {
  event.preventDefault()
  const fields = event.currentTarget.elements
  const draft = Object.fromEntries(['name', 'address', 'user', 'group'].map(name => [name, fields.namedItem(name).value]))
  draft.port = Number(fields.port.value)
  draft.id = editingHost?.id ?? null
  const changedEndpoint = editingHost && ['address', 'user', 'port'].some(key => draft[key] !== editingHost[key])
  if (editingHost?.hasCredential && changedEndpoint && fields.credentialMode.value === 'keep' && !window.confirm('更改连接地址、端口或用户名会清除原有认证资料。继续？')) return
  draft.clear_credential = fields.credentialMode.value === 'clear'
  try {
    // storeHost synchronously disables controls once the credential is ready.
    const mode = fields.credentialMode.value
    const target = editingHost
    const credential = mode === 'replace' ? await credentials(fields) : null
    if (!hostDialog.open || target !== editingHost || mode !== fields.credentialMode.value) return
    draft.credential = credential
    await storeHost('save_host', { draft })
  } catch (error) {
    byId('host-error').textContent = String(error)
    byId('host-error').hidden = false
  }
}
byId('delete-host').onclick = () => {
  if (editingHost && window.confirm('删除主机“' + editingHost.name + '”？')) storeHost('delete_host', { id: editingHost.id })
}
hostDialog.oncancel = event => { if (hostWriteInProgress) event.preventDefault() }

function activateNote(id) {
  if (!openNotes.has(id) || composing) return
  selectedNote = id
  previewProject = null
  renderTabs()
  renderFrame()
}
async function openNote(note) {
  if (openNotes.has(note.id)) {
    activateNote(note.id)
    return
  }
  if (note.previewCopy) {
    openNotes.set(note.id, note)
    activateNote(note.id)
    return
  }
  const revision = workspaceRevision
  try {
    const text = await invoke('read_note', { id: note.id })
    if (revision !== workspaceRevision) return
    openNotes.set(note.id, { ...note, text, persistent: true })
    activateNote(note.id)
  } catch (error) { if (revision === workspaceRevision) failure(error) }
}
async function useSavedNoteText(note, action) {
  const revision = workspaceRevision
  try {
    const text = note.text ?? await invoke('read_note', { id: note.id })
    if (revision === workspaceRevision) await action(text)
  } catch (error) {
    if (revision === workspaceRevision) failure(error)
  }
}
async function copyNote(note) {
  if (note.previewCopy || note.id === 'fixture-note') return copyNotePreview(note)
  const generation = workspaceRevision
  try {
    const copy = await invoke('duplicate_note', {
      id: note.id,
      revision: note.revision ?? null,
      suffix: workspaceLocale.text('副本'),
    })
    if (generation !== workspaceRevision) return
    workspaceNotes.push(copy)
    selectedHost = copy.id
    searchCollapsedGroups.delete(copy.group)
    collapsedGroups.delete(copy.group)
    renderHosts()
    await openNote(copy)
    if (generation === workspaceRevision) projectTreeRow(copy.id)?.focus({ preventScroll: true })
  } catch (error) {
    if (generation === workspaceRevision) failure(error)
  }
}

function copyNotePreview(note) {
  return useSavedNoteText(note, text => {
    const copy = {
      id: crypto.randomUUID(),
      title: note.title + ' ' + workspaceLocale.text('副本'),
      group: displayedGroup(note),
      text,
      previewCopy: true,
      sourceId: note.id,
    }
    workspaceNotes.push(copy)
    openNotes.set(copy.id, copy)
    selectedHost = copy.id
    renderHosts()
    activateNote(copy.id)
    byId('workspace-layout-status').textContent = '已创建便签副本（本次预览）。'
    projectTreeRow(copy.id)?.focus({ preventScroll: true })
  })
}

function projectTreeRow(id) {
  return [...byId('hosts').querySelectorAll('[data-project-row]')].find(row => row.dataset.projectRow === id)
}

const projectMenu = byId('project-menu')
let projectMenuAnchor
function hideProjectMenu(restoreFocus = false) {
  if (projectMenu.hidden) return
  projectMenu.hidden = true
  if (restoreFocus) projectMenuAnchor?.focus()
  projectMenuAnchor = null
}
function installProjectMenu(anchor, actions) {
  function show(event) {
    event.preventDefault()
    projectMenuAnchor = anchor
    projectMenu.replaceChildren(...actions().map(([label, action, destinations]) => {
      const entry = button(label, () => {
        if (destinations) {
          openProjectSubmenu(entry)
          return
        }
        hideProjectMenu(true)
        action()
      })
      localize(entry, label)
      entry.disabled = !action && !destinations
      if (!destinations) return entry
      entry.setAttribute('aria-expanded', 'false')
      entry.setAttribute('aria-controls', 'project-destination-menu')
      const branch = document.createElement('div')
      branch.className = 'project-menu-branch'
      const submenu = document.createElement('div')
      submenu.id = 'project-destination-menu'
      submenu.className = 'popover project-submenu'
      submenu.hidden = true
      submenu.setAttribute('role', 'group')
      localize(submenu, label, 'aria-label')
      for (const [name, pick] of destinations) {
        const option = button(name, () => {
          hideProjectMenu()
          pick()
        })
        option.disabled = !pick
        submenu.append(option)
      }
      branch.append(entry, submenu)
      return branch
    }))
    projectMenu.hidden = false
    const rect = anchor.getBoundingClientRect()
    projectMenu.style.left = Math.max(4, Math.min(rect.left, innerWidth - projectMenu.offsetWidth - 4)) + 'px'
    projectMenu.style.top = Math.max(4, Math.min(rect.bottom, innerHeight - projectMenu.offsetHeight - 4)) + 'px'
    projectMenu.querySelector('button:not(:disabled)')?.focus()
  }
  anchor.oncontextmenu = show
  anchor.onkeydown = event => {
    if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) show(event)
  }
}
function openProjectSubmenu(entry) {
  const submenu = byId(entry.getAttribute('aria-controls'))
  if (!submenu) return
  submenu.hidden = false
  entry.setAttribute('aria-expanded', 'true')
  const host = projectMenu.getBoundingClientRect()
  const width = submenu.offsetWidth
  submenu.style.left = host.right + width <= innerWidth ? '100%' : -width + 'px'
  const overflow = Math.max(0, submenu.getBoundingClientRect().bottom - innerHeight + 4)
  submenu.style.top = -overflow + 'px'
  submenu.querySelector('button:not(:disabled)')?.focus()
}
function closeProjectSubmenu(submenu) {
  submenu.hidden = true
  const trigger = submenu.previousElementSibling
  trigger.setAttribute('aria-expanded', 'false')
  trigger.focus()
}
projectMenu.onkeydown = event => {
  const submenu = event.target.closest('.project-submenu')
  if (event.key === 'Escape' || (event.key === 'ArrowLeft' && submenu)) {
    event.preventDefault()
    if (submenu) closeProjectSubmenu(submenu)
    else hideProjectMenu(true)
  } else if (event.key === 'ArrowRight' && event.target.hasAttribute('aria-controls')) {
    event.preventDefault()
    openProjectSubmenu(event.target)
  } else if (['ArrowUp', 'ArrowDown'].includes(event.key)) {
    event.preventDefault()
    const entries = [...(submenu ?? projectMenu).querySelectorAll('button:not(:disabled)')]
      .filter(control => !control.closest('[hidden]') && (submenu || !control.closest('.project-submenu')))
    const offset = event.key === 'ArrowDown' ? 1 : -1
    const index = entries.indexOf(document.activeElement)
    entries[(index + offset + entries.length) % entries.length]?.focus()
  }
}
document.addEventListener('pointerdown', event => {
  if (!projectMenu.contains(event.target)) hideProjectMenu()
})
function savedGroupNames() {
  return [...new Set(['未分组', ...savedGroups, ...workspaceHosts.filter(isSavedProject).map(item => item.group),
    ...workspaceNotes.filter(isSavedProject).map(item => item.group)])]
}
function workspaceGroupNames() {
  return [...new Set([...savedGroupNames(),
    ...[...workspaceHosts, ...workspaceNotes, ...workspacePreviewProjects].map(displayedGroup)])]
}
function displayedGroup(item) {
  return previewGroups.get(item.id) ?? item.group
}
function isSavedProject(item) {
  return !item.previewCopy && !item.id.startsWith('fixture-') &&
    (workspaceHosts.includes(item) || workspaceNotes.includes(item))
}
async function persistGroupChange(source, destination, change, reportError = failure) {
  if (groupWritePending) return false
  const generation = workspaceRevision
  groupWritePending = true
  try {
    const projects = await invoke('change_group', { source, destination, change })
    if (generation !== workspaceRevision) return false
    const affected = item => isSavedProject(item) && item.group === source &&
      (change.kind === 'rename' || item.id === change.id)
    workspaceHosts = workspaceHosts.map(item =>
      affected(item) ? projects.hosts.find(host => host.id === item.id) ?? item : item)
    workspaceNotes = workspaceNotes.map(item => {
      if (!affected(item)) return item
      const saved = projects.notes.find(note => note.id === item.id)
      if (!saved) return item
      const opened = openNotes.get(item.id)
      if (opened?.persistent && opened.revision === item.revision) {
        opened.group = saved.group
        opened.revision = saved.revision
      }
      return saved
    })
    if (projects.previewProjects) {
      workspacePreviewProjects = [...workspacePreviewProjects.filter(item => !item.persistent), ...projects.previewProjects]
    }
    savedGroups = projects.groups
    if (change.kind === 'rename') await refreshDatabaseProjects(generation).catch(failure)
    byId('workspace-layout-status').textContent = ''
    return true
  } catch (error) {
    if (generation === workspaceRevision) reportError(error)
    return false
  } finally {
    groupWritePending = false
  }
}
async function moveProject(item, group) {
  if (displayedGroup(item) === group) return
  if (isSavedProject(item)) {
    if (!savedGroupNames().includes(group)) return
    const change = workspaceHosts.includes(item)
      ? { kind: 'host', id: item.id }
      : { kind: 'note', id: item.id, revision: item.revision ?? null }
    if (!await persistGroupChange(item.group, group, change)) return
  } else {
    if (!workspaceGroupNames().includes(group)) return
    previewGroups.set(item.id, group)
    byId('workspace-layout-status').textContent = '分组已在界面预览中调整，尚未保存。'
  }
  searchCollapsedGroups.delete(group)
  collapsedGroups.delete(group)
  selectedHost = item.id
  renderHosts()
  projectTreeRow(item.id)?.focus()
}
function projectDestinations(item) {
  const groups = isSavedProject(item) ? savedGroupNames() : workspaceGroupNames()
  return groups.map(group => [
    group,
    group === displayedGroup(item) ? null : () => moveProject(item, group)
  ])
}
const projectDeleteDialog = byId('project-delete-preview')
let projectDeleteContext = null
projectDeleteDialog.addEventListener('close', () => {
  if (projectDeleteDialog.open) return
  const context = projectDeleteContext
  projectDeleteContext = null
  if (context?.anchor?.isConnected) context.anchor.focus({ preventScroll: true })
})
byId('project-delete-confirm').onclick = async () => {
  const context = projectDeleteContext
  const note = context?.note
  if (!note || context.pending) return
  if (!note.previewCopy) {
    const generation = workspaceRevision
    const opened = openNotes.get(note.id)
    context.pending = true
    byId('project-delete-confirm').disabled = true
    const cancel = projectDeleteDialog.querySelector('[data-dismiss]')
    cancel.disabled = true
    const error = byId('project-delete-error')
    error.hidden = true
    try {
      const editor = opened?.view && draftEditors.get(opened.view)
      if (editor && !await editor.flush()) throw Error(workspaceLocale.text('便签保存失败，草稿已保留。'))
      await invoke('change_note', { change: { kind: 'delete', id: note.id, revision: opened?.revision ?? note.revision ?? null } })
      if (generation !== workspaceRevision) return
    } catch (deleteError) {
      error.textContent = String(deleteError)
      error.hidden = false
      return
    } finally {
      context.pending = false
      byId('project-delete-confirm').disabled = false
      cancel.disabled = false
    }
  }
  const next = workspaceNotes.find(item => item.id === note.sourceId) ?? workspaceNotes[workspaceNotes.indexOf(note) - 1]
  workspaceNotes = workspaceNotes.filter(item => item.id !== note.id)
  previewGroups.delete(note.id)
  const wasActive = selectedNote === note.id
  detachNote(note.id)
  if (wasActive && openNotes.has(next?.id)) activateNote(next.id)
  selectedHost = next?.id ?? null
  renderHosts()
  projectDeleteContext.anchor = projectTreeRow(selectedHost) ?? byId('host-search')
  projectDeleteDialog.close()
}
projectDeleteDialog.addEventListener('cancel', event => {
  if (projectDeleteContext?.pending) event.preventDefault()
})
function previewProjectDeletion(title, count, anchor, note) {
  projectDeleteContext = { anchor, note }
  byId('project-delete-error').hidden = true
  byId('project-delete-title').textContent = title
  byId('project-delete-detail').textContent = count > 0
    ? '将 ' + count + ' 个项目移到以下分组，保留所有项目。' : '删除后无法恢复。'
  const destination = byId('project-delete-destination')
  destination.hidden = !(count > 0)
  byId('project-delete-confirm').textContent = count > 0 ? '移动并删除分组' : '删除'
  byId('project-delete-confirm').disabled = !note
  projectDeleteDialog.showModal()
}
function previewGroupDeletion(group) {
  const projects = [...workspaceHosts, ...workspaceNotes, ...workspacePreviewProjects]
  const count = projects.filter(item => displayedGroup(item) === group).length
  const destination = byId('project-delete-destination').querySelector('select')
  destination.replaceChildren(...workspaceGroupNames().filter(name => name !== group).map(name => new Option(name)))
  previewProjectDeletion('删除分组「' + group + '」？', count)
}
function renderHosts() {
  const query = byId('host-search').value.trim().toLocaleLowerCase()
  const projects = [
    ...workspaceHosts.map(item => ({ item, type: 'host', category: 'SSH', open: openHost, title: item.name, detail: item.user + '@' + item.address + ':' + item.port, icon: '›_' })),
    ...workspaceNotes.map(item => ({ item, type: 'note', category: '便签', open: openNote, title: item.title, detail: 'Markdown', icon: '▤' })),
    ...workspacePreviewProjects.map(item => ({
      item, type: 'preview', category: item.kind === 'auth' ? '验证器' : '数据库', open: project => project.databaseProfile ? openSavedDatabase(project) : openProjectPreview(project.kind, project.title, project),
      title: item.title, detail: item.kind === 'auth' ? (item.account ? 'TOTP · ' + item.account : '验证器') : projectViews[item.kind][0],
      icon: item.kind === 'auth' ? '⑥' : '◇'
    }))
  ].filter(project => [project.title, displayedGroup(project.item), project.detail]
    .some(value => value.toLocaleLowerCase().includes(query)))
  const collapsed = activeCollapsedGroups(query)
  const groups = new Map()
  for (const project of projects) {
    const name = categoryView ? project.category : displayedGroup(project.item)
    if (!groups.has(name)) groups.set(name, [])
    groups.get(name).push(project)
  }
  if (!categoryView) {
    for (const name of workspaceGroupNames()) {
      if (name !== '未分组' && !groups.has(name) && name.toLocaleLowerCase().includes(query)) groups.set(name, [])
    }
  }
  visibleProjects = [...groups].filter(([name]) => !collapsed.has(name)).flatMap(([, entries]) => entries)
  if (!visibleProjects.some(({ item }) => item.id === selectedHost)) selectedHost = visibleProjects[0]?.item.id ?? null

  const tree = byId('hosts')
  workspaceAuthenticatorRows.clear()
  tree.replaceChildren()
  for (const [name, entries] of groups) {
    const group = document.createElement('details')
    group.open = !collapsed.has(name)
    const title = document.createElement('summary')
    title.dataset.group = name
    const count = document.createElement('small')
    count.textContent = entries.length
    const nameLabel = document.createElement('span')
    if (categoryView || name === '未分组') localize(nameLabel, name)
    else nameLabel.textContent = name
    title.append(nameLabel, count)
    title.onclick = event => {
      event.preventDefault()
      if (group.open) collapsed.add(name)
      else collapsed.delete(name)
      renderHosts()
      const updatedTitle = [...tree.querySelectorAll('summary')].find(summary => summary.dataset.group === name)
      updatedTitle?.focus()
    }
    title.ondragover = event => {
      if (!categoryView && draggedProject && displayedGroup(draggedProject) !== name &&
          (!isSavedProject(draggedProject) || savedGroupNames().includes(name))) event.preventDefault()
    }
    title.ondrop = event => {
      if (categoryView || !draggedProject) return
      event.preventDefault()
      moveProject(draggedProject, name)
      draggedProject = null
    }
    installProjectMenu(title, () => {
      const target = categoryView ? '未分组' : name
      const actions = projectButtons.filter(control => control.dataset.project !== 'folder').map(control => [
        workspaceLocale.projectTypeLabel(control.dataset.project), () => openNewProject(control.dataset.project, target)
      ])
      actions.push(['全部展开', () => byId('expand-groups').click()], ['全部折叠', () => byId('collapse-groups').click()])
      if (!categoryView && name !== '未分组') {
        actions.push(['重命名分组', () => openProjectForm('folder', name, name)], ['删除分组', () => previewGroupDeletion(name)])
      }
      return actions
    })
    group.append(title)
    for (const { item, type, open, title, detail, icon } of entries) {
      const row = button('', event => {
        selectHost(item)
        if (event.detail === 0) open(item)
      })
      const mark = document.createElement('span')
      mark.className = 'row-mark'
      mark.dataset.symbol = type === 'host' ? 'server' : type === 'note' ? 'note' : item.kind === 'auth' ? 'auth' : 'database'
      mark.setAttribute('aria-hidden', 'true')
      mark.textContent = icon
      const body = document.createElement('span')
      body.className = 'row-content'
      const label = document.createElement('span')
      label.textContent = title
      const subtitle = document.createElement('small')
      subtitle.textContent = categoryView ? detail + ' · ' + displayedGroup(item) : detail
      body.append(label, subtitle)
      row.append(mark, body)
      row.setAttribute('aria-label', title + '，' + detail)
      row.draggable = !(item.kind === 'auth' && item.persistent)
      row.ondragstart = event => {
        draggedProject = item
        event.dataTransfer.setData('application/x-pocketssh-project', item.id)
        event.dataTransfer.effectAllowed = 'move'
      }
      row.ondragend = () => { draggedProject = null }
      row.ondblclick = () => { selectHost(item); open(item) }
      installProjectMenu(row, () => {
        selectHost(item)
        const edit = type === 'host' ? () => editHost(item) :
          () => openProjectForm(item.kind ?? 'note', displayedGroup(item), title, item)
        const actions = [['打开', () => open(item)], [type === 'note' ? '重命名' : '编辑', edit]]
        if (type === 'note') {
          actions.push(
            ['复制便签', () => copyNote(item)],
            ['复制正文', () => useSavedNoteText(item, text => navigator.clipboard.writeText(text))],
            ['导出 Markdown…', () => {
              const open = openNotes.get(item.id)
              const editor = open?.view && draftEditors.get(open.view)
              if (editor) editor.exportMarkdown(row)
              else return useSavedNoteText(open ?? item, text => openNotePanel(row, 'export', row, title, text))
            }]
          )
        }
        if (item.kind === 'auth' && item.persistent) return actions
        actions.push(['移动到分组', null, projectDestinations(item)], ['删除', () => {
          const kind = type === 'note' ? '便签' : type === 'host' ? '主机' : item.kind === 'auth' ? '验证器' : '连接'
          previewProjectDeletion('删除' + kind + '「' + title + '」？', 0, row, type === 'note' && (item.previewCopy || isSavedProject(item)) ? item : null)
        }])
        return actions
      })
      row.dataset[type] = item.id
      row.dataset.projectRow = item.id
      if (item.kind === 'auth') {
        const code = document.createElement('span')
        const digits = item.digits === 8 ? 8 : 6
        code.className = 'row-auth-code'
        maskWorkspaceCode(code, digits)
        code.setAttribute('aria-hidden', 'true')
        row.append(code)
        if (item.persistent) {
          workspaceAuthenticatorRows.set(item.id, { code, digits })
          code.id = 'workspace-code-' + item.id
          row.setAttribute('aria-describedby', code.id)
        }
      }
      row.setAttribute('aria-current', String(item.id === selectedHost))
      group.append(row)
    }
    tree.append(group)
  }
  const empty = byId('empty-tree')
  empty.hidden = groups.size > 0
  localize(empty, query ? '没有匹配的项目' : '暂无项目，点击 + 添加')
  const hasProjects = workspaceHosts.length + workspaceNotes.length + workspacePreviewProjects.length > 0
  localize(byId('empty-hint'), hasProjects ? '双击左侧项目，或选中后按回车。' : '添加 SSH、PostgreSQL 或 Markdown 便签。')
  byId('empty-new').hidden = hasProjects
  scheduleWorkspaceCodes()
}
window.addEventListener('focus', () => scheduleWorkspaceCodes())
window.addEventListener('blur', maskWorkspaceCodes)
window.addEventListener('pagehide', maskWorkspaceCodes)
document.addEventListener('visibilitychange', () => {
  if (document.hidden) maskWorkspaceCodes()
  else scheduleWorkspaceCodes()
})
byId('hosts').closest('.workspace-tree').addEventListener('scroll', () => scheduleWorkspaceCodes(), { passive: true })
const hostSearch = byId('host-search')
let searchComposing = false
hostSearch.addEventListener('compositionstart', () => { searchComposing = true })
function searchChanged() {
  if (searchComposing) return
  searchCollapsedGroups.clear()
  searchCollapsedCategories.clear()
  renderHosts()
}
hostSearch.addEventListener('compositionend', () => { searchComposing = false; searchChanged() })
hostSearch.oninput = searchChanged
function projectKeys(event) {
  if (searchComposing || event.isComposing || event.keyCode === 229 || event.defaultPrevented) return
  const projects = visibleProjects
  const index = projects.findIndex(project => project.item.id === selectedHost)
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault()
    const target = projects[Math.max(0, Math.min(projects.length - 1, index + (event.key === 'ArrowDown' ? 1 : -1)))]
    if (target) {
      selectHost(target.item)
      if (event.currentTarget !== hostSearch && event.target !== event.currentTarget) {
        const row = [...byId('workspace-tree').querySelectorAll('button[data-project-row]')]
          .find(button => button.dataset.projectRow === target.item.id)
        row?.focus({ preventScroll: true })
      }
    }
  } else if (event.key === 'Enter' && index >= 0) {
    event.preventDefault()
    projects[index].open(projects[index].item)
  } else if (event.key === 'Escape') {
    event.preventDefault()
    if (hostSearch.value) { hostSearch.value = ''; renderHosts() }
    else if (event.currentTarget === hostSearch) byId('workspace-tree').focus()
    else focusTerminal()
  }
}
hostSearch.onkeydown = projectKeys
byId('workspace-tree').onkeydown = event => {
  if (event.target === event.currentTarget || ['ArrowUp', 'ArrowDown', 'Escape'].includes(event.key)) projectKeys(event)
}
byId('unlock-workspace').onclick = () => {
  byId('vault-error').hidden = true
  vaultDialog.showModal()
}
byId('show-create-workspace').onclick = () => {
  if (document.documentElement.classList.contains('startup-locked')) return
  vaultDialog.close()
  window.PocketSSHStartupPreview.open('create')
}
byId('show-auto-unlock-failure').onclick = () => {
  if (document.documentElement.classList.contains('startup-locked')) return
  vaultDialog.close()
  window.PocketSSHStartupPreview.open('auto-unlock-failure')
}
let importingLegacyWorkspace = false

function showLegacyImport(enabled) {
  importingLegacyWorkspace = enabled
  byId('vault-import-new').hidden = !enabled
  if (!enabled) byId('vault-import-remembered').hidden = true
  byId('vault-error').hidden = true
  localize(byId('vault-import-new'), '新建工作区')
  localize(vaultDialog.querySelector('h2'), enabled ? '导入旧版 PocketSSH' : '解锁 PocketSSH')
  localize(vaultDialog.querySelector('header p'), enabled
    ? '已发现 SwiftUI 版的本机工作区'
    : '本机资料与云端同步共用加密密码')
  localize(vaultDialog.querySelector('form > p'), enabled
    ? '输入旧版的加密密码以导入副本，或新建一个空工作区。'
    : '输入统一加密密码后，本次运行无需再次解锁。')
  localize(vaultDialog.querySelector('[type=submit]'), enabled ? '导入旧版资料' : '解锁')
}

function finishWorkspaceUnlock(projects) {
  workspaceRevision++
  byId('note-editor-view').replaceChildren()
  for (const note of openNotes.values()) note.unmountLocale?.()
  openNotes.clear()
  selectedNote = null
  previewGroups.clear()
  byId('workspace-layout-status').textContent = ''
  workspaceUnlocked = true
  workspaceArchiveOpen = true
  workspaceHosts = projects.hosts
  workspaceNotes = projects.notes
  savedGroups = projects.groups ?? []
  workspacePreviewProjects = projects.previewProjects ?? []
  refreshDatabaseProjects().catch(failure)
  renderTabs()
  renderFrame()
  if (document.documentElement.classList.contains('startup-locked')) {
    document.documentElement.classList.remove('startup-locked')
    const cancel = vaultDialog.querySelector('[data-dismiss]')
    cancel.textContent = '取消'
    cancel.onclick = () => vaultDialog.close()
    vaultDialog.oncancel = null
  }
  updateWorkspaceFooter()
  renderHosts()
  vaultDialog.close()
  void window.reloadS3Automatic?.(true)
}

byId('vault-form').onsubmit = async event => {
  event.preventDefault()
  const form = event.currentTarget
  const submit = form.querySelector('[type=submit]')
  const { password, remember } = form.elements
  submit.disabled = true
  byId('vault-import-new').disabled = true
  byId('vault-import-remembered').disabled = true
  byId('vault-error').hidden = true
  try {
    const input = password.value
    password.value = ''
    const choice = remember.disabled ? undefined : remember.checked
    const importing = importingLegacyWorkspace
    if (importing) {
      await invoke('vault_import', { password: input, remember: choice })
      showLegacyImport(false)
    }
    const projects = await invoke('vault_unlock', { password: input, remember: importing ? undefined : choice })
    finishWorkspaceUnlock(projects)
  } catch (error) {
    byId('vault-error').textContent = String(error)
    byId('vault-error').hidden = false
    password.focus()
  } finally {
    submit.disabled = false
    byId('vault-import-new').disabled = false
    byId('vault-import-remembered').disabled = false
  }
}
vaultDialog.onclose = () => { byId('vault-form').elements.password.value = '' }

const settingsDialog = byId('settings-dialog')
function updateWorkspaceFooter() {
  byId('workspace-sync').hidden = !workspaceUnlocked
  byId('unlock-workspace').hidden = workspaceUnlocked
}
byId('workspace-sync').onclick = () => openSettings('sync')
byId('settings-button').onclick = () => openSettings()
async function openSettings(section = 'appearance') {
  try {
    const response = await invoke('show_settings', { state: { unlocked: workspaceUnlocked, section } })
    if (response?.fixture) {
      renderSyncAvailability(workspaceUnlocked)
      selectSettingsPanel(section)
      settingsDialog.showModal()
    }
  } catch (error) { failure(error) }
}
const defaultUiPreferences = { language: 'zh', font: 'Source Code Pro', terminalSize: 14, interfaceSize: 0, confirmPaste: true }
const terminalFonts = {
  system: 'ui-monospace, Menlo, monospace',
  Menlo: 'Menlo, monospace',
  Monaco: 'Monaco, monospace',
  'Source Code Pro': '"Source Code Pro", Menlo, monospace'
}
let uiPreferences = { ...defaultUiPreferences }
function terminalLineHeight() {
  return uiPreferences.terminalSize + 4
}
function applyUiPreferences(value) {
  const size = Number(value.terminalSize)
  const next = {
    language: ['en', 'zh', 'system'].includes(value.language) ? value.language : 'zh',
    font: Object.hasOwn(terminalFonts, value.font) ? value.font : defaultUiPreferences.font,
    terminalSize: Number.isFinite(size) ? Math.max(8, Math.min(28, Math.round(size))) : 14,
    interfaceSize: [-1, 0, 2].includes(value.interfaceSize) ? value.interfaceSize : 0,
    confirmPaste: value.confirmPaste !== false
  }
  const terminalChanged = uiPreferences.font !== next.font || uiPreferences.terminalSize !== next.terminalSize
  uiPreferences = next
  window.PocketSSHLocalizationPreview.setLanguage(next.language)
  const style = document.documentElement.style
  style.setProperty('--terminal-font', terminalFonts[next.font])
  style.setProperty('--terminal-size', next.terminalSize + 'px')
  style.setProperty('--terminal-line', terminalLineHeight() + 'px')
  style.setProperty('--interface-adjust', next.interfaceSize + 'px')
  byId('terminal-font').value = next.font
  byId('terminal-size').value = next.terminalSize
  byId('terminal-confirm-paste').checked = next.confirmPaste
  for (const control of settingsDialog.querySelectorAll('[data-interface-size]')) {
    control.setAttribute('aria-pressed', String(Number(control.dataset.interfaceSize) === next.interfaceSize))
  }
  if (terminalChanged && !nativeSettings) {
    paintedFrame = Symbol()
    renderFrame()
    resize()
  }
}
function changeUiPreferences(changes) {
  applyUiPreferences({ ...uiPreferences, ...changes })
  if (nativeSettings && !nativeSettings.preview) invoke('apply_ui_preferences', { preferences: uiPreferences }).catch(reportPreferenceError)
}
byId('open-about-window').onclick = () => invoke('show_about', {
  light: document.documentElement.classList.contains('light')
}).catch(failure)
function renderSyncAvailability(unlocked) {
  byId('sync-locked').hidden = unlocked
  byId('sync-settings-content').hidden = !unlocked
  if (nativeSettings && !nativeSettings.preview && nativeSettings.unlocked !== unlocked) {
    nativeSettings.unlocked = unlocked
    if (unlocked) void loadWorkspaceSyncSettings()
  }
}
byId('terminal-font').onchange = event => changeUiPreferences({ font: event.target.value })
byId('terminal-size').onchange = event => changeUiPreferences({ terminalSize: event.target.valueAsNumber })
byId('terminal-confirm-paste').onchange = event => changeUiPreferences({ confirmPaste: event.target.checked })
byId('restore-terminal').onclick = () => changeUiPreferences({
  font: defaultUiPreferences.font, terminalSize: defaultUiPreferences.terminalSize
})
for (const control of settingsDialog.querySelectorAll('[data-interface-size]')) {
  control.onclick = () => changeUiPreferences({ interfaceSize: Number(control.dataset.interfaceSize) })
}
function renderDisplayOption(option, value) {
  const classes = document.documentElement.classList
  switch (option) {
    case 'light':
      classes.toggle('light', value)
      for (const control of settingsDialog.querySelectorAll('[data-theme]')) {
        control.setAttribute('aria-pressed', String((control.dataset.theme === 'light') === value))
      }
      break
    case 'details':
      classes.toggle('compact-rows', !value)
      byId('show-details').setAttribute('aria-pressed', String(value))
      byId('settings-details').checked = value
      break
    case 'compact':
      classes.toggle('compact-chrome', value)
      byId('compact-toolbars').checked = value
      break
    case 'categorized':
      setCategoryView(value)
      break
  }
}
function renderSavedPreferences(saved) {
  for (const option of ['light', 'details', 'compact', 'categorized']) {
    renderDisplayOption(option, saved[option] === true)
  }
  applyUiPreferences(saved.preferences ?? defaultUiPreferences)
}
function reportPreferenceError(error) {
  if (!nativeSettings) {
    failure(error)
    return
  }
  let alert = byId('settings-preference-error')
  if (!alert) {
    alert = document.createElement('p')
    alert.id = 'settings-preference-error'
    alert.setAttribute('role', 'alert')
    settingsDialog.querySelector('.settings-content').prepend(alert)
  }
  alert.textContent = String(error)
}
function applyDisplay(option, value) {
  renderDisplayOption(option, value)
  if (!nativeSettings?.preview) invoke('apply_display_option', { option, value }).catch(reportPreferenceError)
}
window.PocketSSHLocalizationPreview.init({
  language: nativeSettings?.preferences?.language ?? defaultUiPreferences.language,
  onChange: language => changeUiPreferences({ language })
})
applyUiPreferences(nativeSettings?.preferences ?? defaultUiPreferences)
if (nativeSettings) {
  renderSyncAvailability(nativeSettings.unlocked)
  if (nativeSettings.unlocked && ['sync', 'sync-rebuild', 'quit-sync', 'quit-sync-error'].includes(nativeSettings.section)) {
    byId('sync-encryption').open = true
  }
  document.documentElement.classList.add('settings-window')
  renderSavedPreferences(nativeSettings)
  const syncScenario = ["sync-rebuild", "quit-sync", "quit-sync-error"].includes(nativeSettings.section)
  selectSettingsPanel(syncScenario ? "sync" : nativeSettings.section)
  if (nativeSettings.syncFixture) queueMicrotask(() => showSyncScenario(nativeSettings.section))
  settingsDialog.show()
  if (!nativeSettings.preview && nativeSettings.section === 'sync') {
    settingsDialog.querySelector('[data-settings=sync]').focus()
  }
}
function selectSettingsPanel(section) {
  const controls = [...settingsDialog.querySelectorAll('[data-settings]')]
  const active = controls.find(control => control.dataset.settings === section) ?? controls[0]
  for (const control of controls) control.setAttribute('aria-current', String(control === active))
  const titles = { appearance: '外观', terminal: '终端', sync: '同步', about: '关于' }
  byId('settings-title').textContent = window.PocketSSHLocalizationPreview.text(titles[active.dataset.settings])
  for (const panel of settingsDialog.querySelectorAll('[data-settings-panel]')) {
    panel.hidden = panel.dataset.settingsPanel !== active.dataset.settings
    if (!panel.hidden && panel.dataset.settingsPanel === "about" && !aboutPanelMounted) {
      aboutPanelMounted = true
      window.PocketSSHAboutPanel.mount(panel, window.PocketSSHAboutPreview === true)
    }
  }
}
for (const control of settingsDialog.querySelectorAll('[data-settings]')) {
  control.onclick = () => selectSettingsPanel(control.dataset.settings)
}
for (const control of settingsDialog.querySelectorAll('[data-sync]')) {
  control.onclick = () => {
    for (const sibling of settingsDialog.querySelectorAll('[data-sync]')) sibling.setAttribute('aria-pressed', String(sibling === control))
    for (const panel of settingsDialog.querySelectorAll('[data-sync-panel]')) panel.hidden = panel.dataset.syncPanel !== control.dataset.sync
  }
}
function confirmS3Key() {
  const dialog = byId('s3-key-confirmation')
  if (dialog.open) return Promise.resolve(null)
  const password = dialog.querySelector('input')
  dialog.querySelector('[value=cancel]').onclick = () => dialog.close()
  dialog.returnValue = ''
  return new Promise(resolve => {
    dialog.addEventListener('close', () => {
      const verified = dialog.returnValue === 'verify' ? password.value : null
      password.value = ''
      resolve(verified)
    }, { once: true })
    dialog.showModal()
  })
}
for (const row of settingsDialog.querySelectorAll('.sync-credential')) {
  const field = row.querySelector('input')
  const reveal = row.querySelector('[data-sync-reveal]')
  const copy = row.querySelector('[data-sync-copy]')
  function credentialTarget() {
    return {
      field: field.id === 'sync-access-key' ? 'access' : 'secret',
      endpoint: byId('sync-endpoint').value.trim(),
      bucket: byId('sync-bucket').value.trim()
    }
  }
  let maskTimer
  let disclosureGeneration = 0
  function maskCredential() {
    disclosureGeneration++
    clearTimeout(maskTimer)
    if (field.dataset.savedReveal) {
      delete field.dataset.savedReveal
      field.value = ''
      field.readOnly = false
    }
    field.type = 'password'
    reveal.setAttribute('aria-pressed', 'false')
  }
  field.oninput = () => {
    reveal.disabled = copy.disabled = !field.value && !field.dataset.savedKey
    if (!field.value) maskCredential()
  }
  reveal.onclick = async () => {
    if (field.type === 'text') { maskCredential(); return }
    try {
      if (!field.value) {
        const generation = disclosureGeneration
        const target = credentialTarget()
        const password = await confirmS3Key()
        if (password === null || generation !== disclosureGeneration || !settingsDialog.open) return
        const value = await invoke('workspace_s3_saved_key', { ...target, password })
        if (generation !== disclosureGeneration || field.value || syncBusy || !settingsDialog.open) return
        field.value = value
        field.dataset.savedReveal = 'true'
        field.readOnly = true
      }
      field.type = 'text'
      reveal.setAttribute('aria-pressed', 'true')
      clearTimeout(maskTimer)
      maskTimer = setTimeout(maskCredential, 30000)
    } catch (error) { byId('sync-preview-status').textContent = String(error) }
  }
  copy.onclick = async () => {
    const status = byId('sync-preview-status')
    try {
      const target = credentialTarget()
      const windowsClipboard = realSyncSettings && /Win/.test(navigator.platform)
      const value = windowsClipboard && field.dataset.savedReveal ? null : field.value || null
      const generation = disclosureGeneration
      const password = value === null ? await confirmS3Key() : null
      if (value === null && (password === null || generation !== disclosureGeneration || !settingsDialog.open)) return
      if (windowsClipboard || (realSyncSettings && /Mac/.test(navigator.platform))) {
        await invoke('workspace_s3_copy_key', { ...target, value, password })
      } else {
        await navigator.clipboard.writeText(value ?? await invoke('workspace_s3_saved_key', { ...target, password }))
      }
      status.textContent = window.PocketSSHLocalizationPreview.text('已复制')
    } catch (error) {
      status.textContent = error === '统一加密密码不正确'
        ? window.PocketSSHLocalizationPreview.text(error) : window.PocketSSHLocalizationPreview.text('无法复制')
    }
  }
  for (const id of ['sync-endpoint', 'sync-bucket']) {
    byId(id).addEventListener('input', maskCredential)
  }
  window.addEventListener('blur', maskCredential)
  settingsDialog.addEventListener('close', () => {
    field.value = ''
    maskCredential()
    field.oninput()
  })
}
async function loadS3AutoSetting() {
  if (!realSyncSettings || !nativeSettings.unlocked) return
  try {
    const state = await invoke('workspace_s3_auto_state')
    byId('s3-auto-setting').hidden = !state.available
    byId('s3-auto-enabled').checked = state.enabled
  } catch (error) { syncStatus.textContent = String(error) }
}
byId('s3-auto-enabled').onchange = async event => {
  const field = event.target
  field.disabled = true
  try {
    const state = await invoke('workspace_s3_auto_state', { enabled: field.checked })
    field.checked = state.enabled
  } catch (error) {
    field.checked = !field.checked
    syncStatus.textContent = String(error)
  } finally { field.disabled = false }
}

let oneDrivePreviewSignedIn = false
function previewSyncAction(action) {
  const outcome = byId('sync-fixture-outcome').value
  const status = byId('sync-preview-status')
  if (action === 'disconnect' || (action === 'login' && outcome === 'success')) {
    oneDrivePreviewSignedIn = action === 'login'
    byId('onedrive-preview-state').textContent = oneDrivePreviewSignedIn ? '✓ 已连接' : '○ 未登录'
    const panel = settingsDialog.querySelector('[data-sync-panel=onedrive]')
    panel.querySelector('[data-sync-action=login]').textContent = oneDrivePreviewSignedIn ? '预览切换账户' : '预览登录'
    for (const name of ['disconnect', 'sync']) panel.querySelector('[data-sync-action=' + name + ']').hidden = !oneDrivePreviewSignedIn
    status.textContent = oneDrivePreviewSignedIn ? '模拟登录成功。' : '模拟断开。'
  } else if (outcome === 'conflict' && action === 'sync') {
    byId('sync-rebuild-endpoint').textContent = byId('sync-endpoint').value || 'https://storage.example.invalid/demo'
    byId('sync-rebuild-prefix').textContent = byId('sync-prefix').value || 'PocketSSH'
    byId('sync-rebuild-host-count').textContent = '0 台（示例）'
    byId('sync-rebuild-preview').showModal()
  } else if (outcome === 'cancel') {
    status.textContent = '操作已取消。'
  } else if (outcome === 'failure' || outcome === 'conflict') {
    status.textContent = action === 'login' ? '模拟登录失败，请重试。' : '模拟连接失败，请检查配置后重试。'
  } else {
    status.textContent = action === 'test' ? '模拟连接测试成功。' : '模拟工作区同步完成。'
  }
}
const realSyncSettings = Boolean(nativeSettings && !nativeSettings.preview)
const syncStatus = byId('sync-preview-status')
const syncTargetFields = {
  endpoint: 'sync-endpoint', region: 'sync-region', prefix: 'sync-prefix',
  bucket: 'sync-bucket', accessKey: 'sync-access-key', secretKey: 'sync-secret-key'
}
const syncInputs = Object.values(syncTargetFields).map(byId)
const syncPasswords = [byId('sync-password'), byId('sync-password-confirm')]
const syncRemember = byId('sync-remember')
const syncRememberAvailable = /Mac/.test(navigator.platform)
const syncActions = [...settingsDialog.querySelectorAll('[data-sync-panel=s3] [data-sync-action]')]
let syncBusy = false
let syncRebuildRequest

function setSyncBusy(busy) {
  syncBusy = busy
  syncRemember.disabled = busy || !syncRememberAvailable
  if (busy) {
    for (const row of settingsDialog.querySelectorAll('.sync-credential')) {
      const field = row.querySelector('input')
      if (field.dataset.savedReveal) {
        delete field.dataset.savedReveal
        field.value = ''
        field.readOnly = false
      }
      field.type = 'password'
      row.querySelector('[data-sync-reveal]').setAttribute('aria-pressed', 'false')
    }
  }
  for (const control of [...syncInputs, ...syncPasswords, ...syncActions, byId('sync-r2')]) {
    control.disabled = busy
  }
  for (const row of settingsDialog.querySelectorAll('.sync-credential')) {
    for (const control of row.querySelectorAll('button')) {
      const field = row.querySelector('input')
      control.disabled = busy || (!field.value && !field.dataset.savedKey)
    }
  }
}

function markSavedS3Keys() {
  for (const id of ['sync-access-key', 'sync-secret-key']) {
    const field = byId(id)
    field.value = ''
    field.dataset.savedKey = 'true'
    localize(field, '已保存，留空沿用', 'placeholder')
    field.oninput()
  }
}

function syncRequest(action) {
  const config = Object.fromEntries(Object.entries(syncTargetFields).map(([key, id]) => [
    key, byId(id).dataset.savedReveal ? '' : ['accessKey', 'secretKey'].includes(key) ? byId(id).value : byId(id).value.trim()
  ]))
  config.prefix ||= 'PocketSSH'
  let endpoint
  try { endpoint = new URL(config.endpoint) } catch { /* Show the field error below. */ }
  if (endpoint?.protocol !== 'https:' || endpoint.username || endpoint.password || endpoint.search || endpoint.hash) {
    byId('sync-endpoint').focus()
    throw new Error('请输入完整的 HTTPS S3 API 地址。')
  }
  const request = { action, config }
  if (action !== 'test') {
    const [password, confirm] = syncPasswords.map(input => input.value)
    if ((password || confirm) && ([...password].length < 6 || password !== confirm)) {
      byId('sync-encryption').open = true
      syncPasswords[[...password].length < 6 ? 0 : 1].focus()
      throw new Error('请输入至少 6 个字符的同步加密密码，并确认两次一致。')
    }
    request.password = password
  }
  return request
}

async function runWorkspaceSync(action, confirmedRequest) {
  if (!realSyncSettings || syncBusy) return
  let request
  try { request = confirmedRequest ?? syncRequest(action) }
  catch (error) { syncStatus.textContent = error.message; return }
  setSyncBusy(true)
  syncStatus.textContent = action === 'test' ? '正在测试连接…' : action === 'rebuild' ? '正在重建云端…' : '正在同步…'
  try {
    const result = await invoke('workspace_s3', { request })
    if (!result?.error || result.projects) {
      markSavedS3Keys()
      void loadS3AutoSetting()
      if (action !== 'test') {
        for (const field of syncPasswords) field.value = ''
      }
    }
    if (result?.error) {
      syncStatus.textContent = result.error
      if (action === 'sync' && result.rebuildSuggested) {
        const projects = await invoke('synced_projects')
        syncRebuildRequest = { ...request, action: 'rebuild', confirmed: true }
        const { endpoint, bucket } = request.config
        byId('sync-rebuild-endpoint').textContent = bucket ? `${endpoint} · Bucket ${bucket}` : endpoint
        const reason = byId('sync-rebuild-reason')
        reason.textContent = result.error
        reason.hidden = false
        byId('sync-rebuild-prefix').textContent = request.config.prefix
        byId('sync-rebuild-host-count').textContent = projects.hosts.length + ' 台'
        localize(byId('sync-rebuild-title'), '重建云端同步空间')
        byId('sync-rebuild-confirm').disabled = false
        syncRebuild.showModal()
      }
      return
    }
    syncStatus.textContent = action === 'test'
      ? '连接成功。上传权限将在同步时验证。'
      : action === 'rebuild' ? '云端同步空间已重建。' : '工作区同步完成。'
    if (result?.rememberUpdateFailed) {
      syncRemember.checked = await invoke('workspace_s3_remember_password')
      syncStatus.textContent += '自动解锁凭据未能更新，下次启动可能需要手动输入新密码。'
    }
    if (result?.attachmentCleanupPending) {
      syncStatus.textContent += '云端附件清理将在下次同步时重试。'
    }
  } catch (error) {
    syncStatus.textContent = error instanceof Error ? error.message : String(error)
  } finally {
    setSyncBusy(false)
  }
}

async function loadWorkspaceSyncSettings() {
  if (!realSyncSettings || !nativeSettings.unlocked) return
  setSyncBusy(true)
  try {
    const config = await invoke('workspace_s3_settings')
    if (syncRememberAvailable) syncRemember.checked = await invoke('workspace_s3_remember_password')
    for (const field of ['endpoint', 'region', 'bucket', 'prefix']) {
      byId(syncTargetFields[field]).value = config?.[field] ?? (field === 'prefix' ? 'PocketSSH' : '')
    }
    if (config?.savedKeys) markSavedS3Keys()
  } catch (error) { syncStatus.textContent = String(error) }
  finally { setSyncBusy(false) }
}

for (const control of settingsDialog.querySelectorAll('[data-sync-action]')) {
  control.onclick = () => {
    if (realSyncSettings) {
      if (syncActions.includes(control)) void runWorkspaceSync(control.dataset.syncAction)
    } else {
      previewSyncAction(control.dataset.syncAction)
    }
  }
}
if (realSyncSettings) {
  for (const control of document.querySelectorAll('[data-sync-demo]')) {
    control.hidden = true
    for (const action of control.querySelectorAll('button, input, select')) action.disabled = true
    if (control.matches('button')) control.disabled = true
  }
  byId('sync-remember-row').hidden = !syncRememberAvailable
  localize(syncPasswords[0], '留空沿用当前密码', 'placeholder')
  localize(syncPasswords[1], '更换密码时再次输入新密码', 'placeholder')
  syncRemember.onchange = async () => {
    const enabled = syncRemember.checked
    setSyncBusy(true)
    try {
      syncRemember.checked = await invoke('workspace_s3_remember_password', { enabled })
    } catch (error) {
      syncRemember.checked = !enabled
      syncStatus.textContent = String(error)
    } finally { setSyncBusy(false) }
  }
  localize(syncActions[0], '测试连接')
  localize(syncActions[1], '立即同步')
  byId('sync-r2').onclick = () => {
    byId('sync-region').value = 'auto'
    syncStatus.textContent = 'R2 地址格式为 https://<账户 ID>.r2.cloudflarestorage.com/<桶名>。'
  }
  void loadWorkspaceSyncSettings()
  void loadS3AutoSetting()
}
byId('preview-quit-sync').onclick = () => byId('quit-sync-preview').showModal()
byId('preview-quit-sync-error').onclick = () => {
  byId('quit-sync-preview').close()
  byId('quit-sync-error').showModal()
}
for (const choice of byId('quit-sync-error').querySelectorAll('[data-quit-choice]')) {
  choice.onclick = () => {
    byId('quit-sync-error').close()
    byId('sync-preview-status').textContent = choice.dataset.quitChoice === 'cancel'
      ? '已取消退出。' : '已选择继续退出（预览）。'
  }
}
function showSyncScenario(section) {
  byId('sync-endpoint').value = 'https://storage.example.invalid/demo'
  byId('sync-region').value = 'auto'
  byId('sync-prefix').value = 'PocketSSH'
  if (section === 'sync') return
  if (section === 'sync-rebuild') {
    byId('sync-fixture-outcome').value = 'conflict'
    settingsDialog.querySelector('[data-sync-panel=s3] [data-sync-action=sync]').click()
    return
  }
  byId('preview-quit-sync').click()
  if (section === 'quit-sync-error') byId('preview-quit-sync-error').click()
}
byId('quit-sync-error').addEventListener('cancel', event => {
  event.preventDefault()
  byId('quit-sync-error').querySelector('[data-quit-choice=cancel]').click()
})
const syncRebuild = byId('sync-rebuild-preview')
function cancelSyncRebuild() {
  syncRebuildRequest = undefined
  syncRebuild.close()
  syncStatus.textContent = '已取消重建云端。'
  if (realSyncSettings) syncActions[1].focus()
}
syncRebuild.addEventListener('cancel', event => {
  event.preventDefault()
  cancelSyncRebuild()
})
byId('sync-rebuild-cancel').onclick = cancelSyncRebuild
byId('sync-rebuild-confirm').onclick = () => {
  const request = syncRebuildRequest
  if (!realSyncSettings || !request) return
  syncRebuildRequest = undefined
  syncRebuild.close()
  void runWorkspaceSync('rebuild', request)
}
for (const control of settingsDialog.querySelectorAll('[data-theme]')) {
  control.onclick = () => applyDisplay('light', control.dataset.theme === 'light')
}
byId('settings-details').onchange = event => applyDisplay('details', event.target.checked)
byId('compact-toolbars').onchange = event => applyDisplay('compact', event.target.checked)
for (const control of document.querySelectorAll('[data-project-view]')) {
  control.onclick = () => {
    const enabled = control.dataset.projectView === 'category'
    applyDisplay('categorized', enabled)
  }
}
for (const [id, enabled] of [['group-view', false], ['category-view', true]]) {
  byId(id).onclick = () => {
    applyDisplay('categorized', enabled)
    closeWorkspaceMenu()
    byId('workspace-options').focus()
  }
}
byId('restore-appearance').onclick = () => {
  const details = byId('settings-details')
  const compact = byId('compact-toolbars')
  changeUiPreferences({ interfaceSize: 0 })
  details.checked = false
  compact.checked = false
  byId('project-view-mode').querySelector('[data-project-view=group]').click()
  for (const control of [details, compact]) control.dispatchEvent(new Event('change'))
}
const sidebarToggle = byId('toggle-sidebar')
function toggleSidebar() {
  const hidden = document.documentElement.classList.toggle('sidebar-hidden')
  sidebarToggle.setAttribute('aria-expanded', String(!hidden))
  resize()
}
sidebarToggle.onclick = toggleSidebar
const divider = byId('sidebar-divider')
let sidebarWidth = 380
function setSidebarWidth(value) {
  sidebarWidth = Math.max(220, Math.min(380, Math.round(value)))
  document.documentElement.style.setProperty('--sidebar-width', sidebarWidth + 'px')
  divider.setAttribute('aria-valuenow', String(sidebarWidth))
}
divider.onpointerdown = event => {
  if (event.button === 0) divider.setPointerCapture(event.pointerId)
}
divider.onpointermove = event => {
  if (divider.hasPointerCapture(event.pointerId)) setSidebarWidth(event.clientX)
}
divider.onkeydown = event => {
  if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return
  event.preventDefault()
  setSidebarWidth(sidebarWidth + (event.key === 'ArrowLeft' ? -8 : 8))
}
const menuButton = byId('workspace-options')
function closeWorkspaceMenu() {
  byId('workspace-menu').hidden = true
  menuButton.setAttribute('aria-expanded','false')
}
menuButton.onclick = () => {
  const menu = byId('workspace-menu')
  menu.hidden = !menu.hidden
  menuButton.setAttribute('aria-expanded', String(!menu.hidden))
  if (!menu.hidden) menu.querySelector('button').focus()
}
byId('workspace-menu').onkeydown = event => {
  if (event.key === 'Escape') { closeWorkspaceMenu(); menuButton.focus() }
}
document.addEventListener('pointerdown', event => {
  if (!event.target.closest('#workspace-options, #workspace-menu')) closeWorkspaceMenu()
})
byId('show-details').onclick = () => {
  applyDisplay('details', document.documentElement.classList.contains('compact-rows'))
  closeWorkspaceMenu()
  menuButton.focus()
}
for (const [id, collapse] of [['expand-groups', false], ['collapse-groups', true]]) {
  byId(id).onclick = () => {
    const groups = activeCollapsedGroups(hostSearch.value.trim())
    groups.clear()
    if (collapse) for (const title of byId('hosts').querySelectorAll('summary[data-group]')) groups.add(title.dataset.group)
    renderHosts()
    closeWorkspaceMenu()
    menuButton.focus()
  }
}
byId('duplicate-current').onclick = () => {
  const session = sessions.get(selected)
  if (session) openHost(session.endpoint)
}
function selectAuthentication(mode) {
  for (const control of connectDialog.querySelectorAll('[data-auth]')) {
    control.setAttribute('aria-pressed', String(control.dataset.auth === mode))
  }
  byId('connect-private-key').hidden = mode !== 'key'
  byId('connect-password').hidden = mode === 'key'
}
for (const control of connectDialog.querySelectorAll('[data-auth]')) {
  control.onclick = () => {
    clearCredentials(byId('connect-form').elements)
    selectAuthentication(control.dataset.auth)
  }
}
const chooser = byId('project-chooser')
const projectButtons = [...chooser.querySelectorAll('[data-project]')]
let previewKind = null
const projectViews = {
  mysql: ['MySQL', '新建连接', '◇', 'database-fields', 3306],
  postgres: ['PostgreSQL', '新建连接', '◇', 'database-fields', 5432],
  note: ['新建便签', 'Markdown', '#', 'note-fields'],
  auth: ['验证器', '导入后请确认服务名称和账号', '⑥', 'auth-fields'],
  folder: ['新建分组', '工作区', '＋', 'folder-fields']
}
byId('new-session').onclick = () => showProjectChooser()
function showProjectChooser(target = '未分组') {
  const groups = workspaceGroupNames()
  byId('project-group').replaceChildren(...groups.map(group => {
    const option = document.createElement('option')
    option.textContent = group
    return option
  }))
  byId('project-group').value = groups.includes(target) ? target : '未分组'
  chooser.showModal()
  projectButtons[0].focus()
}
byId('project-group').onchange = () => projectButtons[0].focus()
for (const control of projectButtons) {
  control.onfocus = () => {
    for (const card of projectButtons) card.classList.toggle('chooser-focused', card === control)
  }
  control.onclick = () => {
    const group = byId('project-group').value
    chooser.close()
    openNewProject(control.dataset.project, group)
  }
}
function openNewProject(kind, group) {
  if (kind === 'ssh') {
    replaceTarget = null
    resetConnectForm(group)
    connectDialog.showModal()
    return
  }
  openProjectForm(kind, group)
}
const databaseAction = (op, fields = {}) => invoke('database', { request: { op, ...fields } })
const databaseProfileAction = (op, fields = {}) => invoke('database_profiles', { request: { op, ...fields } })
function databaseProject(record) {
  return { ...record, title: record.name, group: record.group || '未分组', kind: record.engine, databaseProfile: true }
}
async function refreshDatabaseProjects(generation = workspaceRevision) {
  if (!workspaceArchiveOpen) return
  const profiles = await databaseProfileAction('list')
  if (generation !== workspaceRevision || !Array.isArray(profiles)) return
  workspacePreviewProjects = [
    ...workspacePreviewProjects.filter(item => !item.databaseProfile),
    ...profiles.map(databaseProject)
  ]
  renderHosts()
}
async function saveDatabaseForm(fields, profile, connection) {
  const read = key => fields.querySelector('[data-db-field=' + key + ']').value
  const remember = fields.querySelector('[data-db-remember]').checked
  const generation = workspaceRevision
  const saved = await databaseProfileAction('save', { draft: {
    id: profile?.id, name: read('name').trim() || connection.database, group: read('group').trim(),
    connection: { ...connection, password: remember ? connection.password : '' },
    clear_password: !remember,
  } })
  if (generation !== workspaceRevision || !saved?.id) return null
  const item = databaseProject(saved)
  workspacePreviewProjects = [...workspacePreviewProjects.filter(project => project.id !== item.id), item]
  selectedHost = item.id
  collapsedGroups.delete(item.group)
  renderHosts()
  return item
}
function openSavedDatabase(profile) {
  if (openingDatabase) return
  const dialog = byId('project-preview')
  const fields = byId('project-fields')
  openProjectForm(profile.kind, displayedGroup(profile), profile.title, profile, false)
  fields.querySelector('[data-db-save]').checked = false
  openLiveDatabase(profile.kind, fields, dialog, profile, true)
}
let openingDatabase
function databaseConnectionFields(kind, fields) {
  const read = key => fields.querySelector('[data-db-field=' + key + ']').value
  return {
    engine: kind, host: read('host').trim(), port: Number(read('port')), user: read('user').trim(),
    database: read('database').trim(), password: read('password'), tls: read('tls'),
    ca: read('ca'), writable: read('mode') === 'readwrite', sshHostID: read('tunnel') || null,
  }
}
async function openLiveDatabase(kind, fields, dialog, profile, direct = false) {
  if (openingDatabase) return
  const read = key => fields.querySelector('[data-db-field=' + key + ']').value
  const connection = databaseConnectionFields(kind, fields)
  const error = byId('project-group-error')
  const password = fields.querySelector('[data-db-field=password]')
  const showError = message => {
    if (direct && !dialog.open) dialog.showModal()
    error.textContent = message
    error.hidden = false
  }
  error.hidden = true
  if (!connection.host || !connection.user || !connection.database ||
      !Number.isInteger(connection.port) || connection.port < 1 || connection.port > 65535) {
    showError('请填写主机地址、有效端口、用户名和数据库名。')
    return
  }
  const identity = JSON.stringify([kind,connection.host,connection.port,connection.user,connection.database,connection.writable,connection.tls,connection.ca,connection.sshHostID])
  const existing = [...previewTabs].find(tab => tab.databaseIdentity === identity && tab.databaseHandle != null)
  const unchanged = profile && !connection.password &&
    profile.host === connection.host && profile.port === connection.port &&
    profile.user === connection.user && profile.database === connection.database &&
    profile.tls === connection.tls && (profile.ca ?? '') === connection.ca &&
    (profile.sshHostID ?? null) === connection.sshHostID
  const attempt = {}
  openingDatabase = attempt
  const revision = workspaceRevision
  const generation = workspaceWindowGeneration
  const active = () => openingDatabase === attempt && !workspaceWindowHidden &&
    workspaceRevision === revision && workspaceWindowGeneration === generation &&
    password.isConnected && dialog.open !== direct
  const status = byId('status')
  if (direct) localize(status, '连接中')
  const connect = byId('connect-database')
  connect.disabled = true
  let handle
  try {
    if (!existing) {
      const { id: ticket } = await databaseAction('prepare')
      attempt.ticket = ticket
      if (!active()) {
        await databaseAction('abort', { ticket })
        return
      }
      const result = unchanged
        ? await databaseAction('open_saved', { ticket, profileID: profile.id, writable: connection.writable })
        : await databaseAction('open', { ticket, connection: { ...connection } })
      handle = result.id
    }
    if (!active()) return
    const saved = !existing && fields.querySelector('[data-db-save]').checked ? await saveDatabaseForm(fields, profile, connection) : profile
    if (!active()) return
    if (!direct) dialog.close()
    if (existing) {
      activateProjectPreview(existing)
    } else {
      const title = read('name').trim() || connection.database
      openProjectPreview(kind, title, {
        id: saved?.id, databaseHandle: handle, databaseIdentity: identity,
        databaseName: connection.database, writable: connection.writable
      })
      handle = null
    }
  } catch (connectionError) {
    if (active()) showError(String(connectionError))
  } finally {
    connection.password = ''
    password.value = ''
    if (handle != null) await databaseAction('close', { id: handle }).catch(failure)
    if (openingDatabase === attempt) {
      if (direct && status.textContent === workspaceLocale.text('连接中')) localize(status, '')
      openingDatabase = null
      connect.disabled = false
    }
  }
}
function cancelDatabaseOpening() {
  const current = openingDatabase
  if (!current) return
  openingDatabase = null
  byId('connect-database').disabled = false
  if (current.ticket != null) databaseAction('abort', { ticket: current.ticket }).catch(failure)
}
function openProjectForm(kind, group, existingName, profile, show = true) {
  previewKind = kind
  const [title, subtitle, symbol, template, port] = projectViews[kind]
  const existingTitles = { auth: '编辑验证器', note: '编辑便签', folder: '重命名分组' }
  localize(byId('project-title'), (existingName && existingTitles[kind]) || title)
  localize(byId('project-subtitle'), subtitle)
  byId('project-symbol').textContent = symbol
  const fields = byId('project-fields')
  fields.replaceChildren(byId(template).content.cloneNode(true))
  if (port) fields.querySelector('[data-preview-port]').value = port
  workspaceLocale.mountTemplate(template, fields)
  const groupInput = fields.querySelector('[data-preview-group]')
  if (groupInput) groupInput.value = group === '未分组' ? '' : group
  const nameInput = fields.querySelector('[data-preview-name]')
  if (nameInput && existingName) nameInput.value = existingName
  byId('preview-project-workspace').hidden = kind === 'folder' || Boolean(existingName)
  const authSave = kind === 'auth' && workspaceArchiveOpen && (!profile || profile.persistent)
  const authEditor = authSave ? window.PocketSSHAuthenticatorPreview.mountSavedEditor(fields, profile, invoke) : null
  if (kind === 'auth' && !authSave) window.PocketSSHAuthenticatorPreview.mountEditor(fields, profile)
  const dialog = byId('project-preview')
  const save = byId('save-project-group')
  const previewHint = dialog.querySelector('.preview-note')
  const rename = kind === 'folder' && existingName && savedGroupNames().includes(existingName)
  const dbConnect = byId('connect-database')
  const dbForm = kind === 'postgres' || kind === 'mysql'
  dbConnect.hidden = !dbForm || !workspaceArchiveOpen
  dbConnect.disabled = false
  const dbProfile = profile?.databaseProfile ? profile : null
  dbConnect.onclick = dbForm ? () => openLiveDatabase(kind, fields, dialog, dbProfile) : null
  if (dbForm) {
    const field = name => fields.querySelector('[data-db-field=' + name + ']')
    const tunnel = field('tunnel')
    for (const host of workspaceHosts) {
      const option = new Option(host.name + ' (' + host.address + ')', host.id)
      option.disabled = !host.hasCredential
      tunnel.append(option)
    }
    if (dbProfile) {
      for (const name of ['name','host','port','user','database','tls','ca']) field(name).value = dbProfile[name] ?? ''
      tunnel.value = dbProfile.sshHostID ?? ''
      fields.querySelector('[data-db-remember]').checked = dbProfile.hasPassword
    }
    for (const input of fields.querySelectorAll('input[type=checkbox]')) input.disabled = !workspaceArchiveOpen
  }
  const renameError = byId('project-group-error')
  renameError.hidden = true
  save.disabled = !rename
  previewHint.hidden = Boolean(rename)
  save.onclick = rename ? async () => {
    const destination = nameInput.value.trim()
    if (destination === group) {
      dialog.close()
      return
    }
    save.disabled = true
    renameError.hidden = true
    try {
      if (!await persistGroupChange(group, destination, { kind: 'rename' }, error => {
        renameError.textContent = String(error)
        renameError.hidden = false
      })) return
      dialog.close()
      collapsedGroups.delete(destination)
      searchCollapsedGroups.delete(destination)
      renderHosts()
      if (workspaceGroupNames().includes(group)) {
        byId('workspace-layout-status').textContent = '示例项目保留在原分组。'
      }
      const title = [...byId('hosts').querySelectorAll('summary[data-group]')]
        .find(row => row.dataset.group === destination)
      title?.focus()
    } finally {
      save.disabled = false
    }
  } : null
  const noteSave = kind === 'note' && workspaceArchiveOpen &&
    (!existingName || (profile && (profile.persistent || isSavedProject(profile))))
  if (noteSave) {
    byId('preview-project-workspace').hidden = true
    previewHint.hidden = true
    save.disabled = false
    save.onclick = async () => {
      const title = nameInput.value.trim()
      const group = groupInput.value.trim()
      const generation = workspaceRevision
      const cancel = dialog.querySelector('[data-dismiss]')
      save.disabled = cancel.disabled = true
      dialog.dataset.saving = 'true'
      renameError.hidden = true
      try {
        const opened = profile && openNotes.get(profile.id)
        const editor = opened?.view && draftEditors.get(opened.view)
        if (editor && !await editor.flush()) throw Error(workspaceLocale.text('便签保存失败，草稿已保留。'))
        const change = profile
          ? { kind: 'rename', id: profile.id, revision: opened?.revision ?? profile.revision ?? null, title, group }
          : { kind: 'create', title, group }
        const saved = await invoke('change_note', { change })
        if (generation !== workspaceRevision) return
        if (profile) {
          workspaceNotes = workspaceNotes.map(item => item.id === saved.id ? saved : item)
          if (opened) {
            Object.assign(opened, saved)
            const heading = opened.view?.querySelector('[data-note-title]')
            if (heading) heading.textContent = '▤ ' + saved.title
          }
        } else {
          workspaceNotes.push(saved)
        }
        dialog.close()
        hostSearch.value = ''
        selectedHost = saved.id
        collapsedGroups.delete(saved.group)
        renderHosts()
        await openNote(saved)
      } catch (error) {
        renameError.textContent = String(error)
        renameError.hidden = false
      } finally {
        save.disabled = cancel.disabled = false
        delete dialog.dataset.saving
      }
    }
  }
  if (authEditor) {
    byId('preview-project-workspace').hidden = true
    previewHint.hidden = true
    save.disabled = true
    authEditor.loaded.then(ready => {
      if (dialog.open && nameInput.isConnected) save.disabled = !ready
    })
    save.onclick = async () => {
      const cancel = dialog.querySelector('[data-dismiss]')
      save.disabled = cancel.disabled = true
      dialog.dataset.saving = 'true'
      renameError.hidden = true
      try {
        const saved = await invoke('save_authenticator', { draft: authEditor.draft() })
        workspacePreviewProjects = workspacePreviewProjects.filter(item => item.id !== saved.id)
        workspacePreviewProjects.push(saved)
        const opened = [...previewTabs].find(tab => tab.kind === 'auth' && tab.projectId === saved.id)
        if (opened) {
          opened.title = saved.title
          opened.view.querySelector('h1').textContent = saved.title
          opened.view.querySelector('[data-auth-panel-account]').textContent = saved.account
        }
        selectedHost = saved.id
        hostSearch.value = ''
        collapsedGroups.delete(saved.group)
        renderHosts()
        openProjectPreview('auth', saved.title, saved)
      } catch (error) {
        renameError.textContent = String(error)
        renameError.hidden = false
      } finally {
        save.disabled = cancel.disabled = false
        delete dialog.dataset.saving
      }
    }
  }
  if (dbForm && workspaceArchiveOpen) {
    previewHint.hidden = true
    save.disabled = false
    save.onclick = async () => {
      const cancel = dialog.querySelector('[data-dismiss]')
      save.disabled = dbConnect.disabled = cancel.disabled = true
      dialog.dataset.saving = 'true'
      renameError.hidden = true
      const connection = databaseConnectionFields(kind, fields)
      try {
        const saved = await saveDatabaseForm(fields, dbProfile, connection)
        if (saved) {
          dialog.close()
          projectTreeRow(saved.id)?.focus()
        }
      } catch (error) {
        renameError.textContent = String(error)
        renameError.hidden = false
      } finally {
        connection.password = ''
        fields.querySelector('[data-db-field=password]').value = ''
        delete dialog.dataset.saving
        save.disabled = dbConnect.disabled = cancel.disabled = false
      }
    }
  }
  if (rename || noteSave || authSave) nameInput.onkeydown = event => {
    if (event.key === 'Enter' && !event.isComposing) {
      event.preventDefault()
      save.click()
    }
  }
  dialog.dataset.kind = kind
  if (!show) return
  dialog.showModal()
  nameInput?.focus()
}
byId('project-preview').addEventListener('cancel', event => {
  if (event.currentTarget.dataset.saving) event.preventDefault()
})
byId('project-preview').addEventListener('close', () => {
  if (!byId('project-preview').open) cancelDatabaseOpening()
  for (const field of byId('project-fields').querySelectorAll('input[type=password], [data-auth-secret]')) field.value = ''
})
function sqlStatementAtCaret(text, offset) {
  // Match the native editor's conservative range preview for complex SQL.
  if (text.includes('$') || text.includes(String.fromCharCode(92)) || text.includes('/*')) return ''
  let start = 0
  let end = text.length
  const tokens = /--[^\r\n]*|'(?:''|[^'])*'|"(?:""|[^"])*"|[;'"]/g
  for (const token of text.matchAll(tokens)) {
    if (token[0] === "'" || token[0] === '"') return ''
    if (token[0] !== ';') continue
    if (token.index < offset) start = token.index + 1
    else { end = token.index + 1; break }
  }
  return text.slice(start, end).trim()
}
function setupSqlEditor(field, suggestions) {
  const editor = field.querySelector('textarea')
  const backdrop = field.querySelector('.sql-highlight')
  const numbers = field.querySelector('.sql-line-numbers')
  const menu = field.querySelector('[role=listbox]')
  let matches = []
  let activeIndex = 0
  let word = ''
  const keywords = new Set(['SELECT', 'FROM', 'WHERE', 'JOIN', 'ORDER', 'BY', 'LIMIT', 'GROUP', 'INSERT', 'UPDATE', 'DELETE', 'VALUES', 'NULL'])
  const candidates = [...keywords, ...suggestions]
  function syncScroll() {
    backdrop.scrollTop = editor.scrollTop
    numbers.scrollTop = editor.scrollTop
    backdrop.scrollLeft = editor.scrollLeft
  }
  function paint() {
    const source = editor.value
    const tokens = /--[^\r\n]*|'(?:''|[^'])*'|"(?:""|[^"])*"|\b(?:[A-Za-z_][A-Za-z_0-9]*|[0-9]+(?:\.[0-9]+)?)\b/g
    const fragment = document.createDocumentFragment()
    let offset = 0
    for (const match of source.matchAll(tokens)) {
      const token = match[0]
      fragment.append(source.slice(offset, match.index))
      const span = document.createElement('span')
      if (token.startsWith('--')) span.className = 'sql-comment'
      else if (token.startsWith("'") || token.startsWith('"')) span.className = 'sql-string'
      else if (keywords.has(token.toUpperCase())) span.className = 'sql-keyword'
      else if (/^[0-9]/.test(token)) span.className = 'sql-number'
      span.textContent = token
      fragment.append(span)
      offset = match.index + token.length
    }
    fragment.append(source.slice(offset), String.fromCharCode(10))
    backdrop.replaceChildren(fragment)
    const lineCount = source.split(String.fromCharCode(10)).length
    numbers.textContent = Array.from({ length: lineCount }, (_, index) => index + 1).join(String.fromCharCode(10)) + String.fromCharCode(10)
    field.style.setProperty('--sql-gutter-width', Math.max(3, String(lineCount).length + 2) + 'ch')
    syncScroll()
  }
  function hideSuggestions() {
    menu.hidden = true
    editor.removeAttribute('aria-activedescendant')
  }
  function chooseSuggestion() {
    const choice = matches[activeIndex]
    if (!choice) return
    const end = editor.selectionStart
    editor.setRangeText(choice, Math.max(0, end - word.length), end, 'end')
    hideSuggestions()
    paint()
    editor.focus()
  }
  function drawSuggestions() {
    menu.replaceChildren(...matches.map((choice, index) => {
      const option = document.createElement('li')
      option.id = 'sql-completion-' + index
      option.setAttribute('role', 'option')
      option.setAttribute('aria-selected', String(index === activeIndex))
      option.textContent = choice
      option.onpointerdown = event => event.preventDefault()
      option.onclick = () => { activeIndex = index; chooseSuggestion() }
      return option
    }))
    menu.hidden = !matches.length
    if (matches.length) editor.setAttribute('aria-activedescendant', 'sql-completion-' + activeIndex)
    else hideSuggestions()
  }
  function suggest(force = false) {
    word = /[a-z_][a-z_0-9]*$/i.exec(editor.value.slice(0, editor.selectionStart))?.[0] ?? ''
    matches = force || word.length >= 2 ? candidates.filter(choice =>
      choice.toLowerCase().startsWith(word.toLowerCase()) && choice.toLowerCase() !== word.toLowerCase()
    ).slice(0, 7) : []
    activeIndex = 0
    drawSuggestions()
  }
  editor.addEventListener('input', event => {
    paint()
    if (!event.isComposing) suggest()
  })
  editor.addEventListener('compositionend', paint)
  editor.addEventListener('click', hideSuggestions)
  editor.addEventListener('scroll', syncScroll)
  editor.addEventListener('blur', hideSuggestions)
  editor.addEventListener('keydown', event => {
    if (event.isComposing || event.keyCode === 229 || editor.readOnly || (event.ctrlKey && event.key === 'Tab')) return
    if (event.ctrlKey && event.code === 'Space') { event.preventDefault(); suggest(true) }
    else if (!menu.hidden && ['ArrowUp', 'ArrowDown'].includes(event.key)) {
      event.preventDefault()
      activeIndex = (activeIndex + (event.key === 'ArrowDown' ? 1 : -1) + matches.length) % matches.length
      drawSuggestions()
    } else if (!menu.hidden && ['Enter', 'Tab'].includes(event.key)) {
      event.preventDefault()
      chooseSuggestion()
    } else if (event.key === 'Escape') hideSuggestions()
  })
  paint()
}
function setupSqlDivider(sql, separator) {
  let sqlHeight = 340
  function setSqlHeight(height) {
    sqlHeight = Math.max(100, Math.min(720, Math.floor(window.innerHeight * 0.65), Math.round(height)))
    sql.style.height = sqlHeight + 'px'
    separator.setAttribute('aria-valuenow', String(sqlHeight))
  }
  separator.onpointerdown = event => {
    if (event.button === 0) separator.setPointerCapture(event.pointerId)
  }
  separator.onpointermove = event => {
    if (separator.hasPointerCapture(event.pointerId)) setSqlHeight(event.clientY - sql.getBoundingClientRect().top)
  }
  separator.onkeydown = event => {
    if (!['ArrowUp', 'ArrowDown'].includes(event.key)) return
    event.preventDefault()
    setSqlHeight(sql.offsetHeight + (event.key === 'ArrowDown' ? 8 : -8))
  }
  setSqlHeight(sqlHeight)
}
function setupDatabasePreview(body, kind, objectTree, project) {
  const schema = kind === 'mysql' ? 'example' : 'public'
  const search = objectTree.querySelector('#database-object-search')
  const objectGroup = objectTree.querySelector('details')
  const objectRow = objectGroup.querySelector('button')
  const viewsRow = button('▤ item_summary', () => selectDatabaseObject('item_summary'))
  const objectRows = new Map([['items', objectRow]])
  if (!project?.comparisonFixture) {
    objectRows.set('item_summary', viewsRow)
    objectGroup.append(viewsRow)
  }
  if (project?.databaseName) body.querySelector('[data-database-name]').textContent = '/  ' + project.databaseName
  let objectKey = 'items'
  let objectName = schema + '.items'
  objectGroup.querySelector('summary').textContent = schema
  objectGroup.open = true
  search.value = ''
  const stateControl = body.querySelector('[data-db-state]')
  const updateObjects = () => {
    const state = stateControl.value
    const message = objectTree.querySelector('p')
    const query = search.value.trim().toLowerCase()
    for (const [key, control] of objectRows) control.hidden = !(schema + '.' + key).includes(query)
    objectGroup.hidden = state === 'object-error' || state === '08006' || [...objectRows.values()].every(control => control.hidden)
    message.hidden = !objectGroup.hidden
    message.textContent = state === 'object-error' ? '对象加载失败，可重试。'
      : state === '08006' ? '数据库已断开' : '没有匹配的表或视图'
  }
  search.oninput = updateObjects
  updateObjects()

  const modes = [...body.querySelectorAll('.database-modes button:not(.database-stop)')]
  const filters = body.querySelector('.database-filters')
  const form = filters.querySelector('form')
  const fields = form.elements
  const results = body.querySelector('.database-results')
  const sql = body.querySelector('.database-sql')
  const footer = body.querySelector('.database-footer')
  const separator = body.querySelector('.sql-divider')
  setupSqlDivider(sql, separator)
  body.querySelector('.database-tools strong').textContent = objectName
  const editor = sql.querySelector('textarea')
  editor.defaultValue = 'SELECT id, name, status FROM ' + objectName + ';'
  setupSqlEditor(editor.parentElement, ['id', 'name', 'status', schema, 'items', 'item_summary'])
  sql.querySelector('[data-sql-review]').onclick = () => {
    const hasSelection = editor.selectionStart !== editor.selectionEnd
    const selection = editor.value.slice(editor.selectionStart, editor.selectionEnd).trim()
    const statement = sqlStatementAtCaret(editor.value, editor.selectionStart)
    const scope = byId('sql-review-scope')
    scope.querySelector('[value="selection"]').disabled = !hasSelection
    scope.value = hasSelection ? 'selection' : 'current'
    byId('sql-review-database').textContent = body.querySelector('[data-engine]').textContent + ' / 示例数据库'
    const scopes = { selection, current: statement, all: editor.value.trim() }
    const drawReview = () => {
      byId('sql-review-statement').textContent = scopes[scope.value] || '请选择 SQL，或点击运行全部'
    }
    scope.onchange = drawReview
    drawReview()
    const dialog = byId('sql-review-preview')
    dialog.addEventListener('close', () => {
      if (scope.onchange === drawReview) scope.onchange = null
    }, { once: true })
    dialog.showModal()
  }
  const sample = [
    { columns: ['id', 'name', 'status'], rows: [['1', 'Example item', 'active'], ['2', 'Sample item', 'pending']] },
    { columns: ['字段', '类型', '允许空值'], rows: [['id', 'integer', '否'], ['name', 'varchar', '否'], ['status', 'varchar', '是']] },
    { columns: ['名称', '字段', '唯一'], rows: [[kind === 'mysql' ? 'PRIMARY' : 'items_pkey', 'id', '是']] }
  ]
  const notice = body.querySelector('.database-notice')
  const stop = body.querySelector('.database-stop')
  const modesToolbar = body.querySelector('.database-modes')
  const sqlToolbar = sql.querySelector('.feature-bar')
  const retry = body.querySelector('[data-db-retry]')
  const exports = [...body.querySelectorAll('[data-db-export]')]
  const messages = {
    'no-object': '请选择表或视图。',
    'object-error': '未能加载数据库对象。',
    empty: '查询返回空结果集。',
    affected: '影响 0 行。',
    busy: '正在执行 SQL…',
    '42601': 'SQL 语法错误，请检查语句后重试。',
    '57014': '查询已取消或超时。',
    '42501': '当前账户没有执行此操作的权限。',
    '25006': '只读事务不能执行此操作。',
    '08006': '数据库连接已断开。'
  }
  let currentMode = 0
  let objectSelected = true
  let displayedRows = []
  let displayedColumns = []
  let sortResult = null
  let selectedRows = new Set()
  let selectionAnchor = null
  let page = 1
  const objectBrowsing = new Map()
  const previousPage = footer.querySelector('[data-db-previous]')
  const nextPage = footer.querySelector('[data-db-next]')
  const pageSize = 20
  let tableOptions = { sort: '', descending: false, column: '', value: '' }
  function drawTable() {
    const sqlMode = currentMode === 3
    const state = stateControl.value
    const busy = state === 'busy'
    const disconnected = state === '08006'
    const usableObject = objectSelected && !disconnected && state !== 'object-error'
    const showRows = ['ready', 'paged'].includes(state) && (sqlMode || usableObject)
    const hasColumns = showRows || (sqlMode && state === 'empty')
    modes.forEach((control, index) => {
      control.disabled = busy || (index !== 3 && !usableObject)
      control.setAttribute('aria-current', String(index === currentMode))
    })
    for (const [key, control] of objectRows) {
      control.setAttribute('aria-current', String(usableObject && key === objectKey))
      control.disabled = busy || disconnected
    }
    stop.disabled = !busy
    const stopToolbar = sqlMode ? sqlToolbar : modesToolbar
    if (stop.parentElement !== stopToolbar) stopToolbar.append(stop)
    notice.hidden = !messages[state]
    notice.querySelector('[role=status]').textContent = messages[state] ?? ''
    retry.hidden = !['object-error', '42601', '57014', '08006'].includes(state)
    sql.querySelector('[data-sql-review]').disabled = busy || disconnected
    editor.readOnly = busy
    body.querySelector('.database-tools strong').textContent = objectName
    const view = sqlMode
      ? { columns: sample[0].columns, rows: project?.comparisonFixture ? sample[0].rows : [['1', 'Example "item"', null], ['2', 'Sample item', 'pending']] }
      : sample[currentMode]
    sql.hidden = !sqlMode
    separator.hidden = !sqlMode
    footer.hidden = currentMode !== 0 && !sqlMode
    body.querySelector('.database-tools').hidden = sqlMode
    filters.hidden = currentMode !== 0 || !showRows
    footer.hidden = footer.hidden || !showRows
    results.hidden = !hasColumns
    const { columns } = view
    let rows = showRows ? [...view.rows] : []
    if (currentMode === 0 && state === 'paged') {
      rows = Array.from({ length: 42 }, (_, index) => [
        String(index + 1), (objectKey === 'items' ? 'Example item ' : 'Summary ') + (index + 1), index % 2 ? 'pending' : 'active'
      ])
    }
    if (currentMode === 0) {
      const { sort, descending, column, value } = tableOptions
      if (column && value) rows = rows.filter(row => row[columns.indexOf(column)].toLowerCase().includes(value.toLowerCase()))
      if (sort) {
        const index = columns.indexOf(sort)
        rows.sort((left, right) => left[index].localeCompare(right[index], undefined, { numeric: true }) * (descending ? -1 : 1))
      }
    }
    if (currentMode !== 0 && sortResult) {
      const { column, direction } = sortResult
      rows.sort((left, right) => String(left[column] ?? '').localeCompare(String(right[column] ?? ''), undefined, { numeric: true }) * direction)
    }
    results.querySelectorAll('th:not(.database-filler)').forEach((heading, index) => {
      const selectedSort = currentMode === 0
        ? tableOptions.sort === columns[index] ? (tableOptions.descending ? -1 : 1) : 0
        : sortResult?.column === index ? sortResult.direction : 0
      const sortButton = button(columns[index] + (selectedSort ? selectedSort > 0 ? ' ↑' : ' ↓' : ''), () => {
        if (currentMode === 0) {
          tableOptions.sort = columns[index]
          tableOptions.descending = selectedSort > 0
          fields.sort.value = tableOptions.sort
          fields.descending.checked = tableOptions.descending
          page = 1
        } else {
          sortResult = { column: index, direction: selectedSort > 0 ? -1 : 1 }
        }
        drawTable()
        heading.querySelector('button').focus()
      })
      heading.setAttribute('aria-sort', selectedSort === 0 ? 'none' : selectedSort > 0 ? 'ascending' : 'descending')
      heading.replaceChildren(sortButton)
    })
    const paging = currentMode === 0
    const totalRows = rows.length
    const lastPage = Math.max(1, Math.ceil(totalRows / pageSize))
    page = Math.min(page, lastPage)
    previousPage.disabled = !paging || page <= 1
    nextPage.disabled = !paging || page >= lastPage
    const start = (page - 1) * pageSize
    if (paging) rows = rows.slice(start, start + pageSize)
    footer.querySelector('[data-db-page]').textContent = paging && rows.length ? (start + 1) + '–' + (start + rows.length) : '—'
    footer.querySelector('[data-db-truncation]').hidden = !paging
    previousPage.hidden = !paging
    nextPage.hidden = !paging
    footer.querySelector('[data-db-page]').hidden = !paging
    const tableRows = results.querySelector('tbody')
    tableRows.replaceChildren()
    selectedRows = new Set()
    selectionAnchor = null
    function updateRowSelection() {
      for (const [index, row] of [...tableRows.rows].entries()) {
        row.classList.toggle('database-row-selected', selectedRows.has(index))
        row.setAttribute('aria-selected', String(selectedRows.has(index)))
      }
    }
    function copyValue(value) {
      if (navigator.clipboard?.writeText) navigator.clipboard.writeText(value).catch(failure)
      else failure('此窗口无法访问剪贴板。')
    }
    function copyRows(withHeaders) {
      const lines = rows.filter((row, index) => selectedRows.has(index))
      if (withHeaders) lines.unshift(columns)
      copyValue(lines.map(line => line.map(value => value ?? 'NULL').join(String.fromCharCode(9))).join(String.fromCharCode(10)))
    }
    for (const [index, row] of rows.entries()) {
      const tr = tableRows.insertRow()
      tr.setAttribute('aria-selected', 'false')
      tr.onclick = event => {
        if (event.shiftKey && selectionAnchor !== null) {
          selectedRows.clear()
          for (let position = Math.min(index, selectionAnchor); position <= Math.max(index, selectionAnchor); position++) {
            selectedRows.add(position)
          }
        } else {
          if (!event.metaKey && !event.ctrlKey) selectedRows.clear()
          if (selectedRows.has(index)) selectedRows.delete(index)
          else selectedRows.add(index)
          selectionAnchor = index
        }
        updateRowSelection()
      }
      for (const [column, value] of row.entries()) {
        const cell = tr.insertCell()
        cell.textContent = value ?? 'NULL'
        cell.tabIndex = 0
        const showDetail = () => {
          byId('database-cell-title').textContent = columns[column] + ' · 单元格详情'
          byId('database-cell-value').textContent = value ?? 'NULL'
          byId('database-cell-detail').showModal()
        }
        cell.ondblclick = showDetail
        installProjectMenu(cell, () => {
          if (!selectedRows.has(index)) {
            selectedRows = new Set([index])
            selectionAnchor = index
            updateRowSelection()
          }
          return [
            ['复制单元格', () => copyValue(value ?? 'NULL')],
            ['复制所选行', () => copyRows(false)],
            ['复制所选行及表头', () => copyRows(true)]
          ]
        })
        const menuKey = cell.onkeydown
        cell.onkeydown = event => {
          if (event.key === 'Enter') {
            event.preventDefault()
            showDetail()
          } else if (event.key === ' ') {
            event.preventDefault()
            cell.click()
          } else menuKey(event)
        }
      }
      const filler = tr.insertCell()
      filler.className = 'database-filler'
      filler.setAttribute('aria-hidden', 'true')
    }
    displayedRows = rows
    displayedColumns = columns
    exports.forEach(control => { control.disabled = !hasColumns || !columns.length })
    results.querySelector('.database-empty').hidden = rows.length > 0 || state === 'empty'
    footer.querySelector('[data-row-count]').textContent = totalRows + ' 行'
  }
  modes.forEach((control, index) => {
    control.onclick = () => {
      currentMode = index
      sortResult = null
      modes.forEach((sibling, position) => sibling.setAttribute('aria-current', String(index === position)))
      filters.open = false
      drawTable()
    }
  })
  function setPreviewState(state) {
    stateControl.value = state
    page = 1
    objectSelected = !['no-object', '08006', 'object-error'].includes(state)
    if (['busy', 'empty', 'affected', '42601', '57014', '42501', '25006'].includes(state)) currentMode = 3
    updateObjects()
    drawTable()
  }
  stateControl.onchange = () => setPreviewState(stateControl.value)
  stop.onclick = () => setPreviewState('57014')
  retry.onclick = () => setPreviewState('ready')
  body.querySelector('.database-preview').onkeydown = event => {
    if (commandModifier(event) && event.key === '.' && !stop.disabled) {
      event.preventDefault()
      stop.click()
    }
  }
  function selectDatabaseObject(key) {
    objectBrowsing.set(objectKey, { page, tableOptions })
    objectKey = key
    objectName = schema + '.' + key
    const saved = objectBrowsing.get(key)
    page = saved?.page ?? 1
    tableOptions = saved?.tableOptions ?? { sort: '', descending: false, column: '', value: '' }
    fields.sort.value = tableOptions.sort
    fields.descending.checked = tableOptions.descending
    fields.column.value = tableOptions.column
    fields.value.value = tableOptions.value
    fields.value.disabled = !tableOptions.column
    if (stateControl.value === 'no-object') setPreviewState('ready')
    modes[0].click()
  }
  objectRow.onclick = () => selectDatabaseObject('items')
  for (const control of exports) {
    control.onclick = () => {
      const sqlMode = currentMode === 3
      const currentPage = currentMode === 0
      const engine = kind === 'mysql' ? 'mysql' : 'postgres'
      byId('database-export-filename').value = engine + (currentPage ? '-preview.csv' : '-result.csv')
      byId('database-export-scope').textContent = currentPage
        ? '仅导出当前页。长文本可能已截断，二进制字段显示字节数。'
        : ''
      const encode = field => field == null ? '' : '"' + String(field).replaceAll('"', '""') + '"'
      const rows = [displayedColumns, ...displayedRows]
      byId('database-export-example').textContent = rows.map(row => row.map(encode).join(',')).join(String.fromCharCode(13, 10))
      byId('database-export-preview').showModal()
    }
  }
  previousPage.onclick = () => { page--; drawTable() }
  nextPage.onclick = () => { page++; drawTable() }
  fields.column.onchange = () => { fields.value.disabled = !fields.column.value }
  form.onreset = () => {
    page = 1
    tableOptions = { sort: '', descending: false, column: '', value: '' }
    fields.value.disabled = true
    filters.open = false
    drawTable()
  }
  form.onsubmit = event => {
    event.preventDefault()
    page = 1
    tableOptions = { sort: fields.sort.value, descending: fields.descending.checked, column: fields.column.value, value: fields.value.value }
    filters.open = false
    drawTable()
  }
  drawTable()
}
const editorLabels = {
  undo: '撤销', redo: '重做', clear: '清除格式', more: '更多操作',
  outline: '文档大纲', closeOutline: '关闭大纲', noHeadings: '本文档没有标题',
  heading: '标题', paragraph: '正文', bold: '粗体', italic: '斜体',
  strike: '删除线', inline: '行内代码', list: '无序列表', ordered: '有序列表',
  task: '任务列表', image: '图片', pickImage: '插入图片', table: '插入表格',
  quote: '引用', code: '代码块', rule: '分隔线', find: '查找和替换', save: '保存',
  align: '对齐表格', link: '链接', load: '加载网络图片', copy: '复制',
  copied: '已复制', placeholder: '开始编写 Markdown…', addRow: '下方插入行',
  addCol: '右侧插入列', delRow: '删除当前行', delCol: '删除当前列'
}
const editorPhrases = {
  Find: '查找', Replace: '替换', next: '下一个', previous: '上一个', all: '全部',
  'match case': '区分大小写', regexp: '正则表达式', 'by word': '全字匹配',
  replace: '替换', 'replace all': '全部替换', close: '关闭', 'Go to line': '转到行'
}

const noteFileDialog = byId('note-file-preview')
const noteFileInput = byId('note-file-input')
let notePanelPending = false
let noteFileRevision = 0

function showNoteFilePreview(mode, selectedName) {
  noteFileRevision++
  localize(byId('note-file-title'), mode === 'image' ? '插入图片' : '导入 Markdown')
  byId('note-file-choose').hidden = mode !== 'import'
  byId('note-file-name-row').hidden = true
  byId('note-file-name').value = ''
  noteFileInput.value = ''
  byId('note-file-feedback').textContent = mode === 'image'
    ? '已选择 ' + selectedName + '。附件尚未写入便签。'
    : ''
  const content = byId('note-file-content')
  content.textContent = ''
  content.hidden = true
  localize(byId('note-file-confirm'), mode === 'image' ? '插入' : '导入')
  if (!noteFileDialog.open) noteFileDialog.showModal()
  if (mode === 'import' && editorCaptureSurface === 'note-import') markFixtureReady('note-import')
}
noteFileDialog.addEventListener('close', () => {
  if (noteFileDialog.open) return
  noteFileRevision++
  noteFileInput.value = ''
  byId('note-file-name').value = ''
  byId('note-file-content').textContent = ''
  byId('note-file-feedback').textContent = ''
})
noteFileInput.onchange = async () => {
  const revision = ++noteFileRevision
  const file = noteFileInput.files[0]
  const feedback = byId('note-file-feedback')
  const content = byId('note-file-content')
  content.hidden = true
  content.textContent = ''
  feedback.textContent = ''
  if (!file) return
  if (!/\.(?:md|markdown)$/i.test(file.name) || file.size > 16 * 1024 * 1024) {
    feedback.textContent = file.size > 16 * 1024 * 1024 ? '文件超过 16 MB。' : '请选择 Markdown 文件。'
    return
  }
  try {
    const text = await file.text()
    if (revision !== noteFileRevision || !noteFileDialog.open) return
    content.textContent = text
    content.hidden = false
    feedback.textContent = '已读取 ' + file.name + '。原便签未更改。'
  } catch {
    if (revision === noteFileRevision && noteFileDialog.open) feedback.textContent = '无法读取文件。'
  }
}
async function openNotePanel(view, kind, focus, title, text, insertImage) {
  if (notePanelPending) return
  notePanelPending = true
  try {
    if (editorCaptureSurface === 'note-' + (kind === 'image' ? 'attachment' : kind)) {
      markFixtureReady(editorCaptureSurface)
    }
    const name = await invoke('preview_note_panel', {
      request: kind === 'export' ? { kind, title: title || 'Untitled', text } : { kind, persist: Boolean(insertImage) }
    })
    if (!view.isConnected || view.closest('[hidden]')) return
    focus?.focus({ preventScroll: true })
    if (kind === 'image' && name) {
      if (insertImage) insertImage(name)
      else showNoteFilePreview(kind, name)
    }
  } catch (error) {
    if (view.isConnected && !view.closest('[hidden]')) focus?.focus({ preventScroll: true })
    failure(error)
  } finally {
    notePanelPending = false
  }
}
let noteSyncPaused = false
let noteSyncPreparation = 0

function openPersistentEditors() {
  return [...openNotes.values()]
    .filter(note => note.persistent && note.view)
    .map(note => draftEditors.get(note.view))
    .filter(Boolean)
}

window.cancelSyncNotePreparation = () => {
  noteSyncPreparation++
  noteSyncPaused = false
  for (const editor of openPersistentEditors()) editor.resumeAfterSync()
}

window.runSyncNotePhase = async (phase, token) => {
  let success = false
  try {
    if (phase === 'prepare') {
      if (noteSyncPaused) return
      const attempt = ++noteSyncPreparation
      const results = await Promise.all(openPersistentEditors().map(editor => editor.flush()))
      success = attempt === noteSyncPreparation && results.every(Boolean)
      if (success) noteSyncPaused = true
    } else {
      try {
        if (phase === 'refresh') await refreshSyncedWorkspace()
        success = true
      } finally {
        noteSyncPaused = false
        const results = await Promise.all(openPersistentEditors().map(editor => editor.flush()))
        success &&= results.every(Boolean)
      }
    }
  } catch (error) {
    failure(error)
  } finally {
    await invoke('finish_sync_note_phase', { token, success }).catch(failure)
  }
}

async function refreshSyncedWorkspace() {
  if (nativeSettings || !workspaceArchiveOpen) throw new Error('主窗口工作区尚未打开。')
  const generation = workspaceRevision
  const projects = await invoke('synced_projects')
  if (generation !== workspaceRevision) throw new Error('主窗口工作区已切换。')
  workspaceHosts = projects.hosts
  workspaceNotes = projects.notes
  savedGroups = projects.groups
  workspacePreviewProjects = [
    ...workspacePreviewProjects.filter(item => !item.persistent || item.databaseProfile),
    ...projects.previewProjects
  ]
  renderHosts()
  const updates = [...openNotes].map(async ([id, note]) => {
    if (!note.persistent) return
    const latest = projects.notes.find(item => item.id === id)
    if (latest && latest.revision === note.revision) return
    const editor = note.view && draftEditors.get(note.view)
    const text = latest ? await invoke('read_note', { id }) : undefined
    try {
      const draft = editor ? await editor.snapshotForSync() : note.text
      if (draft !== note.text && draft !== text) {
        const copy = await invoke('preserve_sync_draft', { title: note.title, group: note.group, text: draft })
        workspaceNotes = [...workspaceNotes, copy]
        localize(byId('workspace-layout-status'), '便签草稿已另存为冲突副本。')
      }
      if (!latest) {
        detachNote(id)
        return
      }
      Object.assign(note, latest, { text })
      editor?.applySyncedText(text)
    } catch (error) {
      editor?.resumeAfterSync()
      throw error
    }
  })
  const results = await Promise.allSettled(updates)
  renderTabs()
  renderHosts()
  await refreshDatabaseProjects(generation)
  const failed = results.find(result => result.status === 'rejected')
  if (failed) throw failed.reason
}

function setupDraftEditor(view, text, title, note, refreshReadView) {
  const pane = view.querySelector('.note-draft-pane')
  const status = view.querySelector('.note-draft-status')
  const toggle = view.querySelector('[data-note-draft]')
  const root = pane.closest('.note-workspace-preview')
  let frame
  let mode = 'live'
  let ready = false
  let exportFocus
  const persistent = Boolean(note?.persistent)
  const generation = workspaceRevision
  let draftText = text
  let saveTimer
  let saving
  let snapshot

  function scheduleSave(value) {
    if (!persistent || typeof value !== 'string') return
    draftText = value
    clearTimeout(saveTimer)
    if (draftText !== note.text) {
      localize(status, '有未保存的修改。')
      if (!noteSyncPaused) saveTimer = setTimeout(() => saveDraft(), 500)
    }
  }
  async function saveDraft() {
    clearTimeout(saveTimer)
    if (!persistent || generation !== workspaceRevision) return !persistent
    while (saving) {
      if (!await saving) return false
    }
    if (generation !== workspaceRevision) return false
    if (draftText === note.text) return true
    if (noteSyncPaused) return false
    const body = draftText
    localize(status, '正在保存便签…')
    saving = (async () => {
      try {
        const revision = await invoke('save_note', { id: note.id, revision: note.revision ?? null, text: body })
        if (generation !== workspaceRevision) return false
        note.revision = revision
        note.text = body
        const listed = workspaceNotes.find(item => item.id === note.id)
        if (listed) listed.revision = revision
        if (draftText === body) localize(status, '便签已保存。')
        return true
      } catch {
        localize(status, '便签保存失败，草稿已保留。')
        return false
      } finally {
        saving = null
      }
    })()
    return saving
  }
  async function takeSnapshot(freeze = false) {
    if (!persistent || !ready) return true
    if (!snapshot) {
      const token = crypto.randomUUID()
      let complete
      const result = new Promise(resolve => { complete = resolve })
      const timeout = setTimeout(() => complete(false), 2000)
      snapshot = { token, complete, result }
      result.finally(() => {
        clearTimeout(timeout)
        snapshot = null
      })
      post(freeze ? 'sync-snapshot' : 'save-snapshot', token)
    }
    return snapshot.result
  }
  async function flush() {
    if (persistent && noteSyncPaused) return false
    if (!await takeSnapshot()) {
      localize(status, '无法读取编辑器草稿，便签仍保持打开。')
      return false
    }
    if (!persistent) return true
    do {
      if (!await saveDraft()) return false
    } while (draftText !== note.text)
    return true
  }

  function post(type, value) {
    frame.contentWindow?.postMessage({ channel: 'pocketssh-note', type, value }, '*')
  }
  function appearance() {
    const locale = workspaceLocale.locale()
    return {
      mode, light: document.documentElement.classList.contains('light'), size: 0, font: 'Menlo', locale,
      toolbarLabel: workspaceLocale.text('便签工具栏'),
      labels: Object.fromEntries(Object.entries(editorLabels).map(([key, label]) => [key, workspaceLocale.text(label)])),
      phrases: locale === 'en' ? {} : editorPhrases
    }
  }
  function setDraftOpen(draftOpen) {
    root.classList.toggle('note-draft-open', draftOpen)
    toggle.setAttribute('aria-pressed', String(draftOpen))
    localize(root.querySelector('.note-readonly'), draftOpen ? '草稿' : '只读')
    localize(root.querySelector('.segments button:first-child'), draftOpen ? '实时编辑' : '阅读预览')
    localize(toggle, draftOpen ? '返回只读' : '试用编辑')
    pane.hidden = !draftOpen
    status.hidden = !draftOpen
    if (!draftOpen || frame) return
    localize(status, '正在加载编辑器…')
    frame = document.createElement('iframe')
    localize(frame, 'Markdown 编辑试用', 'title')
    frame.setAttribute('sandbox', 'allow-scripts')
    frame.src = 'note-editor.html'
    pane.append(frame)
    setTimeout(() => {
      if (!ready && pane.isConnected) {
        localize(status, note ? '编辑器加载失败，请关闭便签后重新打开。' : '编辑器加载失败。可返回只读预览。')
      }
    }, 8000)
  }
  if (note) {
    toggle.hidden = true
    root.querySelector('.note-readonly').hidden = true
    setDraftOpen(true)
  } else {
    toggle.onclick = () => setDraftOpen(!root.classList.contains('note-draft-open'))
  }
  return {
    flush,
    async snapshotForSync() {
      clearTimeout(saveTimer)
      if (!await takeSnapshot(true)) throw new Error('无法读取同步期间的便签草稿。')
      return draftText
    },
    resumeAfterSync() {
      if (ready) post('sync-release')
      if (!noteSyncPaused && draftText !== note?.text) scheduleSave(draftText)
    },
    applySyncedText(value) {
      draftText = value
      view.querySelector('[data-note-title]').textContent = '▤ ' + note.title
      refreshReadView(value)
      if (frame) {
        ready = false
        delete pane.dataset.ready
        root.classList.remove('note-draft-ready')
        frame.src = 'note-editor.html'
      }
    },
    exportMarkdown(focus) {
      if (ready) { exportFocus = focus; post('export-preview') }
      else openNotePanel(focus?.isConnected ? focus : view, 'export', focus, note?.title ?? title, note?.text ?? text)
    },
    localize() {
      workspaceLocale.refreshFields(view)
      if (ready) post('configure', appearance())
    },
    configure(nextMode = mode) {
      mode = nextMode
      if (ready) post('configure', appearance())
    },
    receive(event) {
      if (!frame || event.source !== frame.contentWindow) return
      const { type } = event.data
      if (type === 'ready') {
        post('start', { ...appearance(), text: note?.text ?? text, persistent, position: [0, 0, 0] })
      } else if (type === 'started') {
        ready = true
        pane.dataset.ready = 'true'
        root.classList.add('note-draft-ready')
        switch (editorCaptureSurface) {
          case 'note-import':
            view.querySelector('[data-note-import]').click()
            break
          case 'note-export':
            view.querySelector('[data-note-export]').click()
            break
          case 'note-attachment':
            openNotePanel(view, 'image', frame)
            break
          default:
            if (editorCaptureSurface) markFixtureReady(editorCaptureSurface)
        }
        localize(status, persistent ? '便签已保存。' : '试用编辑，修改仅保留在此预览中。')
      } else if (type === 'workspace-navigation' && windowsDesktop && note?.id === selectedNote &&
                 !previewProject && document.activeElement === frame && !document.querySelector('dialog[open]')) {
        if (event.data.value?.key === 'k') focusWorkspaceSearch()
        if (event.data.value?.key === 'tab') cycleWorkspaceTab(event.data.value.backwards)
      } else if (type === 'close-tab' && note?.id === selectedNote && !previewProject &&
                 document.activeElement === frame && !document.querySelector('dialog[open]')) {
        closeNote(note.id)
      } else if (type === 'edit' && persistent) {
        scheduleSave(event.data.value)
      } else if (type === 'save' && persistent) {
        scheduleSave(event.data.value)
        saveDraft()
      } else if (type === 'save-snapshot' && snapshot?.token === event.data.value?.token) {
        scheduleSave(event.data.value.text)
        snapshot.complete(true)
      } else if (type === 'export-preview' && exportFocus && typeof event.data.value === 'string') {
        const focus = exportFocus
        exportFocus = null
        if (view.isConnected) openNotePanel(focus?.isConnected ? focus : view, 'export', focus, note?.title ?? title, event.data.value)
      } else if (type === 'resolve-attachment') {
        const { id, token } = event.data.value
        if (!persistent || !validNoteAttachment(id)) {
          post('attachment-result', { token })
          return
        }
        invoke('read_note_image', { id }).then(
          url => { if (view.isConnected) post('attachment-result', { token, url }) },
          () => { if (view.isConnected) post('attachment-result', { token }) }
        )
      } else if (type === 'pickImage') {
        if (view.isConnected && !view.closest('[hidden]')) {
          openNotePanel(view, 'image', frame, undefined, undefined,
            persistent ? id => post('insert-attachment', id) : undefined)
        }
      } else if (type === 'image' && persistent && typeof event.data.value === 'string') {
        invoke('paste_note_image', { image: event.data.value }).then(id => {
          if (view.isConnected) post('insert-attachment', id)
        }, failure)
      } else if (type === 'imageError') {
        localize(status, '无法读取图片或文件超过 16 MB。')
      } else if (type === 'tableError') {
        localize(status, '请将光标放在可编辑的表格单元格中。')
      }
    }
  }
}
const draftEditors = new WeakMap()
let s3AutomaticEnabled = false
let automaticProvider = 's3'
let s3AutomaticTimer
let s3AutomaticOperation
let s3AutomaticRetry = 0
let s3Queued = false

function s3Caption(state) {
  const button = byId('workspace-sync')
  localize(button.lastElementChild, state)
}
function queueS3Automatic(delay) {
  if (!s3AutomaticEnabled || !workspaceArchiveOpen) return
  s3Queued = true
  clearTimeout(s3AutomaticTimer)
  if (exitingAfterNotes) return
  s3Caption(navigator.onLine ? '等待同步' : '离线')
  if (navigator.onLine) s3AutomaticTimer = setTimeout(runS3Automatic, delay)
}
window.reloadS3Automatic = async (startup = false) => {
  if (nativeSettings || !workspaceArchiveOpen) return
  try {
    const state = await invoke('workspace_s3_auto_state')
    const wasEnabled = s3AutomaticEnabled
    automaticProvider = state.onedrive ? 'onedrive' : 's3'
    s3AutomaticEnabled = state.enabled || state.onedrive
    if (!s3AutomaticEnabled) {
      clearTimeout(s3AutomaticTimer)
      s3Queued = false
      s3AutomaticRetry = 0
      s3Caption('同步')
    } else if (startup || !wasEnabled) queueS3Automatic(0)
  } catch (error) { failure(error) }
}
async function runS3Automatic() {
  if (exitingAfterNotes || !s3AutomaticEnabled || !navigator.onLine) return
  if (s3AutomaticOperation) return
  s3Queued = false
  s3Caption('同步中')
  s3AutomaticOperation = invoke(`workspace_${automaticProvider}_automatic`, { waitForActive: false })
  try {
    const result = await s3AutomaticOperation
    if (result.busy) {
      queueS3Automatic(1000)
      return
    }
    if (result.error) throw new Error(result.error)
    s3AutomaticRetry = 0
    if (result.skipped) await window.reloadS3Automatic()
    else if (!s3Queued) s3Caption('已同步')
  } catch (error) {
    s3AutomaticRetry++
    s3Caption(navigator.onLine ? '同步失败' : '离线')
    if (/网络|连接失败|HTTP 5/.test(String(error)) && navigator.onLine && !exitingAfterNotes) {
      s3Queued = true
      s3AutomaticTimer = setTimeout(runS3Automatic, Math.min(60000, 1000 * 2 ** Math.min(6, s3AutomaticRetry)))
    }
  } finally {
    s3AutomaticOperation = null
    if (s3Queued && !s3AutomaticRetry && !exitingAfterNotes) queueS3Automatic(5000)
  }
}
addEventListener('offline', () => {
  if (!s3AutomaticEnabled) return
  clearTimeout(s3AutomaticTimer)
  s3Caption('离线')
})
addEventListener('online', () => {
  if (s3AutomaticEnabled && (s3Queued || s3AutomaticRetry)) queueS3Automatic(1000)
})
async function confirmS3Exit() {
  const progress = byId('s3-exit-progress')
  try {
    const state = await invoke('workspace_s3_auto_state')
    if (!state.enabled && !state.onedrive) return true
    progress.oncancel = event => event.preventDefault()
    progress.showModal()
    if (!navigator.onLine) throw new Error('当前离线，无法同步。')
    const result = await invoke(state.onedrive ? 'workspace_onedrive_automatic' : 'workspace_s3_automatic', { waitForActive: true })
    if (result.error) throw new Error(result.error)
    return true
  } catch (error) {
    if (progress.open) progress.close()
    const reason = error instanceof Error ? error.message : String(error)
    if (/Mac/.test(navigator.platform)) {
      return await invoke('confirm_native_sync_exit', { reason, english: workspaceLocale.locale() === 'en' })
    }
    const dialog = byId('s3-exit-error')
    byId('s3-exit-reason').textContent = reason
    return await new Promise(resolve => {
      dialog.returnValue = 'cancel'
      dialog.addEventListener('close', () => resolve(dialog.returnValue === 'exit'), { once: true })
      for (const button of dialog.querySelectorAll('button')) button.onclick = () => dialog.close(button.value)
      dialog.showModal()
    })
  } finally { if (progress.open) progress.close() }
}
let exitingAfterNotes = false
let quitAfterHiding = false
let workspaceWindowGeneration = 0
window.resumeWorkspaceWindow = () => {
  workspaceWindowHidden = false
  scheduleWorkspaceCodes()
}
function disconnectWorkspaceView() {
  for (const run of uploadRuns.values()) cancelUpload(run)
  uploadResults.clear()
  trustTarget = pasteTarget = null
  for (const id of ['project-preview', 'connect-dialog', 'trust-dialog', 'paste-dialog', 'sql-review-preview', 'database-cell-detail', 'upload-preview', 'upload-conflict-preview', 'upload-result-preview']) {
    if (byId(id).open) byId(id).close()
  }
  for (const session of sessions.values()) {
    session.frame = { ...session.frame, ended: true, status: '已断开', hideCursor: true, zmodem: null }
  }
  let firstDraft = null
  for (const preview of previewTabs) {
    const state = preview.view.querySelector('[data-db-state]')
    if (!state) continue
    const sql = preview.view.querySelector('.database-sql textarea')
    if (!sql?.value.trim()) {
      closeProjectWorkspace(preview)
      continue
    }
    if (preview.disconnectDatabase) preview.disconnectDatabase()
    else {
      state.value = '08006'
      state.dispatchEvent(new Event('change'))
    }
    firstDraft ??= preview
  }
  if (firstDraft) activateProjectPreview(firstDraft)
  else {
    renderTabs()
    renderFrame()
  }
}
window.flushNotesBeforeExit = async (hideWindow = false) => {
  if (exitingAfterNotes) {
    if (!hideWindow) quitAfterHiding = true
    return
  }
  exitingAfterNotes = true
  let proceed = false
  let editorWasInert
  clearTimeout(s3AutomaticTimer)
  try {
    if (s3AutomaticOperation) await s3AutomaticOperation.catch(() => {})
    if (workspaceArchiveOpen) await invoke('wait_for_workspace_sync', { quitting: !hideWindow })

    const flushOpenNotes = async () => {
      const editors = [...openNotes.values()].map(note => note.view && draftEditors.get(note.view))
      return (await Promise.all(editors.map(editor => editor?.flush() ?? true))).every(Boolean)
    }
    if (!await flushOpenNotes()) {
      failure('无法保存所有便签，应用仍保持打开。')
      return
    }
    if (hideWindow) {
      workspaceWindowHidden = true
      maskWorkspaceCodes()
      try {
        await invoke('hide_main_after_notes')
        workspaceWindowGeneration++
      } catch (error) {
        workspaceWindowHidden = false
        scheduleWorkspaceCodes()
        throw error
      }
      disconnectWorkspaceView()
    } else {
      if (workspaceArchiveOpen && !await confirmS3Exit()) return
      editorWasInert = document.body.inert
      document.body.inert = true
      proceed = await flushOpenNotes()
      if (!proceed) failure('无法保存所有便签，应用仍保持打开。')
    }
  } catch (error) {
    failure(error)
  } finally {
    if (!hideWindow) {
      try { await invoke('finish_workspace_exit', { proceed }) }
      catch (error) { failure(error); proceed = false }
    }
    if (!proceed && editorWasInert !== undefined) document.body.inert = editorWasInert
    const resumeQuit = hideWindow && quitAfterHiding
    quitAfterHiding = false
    exitingAfterNotes = false
    if (resumeQuit) void window.flushNotesBeforeExit()
    else if (!proceed && s3Queued) queueS3Automatic(5000)
  }
}
function forEachDraftEditor(action) {
  for (const preview of previewTabs) {
    const editor = draftEditors.get(preview.view)
    if (editor) action(editor)
  }
  for (const note of openNotes.values()) {
    const editor = note.view && draftEditors.get(note.view)
    if (editor) action(editor)
  }
}
let previousEditorLocale
workspaceLocale.bind(draftEditors, () => {
  const locale = workspaceLocale.locale()
  if (previousEditorLocale === locale) return
  previousEditorLocale = locale
  forEachDraftEditor(editor => editor.localize())
})
let previousLightTheme = document.documentElement.classList.contains('light')
const editorThemeObserver = new MutationObserver(() => {
  const light = document.documentElement.classList.contains('light')
  if (previousLightTheme === light) return
  previousLightTheme = light
  forEachDraftEditor(editor => editor.configure())
})
editorThemeObserver.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] })
addEventListener('message', event => {
  if (event.data?.channel !== 'pocketssh-note') return
  forEachDraftEditor(editor => editor.receive(event))
})

function validNoteAttachment(id) {
  return typeof id === 'string' && /^[a-f0-9]{64}$/.test(id)
}

function renderNoteAttachments(node, text) {
  const images = /!\[([^\]]*)\]\(attachment:\/\/([a-f0-9]{64})\)/g
  let offset = 0
  for (const match of text.matchAll(images)) {
    const [, alt, id] = match
    const image = document.createElement('img')
    image.className = 'note-image'
    image.alt = alt
    node.append(text.slice(offset, match.index), image)
    invoke('read_note_image', { id }).then(url => {
      if (image.isConnected) image.src = url
    }, () => { image.replaceWith(alt || workspaceLocale.text('附件缺失或损坏')) })
    offset = match.index + match[0].length
  }
  node.append(text.slice(offset))
}

function setupNoteView(view, note) {
  const modes = [...view.querySelectorAll('.segments button')]
  const paper = view.querySelector('article.note-paper')
  const source = view.querySelector('pre.note-paper')
  const outline = view.querySelector('.note-outline')
  localize(view.querySelector('.segments button:first-child'), '阅读预览')
  view.querySelector('.note-readonly').hidden = Boolean(note)
  const metadata = view.querySelector('[data-note-metadata]')
  metadata.hidden = !note
  if (note) {
    const edit = () => openProjectForm('note', displayedGroup(note), note.title, note)
    metadata.onclick = () => {
      metadata.closest('details').open = false
      edit()
    }
    const title = button('▤ ' + note.title, edit)
    title.dataset.noteTitle = ''
    localize(title, '重命名', 'title')
    view.querySelector('[data-note-title]').replaceWith(title)
  }
  function refreshReadView(savedText) {
    if (savedText !== undefined) {
      source.textContent = savedText
      paper.replaceChildren()
      for (const line of savedText.split(/\r?\n/)) {
        if (!line.trim()) continue
        const heading = /^(#{1,6}) +(.+)$/.exec(line)
        const node = document.createElement(heading ? 'h' + heading[1].length : 'p')
        renderNoteAttachments(node, heading ? heading[2] : line)
        paper.append(node)
      }
    }
    outline.replaceChildren()
    for (const heading of paper.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
      const link = button(heading.textContent, () => {
        modes[0].click()
        heading.scrollIntoView({ block: 'nearest' })
      })
      link.style.paddingInlineStart = 8 + (Number(heading.tagName[1]) - 1) * 12 + 'px'
      outline.append(link)
    }
    if (!outline.childElementCount) localize(outline, '本文档没有标题')
  }
  refreshReadView(note?.text)
  const outlineToggle = view.querySelector('[data-note-outline]')
  outlineToggle.onclick = () => {
    outline.hidden = !outline.hidden
    outlineToggle.setAttribute('aria-expanded', String(!outline.hidden))
  }

  const find = view.querySelector('.note-find')
  const findToggle = view.querySelector('[data-note-find]')
  const search = find.querySelector('input[type=search]')
  let position = 0
  function clearMatches() {
    for (const pane of [paper, source]) {
      for (const mark of pane.querySelectorAll('mark[data-note-match]')) {
        mark.replaceWith(document.createTextNode(mark.textContent))
      }
      pane.normalize()
    }
  }
  function findMatches(step = 0) {
    clearMatches()
    const query = search.value
    const pane = paper.hidden ? source : paper
    const matches = []
    if (query) {
      const pattern = new RegExp([...query].map(character => /[.*+?^${}()|[\]\\]/.test(character) ? '\\' + character : character).join(''), 'giu')
      const walker = document.createTreeWalker(pane, NodeFilter.SHOW_TEXT)
      const textNodes = []
      while (walker.nextNode()) textNodes.push(walker.currentNode)
      for (const node of textNodes) {
        const hits = [...node.data.matchAll(pattern)]
        if (!hits.length) continue
        const fragment = document.createDocumentFragment()
        let offset = 0
        for (const hit of hits) {
          fragment.append(node.data.slice(offset, hit.index))
          const mark = document.createElement('mark')
          mark.dataset.noteMatch = ''
          mark.textContent = hit[0]
          matches.push(mark)
          fragment.append(mark)
          offset = hit.index + hit[0].length
        }
        fragment.append(node.data.slice(offset))
        node.replaceWith(fragment)
      }
    }
    position = matches.length ? (position + step + matches.length) % matches.length : 0
    const selected = matches[position]
    selected?.setAttribute('data-active', '')
    selected?.scrollIntoView({ block: 'nearest' })
    find.querySelector('output').textContent = (matches.length ? position + 1 : 0) + ' / ' + matches.length
  }
  function toggleFind(show) {
    find.hidden = !show
    findToggle.setAttribute('aria-expanded', String(show))
    if (show) { findMatches(); search.focus() }
    else { clearMatches(); findToggle.focus() }
  }
  findToggle.onclick = () => toggleFind(find.hidden)
  find.querySelector('[data-note-find-close]').onclick = () => toggleFind(false)
  find.querySelector('[data-note-previous]').onclick = () => findMatches(-1)
  find.querySelector('[data-note-next]').onclick = () => findMatches(1)
  search.oninput = () => { position = 0; findMatches() }
  search.onkeydown = event => {
    if (event.isComposing || event.keyCode === 229) return
    if (event.key === 'Escape') toggleFind(false)
    if (event.key === 'Enter') findMatches(event.shiftKey ? -1 : 1)
  }
  const draft = setupDraftEditor(view, source.textContent, note?.title, note, refreshReadView)
  const save = view.querySelector('[data-note-save]')
  save.disabled = !note?.persistent
  save.onclick = async event => {
    event.currentTarget.closest('details').open = false
    const status = view.querySelector('.note-draft-status')
    status.hidden = false
    if (await draft.flush()) localize(status, '便签已保存。')
  }
  view.querySelector('[data-note-export]').onclick = event => {
    event.currentTarget.closest('details').open = false
    draft.exportMarkdown(event.currentTarget.closest('details').querySelector('summary'))
  }
  view.querySelector('[data-note-import]').onclick = event => {
    event.currentTarget.closest('details').open = false
    showNoteFilePreview('import')
  }
  draftEditors.set(view, draft)
  modes.forEach((control, index) => {
    control.onclick = () => {
      modes.forEach((mode, i) => mode.setAttribute('aria-pressed', String(i === index)))
      paper.hidden = index !== 0
      source.hidden = index !== 1
      draft.configure(index ? 'source' : 'live')
      if (!find.hidden) { position = 0; findMatches() }
    }
  })
}
byId('preview-project-workspace').onclick = () => openProjectPreview(previewKind)
function setupLiveDatabase(preview, project) {
  const { view, objects } = preview
  const id = project.databaseHandle
  const sqlPanel = view.querySelector('.database-sql')
  const sqlDivider = view.querySelector('.sql-divider')
  setupSqlDivider(sqlPanel, sqlDivider)
  const textarea = sqlPanel.querySelector('textarea')
  const notice = view.querySelector('.database-notice')
  const status = notice.querySelector('[role=status]')
  const buttons = [...sqlPanel.querySelectorAll('.feature-bar button')]
  const stop = view.querySelector('.database-stop')
  const result = view.querySelector('.database-results')
  const table = result.querySelector('table')
  const empty = result.querySelector('.database-empty')
  const objectList = objects.querySelector('details')
  const objectSearch = objects.querySelector('input')
  const refreshObjects = objects.querySelector('header button')
  const previous = view.querySelector('[data-db-previous]')
  const next = view.querySelector('[data-db-next]')
  const pageLabel = view.querySelector('[data-db-page]')
  const tools = view.querySelector('.database-tools')
  const filterForm = tools.querySelector('form')
  const { sort, descending, column, value } = filterForm.elements
  const modes = [...view.querySelectorAll('.database-modes button:not(.database-stop)')]
  const exports = [...view.querySelectorAll('[data-db-export]')]
  function setMode(index) {
    sqlPanel.hidden = index !== 3
    sqlDivider.hidden = sqlPanel.hidden
    tools.hidden = index !== 0
    modes.forEach((control, position) => control.setAttribute('aria-current', String(position === index)))
  }
  function updateFilterColumns(selection) {
    for (const [picker, current] of [[sort, selection.sort_column], [column, selection.filter_column]]) {
      picker.replaceChildren(new Option('默认', ''), ...columns.map(name => new Option(name)))
      if (columns.includes(current)) picker.value = current
    }
    value.value = selection.filter_value ?? ''
    descending.checked = selection.descending ?? false
    value.disabled = !column.value
  }
  const browseOptions = new Map()
  const objectKey = object => JSON.stringify([object.schema, object.name])
  let pendingBrowse
  let showingPreview = false
  let selectedObject
  let offset = 0
  let hasNext = false
  let rows = []
  let columns = []
  let limited = false
  let mixed = false
  let busy = false
  let objectRows = []
  let alive = true
  preview.databaseHandle = id
  preview.databaseIdentity = project.databaseIdentity
  preview.disconnectDatabase = () => {
    alive = false
    pendingBrowse = null
    preview.databaseHandle = null
    buttons.forEach(button => { button.disabled = true })
    exports.forEach(button => { button.disabled = true })
    stop.disabled = refreshObjects.disabled = previous.disabled = next.disabled = true
    localize(status, '数据库已断开')
    notice.hidden = false
  }
  const active = () => alive && preview.databaseHandle === id
  const show = message => {
    if (!active()) return
    status.textContent = message
    notice.hidden = !message
  }
  function clearQueryResult() {
    columns = []
    rows = []
    showingPreview = limited = mixed = hasNext = false
    previous.parentElement.hidden = true
    table.tHead.replaceChildren()
    table.tBodies[0].replaceChildren()
    table.onkeydown = null
    table.hidden = empty.hidden = true
    view.querySelector('[data-row-count]').textContent = ''
    exports.forEach(button => { button.disabled = true })
  }
  function renderResult(reply, object = null) {
    limited = Boolean(reply.limited)
    mixed = Boolean(reply.mixed)
    columns = reply.columns.map(column => column.name)
    rows = reply.rows
    const header = document.createElement('tr')
    for (const name of columns) {
      const cell = document.createElement('th')
      cell.textContent = name
      header.append(cell)
    }
    table.tHead.replaceChildren(header)
    const data = document.createDocumentFragment()
    const selection = new Set()
    const rowElements = []
    let anchor
    const tab = String.fromCharCode(9)
    const newline = String.fromCharCode(10)
    const copy = text => navigator.clipboard.writeText(text).catch(error => show(String(error)))
    function paintSelection() {
      rowElements.forEach((line, index) => {
        line.setAttribute('aria-selected', String(selection.has(index)))
        line.classList.toggle('database-row-selected', selection.has(index))
      })
    }
    function selectRow(index, event) {
      const extend = event?.metaKey || event?.ctrlKey
      if (event?.shiftKey && anchor != null) {
        if (!extend) selection.clear()
        for (let row = Math.min(anchor, index); row <= Math.max(anchor, index); row++) selection.add(row)
      } else {
        if (!extend) selection.clear()
        if (selection.has(index)) selection.delete(index)
        else selection.add(index)
        anchor = index
      }
      paintSelection()
    }
    function copyRows(withHeader) {
      const lines = [...selection].sort((left, right) => left - right)
        .map(index => rows[index].map(item => item ?? 'NULL').join(tab))
      if (withHeader) lines.unshift(columns.join(tab))
      if (lines.length) copy(lines.join(newline))
    }
    table.onkeydown = event => {
      if (event.isComposing || (!event.metaKey && !event.ctrlKey) ||
          event.key.toLowerCase() !== 'c' || !selection.size || window.getSelection()?.toString()) return
      event.preventDefault()
      copyRows(false)
    }
    for (const [rowIndex, row] of rows.entries()) {
      const line = document.createElement('tr')
      rowElements.push(line)
      line.setAttribute('aria-selected', 'false')
      line.onclick = event => selectRow(rowIndex, event)
      for (const [columnIndex, value] of row.entries()) {
        const cell = document.createElement('td')
        const label = value == null ? 'NULL' : String(value)
        cell.textContent = label
        cell.tabIndex = 0
        async function detail() {
          let text = label
          const locator = reply.locators?.[rowIndex]
          if (object && locator && active()) {
            try {
              const response = await databaseAction('preview', {
                id, schema: object.schema, table: object.name,
                selection: { mode: 'detail', detail_column: columns[columnIndex], locator }
              })
              if (!active()) return
              text = response.value == null ? 'NULL' : String(response.value)
              if (response.limited) text += '…'
            } catch (error) { show(String(error)); return }
          }
          byId('database-cell-title').textContent = columns[columnIndex] + ' · 单元格详情'
          byId('database-cell-value').textContent = text
          byId('database-cell-detail').showModal()
        }
        cell.ondblclick = detail
        cell.onkeydown = event => { if (event.key === 'Enter') detail() }
        installProjectMenu(cell, () => {
          if (!selection.has(rowIndex)) selectRow(rowIndex)
          return [
            ['单元格详情', detail],
            ['复制单元格', () => copy(label)],
            ['复制所选行', () => copyRows(false)],
            ['复制所选行及表头', () => copyRows(true)]
          ]
        })
        line.append(cell)
      }
      data.append(line)
    }
    table.tBodies[0].replaceChildren(data)
    table.hidden = !columns.length
    empty.hidden = rows.length > 0 || !reply.row_result
    view.querySelector('[data-row-count]').textContent = reply.row_result
      ? rows.length + ' 行' + (reply.limited ? '（已达限制）' : '')
      : '影响 ' + reply.affected + ' 行'
    exports.forEach(button => { button.disabled = !columns.length })
  }
  function setBusy(value) {
    busy = value
    buttons[0].disabled = buttons[1].disabled = refreshObjects.disabled = value || !active()
    stop.disabled = !value || !active()
    previous.disabled = value || !active() || !selectedObject || offset === 0
    next.disabled = value || !active() || !selectedObject || !hasNext
    if (!value && active() && pendingBrowse) {
      const { object, selection } = pendingBrowse
      pendingBrowse = null
      loadObjectPage(object, selection)
    }
  }
  function browse(object, options) {
    const selection = options ?? browseOptions.get(objectKey(object)) ?? { mode: 'page', offset: 0 }
    if (!active()) return
    if (busy) {
      pendingBrowse = { object, selection }
      return
    }
    loadObjectPage(object, selection)
  }
  async function loadObjectPage(object, selection) {
    setBusy(true)
    show('正在读取数据库对象…')
    try {
      const reply = await databaseAction('preview', {
        id, schema: object.schema, table: object.name, selection
      })
      if (!active()) return
      selectedObject = object
      browseOptions.set(objectKey(object), selection)
      showingPreview = true
      offset = selection.offset
      tools.querySelector('strong').textContent = object.schema + '.' + object.name
      setMode(0)
      hasNext = reply.limited
      pageLabel.textContent = String(Math.floor(offset / 20) + 1)
      previous.parentElement.hidden = false
      renderResult(reply, object)
      updateFilterColumns(selection)
      show('')
    } catch (error) { show(String(error)) }
    finally { setBusy(false) }
  }
  function reviewQuery(sql, scope) {
    const dialog = byId('sql-review-preview')
    if (dialog.open) return Promise.resolve(false)
    const confirm = dialog.querySelector('.actions button:last-child')
    const scopeControl = byId('sql-review-scope')
    byId('sql-review-database').textContent = preview.title + ' / ' + project.databaseName
    scopeControl.onchange = null
    scopeControl.value = scope
    scopeControl.disabled = true
    byId('sql-review-statement').textContent = sql
    dialog.querySelector('.preview-note').hidden = true
    dialog.returnValue = ''
    confirm.disabled = false
    confirm.onclick = () => dialog.close('execute')
    return new Promise(resolve => {
      dialog.addEventListener('close', () => {
        confirm.disabled = true
        confirm.onclick = null
        scopeControl.disabled = false
        dialog.querySelector('.preview-note').hidden = false
        resolve(dialog.returnValue === 'execute')
      }, { once: true })
      dialog.showModal()
    })
  }
  async function query(sql, scope = 'current', metadata = false) {
    if (!active() || busy || !sql.trim()) return
    setBusy(true)
    show('执行中…')
    try {
      const review = metadata ? {} : await databaseAction('review', { sql })
      if (!active() || (review.confirm && !await reviewQuery(sql, scope)) || !active()) {
        show('')
        return
      }
      clearQueryResult()
      const reply = await databaseAction('query', { id, sql })
      if (active()) {
        renderResult(reply)
        show('')
      }
    } catch (error) {
      if (active()) clearQueryResult()
      show(String(error))
    } finally {
      setBusy(false)
    }
  }
  function selectMetadata(index) {
    if (busy) return
    if (!selectedObject) {
      show('请先选择数据库表或视图。')
      return
    }
    setMode(index)
    const mysql = preview.kind === 'mysql'
    const literal = text => {
      const hex = [...new TextEncoder().encode(text)].map(byte => byte.toString(16).padStart(2, '0')).join('')
      return mysql ? "CONVERT(X'" + hex + "' USING utf8mb4)" : "convert_from(decode('" + hex + "','hex'),'UTF8')"
    }
    const schema = literal(selectedObject.schema)
    const table = literal(selectedObject.name)
    if (index === 1) {
      query('SELECT column_name, data_type, is_nullable, column_default FROM information_schema.columns WHERE table_schema = ' +
        schema + ' AND table_name = ' + table + ' ORDER BY ordinal_position', 'current', true)
    } else {
      const condition = mysql ? 'table_schema = ' + schema + ' AND table_name = ' + table
        : 'schemaname = ' + schema + ' AND tablename = ' + table
      query((mysql ? 'SELECT INDEX_NAME, COLUMN_NAME, SEQ_IN_INDEX, NON_UNIQUE, INDEX_TYPE FROM information_schema.statistics WHERE '
        : 'SELECT indexname, indexdef FROM pg_catalog.pg_indexes WHERE ') + condition +
        (mysql ? ' ORDER BY INDEX_NAME, SEQ_IN_INDEX' : ' ORDER BY indexname'), 'current', true)
    }
  }
  function renderObjects() {
    const search = objectSearch.value.toLowerCase()
    const summary = document.createElement('summary')
    summary.textContent = project.databaseName
    objectList.replaceChildren(summary)
    for (const [schema, name] of objectRows) {
      const label = schema + '.' + name
      if (!label.toLowerCase().includes(search)) continue
      const option = button(label, () => browse({ schema, name }))
      objectList.append(option)
    }
    objects.querySelector('p').hidden = objectList.childElementCount > 1
  }
  async function loadObjects() {
    if (!active() || busy) return
    setBusy(true)
    try {
      const result = await databaseAction('objects', { id })
      if (!active()) return
      objectRows = result.rows
      renderObjects()
      show('')
    } catch (error) { show(String(error)) }
    finally { setBusy(false) }
  }
  view.querySelector('.database-scenario').hidden = true
  setMode(3)
  view.querySelector('[data-database-name]').textContent = '/  ' + project.databaseName
  const badge = view.querySelector('.mode-badge')
  if (project.writable) localize(badge, '读写')
  modes[1].onclick = () => selectMetadata(1)
  modes[2].onclick = () => selectMetadata(2)
  modes[0].onclick = () => {
    if (selectedObject) browse(selectedObject)
    else setMode(0)
  }
  modes[3].onclick = () => setMode(3)
  filterForm.onsubmit = event => {
    event.preventDefault()
    if (selectedObject) browse(selectedObject, {
      mode: 'page', offset: 0, sort_column: sort.value || null, descending: descending.checked,
      filter_column: column.value || null, filter_value: column.value ? value.value : null
    })
  }
  column.onchange = () => { value.disabled = !column.value }
  view.querySelector('[data-db-truncation]').hidden = true
  view.querySelector('[data-db-previous]').parentElement.hidden = true
  sqlPanel.hidden = false
  textarea.value = textarea.defaultValue = ''
  table.hidden = true
  buttons[2].hidden = true
  exports.forEach(button => { button.disabled = true })
  refreshObjects.disabled = false
  setupSqlEditor(sqlPanel.querySelector('.sql-edit-field'), [])
  buttons[0].onclick = () => {
    const selected = textarea.value.slice(textarea.selectionStart, textarea.selectionEnd).trim()
    if (textarea.selectionStart !== textarea.selectionEnd && !selected) {
      show('选区没有 SQL，请重新选择。')
      return
    }
    const statement = selected || sqlStatementAtCaret(textarea.value, textarea.selectionStart)
    if (!statement && textarea.value.includes(';')) {
      show('请选择要执行的 SQL 文本，或使用运行全部。')
      return
    }
    query(statement || textarea.value, selected ? 'selection' : 'current')
  }
  buttons[1].onclick = () => query(textarea.value, 'all')
  const exportCsv = async () => {
    if (!active() || busy || !columns.length) return
    const quote = cell => cell == null ? '' : '"' + String(cell).replaceAll('"', '""') + '"'
    const csv = [columns, ...rows].map(row => row.map(quote).join(',')).join(String.fromCharCode(13, 10))
    try { await invoke('database_export_csv', { csv, engine: preview.kind, preview: showingPreview, limited, mixed }) }
    catch (error) { show(String(error)) }
  }
  for (const control of exports) control.onclick = exportCsv
  function turnPage(nextOffset) {
    if (!selectedObject) return
    const applied = browseOptions.get(objectKey(selectedObject))
    browse(selectedObject, { ...applied, offset: nextOffset })
  }
  previous.onclick = () => turnPage(Math.max(0, offset - 20))
  next.onclick = () => turnPage(offset + 20)
  stop.onclick = () => { if (active()) databaseAction('cancel', { id }).catch(error => show(String(error))) }
  view.addEventListener('keydown', event => {
    if (event.isComposing || !commandModifier(event) || event.key !== '.' || stop.disabled) return
    event.preventDefault()
    stop.click()
  })
  refreshObjects.onclick = loadObjects
  objectSearch.oninput = renderObjects
  renderObjects()
  loadObjects()
}

function openProjectPreview(kind, title, project) {
  const name = kind === 'mysql' || kind === 'postgres' ? 'database' : kind
  const template = byId(name + '-workspace')
  if (!template) return
  if (byId('project-preview').open) byId('project-preview').close()
  const existing = project?.id != null && [...previewTabs].find(tab => tab.kind === kind && tab.projectId === project.id)
  let previousDraft = ''
  if (existing) {
    if (project?.databaseHandle == null) {
      activateProjectPreview(existing)
      return
    }
    previousDraft = existing.view.querySelector('.database-sql textarea')?.value ?? ''
    closeProjectWorkspace(existing)
  }

  const view = document.createElement('div')
  view.className = 'project-tab-view'
  view.tabIndex = -1
  view.append(template.content.cloneNode(true))
  const unmountLocale = window.PocketSSHLocalizationPreview.mountTemplate(name + '-workspace', view)
  const preview = { kind, title: title ?? projectViews[kind][0], projectId: project?.id, view, unmountLocale }
  if (name === 'database') {
    preview.objects = byId('database-objects-template').content.firstElementChild.cloneNode(true)
    view.querySelector('[data-engine]').textContent = preview.title
    if (project?.databaseHandle != null) {
      setupLiveDatabase(preview, project)
      if (previousDraft) {
        const textarea = view.querySelector('.database-sql textarea')
        textarea.value = previousDraft
        textarea.dispatchEvent(new Event('input'))
      }
    }
    else setupDatabasePreview(view, kind, preview.objects, project)
  } else if (name === 'note') {
    setupNoteView(view)
  } else if (name === 'auth') {
    if (title) view.querySelector('h1').textContent = title
    view.querySelector('[data-auth-panel-account]').textContent = project?.account ?? 'example@example.test'
    if (project?.persistent) {
      preview.savedAuthenticator = true
      const stop = window.PocketSSHAuthenticatorPreview.mountSavedPanel(view, project.id, invoke)
      preview.unmountLocale = () => { stop(); unmountLocale() }
    } else if (project?.comparisonFixture) {
      view.classList.add('auth-comparison')
      view.querySelector('progress').value = 0
      view.querySelector('progress + .preview-note').textContent = '剩余 0 秒'
      view.querySelector('[data-preview-qr]').disabled = true
    } else {
      window.PocketSSHAuthenticatorPreview.mountPanel(view)
    }
    view.querySelector('[data-preview-auth-edit]').onclick = () => {
      const current = project?.persistent ? workspacePreviewProjects.find(item => item.id === project.id) : project
      if (project?.persistent && !current) return
      openProjectForm('auth', current ? displayedGroup(current) : '未分组', current?.title ?? title ?? '验证器示例', current)
    }
  }

  const rememberFocus = event => { preview.focus = event.target }
  view.addEventListener('focusin', rememberFocus)
  preview.objects?.addEventListener('focusin', rememberFocus)
  previewTabs.add(preview)
  activateProjectPreview(preview)
}

function activateProjectPreview(preview) {
  if (composing) return
  previewProject = preview
  if (preview.projectId != null && selectedHost !== preview.projectId) selectHost({ id: preview.projectId })
  renderTabs()
  renderFrame()
  const focus = preview.focus
  if (focus?.isConnected && !focus.closest('[hidden]') && !focus.matches(':disabled')) {
    focus.focus({ preventScroll: true })
  }
  if (document.activeElement !== focus) preview.view.focus({ preventScroll: true })
}

byId('close-project-workspace').onclick = () => {
  if (previewProject) requestPreviewClose(previewProject)
}
function requestPreviewClose(preview) {
  const editor = preview.view.querySelector('.database-sql textarea')
  const pending = preview.databaseHandle == null && preview.view.querySelector('[data-db-state]')?.value === 'busy'
  const changed = editor && editor.value !== editor.defaultValue
  if (pending || changed) {
    pendingPreviewClose = preview
    byId('database-close-reason').textContent = [
      pending ? '关闭将结束运行中的预览。' : '',
      changed ? '尚未保存的 SQL 草稿将被丢弃。' : ''
    ].filter(Boolean).join(' ')
    byId('database-close-preview').showModal()
    return
  }
  closeProjectWorkspace(preview)
}
byId('database-close-preview').addEventListener('close', () => {
  if (!byId('database-close-preview').open) pendingPreviewClose = null
})
byId('database-close-confirm').onclick = () => {
  const preview = pendingPreviewClose
  pendingPreviewClose = null
  byId('database-close-preview').close()
  if (preview) closeProjectWorkspace(preview)
}
function closeProjectWorkspace(preview) {
  if (preview.databaseHandle != null) {
    const id = preview.databaseHandle
    preview.disconnectDatabase()
    databaseAction('close', { id }).catch(failure)
  }
  preview.unmountLocale?.()
  previewTabs.delete(preview)
  if (previewProject === preview) {
    const fallback = [...previewTabs].at(-1)
    if (fallback) {
      activateProjectPreview(fallback)
      focusAfterTabClose()
      return
    }
    previewProject = null
    renderTabs()
    renderFrame()
    focusAfterTabClose()
    return
  }
  renderTabs()
}
chooser.onkeydown = event => {
  if (event.isComposing || event.keyCode === 229 || event.target.matches('select')) return
  const index = projectButtons.indexOf(document.activeElement)
  const numeric = /^[1-6]$/.test(event.key) ? Number(event.key) - 1 : -1
  if (numeric >= 0) {
    event.preventDefault()
    projectButtons[numeric].click()
    return
  }
  const delta = { ArrowLeft: index % 3 ? -1 : 0, ArrowRight: index % 3 !== 2 ? 1 : 0, ArrowUp: -3, ArrowDown: 3 }[event.key]
  if (delta) {
    event.preventDefault()
    projectButtons[index + delta]?.focus()
  }
}
byId('empty-new').onclick = () => byId('new-session').click()
const passwordVisibility = byId('toggle-ssh-password')
function setPasswordVisibility(visible) {
  const field = byId('ssh-password')
  field.type = visible ? 'text' : 'password'
  passwordVisibility.setAttribute('aria-pressed', String(visible))
  passwordVisibility.setAttribute('aria-label', visible ? '隐藏密码' : '显示密码')
}
passwordVisibility.onclick = () => setPasswordVisibility(passwordVisibility.getAttribute('aria-pressed') !== 'true')
const connectForm = byId('connect-form')
const saveSSHHost = byId('save-ssh-host')
const connectError = byId('connect-error')
let connectAttempt = null
let connectCommitPending = false

function updateConnectActions() {
  const { saveHost, remember } = connectForm.elements
  remember.disabled = !saveHost.checked
  if (!saveHost.checked) remember.checked = false
  saveSSHHost.disabled = !saveHost.checked || connectAttempt !== null
  connectForm.querySelector('.primary-button').disabled = connectAttempt !== null
}
function resetConnectForm(group) {
  connectAttempt = null
  connectForm.reset()
  connectForm.elements.connectionGroup.value = group === '未分组' ? '' : (group ?? '')
  setPasswordVisibility(false)
  selectAuthentication('password')
  connectError.hidden = true
  updateConnectActions()
}

connectForm.elements.saveHost.onchange = updateConnectActions
connectForm.elements.pem.oninput = () => { connectForm.elements.keyFile.value = '' }
connectForm.elements.keyFile.onchange = () => {
  if (connectForm.elements.keyFile.files.length) connectForm.elements.pem.value = ''
}
connectDialog.oncancel = event => {
  if (connectCommitPending) event.preventDefault()
}
connectDialog.onclose = () => {
  if (connectDialog.open) return
  resetConnectForm()
}

saveSSHHost.onclick = () => {
  if (connectForm.reportValidity()) submitSSH(false)
}
connectForm.onsubmit = event => {
  event.preventDefault()
  return submitSSH(true)
}

async function submitSSH(connect) {
  if (connectAttempt || !connectDialog.open) return
  const fields = connectForm.elements
  const save = fields.saveHost.checked
  if (!save && !connect) return
  const attempt = {}
  connectAttempt = attempt
  const current = () => connectDialog.open && connectAttempt === attempt
  updateConnectActions()
  connectError.hidden = true
  const cancel = connectDialog.querySelector('[data-dismiss]')
  try {
    const replacing = replaceTarget
    const endpoint = {
      address: fields.address.value.trim(),
      port: Number(fields.port.value),
      username: fields.username.value.trim(),
    }
    if (!endpoint.address || !endpoint.username) throw Error('请输入主机地址和用户名')
    if (save && !workspaceUnlocked) throw Error('请先解锁工作区')
    const title = fields.displayName.value.trim() || endpoint.username + '@' + endpoint.address
    const group = fields.connectionGroup.value
    const remember = save && fields.remember.checked
    if ((connect || remember) && !byId('connect-private-key').hidden && !fields.keyFile.files.length && !fields.pem.value.trim()) {
      throw Error('请粘贴私钥或选择私钥文件')
    }
    const credential = connect || remember ? await credentials(fields) : null
    if (!current()) return
    if (save) {
      connectCommitPending = true
      cancel.disabled = true
      try {
        workspaceHosts = await invoke('save_host', { draft: {
          name: title, address: endpoint.address, port: endpoint.port, user: endpoint.username,
          group, credential: remember ? credential : null, clear_credential: false,
        } })
        renderHosts()
      } finally {
        connectCommitPending = false
        cancel.disabled = false
      }
      if (!current()) return
      fields.saveHost.checked = false
      updateConnectActions()
    }
    if (connect) {
      const generation = workspaceWindowGeneration
      const { id } = await invoke('connect', { ...endpoint, credential })
      if (!current()) {
        terminal('close', id).catch(failure)
        return
      }
      addSession(id, endpoint, replacing?.title ?? title, replacing, generation)
    }
    connectDialog.close()
  } catch (error) {
    if (current()) {
      clearCredentials(fields)
      setPasswordVisibility(false)
      connectError.textContent = String(error)
      connectError.hidden = false
    }
  } finally {
    if (connectAttempt === attempt) {
      connectAttempt = null
      updateConnectActions()
    }
  }
}

function requestTrust(session) {
  if (previewProject || selectedNote !== null || trustTarget || !session.frame?.needsTrust || session.trustPrompted) return
  session.trustPrompted = true
  trustTarget = session
  const { address, port } = session.endpoint
  byId('trust-host').textContent = (address.includes(':') ? '[' + address + ']' : address) + ':' + port
  byId('fingerprint').textContent = session.frame.fingerprint ?? ''
  trustDialog.showModal()
}
function resolveTrust(accept) {
  const session = trustTarget
  trustTarget = null
  trustDialog.close()
  if (session) {
    terminal('trust', session.id, { accept, fingerprint: byId('fingerprint').textContent })
      .then(() => refreshSession(session))
      .catch(async error => {
        failure(error)
        await refreshSession(session)
        session.trustPrompted = false
      })
  }
  focusTerminal()
}
byId('accept').onclick = () => resolveTrust(true)
byId('reject').onclick = () => resolveTrust(false)
trustDialog.oncancel = event => {
  event.preventDefault()
  resolveTrust(false)
}

function sessionSymbol(frame) {
  if (frame?.status === '已连接') return 'connected'
  if (!frame?.ended || frame.status === '已断开') return 'disconnected'
  return 'warning'
}

async function refreshSession(session) {
  if (session.frame?.ended || session.refreshing) return
  session.refreshing = true
  try {
    const frame = await terminal('frame', session.id, { revision: session.frame?.revision ?? 0 })
    if (!sessions.has(session.id) || session.frame?.ended || workspaceWindowHidden || frame.unchanged) return
    const previousSymbol = sessionSymbol(session.frame)
    session.frame = frame
    const symbol = sessionSymbol(frame)
    if (symbol !== previousSymbol) {
      const tab = byId('tabs').querySelector('[data-session-tab="' + session.id + '"]')
      if (tab) tab.dataset.sessionSymbol = symbol
    }
    if (session.id === selected && !previewProject) renderFrame()
  } catch (error) {
    if (!workspaceWindowHidden && !session.frame?.ended && sessions.has(session.id)) failure(error)
  } finally {
    session.refreshing = false
  }
}
async function poll() {
  await Promise.all([...sessions.values()].map(refreshSession))
  const current = sessions.get(selected)
  if (current && !zmodemPrompt && selectedNote === null && !previewProject && !document.querySelector('dialog[open]')) requestTrust(current)
  offerZmodem()
  setTimeout(poll, 45)
}
if (!nativeSettings) poll()

function resize() {
  const session = sessions.get(selected)
  if (!session || previewProject || selectedNote !== null || session.frame?.ended) return
  const screen = byId('screen')
  const font = getComputedStyle(output).font
  const context = document.createElement('canvas').getContext('2d')
  context.font = font
  const cols = Math.max(10, Math.min(300, Math.floor((screen.clientWidth - 16) / context.measureText('M').width)))
  const rows = Math.max(2, Math.min(120, Math.floor((screen.clientHeight - 16) / terminalLineHeight())))
  const size = rows + ':' + cols
  if (session.size === size) return
  session.size = size
  terminal('resize', session.id, { rows, cols }).catch(error => {
    session.size = ''
    failure(error)
  })
}
new ResizeObserver(resize).observe(byId('screen'))
byId('screen').addEventListener('click', () => {
  if (getSelection()?.isCollapsed) focusTerminal()
})

function send(text, key = false, paste = false, id = selected) {
  if (!text || id === null || !sessions.has(id)) return
  const session = sessions.get(id)
  if (session.frame?.status !== '已连接') return
  session.inputQueue = (session.inputQueue ?? Promise.resolve()).then(() => {
    if (sessions.get(id) === session && !session.frame?.ended) return terminal('input', id, { text, key, paste })
  }).catch(failure)
}
let compositionSession = null
let committedComposition = null
input.addEventListener('compositionstart', () => {
  composing = true
  compositionSession = sessions.get(selected)
  committedComposition = null
})
input.addEventListener('compositionend', event => {
  const session = compositionSession
  compositionSession = null
  composing = false
  const text = event.data ?? input.value
  input.value = ''
  if (text && session && sessions.get(session.id) === session) {
    committedComposition = { text, at: performance.now() }
    send(text, false, false, session.id)
  }
})
input.oninput = event => {
  if (event.isComposing || composing) return
  const text = input.value
  input.value = ''
  const committed = committedComposition
  committedComposition = null
  if (event.inputType === 'insertFromComposition' ||
      (committed?.text === text && performance.now() - committed.at < 100)) return
  send(text)
}
function terminalSelectionText() {
  const selection = getSelection()
  if (!selection || selection.isCollapsed ||
      !output.contains(selection.anchorNode) || !output.contains(selection.focusNode)) return ''
  return selection.toString().replace(/ +$/gm, '')
}
document.addEventListener('copy', event => {
  const text = terminalSelectionText()
  if (!text || !event.clipboardData) return
  event.clipboardData.setData('text/plain', text)
  event.preventDefault()
})
const special = {
  ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right',
  Home: 'home', End: 'end', Delete: 'delete', PageUp: 'pageup', PageDown: 'pagedown'
}
const controls = { Enter: '\r', Tab: '\t', Backspace: '\x7f', Escape: '\x1b' }
byId('screen').addEventListener('wheel', event => {
  const session = sessions.get(selected)
  if (!session || !event.deltaY) return
  event.preventDefault()
  let lines = -Math.sign(event.deltaY) * 3
  if (event.deltaMode === WheelEvent.DOM_DELTA_PIXEL) {
    const delta = -event.deltaY
    const previous = session.wheel
    const pending = previous?.direction === Math.sign(delta) &&
      event.timeStamp - previous.at < 180 ? previous.remainder : 0
    const total = pending + delta
    const height = terminalLineHeight()
    lines = Math.trunc(total / height)
    session.wheel = { direction: Math.sign(delta), at: event.timeStamp, remainder: total - lines * height }
  } else {
    session.wheel = null
  }
  if (lines) terminal('scroll', session.id, { lines }).catch(failure)
}, { passive: false })
input.onkeydown = event => {
  if (event.isComposing || composing || event.keyCode === 229 || event.metaKey || event.getModifierState('AltGraph')) return
  committedComposition = null
  if ((event.ctrlKey && event.key === 'Tab') || terminalWorkspaceShortcut(event)) return
  if (windowsDesktop && commandModifier(event) && event.shiftKey && /^[cv]$/i.test(event.key)) {
    event.preventDefault()
    if (event.key.toLowerCase() === 'c') {
      const text = terminalSelectionText()
      if (text) navigator.clipboard.writeText(text).catch(failure)
    } else {
      const id = selected
      navigator.clipboard.readText().then(text => {
        if (selected === id && document.activeElement === input && !document.querySelector('dialog[open]')) pasteTerminalText(text)
      }).catch(failure)
    }
    return
  }
  if (event.ctrlKey && event.key.length === 1 && /[@-_a-z]/i.test(event.key)) {
    event.preventDefault()
    send(String.fromCharCode(event.key.toUpperCase().charCodeAt(0) & 31))
  } else if (special[event.key] || controls[event.key]) {
    event.preventDefault()
    send(special[event.key] ?? controls[event.key], Boolean(special[event.key]))
  } else if (event.altKey && event.key.length === 1) {
    event.preventDefault()
    send('\x1b' + event.key)
  }
}
input.onpaste = event => {
  event.preventDefault()
  pasteTerminalText(event.clipboardData?.getData('text/plain'))
}
function pasteTerminalText(text) {
  if (!text) return
  if (uiPreferences.confirmPaste && /[\r\n]/.test(text)) {
    pasteTarget = { text, id: selected }
    const characters = text.match(/^[\s\S]{0,400}/u)[0]
    byId('paste-preview').textContent = characters + (characters.length < text.length ? '…' : '')
    byId('paste-trim').hidden = !/[\r\n]$/.test(text)
    pasteDialog.showModal()
  } else send(text, false, true)
}
function confirmPaste(trim) {
  if (!pasteTarget) return
  const { text, id } = pasteTarget
  send(trim ? text.replace(/[\r\n]+$/, '') : text, false, true, id)
  pasteDialog.close()
}
byId('paste-all').onclick = () => confirmPaste(false)
byId('paste-trim').onclick = () => confirmPaste(true)
pasteDialog.onclose = () => {
  pasteTarget = null
  focusTerminal()
}

function focusWorkspaceSearch() {
  if (document.documentElement.classList.contains('sidebar-hidden')) toggleSidebar()
  hostSearch.focus()
  hostSearch.select()
}
function cycleWorkspaceTab(backwards) {
  const tabs = [...byId('tabs').children]
  if (tabs.length < 2) return
  const current = tabs.findIndex(tab => tab.firstElementChild.getAttribute('aria-current') === 'true')
  const step = backwards ? -1 : 1
  const next = current === -1 ? (backwards ? tabs.length - 1 : 0) : (current + step + tabs.length) % tabs.length
  tabs[next].firstElementChild.click()
}

document.addEventListener('keydown', event => {
  if (event.isComposing || event.keyCode === 229) return
  const fromWindowsTerminal = windowsDesktop && event.target === input
  const command = fromWindowsTerminal ? terminalWorkspaceShortcut(event) : commandModifier(event)
  if (nativeSettings) {
    if (event.key === 'Escape' || (command && event.key.toLowerCase() === 'w')) {
      event.preventDefault()
      invoke('close_settings').catch(failure)
    }
    return
  }
  if (event.defaultPrevented || composing || event.isComposing || document.querySelector('dialog[open]')) return
  if (command && event.key.toLowerCase() === 'b' && (fromWindowsTerminal || event.shiftKey === (selectedNote !== null))) {
    event.preventDefault()
    toggleSidebar()
    return
  }
  if (command && event.key.toLowerCase() === 'n') {
    event.preventDefault()
    byId('new-session').click()
    return
  }
  const shortcut = event.key.toLowerCase()
  if (command && shortcut === 'r') {
    event.preventDefault()
    openSettings('sync')
    return
  }
  if (command && (shortcut === 'k' || shortcut === 'i' || (shortcut === 'f' && (selectedNote !== null || !sessions.has(selected) || previewProject)))) {
    event.preventDefault()
    focusWorkspaceSearch()
    return
  }
  if (command && event.key.toLowerCase() === 'f' && selectedNote === null && !previewProject && sessions.has(selected)) {
    event.preventDefault()
    openHistory(sessions.get(selected))
    return
  }
  if (command && event.key.toLowerCase() === 't' && selectedNote === null && !previewProject && sessions.has(selected)) {
    event.preventDefault()
    openHost(sessions.get(selected).endpoint)
    return
  }
  if (command && /^[1-9]$/.test(event.key)) {
    const tab = byId('tabs').children[Number(event.key) - 1]
    if (!tab) return
    event.preventDefault()
    tab.firstElementChild.click()
    return
  }
  if (command && event.key.toLowerCase() === 'w') {
    if (previewProject) {
      event.preventDefault()
      byId('close-project-workspace').click()
      return
    }
    if (selectedNote !== null) {
      event.preventDefault()
      if (!event.repeat) closeNote(selectedNote)
      return
    }
    if (sessions.has(selected)) {
      event.preventDefault()
      closeSession(sessions.get(selected))
      return
    }
  }
  if (event.ctrlKey && event.key === 'Tab') {
    if (byId('tabs').childElementCount < 2) return
    event.preventDefault()
    cycleWorkspaceTab(event.shiftKey)
  }
})

function markFixtureReady(surface) {
  requestAnimationFrame(() => requestAnimationFrame(() => invoke('interface_preview_ready', { surface }).catch(failure)))
}

function showMixedWorkspaceFixture(scene = 'mixed') {
  workspaceUnlocked = true
  updateWorkspaceFooter()
  document.documentElement.classList.add('compact-rows')
  byId('show-details').setAttribute('aria-pressed', 'false')
  byId('settings-details').checked = false
  const group = '示例项目'
  const database = { id: 'fixture-postgres', title: '示例数据库', kind: 'postgres', group, databaseName: 'example', comparisonFixture: true }
  const auth = { id: 'fixture-auth', title: '示例验证器', kind: 'auth', group, issuer: 'PocketSSH', account: 'example', comparisonFixture: scene !== 'auth-qr' }
  const note = {
    id: 'fixture-note', title: '示例便签', group,
    text: [
      '# 部署记录', '', '## 检查服务状态', '', '```text', 'systemctl status app', '```', '',
      '- 检查日志', '- 确认服务正常'
    ].join(String.fromCharCode(10))
  }
  workspacePreviewProjects = [database, auth]
  workspaceNotes = [note]
  openNotes.set(note.id, note)
  selectedHost = scene === 'mixed-note' ? note.id : database.id
  renderHosts()
  openProjectPreview('auth', auth.title, auth)
  openProjectPreview('postgres', database.title, database)
  if (scene === 'mixed-auth' || scene === 'mixed-auth-edit' || scene === 'auth-qr') {
    openProjectPreview('auth', auth.title, auth)
    const view = byId('project-workspace-body')
    view.querySelector('.auth-code').textContent = '••••••'
    view.querySelector('.auth-code').setAttribute('aria-label', '验证码占位')
    if (scene === 'mixed-auth-edit') view.querySelector('[data-preview-auth-edit]').click()
    if (scene === 'auth-qr') view.querySelector('[data-preview-qr]').click()
  }
  if (scene === 'mixed-note' || scene.startsWith('note-')) {
    editorCaptureSurface = scene
    activateNote(note.id)
    return
  }
  if (scene === 'mixed-sql') {
    const workspace = byId('project-workspace-body')
    workspace.querySelectorAll('.database-modes button')[3].click()
    const editor = workspace.querySelector('.database-sql textarea')
    editor.value = 'SELECT id, name, status FROM public.items ORDER BY id;'
    editor.dispatchEvent(new Event('input'))
    editor.focus({ preventScroll: true })
  }
  markFixtureReady(scene)
}

if (!nativeSettings) {
  invoke('get_ui_preferences').then(renderSavedPreferences).catch(failure)
    .then(() => invoke('startup_surface')).then(surface => {
    if (surface === 'workspace-preview') {
      workspaceUnlocked = true
      updateWorkspaceFooter()
      markFixtureReady('workspace')
      return
    }
    if (['mixed-preview', 'mixed-note-preview', 'mixed-sql-preview', 'mixed-auth-preview', 'mixed-auth-edit-preview',
      'note-import-preview', 'note-export-preview', 'note-attachment-preview', 'auth-qr-preview'].includes(surface)) {
      showMixedWorkspaceFixture(surface.slice(0, -'-preview'.length))
      return
    }
    if (surface === 'upload-preview' || surface === 'upload-conflict-preview') {
      byId('upload-session-title').textContent = 'example@ssh.example.invalid'
      byId('upload-directory').value = '/example/reports'
      renderUploadFiles(['summary.md', 'details.md'])
      const dialog = byId('upload-preview')
      dialog.dataset.comparison = ''
      dialog.showModal()
      byId('upload-directory').select()
      if (surface === 'upload-conflict-preview') byId('upload-simulate').click()
      markFixtureReady(surface.slice(0, -'-preview'.length))
      return
    }
    if (surface === 'ssh-form-preview' || surface === 'ssh-key-preview') {
      showProjectChooser()
      projectButtons[0].click()
      const fields = byId('connect-form').elements
      fields.displayName.value = '示例连接'
      fields.address.value = 'ssh.example.invalid'
      fields.username.value = 'example'
      fields.displayName.select()
      if (surface === 'ssh-key-preview') {
        connectDialog.querySelector('[data-auth=key]').click()
        fields.pem.focus()
      }
      markFixtureReady(surface.slice(0, -'-preview'.length))
      return
    }
    if (surface === 'chooser-preview') {
      showProjectChooser()
      markFixtureReady('chooser')
      return
    }
    if (surface === 'editor-preview') {
      editorCaptureSurface = 'editor'
      openProjectPreview('note')
      byId('project-workspace-body').querySelector('[data-note-draft]').click()
      return
    }
    if (!['unlock', 'auto-unlock', 'import', 'import-remembered', 'create', 'create-preview'].includes(surface)) return
    document.documentElement.classList.add('startup-locked')
    if (surface === 'create-preview') {
      const preview = window.PocketSSHStartupPreview.open('create')
      markFixtureReady('startup')
      preview.addEventListener('close', () => invoke('quit_startup').catch(failure), { once: true })
      return
    }
    const opening = vaultDialog
    const mac = /Mac/.test(navigator.platform)
    const remember = byId('vault-form').elements.remember
    remember.disabled = !mac
    remember.checked = surface === 'auto-unlock' || surface === 'import-remembered'
    const exit = opening.querySelector('[data-dismiss]')
    if (exit) {
      exit.textContent = '退出'
      exit.onclick = () => invoke('quit_startup').catch(failure)
    }
    opening.oncancel = event => {
      if (!document.documentElement.classList.contains('startup-locked')) return
      event.preventDefault()
      invoke('quit_startup').catch(failure)
    }
    const autoUnlock = async importing => {
      const keepPassword = remember.checked
      const controls = [...opening.querySelectorAll('input, button')].filter(control => !control.disabled)
      controls.forEach(control => { control.disabled = true })
      try {
        const projects = await invoke('vault_auto_unlock', { import: importing, remember: keepPassword })
        if (importing) showLegacyImport(false)
        finishWorkspaceUnlock(projects)
      } catch {
        localize(byId('vault-error'), '自动解锁失败，请输入统一加密密码重试。')
        byId('vault-error').hidden = false
      } finally {
        controls.forEach(control => { control.disabled = false })
        if (opening.open) byId('vault-form').elements.password.focus()
      }
    }
    const showCreation = () => {
      if (opening.open) opening.close()
      window.PocketSSHStartupPreview.open('create', {
        onExit: () => invoke('quit_startup').catch(failure),
        allowKeychainMigration: surface === 'create' && mac,
        allowRemember: mac,
        async onCreate(password, dialog, migrate, keepPassword) {
          await invoke('vault_create', { password, migrate, remember: keepPassword })
          if (importingLegacyWorkspace) showLegacyImport(false)
          dialog.close()
          remember.checked = Boolean(keepPassword)
          try {
            finishWorkspaceUnlock(await invoke('vault_unlock', { password }))
          } catch (error) {
            localize(byId('vault-error'), String(error))
            byId('vault-error').hidden = false
            opening.showModal()
          }
        }
      })
    }
    if (surface === 'create') {
      showCreation()
    } else {
      if (surface === 'import' || surface === 'import-remembered') {
        showLegacyImport(true)
        byId('vault-import-new').onclick = showCreation
      }
      opening.showModal()
      if (surface === 'import-remembered') {
        const button = byId('vault-import-remembered')
        localize(button, '使用已保存密码导入')
        button.hidden = false
        button.onclick = () => autoUnlock(true)
      }
      if (surface === 'auto-unlock') autoUnlock(false)
    }
  }).catch(failure)
}
