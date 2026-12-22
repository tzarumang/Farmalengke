import { createServerClient } from '@supabase/ssr';
import { NextResponse, type NextRequest } from 'next/server';

/**
 * A Content-Security-Policy with a fresh nonce for this request.
 *
 * `strict-dynamic` means only scripts Next.js itself emits (which carry the nonce)
 * and scripts those load may run: markup injected through a bug cannot execute.
 * The Supabase origin is the one place the browser talks to besides this app — for
 * auth, storage uploads and the signed image links to private buckets.
 */
function contentSecurityPolicy(nonce: string): string {
  const isDev = process.env.NODE_ENV === 'development';
  let supabase = '';
  let realtime = '';
  let supabaseIsHttps = false;
  try {
    const url = new URL(process.env.NEXT_PUBLIC_SUPABASE_URL!);
    supabase = url.origin;
    realtime = url.origin.replace(/^http/, 'ws');
    supabaseIsHttps = url.protocol === 'https:';
  } catch {
    // Misconfigured URL: fail closed to same-origin only.
  }

  return [
    `default-src 'self'`,
    `script-src 'self' 'nonce-${nonce}' 'strict-dynamic'${isDev ? " 'unsafe-eval'" : ''}`,
    // React writes style attributes and Next.js inlines small style tags.
    `style-src 'self' 'unsafe-inline'`,
    `img-src 'self' blob: data: ${supabase}`.trim(),
    `connect-src 'self' ${supabase} ${realtime}`.trim(),
    `font-src 'self'`,
    `object-src 'none'`,
    `base-uri 'self'`,
    `form-action 'self'`,
    `frame-ancestors 'none'`,
    // Not while Supabase is plain HTTP (local stack): the browser would rewrite
    // those requests to HTTPS and they would fail.
    ...(supabaseIsHttps ? ['upgrade-insecure-requests'] : []),
  ].join('; ');
}

/**
 * Refreshes the Supabase session cookie and redirects signed-out visitors away from
 * the app shell.
 *
 * This is a user-experience optimisation, NOT a security boundary. Every page and
 * action re-verifies identity itself — see the checks in the route handlers and the
 * data-access layer. Treating this file as the authorization gate is the classic
 * Next.js middleware mistake.
 */
export async function proxy(request: NextRequest) {
  const nonce = Buffer.from(crypto.randomUUID()).toString('base64');
  const csp = contentSecurityPolicy(nonce);

  // Next.js reads the policy from the request headers to learn the nonce it must
  // put on its own scripts.
  const requestHeaders = new Headers(request.headers);
  requestHeaders.set('x-nonce', nonce);
  requestHeaders.set('Content-Security-Policy', csp);

  let response = NextResponse.next({ request: { headers: requestHeaders } });
  response.headers.set('Content-Security-Policy', csp);

  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll();
        },
        setAll(cookiesToSet) {
          for (const { name, value } of cookiesToSet) {
            request.cookies.set(name, value);
            requestHeaders.set('cookie', request.cookies.toString());
          }
          response = NextResponse.next({ request: { headers: requestHeaders } });
          response.headers.set('Content-Security-Policy', csp);
          for (const { name, value, options } of cookiesToSet) {
            response.cookies.set(name, value, options);
          }
        },
      },
    },
  );

  // getClaims() verifies the JWT signature locally. Never authorize off getSession().
  const { data } = await supabase.auth.getClaims();

  const isSignedIn = Boolean(data?.claims);
  const { pathname } = request.nextUrl;
  const isAuthRoute = pathname.startsWith('/login');

  if (!isSignedIn && !isAuthRoute) {
    const url = request.nextUrl.clone();
    url.pathname = '/login';
    return NextResponse.redirect(url);
  }

  if (isSignedIn && isAuthRoute) {
    const url = request.nextUrl.clone();
    url.pathname = '/profile';
    return NextResponse.redirect(url);
  }

  return response;
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)'],
};
