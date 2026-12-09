/** @type {import('next').NextConfig} */
const nextConfig = {
  output: 'standalone',

  // Only API routes are uncacheable (they carry live, tenant-scoped data).
  // Static assets and pages keep Next's default caching, so repeat visits
  // do not re-download the whole app on every build/navigation.
  async headers() {
    return [
      {
        source: '/api/:path*',
        headers: [
          {
            key: 'Cache-Control',
            value: 'no-store, must-revalidate',
          },
        ],
      },
    ]
  },
}

module.exports = nextConfig
