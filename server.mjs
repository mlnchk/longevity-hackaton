// npm start: http на localhost и https в локальной сети (камера и датчики телефона требуют https).
import http from 'node:http';
import https from 'node:https';
import { readFile, access } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { networkInterfaces } from 'node:os';
import { join, extname, normalize, sep } from 'node:path';

const root = join(import.meta.dirname, 'app'), certDir = join(import.meta.dirname, '.cert');
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css' };
const PORT = +(process.env.PORT || 4173);
async function serve(req, res) {
  try {
    const path = decodeURIComponent(new URL(req.url, 'http://x').pathname);
    const file = normalize(join(root, path.endsWith('/') ? `${path}index.html` : path));
    if (!file.startsWith(root + sep)) throw 0;
    const data = await readFile(file);
    res.writeHead(200, { 'content-type': TYPES[extname(file)] || 'application/octet-stream', 'cache-control': 'no-store' }).end(data);
  } catch { res.writeHead(404).end('404'); }
}
const ip = Object.values(networkInterfaces()).flat().find((i) => i.family === 'IPv4' && !i.internal)?.address;
http.createServer(serve).listen(PORT, '127.0.0.1', () => console.log(`Ноутбук:  http://localhost:${PORT}`));
if (ip) {
  const key = join(certDir, 'key.pem'), cert = join(certDir, `${ip}.pem`);
  try { await access(cert); } catch {
    execFileSync('mkdir', ['-p', certDir]);
    execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '365', '-keyout', key, '-out', cert, '-subj', '/CN=trek.local', '-addext', `subjectAltName=IP:${ip}`], { stdio: 'ignore' });
  }
  https.createServer({ key: await readFile(key), cert: await readFile(cert) }, serve).listen(PORT + 1, '0.0.0.0', () => console.log(`Телефон:  https://${ip}:${PORT + 1}  (та же Wi-Fi сеть; браузер предупредит о самоподписанном сертификате)`));
}
