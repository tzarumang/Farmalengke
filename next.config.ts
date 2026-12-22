import type { NextConfig } from 'next';

const nextConfig: NextConfig = {
  reactStrictMode: true,

  // Do not advertise the framework and version to anyone probing the site.
  poweredByHeader: false,

  // PRD section 8 targets a 3G connection on a 2 GB Android device, with a payload
  // budget under 300 KB compressed. Typed routes and strict builds are cheap ways to
  // keep regressions out; the payload itself is watched in CI.
  typedRoutes: true,

  // Next 16 no longer runs ESLint during `next build`, so lint is a separate step
  // in CI rather than something the build would catch.
  typescript: {
    ignoreBuildErrors: false,
  },

  async headers() {
    return [
      {
        source: '/:path*',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          { key: 'X-Frame-Options', value: 'DENY' },
          {
            key: 'Strict-Transport-Security',
            // Browsers ignore this over plain HTTP, so it is inert in local development.
            value: 'max-age=63072000; includeSubDomains',
          },
          { key: 'Cross-Origin-Opener-Policy', value: 'same-origin' },
          {
            key: 'Permissions-Policy',
            // Location is this origin's only, and only when a delivery provider
            // presses "Send my location" (FR-19). `geolocation=()` would switch the
            // API off for the app itself. Photographs use the device's own camera
            // app through a file input, which needs no camera permission.
            value: 'camera=(), microphone=(), geolocation=(self), payment=(), usb=()',
          },
        ],
      },
    ];
  },
};

export default nextConfig;
