# A loopback stand-in for Open-Meteo (docs/design.md sections 7 and 8) as a NixOS module, and the directory it keeps its files in.
{ pkgs }:
let
  port = 8411;
  dir = "/run/ely-weather-stub";
  # Answers a GET of /v1/search with the places it has by that name and any other with the forecast below, with HTTP 500 and the request's path as the reason while the file fail exists in its directory, or with half the reply and no more while the file hang exists; appends each request's path to its file requests.
  stub = pkgs.writers.writePython3 "ely-weather-stub" { flakeIgnore = [ "E501" ]; } ''
    import json
    import os
    import sys
    import time
    import urllib.parse
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    PORT, DIR = int(sys.argv[1]), sys.argv[2]
    REPLY = json.dumps({
        "current": {"time": "2026-12-11T14:30", "temperature_2m": 7.6, "weather_code": 3},
        "daily": {
            "time": ["2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15"],
            "weather_code": [3, 61, 0, 71, 95],
            "temperature_2m_max": [9.4, 8.5, 11, 2.2, 6],
            "temperature_2m_min": [3.5, -0.4, -2.5, -6.6, 1],
        },
    }).encode()
    PLACES = {
        "上海": [
            {"name": "上海", "latitude": 31.22222, "longitude": 121.45806, "country": "中国", "admin1": "上海市", "admin2": "上海市"},
            {"name": "上海", "latitude": 29.32955, "longitude": 121.05804, "country": "中国", "admin1": "浙江", "admin2": "绍兴市"},
        ],
    }


    def places(query):
        found = PLACES.get(urllib.parse.parse_qs(query)["name"][0])
        return json.dumps({"generationtime_ms": 0.1} if found is None else {"results": found}).encode()


    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            with open(os.path.join(DIR, "requests"), "a") as log:
                log.write(self.path + "\n")
            url = urllib.parse.urlsplit(self.path)
            reply = places(url.query) if url.path == "/v1/search" else REPLY
            hang = os.path.join(DIR, "hang")
            if os.path.exists(hang):
                self.send_response(200)
                self.send_header("Content-Length", str(len(reply)))
                self.end_headers()
                self.wfile.write(reply[: len(reply) // 2])
                self.wfile.flush()
                while os.path.exists(hang):
                    time.sleep(0.2)
                return
            failing = os.path.exists(os.path.join(DIR, "fail"))
            body = b'{"error": true, "reason": "stub failure"}' if failing else reply
            self.send_response(*((500, self.path) if failing else (200,)))
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)


    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
  '';
in
{
  inherit dir;
  node = {
    ely.desktop.weather = {
      endpoint = "http://127.0.0.1:${toString port}/v1/forecast";
      placesEndpoint = "http://127.0.0.1:${toString port}/v1/search";
    };
    systemd.services.ely-weather-stub = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${stub} ${toString port} ${dir}";
        RuntimeDirectory = baseNameOf dir;
      };
    };
  };
}
