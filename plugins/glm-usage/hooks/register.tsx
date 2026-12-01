import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type {
  GlmDailyPoint,
  GlmModelUsage,
  GlmQuotaWindow,
  GlmResets,
  GlmSnapshot,
  GlmSubscription,
} from '../types'

const PANE = 'glm-usage'

const snapshot = atom(
  { plugin: 'glm-usage', key: 'snapshot' } as const,
  {} as GlmSnapshot,
  { shape: 'glm-usage-2' },
)

type Options = {
  apiKey?: string
  apiKeyEnv?: string
  authCommand?: string
  baseUrl?: string
  refreshMinutes?: string
}

// The key never sits in settings in plain text when authCommand or apiKeyEnv is set:
// the command runs on every refresh (the key never lands in the snapshot), the
// variable is read from the engine process environment.
async function resolveApiKey(
  $: EngineInterface,
  options: Options,
): Promise<string | undefined> {
  if (options.authCommand && options.authCommand.trim() !== '') {
    const { exitCode, stdout, stderr } = await $.process.run(
      ['/bin/bash', '-c', options.authCommand],
      { timeoutMs: 5000 },
    )
    if (exitCode !== 0) {
      throw new Error(
        `authCommand: exit ${exitCode}${stderr.trim() === '' ? '' : `, ${stderr.trim().slice(0, 80)}`}`,
      )
    }
    const key = stdout.trim()
    return key === '' ? undefined : key
  }
  if (options.apiKeyEnv && options.apiKeyEnv.trim() !== '') {
    // $.env.get demands a literal name; a configurable variable name is read with
    // printenv in a child process of the engine's environment.
    const { exitCode, stdout } = await $.process.run(
      ['/bin/bash', '-c', 'printenv "$1"', '--', options.apiKeyEnv.trim()],
      { timeoutMs: 5000 },
    )
    if (exitCode !== 0) {
      return undefined
    }
    const key = stdout.trim()
    return key === '' ? undefined : key
  }
  return options.apiKey
}

const num = (v: unknown): number | undefined =>
  typeof v === 'number' && Number.isFinite(v) ? v : undefined
const str = (v: unknown): string | undefined =>
  typeof v === 'string' && v.length > 0 ? v : undefined

const fmtTokens = (n: number): string => {
  if (Math.abs(n) >= 1e6) return `${(n / 1e6).toLocaleString('en-US', { maximumFractionDigits: 2 })}M`
  if (Math.abs(n) >= 1e3) return `${(n / 1e3).toLocaleString('en-US', { maximumFractionDigits: 1 })}K`
  return n.toLocaleString('en-US')
}

// unit: 3 — 5-hour window, 6 — weekly
function parseWindow(raw: unknown): GlmQuotaWindow | undefined {
  if (typeof raw !== 'object' || raw === null) return undefined
  const r = raw as Record<string, unknown>
  const usedPercent = num(r.percentage)
  const remaining = num(r.remaining)
  const resetMs = num(r.nextResetTime)
  if (usedPercent === undefined && remaining === undefined) return undefined
  return {
    usedPercent: usedPercent ?? 0,
    remaining: remaining ?? 0,
    nextResetTime:
      resetMs !== undefined ? new Date(resetMs).toISOString() : undefined,
  }
}

async function fetchJson(
  $: EngineInterface,
  base: string,
  apiKey: string,
  path: string,
): Promise<Record<string, unknown>> {
  const res = await $.http.fetch(`${base}${path}`, {
    headers: { Authorization: `Bearer ${apiKey}`, Accept: 'application/json' },
  })
  if (!res.ok) throw new Error(`${path}: HTTP ${res.status}`)
  return JSON.parse(res.text) as Record<string, unknown>
}

