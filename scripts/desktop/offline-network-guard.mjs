import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// A per-run loopback proxy makes every HTTP or HTTPS destination unavailable to the
// installed WebView from its first request. Count attempts, without storing their URLs.
export async function startOfflineGuard() {
  const counts = { requests: 0, runtimeConfiguration: 0 };
  const count = (destination) => {
    counts.requests++;
    // This host serves Microsoft Edge's runtime configuration. Keep it visible in the
    // shipping-default observation. The instrumented league test requires zero of either.
    if (URL.canParse(destination) && new URL(destination).hostname === 'config.edge.skype.com') {
      counts.runtimeConfiguration++;
    }
  };
  const server = http.createServer((request, response) => {
    count(request.url);
    response.writeHead(503, { Connection: 'close' }).end();
  });
  server.on('connect', (request, socket) => {
    count('https://' + request.url);
    socket.end('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n');
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => resolve(undefined));
  });
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('Expected a loopback TCP address.');
  return {
    port: address.port,
    close: async () => {
      await new Promise((resolve, reject) => {
        server.close((error) => (error ? reject(error) : resolve()));
      });
      return counts;
    },
  };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const guard = await startOfflineGuard();
  console.log(guard.port);
  // The parent closes its pipe after the last test, and Windows closes it if
  // the harness exits unexpectedly. Neither path leaves a listener behind.
  process.stdin.resume();
  process.stdin.once('end', async () => console.log(JSON.stringify(await guard.close())));
}
