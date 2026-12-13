import PremiumLandingPage from './premium/page'

/* Root route renders the premium SaaS landing (dark navy, interactive
   dashboard hero, no video). The original landing page is preserved
   byte-for-byte at /classic (src/app/classic/page.tsx) as a backup —
   switch back by rendering ClassicLandingPage here instead.
   The premium landing is also reachable at /premium. */
export default function HomePage() {
  return <PremiumLandingPage />
}
