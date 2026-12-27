function buildQuotaModel(response, now = Date.now()) {
  const snapshot = pickCodexSnapshot(response);
  const windows = [snapshot?.primary, snapshot?.secondary]
    .filter(window => Number.isFinite(window?.usedPercent) && window.usedPercent >= 0 && window.usedPercent <= 100);
  const week = 7 * 1440;
  const weekly = windows.filter(window => window.windowDurationMins >= 6 * 1440 && window.windowDurationMins <= 8 * 1440)
    .sort((a, b) => Math.abs(a.windowDurationMins - week) - Math.abs(b.windowDurationMins - week))[0];
  function codexWindow(window) {
    if (!window) return null;
    const reset = window.resetsAt * 1000;
    return {
      percent: 100 - window.usedPercent,
      resetsAt: Number.isFinite(window.resetsAt) && Number.isSafeInteger(Math.round(reset)) ? reset : null
    };
  }
  const codex = snapshot && windows.length ? {
    fiveHour: codexWindow(windows.find(window => window.windowDurationMins === 300)),
    weekly: codexWindow(weekly),
    updatedAt: response.snapshotUpdatedAt ?? now,
    plan: String(snapshot.planType ?? response.planType ?? '').toLowerCase(),
    resetCredits: readResetCredits(response.rateLimitResetCredits, now)
  } : null;
  const source = response?.geminiQuota;
  function geminiWindow(window) {
    const percent = window?.remainingPercent;
    return Number.isFinite(percent) && percent >= 0 && percent <= 100 ? {
      percent,
      resetsAt: Number.isFinite(window.resetsAt) ? window.resetsAt : null
    } : null;
  }
  const fiveHour = geminiWindow(source?.fiveHour);
  const geminiWeek = geminiWindow(source?.weekly);
  const fetchedAt = source?.fetchedAt;
  const gemini = (fiveHour || geminiWeek) && Number.isFinite(fetchedAt) && fetchedAt > 0
    && fetchedAt <= now + 5000 && now < fetchedAt + 150000 ? { fiveHour, weekly: geminiWeek, updatedAt: fetchedAt } : null;
  return { codex, gemini, usesLocalTime: response?.usesLocalTime === true };
}

function readResetCredits(summary, now) {
  if (!isRecord(summary)) return null;
  const rows = Array.isArray(summary.credits) ? summary.credits.filter(row =>
    row?.status === 'available' && row.resetType === 'codexRateLimits'
      && (row.expiresAt === null || (Number.isFinite(row.expiresAt) && row.expiresAt * 1000 > now))) : null;
  const count = summary.availableCount ?? rows?.length;
  if (!Number.isSafeInteger(count) || count < 0) return null;
  const earliest = summary.nextExpiresAt ?? rows?.reduce((first, row) =>
    row.expiresAt === null ? first : Math.min(first, row.expiresAt), Infinity);
  const expiresAt = new Date(earliest * 1000).getTime();
  return {
    count, complete: summary.detailsComplete === true || rows?.length === count,
    expiresAt: Number.isFinite(expiresAt) ? expiresAt : null
  };
}

