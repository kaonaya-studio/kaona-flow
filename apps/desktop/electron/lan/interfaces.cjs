'use strict';

// Private IPv4 interfaces of this computer, best first. Shared by the QR bridge and the
// kaona-lan/1 transport: both listen on these addresses only, never on 0.0.0.0, so
// nothing is exposed on a public, VPN or virtual interface. No Electron dependency.

const os = require('os');

const VIRTUAL = /(vethernet|wsl|docker|vmware|vbox|virtualbox|hyper-v|loopback|tailscale|zerotier|wireguard|utun|tun|tap)/i;
const PRIVATE_V4 = /^(192\.168\.|10\.|172\.(1[6-9]|2\d|3[0-1])\.)/;

const isPrivateV4 = (ip) => typeof ip === 'string' && PRIVATE_V4.test(ip);

/** Strips the IPv4-mapped prefix that dual-stack sockets report ("::ffff:192.0.2.10"). */
function normalizeIp(ip) {
  const s = String(ip || '');
  return s.startsWith('::ffff:') && s.includes('.') ? s.slice(7) : s;
}

/**
 * [{ name, ip, netmask, score }] for every private, non-internal IPv4 address, best first.
 * `nets` defaults to os.networkInterfaces() (injectable for tests).
 */
function listPrivateLanInterfaces(nets = os.networkInterfaces()) {
  const candidates = [];
  for (const [name, list] of Object.entries(nets || {})) {
    if (!Array.isArray(list)) continue;
    for (const info of list) {
      if (!info || info.internal || (info.family !== 'IPv4' && info.family !== 4)) continue;
      const ip = info.address;
      if (!isPrivateV4(ip)) continue;
      const score =
        (VIRTUAL.test(name) ? 0 : 100) +
        (/wi-?fi|wlan|wireless/i.test(name) ? 30 : 0) +
        (ip.startsWith('192.168.') ? 20 : 10);
      candidates.push({ name, ip, netmask: info.netmask || '255.255.255.0', score });
    }
  }
  candidates.sort((a, b) => b.score - a.score);
  return candidates;
}

/** The listen candidates without virtual / VPN adapters; none when only those exist. */
function listListenAddresses(nets) {
  return listPrivateLanInterfaces(nets).filter((c) => c.score >= 100);
}

const toInt = (ip) => ip.split('.').reduce((acc, p) => ((acc << 8) | (Number(p) & 255)) >>> 0, 0);

/** True when `ip` is in the same IPv4 subnet as `localIp`/`netmask` (loopback always matches itself). */
function sameSubnet(ip, localIp, netmask) {
  const a = normalizeIp(ip);
  if (!/^\d+\.\d+\.\d+\.\d+$/.test(a) || !/^\d+\.\d+\.\d+\.\d+$/.test(localIp || '')) return false;
  if (localIp.startsWith('127.')) return a.startsWith('127.');
  const m = toInt(netmask || '255.255.255.0');
  return (toInt(a) & m) === (toInt(localIp) & m);
}

module.exports = { listPrivateLanInterfaces, listListenAddresses, isPrivateV4, normalizeIp, sameSubnet };
