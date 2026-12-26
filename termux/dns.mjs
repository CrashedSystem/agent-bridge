// glibc-runner DNS preload for Termux on Android.
// glibc on Android lacks /etc/resolv.conf, so Node's c-ares / getaddrinfo
// falls back to 127.0.0.1:53 and fails. Setting public/local resolvers and
// IPv4-first ordering fixes DNS lookup under `grun`.
import dns from 'node:dns';

const servers = (process.env.AGENT_BRIDGE_DNS || '1.1.1.1,8.8.8.8,9.9.9.9')
  .split(',')
  .map((s) => s.trim())
  .filter(Boolean);

try {
  dns.setDefaultResultOrder('ipv4first');
} catch {}

try {
  const current = dns.getServers();
  const unusable =
    !current.length ||
    current.every((ip) => ip === '127.0.0.1' || ip === '::1' || ip === '0.0.0.0');
  if (unusable && servers.length) {
    dns.setServers(servers);
  }
} catch {}