async function refresh($: EngineInterface, options: Options) {
  let apiKey: string | undefined
  try {
    apiKey = await resolveApiKey($, options)
  } catch (err) {
    await update($, snapshot, s => ({
      ...s,
      error: err instanceof Error ? err.message : String(err),
    }))
    return
  }
  if (!apiKey) {
    await update($, snapshot, s => ({
      ...s,
      error:
        'No API key found: set authCommand or apiKeyEnv in /config → glm-usage (or apiKey directly)',
    }))
    return
  }
  const base = (options.baseUrl ?? 'https://api.z.ai').replace(/\/+$/, '')
  const fmt = (d: Date) =>
    `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(
      d.getDate(),
    ).padStart(2, '0')} ${String(d.getHours()).padStart(2, '0')}:${String(
      d.getMinutes(),
    ).padStart(2, '0')}:${String(d.getSeconds()).padStart(2, '0')}`
  // Subscription and manual resets rarely change: fetched once per session
  let statics: Partial<GlmSnapshot> = {}
  try {
    const subRes = await fetchJson($, base, apiKey, '/api/biz/subscription/list')
    const subs = Array.isArray(subRes.data) ? subRes.data : []
    const sub = (subs[0] ?? {}) as Record<string, unknown>
    const valid = str(sub.valid) ?? ''
    const dates = valid.match(/\d{4}-\d{2}-\d{2}/g)
    const subscription: GlmSubscription = {
      product: str(sub.productName),
      validUntil: dates?.[1],
      autoRenew: sub.autoRenew === 1,
      actualPrice: num(sub.actualPrice),
      renewPrice: num(sub.renewPrice),
    }
    const resetRes = await fetchJson(
      $,
      base,
      apiKey,
      '/api/biz/customer-package-reset/list?targetType=PERSONAL',
    )
    const resetData = (resetRes.data ?? resetRes) as Record<string, unknown>
    const resets: GlmResets = {
      fiveHourCount: Array.isArray(resetData.fiveHourResets)
        ? resetData.fiveHourResets.length
        : 0,
      weekCount: Array.isArray(resetData.weekResets)
        ? resetData.weekResets.length
        : 0,
      lastFiveHour: str(resetData.lastFiveHourResetTime),
      lastWeek: str(resetData.lastWeekResetTime),
    }
    statics = { subscription, resets }
  } catch {
    // non-critical: quotas matter more
  }

  try {
    const limit = await fetchJson($, base, apiKey, '/api/monitor/usage/quota/limit')
    const limitData = (limit.data ?? limit) as Record<string, unknown>
    const limits = Array.isArray(limitData.limits) ? limitData.limits : []
    const byUnit = (unit: number) =>
      limits.find(
        l =>
          typeof l === 'object' &&
          l !== null &&
          (l as Record<string, unknown>).unit === unit,
      )
    const usageRes = await fetchJson(
      $,
      base,
      apiKey,
      `/api/monitor/usage/model-usage?startTime=${encodeURIComponent(
        fmt(new Date(Date.now() - 7 * 86_400_000)),
      )}&endTime=${encodeURIComponent(fmt(new Date()))}`,
    )
    const usageData = (usageRes.data ?? usageRes) as Record<string, unknown>
    const totals = (usageData.totalUsage ?? {}) as Record<string, unknown>
    const xTime = Array.isArray(usageData.x_time)
      ? (usageData.x_time as unknown[])
      : []
    const series = Array.isArray(usageData.tokensUsage)
      ? (usageData.tokensUsage as unknown[])
      : []
    const byDay = new Map<string, number>()
    xTime.forEach((t, i) => {
      if (typeof t !== 'string') return
      const day = t.slice(0, 10)
      byDay.set(day, (byDay.get(day) ?? 0) + (num(series[i]) ?? 0))
    })
    const daily: GlmDailyPoint[] = [...byDay].map(([day, tokens]) => ({
      day,
      tokens,
    }))
    const creditRes = await fetchJson(
      $,
      base,
      apiKey,
      `/api/monitor/credit-usage/usage-detail?usageType=MODEL&startTime=${encodeURIComponent(
        fmt(new Date(Date.now() - 7 * 86_400_000)),
      )}&endTime=${encodeURIComponent(fmt(new Date()))}`,
    )
    const creditData = (creditRes.data ?? creditRes) as Record<string, unknown>
    const creditSummary = (creditData.summary ?? {}) as Record<string, unknown>
    const cv = (k: string) => {
      const v = creditSummary[k] as Record<string, unknown> | undefined
      return v === undefined ? undefined : num(Number(v.value))
    }
    const credits = {
      cacheHitRate: cv('cacheHitRate'),
      offPeakRate: cv('offPeakUsageRate'),
      totalCredits: cv('totalCredits'),
      avgDailyCredits: cv('averageDailyCredits'),
    }
    const creditModels = ((creditData.modelUsage ?? {}) as Record<string, unknown>)
      .modelSummaryList
    const creditSummaryList = Array.isArray(creditModels) ? creditModels : []
    const models: GlmModelUsage[] = creditSummaryList
      .map(m =>
        typeof m === 'object' && m !== null
          ? {
              model: str((m as Record<string, unknown>).modelName) ?? '?',
              tokens: num((m as Record<string, unknown>).totalTokens) ?? 0,
              credits: num(Number((m as Record<string, unknown>).totalCredits)) ?? 0,
            }
          : null,
      )
      .filter((m): m is GlmModelUsage => m !== null)
    const prev = await read($, snapshot)
    const snap: GlmSnapshot = {
      plan: str(limitData.level),
      fiveHour: parseWindow(byUnit(3)),
      weekly: parseWindow(byUnit(6)),
      totalCalls: num(totals.totalModelCallCount),
      totalTokens: num(totals.totalTokensUsage),
      models,
      daily,
      credits,
      subscription: statics.subscription ?? prev.subscription,
      resets: statics.resets ?? prev.resets,
      fetchedAt: new Date().toISOString(),
    }
    await update($, snapshot, () => snap)
  } catch (err) {
    await update($, snapshot, s => ({
      ...s,
      error: err instanceof Error ? err.message : String(err),
      fetchedAt: new Date().toISOString(),
    }))
  }
}

