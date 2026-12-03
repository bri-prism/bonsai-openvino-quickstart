# Ternary Bonsai on Intel GPUs with OpenVINO

Prebuilt OpenVINO and OpenVINO GenAI with the open Bonsai pull requests applied, plus a one-command script that installs them, downloads a Ternary Bonsai model and benchmarks it on your Intel GPU.

Windows:

```powershell
curl.exe -fLO https://github.com/bri-prism/bonsai-openvino-quickstart/releases/latest/download/run.ps1
powershell -ExecutionPolicy Bypass -File run.ps1
```

Linux:

```sh
curl -fLO https://github.com/bri-prism/bonsai-openvino-quickstart/releases/latest/download/run.sh
bash run.sh
```

The full guide, for people and coding agents, is [AGENTS.md](AGENTS.md). Each release lists its exact OpenVINO base and pull requests in `MANIFEST.txt`.

Windows and Linux builds are published as separate releases: `run.ps1` picks the newest Windows release and `run.sh` the newest Linux one (tags ending in `-linux`). Linux builds are CI-built and not yet tested on Intel hardware.
