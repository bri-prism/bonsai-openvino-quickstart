#!/usr/bin/env bash
# One-command test of a Prism OpenVINO release on an Intel GPU (Linux x64).
# Downloads the release wheels, creates a Python 3.12 virtual environment, downloads a Ternary Bonsai GGUF, runs
# OpenVINO GenAI on the GPU with greedy decoding on fixed prompts, and writes a report to paste back.
#
#   bash run.sh                       # Ternary Bonsai 2.5 27B PQ2_0 on GPU
#   MODEL=2-4B-PQ2_0 DEVICE=GPU.1 bash run.sh
#
# Needs: Python 3.12, curl, sha256sum, the Intel GPU compute runtime (intel-opencl-icd / level-zero), and gh logged
# in only if you point REPO at a private repository.
set -euo pipefail
MODEL="${MODEL:-2.5-27B-PQ2_0}"
DEVICE="${DEVICE:-GPU}"
TAG="${TAG:-latest}"
REPO="${REPO:-bri-prism/bonsai-openvino-quickstart}"
MAX_NEW_TOKENS="${MAX_NEW_TOKENS:-256}"
DIR="${DIR:-$(cd "$(dirname "$0")" && pwd)/work}"

case "$MODEL" in
  2.5-27B-PQ2_0) HF=prism-ml/Ternary-Bonsai-2.5-27B-gguf; FILE=Ternary-Bonsai-2.5-27B-PQ2_0.gguf; SHA=103a11c94324029d8bae3f8152f30bba414730064cfb77438f8589db72e1aa85 ;;
  2-27B-PQ2_0)   HF=prism-ml/Ternary-Bonsai-2-27B-gguf;   FILE=Ternary-Bonsai-2-27B-PQ2_0.gguf;   SHA=3907dc1658db1f78a9826bf8d5bcb8dc65db0d466388937af57f2294fae62ec1 ;;
  2-9B-PQ2_0)    HF=prism-ml/Ternary-Bonsai-2-9B-gguf;    FILE=Ternary-Bonsai-2-9B-PQ2_0.gguf;    SHA=7a89ab48f5038c704480f60781f9b8d4035351f5f6beb7d11fad80001fde23f9 ;;
  2-4B-PQ2_0)    HF=prism-ml/Ternary-Bonsai-2-4B-gguf;    FILE=Ternary-Bonsai-2-4B-PQ2_0.gguf;    SHA=d406b1e912c0d2a4c124ad10bf38a76ae662fdc4d24b176451403dc7b7f30409 ;;
  *) echo "unknown MODEL $MODEL"; exit 1 ;;
esac
mkdir -p "$DIR/models" "$DIR/results" "$DIR/wheels"
STAMP=$(date +%Y%m%d-%H%M%S); REPORT="$DIR/results/report-$STAMP.md"
say() { echo "$*" | tee -a "$REPORT"; }

