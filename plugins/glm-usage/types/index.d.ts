export type GlmQuotaWindow = {
  usedPercent: number
  remaining: number
  nextResetTime?: string
}

export type GlmModelUsage = { model: string; tokens: number; credits: number }

export type GlmCredits = {
  cacheHitRate?: number
  offPeakRate?: number
  totalCredits?: number
  avgDailyCredits?: number
}

export type GlmDailyPoint = { day: string; tokens: number }

export type GlmSubscription = {
  product?: string
  validUntil?: string
  autoRenew?: boolean
  actualPrice?: number
  renewPrice?: number
}

export type GlmResets = {
  fiveHourCount: number
  weekCount: number
  lastFiveHour?: string
  lastWeek?: string
}

export type GlmSnapshot = {
  plan?: string
  fiveHour?: GlmQuotaWindow
  weekly?: GlmQuotaWindow
  totalCalls?: number
  totalTokens?: number
  models?: GlmModelUsage[]
  daily?: GlmDailyPoint[]
  credits?: GlmCredits
  subscription?: GlmSubscription
  resets?: GlmResets
  error?: string
  fetchedAt?: string
}

declare module 'claude-code' {
  interface PluginState {
    'glm-usage': { snapshot: Shaped<GlmSnapshot> }
  }
}
