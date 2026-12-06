#!/usr/bin/env bash
# Checks a Judge0 instance the way Sparx's browser client uses it.
#   ./smoke-test.sh https://judge0.example.com [https://your-sparx-site]
# Exit code is non-zero if anything fails. Needs curl and python3.
set -u

BASE="${1:?usage: $0 <judge0 base url> [sparx site origin]}"
BASE="${BASE%/}"
ORIGIN="${2:-https://example.com}"
status=0

echo "1. reachable"
code=$(curl -s -m 15 -o /dev/null -w '%{http_code}' "$BASE/about")
if [ "$code" = 200 ]; then echo "   ok   GET /about -> 200"; else echo "   FAIL GET /about -> $code"; status=1; fi

echo "2. CORS preflight from $ORIGIN"
hdr=$(curl -s -m 15 -i -X OPTIONS "$BASE/submissions/batch?base64_encoded=false" \
  -H "Origin: $ORIGIN" -H 'Access-Control-Request-Method: POST' \
  -H 'Access-Control-Request-Headers: content-type' | tr -d '\r' | grep -i '^access-control-allow-origin')
if [ -n "$hdr" ]; then echo "   ok   $hdr"; else echo "   FAIL no access-control-allow-origin header"; status=1; fi

echo "3. every language Sparx offers a contest, plus a 20-job burst"
python3 - "$BASE" "$ORIGIN" <<'PY' || status=1
import json, sys, time, urllib.request

base, origin = sys.argv[1], sys.argv[2]

def call(method, path, body=None):
    req = urllib.request.Request(
        base + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Content-Type": "application/json", "Origin": origin})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)

def run_batch(subs, timeout=90):
    created = call("POST", "/submissions/batch?base64_encoded=false", {"submissions": subs})
    tokens = ",".join(c["token"] for c in created)
    deadline = time.time() + timeout
    while time.time() < deadline:
        time.sleep(1)
        res = call("GET", f"/submissions/batch?tokens={tokens}&base64_encoded=false"
                          "&fields=token,status,stdout,stderr,compile_output,time")["submissions"]
        if all(r["status"]["id"] > 2 for r in res):
            return res
    raise TimeoutError("jobs still queued/running after %ds" % timeout)

hello = {
    "python": (71, 'print("ok")'),
    "c++":    (54, '#include <iostream>\nint main(){std::cout<<"ok";}'),
    "java":   (62, 'public class Main { public static void main(String[] a){ System.out.print("ok"); } }'),
    "js":     (63, 'console.log("ok")'),
    "c":      (50, '#include <stdio.h>\nint main(){printf("ok");return 0;}'),
    "dart":   (90, 'void main(){ print("ok"); }'),
}

failed = False
try:
    names = list(hello)
    res = run_batch([{"source_code": src, "language_id": lid, "cpu_time_limit": 2} for lid, src in hello.values()])
    for name, r in zip(names, res):
        good = r["status"]["id"] == 3 and (r["stdout"] or "").strip() == "ok"
        failed |= not good
        detail = "" if good else "  -> %s %s" % (r["status"]["description"], (r["compile_output"] or r["stderr"] or "").strip()[:120])
        print("   %s %-7s%s" % ("ok  " if good else "FAIL", name, detail))

    t0 = time.time()
    burst = run_batch([{"source_code": "print(input())", "language_id": 71, "stdin": str(i),
                        "expected_output": str(i), "cpu_time_limit": 2} for i in range(20)])
    bad = [r for r in burst if r["status"]["id"] != 3]
    failed |= bool(bad)
    print("   %s 20-job burst: %d/20 accepted in %.1fs" % ("ok  " if not bad else "FAIL", 20 - len(bad), time.time() - t0))
except Exception as e:
    print("   FAIL", type(e).__name__, e)
    failed = True
sys.exit(1 if failed else 0)
PY

echo
if [ "$status" = 0 ]; then echo "PASS"; else echo "FAILED — see README.md > Troubleshooting"; fi
exit "$status"
