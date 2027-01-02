(() => {
  'use strict';

  const config = window.PocketSSHAbout ?? {};
  const localization = window.PocketSSHLocalizationPreview;
  const { localize } = localization;
  const invoke = (...args) => window.__TAURI__.core.invoke(...args);
  const results = {
    current: '当前已是最新版本。',
    unpublished: '暂未找到正式发布版本。',
    incomparable: '无法比较版本，请前往发布页面查看。',
    failed: '检查更新失败，请稍后重试或前往发布页面。',
    timeout: '检查更新超时，请重试或前往发布页面。',
    available: '发现新版本',
  };

  function mount(root, preview) {
    const find = (id) => root.querySelector('#' + id);
    const version = find('version');
    const result = find('result');
    const latest = find('latest');
    const spinner = find('spinner');
    const check = find('check');
    const release = find('release');
    const feedback = find('release-feedback');
    const scenario = find('scenario');
    const displayVersion = (info = {}) => localize(version, '版本 {0}（构建 {1}）',
      'textContent', info.version ?? '—', info.build ?? '—');

    const settingsNote = find('about-update-note');
    if (settingsNote) {
      localize(settingsNote, preview ? '界面预览。更新检查和发布操作均为本地模拟。'
        : '更新检查通过 GitHub 获取正式发布版本，下载后手动安装。');
    }
    displayVersion();
    if (window.__TAURI__) invoke('about_version').then(displayVersion).catch(() => {});
    release.disabled = false;
    let checking = false;
    let available = false;

    async function checkForUpdates() {
      if (checking) return;
      checking = true;
      available = false;
      check.disabled = true;
      if (scenario) scenario.disabled = true;
      feedback.hidden = true;
      if (spinner) spinner.hidden = false;
      latest.textContent = '';
      localize(check, '检查更新');
      localize(release, '查看发布页面');
      localize(result, '正在检查更新…');
      let outcome;
      try {
        if (preview && scenario) {
          await new Promise(resolve => window.setTimeout(resolve, 850));
          outcome = { status: scenario.value, tag: 'v99.0.0' };
        } else {
          outcome = await invoke('check_about_update');
        }
      } catch {
        outcome = { status: 'failed' };
      }
      available = outcome.status === 'available';
      latest.textContent = available ? outcome.tag : '';
      localize(result, results[outcome.status] ?? results.failed);
      if (available) localize(release, '下载新版本');
      if (outcome.status === 'failed' || outcome.status === 'timeout') localize(check, '重试');
      if (spinner) spinner.hidden = true;
      checking = false;
      check.disabled = false;
      if (scenario) scenario.disabled = false;
    }

    check.addEventListener('click', checkForUpdates);
    release.addEventListener('click', async () => {
      feedback.hidden = true;
      try {
        if (preview) {
          localize(feedback, '已模拟打开发布页面。');
          feedback.hidden = false;
        } else {
          await invoke('open_about_release');
        }
      } catch {
        localize(feedback, '无法打开发布页面。');
        feedback.hidden = false;
      }
    });
    checkForUpdates();
  }

  window.PocketSSHAboutPanel = { mount };
  const scenario = document.getElementById('scenario');
  if (!scenario) return;

  if (config.theme === 'light' || config.theme === 'dark') {
    document.documentElement.dataset.theme = config.theme;
  }
  const preview = config.preview === true || !window.__TAURI__;
  scenario.parentElement.hidden = !preview;
  document.getElementById('preview-note').hidden = !preview;
  document.getElementById('update-note').hidden = preview;
  for (const element of document.querySelectorAll('main > p, #preview-note, #update-note, #scenario option')) {
    localize(element, element.textContent.trim());
  }
  const updateHeading = document.getElementById('updates').lastChild;
  const scenarioLabel = scenario.parentElement.firstChild;
  localization.bind(document, text => {
    document.title = text('关于 PocketSSH');
    updateHeading.data = text('版本更新');
    scenarioLabel.data = text('模拟结果') + ' ';
  });
  localization.init({ language: window.PocketSSHAboutLanguage ?? config.language ?? 'zh' });
  mount(document, preview);
})();