# 1. release wheels (Linux ones only)
if command -v gh > /dev/null && gh auth status > /dev/null 2>&1; then
  [ "$TAG" = latest ] && TAG=$(gh release list -R "$REPO" --limit 30 --json tagName --jq '.[].tagName' | grep -E '^prism-ov-2.*-linux$' | head -n 1 || true)  # newest Linux Bonsai release; skips Windows, GLM and tool releases
  [ -n "$TAG" ] || { echo "no Linux release found in $REPO"; exit 1; }
  ls "$DIR"/wheels/*linux*.whl > /dev/null 2>&1 || gh release download "$TAG" -R "$REPO" -p '*linux*.whl' -p SHA256SUMS -p MANIFEST.txt -D "$DIR/wheels" --clobber
else
  if [ "$TAG" = latest ]; then
    # Windows and Linux are separate releases: take the newest Linux one, not GitHub's "latest"
    curl -fsSL -A prism-ov-quickstart "https://api.github.com/repos/$REPO/releases?per_page=30" | python3 -c '
import json, sys
rels = [r for r in json.load(sys.stdin) if r["tag_name"].startswith("prism-ov-2") and r["tag_name"].endswith("-linux")]
if not rels: sys.exit("no Linux release found")
json.dump(rels[0], sys.stdout)' > "$DIR/release.json"
  else
    curl -fsSL -A prism-ov-quickstart "https://api.github.com/repos/$REPO/releases/tags/$TAG" > "$DIR/release.json"
  fi
  TAG=$(python3 -c "import json;print(json.load(open('$DIR/release.json'))['tag_name'])")
  python3 - "$DIR/release.json" "$DIR/wheels" <<'PY'
import json, os, sys, urllib.request
for a in json.load(open(sys.argv[1]))["assets"]:
    n = a["name"]
    if ("linux" in n and n.endswith(".whl")) or n in ("SHA256SUMS", "MANIFEST.txt"):
        d = os.path.join(sys.argv[2], n)
        if not os.path.exists(d):
            urllib.request.urlretrieve(a["browser_download_url"], d)
PY
fi
ls "$DIR"/wheels/*linux*.whl > /dev/null 2>&1 || { echo "release $TAG has no Linux wheels (build it with linux-build, then re-run release)"; exit 1; }
(cd "$DIR/wheels" && grep -E 'linux.*\.whl$' SHA256SUMS | sha256sum -c --quiet -)   # only the wheels are downloaded

# 2. Python 3.12 environment
PY=$(command -v python3.12 || (command -v uv > /dev/null && uv python find 3.12 2> /dev/null) || true)
[ -n "$PY" ] || { python3 -c 'import sys; sys.exit(sys.version_info[:2] != (3, 12))' && PY=$(command -v python3); }
[ -n "$PY" ] || { echo "Python 3.12 not found"; exit 1; }
VENV="$DIR/venv-$TAG"
if [ ! -x "$VENV/bin/python" ]; then
  # Ubuntu without python3.12-venv has no ensurepip, so plain venv fails; fall back to uv or virtualenv (user-level)
  if ! "$PY" -m venv "$VENV" 2> /dev/null; then
    rm -rf "$VENV"
    if command -v uv > /dev/null; then uv venv -q --seed --python "$PY" "$VENV"
    elif "$PY" -m virtualenv --version > /dev/null 2>&1; then "$PY" -m virtualenv -q "$VENV"
    else echo "cannot create a Python 3.12 virtual environment: install python3.12-venv (apt) or uv (https://docs.astral.sh/uv/)"; exit 1; fi
  fi
  "$VENV/bin/python" -m pip install -q --upgrade pip
  "$VENV/bin/python" -m pip install -q "$DIR"/wheels/*linux*.whl
fi

# 3. model
GGUF="$DIR/models/$FILE"
if [ ! -f "$GGUF" ] || ! echo "$SHA  $GGUF" | sha256sum -c --quiet - 2> /dev/null; then
  echo "downloading $FILE"; curl -fsSL --retry 8 --retry-delay 5 --retry-all-errors -C - -o "$GGUF.part" "https://huggingface.co/$HF/resolve/main/$FILE"
  echo "$SHA  $GGUF.part" | sha256sum -c --quiet - || { rm -f "$GGUF.part"; echo "sha256 mismatch for $FILE"; exit 1; }
  mv "$GGUF.part" "$GGUF"
fi

# 4. system
say "# Prism OpenVINO on Intel: $MODEL"
say ""
say "- release: $TAG ($REPO)"
say "- model: $FILE (sha256 ${SHA:0:12}...)"
say "- GPU: $(lspci 2>/dev/null | grep -i -m1 -E 'vga|display' | cut -d: -f3- | xargs || echo unknown); device $DEVICE"
say "- CPU: $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | xargs), RAM $(free -g | awk '/Mem:/{print $2}') GB, $(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r)"
say ""

# 5. GenAI run
cat > "$DIR/bench.py" <<'PY'
import json, sys, time
import openvino as ov, openvino_genai as og
gguf, device, n_new, out = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
core = ov.Core()
info = {"openvino": ov.get_version(), "genai": getattr(og, "__version__", "?"),
        "devices": {d: core.get_property(d, "FULL_DEVICE_NAME") for d in core.available_devices}}
t0 = time.time()
pipe = og.LLMPipeline(gguf, device, GGUF_READER="FRONTEND")  # the legacy GGUF reader cannot read these models
info["load_s"] = round(time.time() - t0, 1)
cfg = og.GenerationConfig(); cfg.max_new_tokens = n_new; cfg.do_sample = False
prompts = ["Write a Python function that parses an ISO 8601 date string and returns a datetime, with tests.",
           "Explain how a hash map handles collisions, with a short example.",
           "List the HTTP status codes a REST API should return for common errors, one line each.",
           "Plan a three-day trip to Kyoto for someone who likes food and temples."]
pipe.generate("Hello", og.GenerationConfig(max_new_tokens=8))  # warm-up, not recorded
rows = []
for p in prompts:
    r = pipe.generate([p], cfg)
    m = r.perf_metrics
    rows.append({"tokens": m.get_num_generated_tokens(), "ttft_ms": m.get_ttft().mean, "tpot_ms": m.get_tpot().mean,
                 "tok_s": m.get_throughput().mean, "text": r.texts[0][:200]})
info["rows"] = rows
json.dump(info, open(out, "w"), indent=1)
PY
JSON="$DIR/results/genai-$STAMP.json"
if ! "$VENV/bin/python" "$DIR/bench.py" "$GGUF" "$DEVICE" "$MAX_NEW_TOKENS" "$JSON" 2> "$DIR/results/genai-$STAMP.err"; then
  say "GenAI run FAILED; see results/genai-$STAMP.err"; exit 1
fi
python3 - "$JSON" <<'PY' | tee -a "$REPORT"
import json, sys
r = json.load(open(sys.argv[1]))
print(f"- OpenVINO {r['openvino']}, GenAI {r['genai']}, model load {r['load_s']} s")
print()
print("| prompt | tokens | TTFT (ms) | time per output token (ms) | tokens/s |")
print("|---|---|---|---|---|")
for i, x in enumerate(r["rows"], 1):
    print(f"| {i} | {x['tokens']} | {x['ttft_ms']:.0f} | {x['tpot_ms']:.1f} | {x['tok_s']:.1f} |")
PY
echo ""
echo "Report written to $REPORT. Paste its contents back to the Prism team."
