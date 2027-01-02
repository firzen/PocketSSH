(() => {
  'use strict';
  if (!realSyncSettings) return;

  const panel = settingsDialog.querySelector('[data-sync-panel=onedrive]');
  const tab = settingsDialog.querySelector('[data-sync=onedrive]');
  const segments = tab.parentElement;
  const login = panel.querySelector('[data-sync-action=login]');
  const disconnect = panel.querySelector('[data-sync-action=disconnect]');
  const sync = panel.querySelector('[data-sync-action=sync]');
  const test = panel.querySelector('[data-onedrive-test]');
  const cancel = panel.querySelector('[data-onedrive-cancel]');
  const rebuild = byId('onedrive-rebuild');
  let connected = false;
  let action = '';

  segments.hidden = false;
  tab.hidden = false;
  for (const button of segments.querySelectorAll('button')) button.disabled = false;

  function render() {
    localize(byId('onedrive-preview-state'), connected ? '✓ 已连接' : '○ 未登录');
    localize(login, connected ? '切换账号' : '登录 OneDrive');
    localize(cancel, '取消登录');
    localize(disconnect, '断开');
    localize(test, '测试连接');
    localize(sync, '立即同步');
    login.disabled = Boolean(action);
    cancel.hidden = action !== 'login';
    cancel.disabled = false;
    for (const button of [disconnect, test, sync]) {
      button.hidden = !connected;
      button.disabled = Boolean(action);
    }
  }

  const status = (message) => localize(syncStatus, message);
  const errorText = (error) => error instanceof Error ? error.message : String(error);

  async function run(name, progress, task) {
    if (action || syncBusy || !nativeSettings.unlocked) return;
    action = name;
    setSyncBusy(true);
    render();
    status(progress);
    try {
      await task();
    } catch (error) {
      status(errorText(error));
    } finally {
      action = '';
      setSyncBusy(false);
      render();
    }
  }

  async function synchronize(name) {
    const [password, confirm] = syncPasswords.map(input => input.value);
    if (name !== 'test' && (password || confirm) && ([...password].length < 6 || password !== confirm)) {
      byId('sync-encryption').open = true;
      syncPasswords[[...password].length < 6 ? 0 : 1].focus();
      status('请输入至少 6 个字符的同步加密密码，并确认两次一致。');
      return;
    }
    await run(name, name === 'test' ? '正在测试连接…' : name === 'rebuild' ? '正在重建云端…' : '正在同步…', async () => {
      const result = await invoke('workspace_onedrive_sync', { action: name, password: name === 'test' ? '' : password });
      if (result?.error) {
        status(result.error);
        if (name === 'sync' && result.rebuildSuggested) rebuild.showModal();
        return;
      }
      if (name !== 'test') for (const input of syncPasswords) input.value = '';
      status(name === 'test' ? '连接成功。上传权限将在同步时验证。'
        : name === 'rebuild' ? '云端同步空间已重建。' : '工作区同步完成。');
      if (result?.rememberUpdateFailed) {
        syncRemember.checked = await invoke('workspace_s3_remember_password');
        status('工作区已同步，自动解锁凭据未能更新。');
      }
      if (result?.attachmentCleanupPending) status('工作区已同步，云端附件清理将在下次同步时重试。');
    });
  }

  tab.addEventListener('click', () => {
    if (nativeSettings.unlocked && !action) {
      invoke('workspace_onedrive_status').then(value => {
        if (!action) {
          connected = value;
          render();
        }
      }).catch(error => status(errorText(error)));
    }
  });
  login.onclick = () => run('login', '等待 Microsoft 登录…', async () => {
    await invoke('workspace_onedrive_login');
    connected = true;
    status('OneDrive 登录成功。请手动同步以应用此账号。');
  });
  cancel.onclick = async () => {
    cancel.disabled = true;
    try {
      await invoke('workspace_onedrive_cancel');
    } catch (error) {
      cancel.disabled = false;
      status(errorText(error));
    }
  };
  disconnect.onclick = () => run('disconnect', '正在断开 OneDrive…', async () => {
    await invoke('workspace_onedrive_disconnect');
    connected = false;
    status('已断开，本机与云端资料保留。');
  });
  test.onclick = () => synchronize('test');
  sync.onclick = () => synchronize('sync');
  rebuild.addEventListener('close', () => {
    if (rebuild.returnValue === 'rebuild') void synchronize('rebuild');
    rebuild.returnValue = '';
  });
  rebuild.querySelectorAll('h2, p, button').forEach(element => localize(element, element.textContent));
  render();
})();
