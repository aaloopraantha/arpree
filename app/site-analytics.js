'use client'

import { Analytics } from '@vercel/analytics/next'

// Only record public page categories, not identifiers or auth callback URLs.
export function privacyFilter(event) {
  if (event.type !== 'pageview') return null
  try {
    const url = new URL(event.url)
    if (!['www.arpree.com', 'arpree.com'].includes(url.hostname)) return null
    const authKeys = ['code', 'token', 'token_hash', 'access_token', 'refresh_token', 'error', 'error_description']
    if (authKeys.some(key => url.searchParams.has(key)) || /(?:access_token|refresh_token|token_hash|error_description)=/i.test(url.hash)) return null
    const view = url.searchParams.get('view')
    const path = url.pathname.startsWith('/profile/') || url.searchParams.has('profile')
      ? '/profile'
      : url.pathname === '/' && ['explore', 'journal', 'profile', 'settings', 'login', 'register'].includes(view)
        ? '/' + view
        : '/'
    return { ...event, url: 'https://www.arpree.com' + path, ...('route' in event ? {route:path} : {}) }
  } catch {
    return null
  }
}

export default function SiteAnalytics() {
  return <Analytics beforeSend={privacyFilter} />
}
