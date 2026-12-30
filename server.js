const http = require('http');
const fs = require('fs');
const path = require('path');

const PORT = 3847;
const DIR = __dirname;

const MIME = {
    '.html': 'text/html',
    '.css': 'text/css',
    '.js': 'application/javascript',
    '.json': 'application/json',
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.svg': 'image/svg+xml',
    '.ico': 'image/x-icon',
};

const server = http.createServer((req, res) => {
    const rawPath = (req.url || '/').split('?')[0];
    let decoded;
    try {
        decoded = decodeURIComponent(rawPath);
    } catch {
        res.writeHead(400);
        res.end('Bad Request');
        return;
    }
    const relPath = (decoded === '/' ? 'index.html' : decoded).replace(/^\/+/, '');
    if (/^(\.env|\.git|data\/|server\/)/i.test(relPath) || /\.(ps1|bak|log)$/i.test(relPath)) {
        res.writeHead(403);
        res.end('Forbidden');
        return;
    }
    const rootPrefix = path.resolve(DIR) + path.sep;
    const filePath = path.resolve(DIR, relPath);
    if (!filePath.startsWith(rootPrefix)) {
        res.writeHead(403);
        res.end('Forbidden');
        return;
    }
    const ext = path.extname(filePath).toLowerCase();
    const contentType = MIME[ext] || 'application/octet-stream';

    fs.readFile(filePath, (err, data) => {
        if (err) {
            res.writeHead(404);
            res.end('Not found');
            return;
        }
        res.writeHead(200, { 'Content-Type': contentType });
        res.end(data);
    });
});

server.listen(PORT, () => {
    console.log(`\n===========================================`);
    console.log(`  BizOps Challenge Server LIVE!`);
    console.log(`  URL: http://localhost:${PORT}`);
    console.log(`===========================================\n`);
});
