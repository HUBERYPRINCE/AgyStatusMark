(function () {
  const f = window.sidecar?.fetch ? window.sidecar.fetch.bind(window.sidecar) : fetch;
  let lastHandledSeq = 0;

  async function apiGet(path) {
    const res = await f(path, {
      method: 'GET',
      headers: { 'X-Sidecar-Background-Poll': '1' },
    });
    return res.json();
  }

  function openConv(id) {
    if (!id) return;
    if (window.sidecar?.ui?.toggleConversation) {
      window.sidecar.ui.toggleConversation(id);
    }
  }

  function renderList(conversations) {
    const listEl = document.getElementById('conv-list');
    const badgeEl = document.getElementById('running-count');
    if (!listEl || !badgeEl) return;

    const running = conversations.filter((c) => c.runState === 'RUN_STATE_RUNNING');
    badgeEl.textContent = `${running.length} 运行中`;

    const shown = conversations.slice(0, 12);
    listEl.innerHTML = '';
    for (const c of shown) {
      const isRun = c.runState === 'RUN_STATE_RUNNING';
      const row = document.createElement('div');
      row.className = 'conv-row';
      row.onclick = () => openConv(c.id);

      const meta = document.createElement('div');
      meta.className = 'conv-meta';

      const dot = document.createElement('span');
      dot.className = `dot${isRun ? ' running' : ''}`;

      const wrap = document.createElement('div');
      wrap.className = 'title-wrap';

      const title = document.createElement('div');
      title.className = 'conv-title';
      title.textContent = c.title || '新对话';

      const sub = document.createElement('div');
      sub.className = 'conv-sub';
      sub.textContent = c.projectName || 'Workspace';

      wrap.appendChild(title);
      wrap.appendChild(sub);
      meta.appendChild(dot);
      meta.appendChild(wrap);

      const tag = document.createElement('span');
      tag.className = `state-tag${isRun ? ' running' : ''}`;
      tag.textContent = isRun ? '运行中' : '空闲';

      row.appendChild(meta);
      row.appendChild(tag);
      listEl.appendChild(row);
    }
  }

  async function poll() {
    try {
      const currentId = window.sidecar?.conversationId || '';
      const q = currentId ? `?activeConversationId=${encodeURIComponent(currentId)}` : '';
      const data = await apiGet(`/api/panel-state${q}`);

      if (data?.pendingFocus && data.pendingFocus.seq > lastHandledSeq) {
        lastHandledSeq = data.pendingFocus.seq;
        openConv(data.pendingFocus.conversationId);
        await apiGet(`/api/ack-focus?seq=${lastHandledSeq}`);
      }

      if (Array.isArray(data?.conversations)) {
        renderList(data.conversations);
      }
    } catch {}
  }

  document.getElementById('demo-btn')?.addEventListener('click', async () => {
    try {
      await apiGet('/api/trigger-demo');
    } catch {}
  });

  poll();
  setInterval(poll, 950);
})();