export const register: Register = (on, options) => {
  const opts = options as Options

  on('session.start', async ($, e, next) => {
    // The status line is persistent: clear a tail left by earlier versions of the mod.
    $.ui.status(undefined)
    await $.command.register({
      name: 'glm-usage',
      description: 'Show GLM Coding Plan subscription usage',
    })
    const minutes = Number(opts.refreshMinutes ?? '5')
    if (Number.isFinite(minutes) && minutes > 0) {
      $.clock.every(minutes * 60_000, () => void refresh($, opts))
    }
    return next(e)
  })

  on('command.run', { command: 'glm-usage' }, async $ => {
    await $.ui.open({ id: PANE, title: 'GLM Coding Plan usage' })
    void refresh($, opts)
    return { text: 'GLM usage pane opened.' }
  })

  on('turn.complete', ($, e, next) => {
    void refresh($, opts)
    return next(e)
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const s = await read($, snapshot)
    if (!s.fiveHour && !s.weekly) {
      return next(e)
    }
    const { Box, Text } = $.ui.resolve(e)
    const quotaColor = (p: number): string =>
      p >= 80 ? 'red' : p >= 50 ? 'yellow' : 'green'
    const quota = (label: string, q: GlmQuotaWindow | undefined) =>
      q === undefined ? null : (
        <Text color={quotaColor(q.usedPercent)}>
          {label} {Math.round(q.usedPercent)}%
        </Text>
      )

    return (
      <Box>
        <Text dimColor>GLM </Text>
        {quota('5h', s.fiveHour)}
        {s.fiveHour?.nextResetTime && (
          <Text dimColor>
            {' '}
            · resets{' '}
            {new Date(s.fiveHour.nextResetTime).toLocaleTimeString('en-GB', {
              hour: '2-digit',
              minute: '2-digit',
              hour12: false,
            })}
          </Text>
        )}
        {s.weekly && <Text dimColor> · </Text>}
        {quota('wk', s.weekly)}
      </Box>
    )
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Button } = $.ui.resolve(e)
    const s = await read($, snapshot)

    const bar = (label: string, w: GlmQuotaWindow) => (
      <Box flexDirection="column">
        <Text>
          {label} {Math.round(w.usedPercent)}% (left {w.remaining})
        </Text>
        <Box>
          {Array.from({ length: 20 }, (_, i) => (
            <Text
              key={String(i)}
              color={i < Math.round(w.usedPercent / 5) ? 'yellow' : 'gray'}
            >
              █
            </Text>
          ))}
        </Box>
        {w.nextResetTime && (
          <Text dimColor>
            resets: {w.nextResetTime.slice(0, 10)} at{' '}
            {new Date(w.nextResetTime).toLocaleTimeString('en-GB', {
              hour: '2-digit',
              minute: '2-digit',
              hour12: false,
            })}
          </Text>
        )}
      </Box>
    )

    if (s.error && !s.fiveHour && !s.weekly) {
      return (
        <Box flexDirection="column">
          <Text color="red">{s.error}</Text>
          <Button onPress={() => void refresh($, opts)}>Refresh</Button>
        </Box>
      )
    }

    return (
      <Box flexDirection="column">
        <Text bold>{s.plan ?? 'GLM Coding Plan'}</Text>
        {s.fiveHour && bar('5-hour window:', s.fiveHour)}
        {s.weekly && bar('Weekly window:', s.weekly)}
        {!s.fiveHour && !s.weekly && <Text dimColor>no quota data</Text>}
        {s.models && s.models.length > 0 && (
          <Box flexDirection="column">
            <Text> </Text>
            <Text>
              7 days: {s.totalCalls ?? '?'} calls,{' '}
              {fmtTokens(s.totalTokens ?? 0)} tokens
            </Text>
            {s.models.map(m => (
              <Text key={m.model} dimColor>
                {m.model}: {fmtTokens(m.tokens)} tokens,{' '}
                {(m.credits ?? 0).toLocaleString('en-US', { maximumFractionDigits: 1 })}{' '}
                credits
              </Text>
            ))}
          </Box>
        )}
        {s.daily && s.daily.length > 0 && (
          <Box flexDirection="column">
            <Text> </Text>
            <Text bold>Tokens by day:</Text>
            {(() => {
              const max = Math.max(...s.daily!.map(p => p.tokens), 1)
              return s.daily!.map(p => {
                const width = Math.max(
                  Math.round((p.tokens / max) * 20),
                  p.tokens > 0 ? 1 : 0,
                )
                return (
                  <Text key={p.day} dimColor>
                    {p.day.slice(5)}{' '}
                    {'█'.repeat(width)}
                    {'·'.repeat(20 - width)}{' '}
                    {fmtTokens(p.tokens)}
                  </Text>
                )
              })
            })()}
          </Box>
        )}
        {s.credits && (
          <Box flexDirection="column">
            <Text> </Text>
            <Text bold>Credits (7 days):</Text>
            <Text dimColor>
              total {s.credits.totalCredits?.toFixed(1) ?? '—'}, avg{' '}
              {s.credits.avgDailyCredits?.toFixed(1) ?? '—'}/day
            </Text>
            <Text dimColor>
              cache hit {(100 * (s.credits.cacheHitRate ?? 0)).toFixed(1)}%,
              off-peak {(100 * (s.credits.offPeakRate ?? 0)).toFixed(1)}%
            </Text>
          </Box>
        )}
        {s.subscription && (
          <Box flexDirection="column">
            <Text> </Text>
            <Text bold>Subscription:</Text>
            <Text dimColor>
              {s.subscription.product ?? '—'}
              {s.subscription.validUntil ? `, until ${s.subscription.validUntil}` : ''}
              {s.subscription.actualPrice !== undefined
                ? `, $${s.subscription.actualPrice.toFixed(2)}${
                    s.subscription.renewPrice !== undefined &&
                    s.subscription.renewPrice !== s.subscription.actualPrice
                      ? ` → $${s.subscription.renewPrice.toFixed(2)}`
                      : ''
                  }`
                : ''}
              {s.subscription.autoRenew ? ', auto-renew' : ', no auto-renew'}
            </Text>
          </Box>
        )}
        {s.resets && (
          <Box flexDirection="column">
            <Text> </Text>
            <Text bold>Manual resets:</Text>
            <Text dimColor>
              5h: {s.resets.fiveHourCount}, week: {s.resets.weekCount}
              {s.resets.lastFiveHour ? `, last 5h: ${s.resets.lastFiveHour}` : ''}
            </Text>
          </Box>
        )}
        <Text> </Text>
        {s.error && <Text color="red">{s.error}</Text>}
        <Text dimColor>
          updated:{' '}
          {s.fetchedAt
            ? new Date(s.fetchedAt).toLocaleTimeString('en-GB', {
                hour: '2-digit',
                minute: '2-digit',
                second: '2-digit',
                hour12: false,
              })
            : '—'}
        </Text>
        <Button onPress={() => void refresh($, opts)}>Refresh</Button>
      </Box>
    )
  })
}
