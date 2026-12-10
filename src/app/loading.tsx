export default function Loading() {
  return (
    <div
      data-app-loading
      className="mx-auto w-full max-w-5xl px-4 py-6"
      role="status"
      aria-live="polite"
      aria-label="စာမျက်နှာဖွင့်နေသည်"
    >
      <div className="mb-5 flex items-center gap-3">
        <span className="h-5 w-5 animate-spin rounded-full border-2 border-blue-500/25 border-t-blue-600" />
        <span className="text-sm font-medium text-ink-muted">စာမျက်နှာဖွင့်နေသည်...</span>
      </div>
      <div className="mb-4 h-7 w-48 animate-pulse rounded-lg bg-surface-3/70" />
      <div className="mb-5 grid grid-cols-2 gap-3 md:grid-cols-4">
        {Array.from({ length: 4 }, (_, index) => (
          <div key={index} className="h-20 animate-pulse rounded-xl bg-surface-3/60" />
        ))}
      </div>
      <div className="space-y-3">
        {Array.from({ length: 5 }, (_, index) => (
          <div key={index} className="h-14 animate-pulse rounded-xl bg-surface-3/50" />
        ))}
      </div>
    </div>
  )
}
