  // Classic scripts work in local Chromium tabs without a server or file-access flags.
  const picker = el('runs');
  el('picker').hidden = false;
  let refresh, previousIndex, displayed, runKey, snapshot, request = 0;
  function readLocal(path) {
    return new Promise((resolve, reject) => {
      if (location.protocol !== 'file:' || location.hostname) return reject();
      const script = document.createElement('script');
      script.onload = () => {
        script.remove();
        if (script.snapshot) resolve(script.snapshot);
        else reject();
      };
      script.onerror = () => { script.remove(); reject(); };
      script.src = './' + path + '?read=' + Date.now();
      document.head.append(script);
    });
  }
  refresh = async () => {
    const current = ++request;
    try {
      const index = await readLocal('telemetry-index.js');
      if (current !== request) return;
      const serialized = JSON.stringify(index.runs.map(r => [r.key, r.run]));
      if (previousIndex !== serialized) {
        const previous = new Set(Array.from(picker.options, option => option.value));
        const sorted = index.runs.sort((a,b) => b.updated - a.updated);
        const selected = previous.has(sorted[0].key) ? picker.value : sorted[0].key;
        picker.replaceChildren();
        for (const run of sorted) add(picker, 'option', run.run + ' · ' + run.key).value = run.key;
        if (sorted.some(item => item.key === selected)) picker.value = selected;
        previousIndex = serialized;
      }
      const entry = index.runs.find(item => item.key === picker.value);
      if (!/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}$/.test(entry.key) || entry.key.endsWith('.')) throw Error();
      if (runKey !== entry.key || displayed !== entry.revision) {
        const data = await readLocal(entry.key + '/metrics.js');
        if (current !== request) return;
        if (data.version !== 1 || data.run !== entry.run) throw Error();
        const sameRun = runKey === entry.key;
        const scroll = window.scrollY;
        render(data, sameRun ? snapshot : null);
        snapshot = data;
        if (sameRun) window.scrollTo(0, scroll);
        runKey = entry.key;
        displayed = entry.revision;
      }
      el('status').textContent = '';
    } catch {
      if (current === request) el('status').textContent = 'Cannot read the local measurements. Refresh to retry.';
    }
  };
  picker.addEventListener('change', refresh);
  refresh();
