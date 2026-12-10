import PremiumLandingPage from './premium/page'

/* Root route renders the premium landing journey.
   The previous landing page is preserved byte-for-byte at /classic
   (src/app/classic/page.tsx) as a backup — switch back by rendering
   ClassicLandingPage here instead. Premium is also reachable at /premium. */
export default function HomePage() {
  return <PremiumLandingPage />
}
