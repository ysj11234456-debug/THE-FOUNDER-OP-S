import http.server
import os

PORT = 3847
DIR = os.path.dirname(os.path.abspath(__file__))
os.chdir(DIR)

handler = http.server.SimpleHTTPRequestHandler
with http.server.HTTPServer(("", PORT), handler) as httpd:
    print(f"\n{'='*47}")
    print(f"  BizOps Challenge Server LIVE!")
    print(f"  URL: http://localhost:{PORT}")
    print(f"{'='*47}\n")
    httpd.serve_forever()