// Also runs inside the renderer, independently of the agent and bridge.
function presentQuota(model, now = Date.now()) {
  const deadline = [];
  const codex = model?.codex;
  const gemini = model?.gemini;
  const localTime = model?.usesLocalTime === true;
  let shortDate, fullDate;
  function formatDate(at, includeYear = false) {
    if (!Number.isFinite(at)) return null;
    const options = { timeZone: localTime ? undefined : 'Asia/Singapore', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' };
    const formatter = includeYear
      ? (fullDate ??= new Intl.DateTimeFormat('zh-CN', { ...options, year: 'numeric', month: '2-digit', day: '2-digit' }))
      : (shortDate ??= new Intl.DateTimeFormat('zh-CN', { ...options, month: 'numeric', day: 'numeric' }));
    const date = new Date(at);
    if (!Number.isFinite(date.getTime())) return null;
    const zone = localTime ? formatter.resolvedOptions().timeZone : includeYear ? '新加坡时间' : 'SGT';
    return includeYear ? `${formatter.format(date)}（${zone}）` : `${formatter.format(date)} ${zone}`;
  }
  function fresh(source) {
    const at = source?.updatedAt;
    if (!Number.isFinite(at) || at <= 0 || at > now + 5000 || now >= at + 150000) return false;
    deadline.push(at + 150000);
    return true;
  }
  // Mirror QuotaFormat.percent. Keep the raw value for the gauge and VoiceOver.
  function digits(value) {
    if (!Number.isFinite(value)) return '—';
    if (value > 0 && value < 0.1) return '<0.1%';
    if (value > 99 && value < 100) return '>99%';
    if (value < 10 && !Number.isInteger(value)) {
      const scaled = value * 10;
      if (Number.isInteger(value * 4) && scaled % 2 === 0.5) return (Math.floor(scaled) / 10).toFixed(1) + '%';
      return Math.min(9.9, value).toFixed(1) + '%';
    }
    return Math.round(value) + '%';
  }
  function tone(percent) {
    return percent === null ? 'muted' : percent <= 10 ? 'danger' : percent <= 25 ? 'warning' : 'normal';
  }
  function meter(key, label, reading, isFresh) {
    const resetsAt = reading?.resetsAt;
    const awaiting = isFresh && Number.isFinite(resetsAt) && resetsAt <= now;
    const percent = isFresh && !awaiting ? reading?.percent ?? null : null;
    const reset = percent !== null ? formatDate(resetsAt) : null;
    if (percent !== null && reset) deadline.push(resetsAt);
    return { key, label, percent, digits: digits(percent), tone: tone(percent), title:
      `${label}：${awaiting ? '已到重置时间，等待核实' : percent === null ? '暂不可用' : `剩余 ${digits(percent)}`}${reset ? `，${reset} 重置` : ''}` };
  }
  function creditDetails(credits, codexFresh) {
    if (!credits || !codexFresh || (credits.count > 0 && Number.isFinite(credits.expiresAt) && credits.expiresAt <= now)) return null;
    const lines = [`Codex 重置卡：${credits.count} 张可用`];
    if (!credits.count) return { lines };
    const expiry = formatDate(credits.expiresAt, true);
    if (!expiry) return { lines: [...lines, credits.complete ? '有效期：长期有效' : '最近到期：暂未获取'] };
    deadline.push(credits.expiresAt);
    return { lines: [...lines, `${credits.complete ? '最近到期' : '已知最早到期'}：${expiry}`], expiresAt: credits.expiresAt };
  }
  const codexFresh = fresh(codex);
  const geminiFresh = fresh(gemini);
  const codexFiveHour = meter('five-hour', '5h额度', codex?.fiveHour, codexFresh);
  const codexWeekly = meter('weekly', '周额度', codex?.weekly, codexFresh);
  const prefersWeek = !!codex?.weekly && (!codex.fiveHour || codex.plan.startsWith('pro'));
  const showWeek = codexWeekly.percent !== null && codexFiveHour.percent === null ? true
    : codexWeekly.percent === null && codexFiveHour.percent !== null ? false : prefersWeek;
  const primary = showWeek ? codexWeekly : codexFiveHour;
  const rings = codex?.plan === 'plus' && !gemini ? [codexFiveHour, codexWeekly] : null;
  const geminiQuota = gemini ? {
    weekly: meter('weekly', 'Gemini 周额度', gemini.weekly, geminiFresh),
    fiveHour: meter('fiveHour', 'Gemini 5h额度', gemini.fiveHour, geminiFresh),
    fetchedAt: gemini.updatedAt,
    updatedLabel: geminiFresh ? formatDate(gemini.updatedAt) : null
  } : null;
  const resetCredits = creditDetails(codex?.resetCredits, codexFresh);
  const codexAvailable = codexFiveHour.percent !== null || codexWeekly.percent !== null;
  const geminiAvailable = !!geminiQuota && (geminiQuota.fiveHour.percent !== null || geminiQuota.weekly.percent !== null);
  const details = [codex?.fiveHour && codexFiveHour.title, codex?.weekly && codexWeekly.title].filter(Boolean);
  const heading = rings ? 'Plus 剩余额度' : codexFresh ? 'Codex 剩余额度' : '暂时无法读取 Codex 剩余用量';
  const title = (geminiQuota ? ['Gemini 剩余额度', geminiQuota.weekly.title, geminiQuota.fiveHour.title, heading] : [heading])
    .concat(rings ? rings.map(ring => ring.title) : details, resetCredits?.lines ?? []).join('\n');
  return {
    percent: primary.percent, digits: primary.digits, tone: primary.tone, title, resetCredits, rings, geminiQuota,
    mode: geminiQuota ? 'combined' : rings ? 'dual' : 'single',
    windowLabel: showWeek ? '周' : '', codexLabel: showWeek ? 'Codex 周' : codex?.fiveHour ? 'Codex 5h' : 'Codex',
    codexTitle: prefersWeek === showWeek ? primary.title : [primary.title, (prefersWeek ? codexWeekly : codexFiveHour).title].join('\n'),
    updatedAt: Math.max(codexFresh ? codex.updatedAt : 0, geminiFresh ? gemini.updatedAt : 0) || null,
    stale: !codexAvailable && !geminiAvailable, codexAvailable, geminiAvailable,
    nextChange: deadline.length ? Math.min(...deadline) : null
  };
}

function formatRateLimits(response, now = Date.now()) {
  const model = buildQuotaModel(response, now);
  return { ...presentQuota(model, now), model };
}
