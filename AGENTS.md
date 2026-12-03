# Testing a Prism OpenVINO release on Intel GPUs

A Prism OpenVINO release is a Windows x64 and Linux x64 build of OpenVINO and OpenVINO GenAI with the open Bonsai pull requests applied. These add ternary FullyConnected via TernOCL, the Hadamard rotations of the Ternary Bonsai models, and GGUF loading of those models. It is for people at Intel, and their coding agents, who want to run the models on an Intel GPU before the pull requests merge upstream. `MANIFEST.txt` in each release names the exact base commits and pull requests.

## One command

Windows x64, with an Intel Arc or Core Ultra GPU, a current Intel GPU driver and, optionally, Python 3.12: if the script finds none, it downloads a private copy of the python.org build under `work\`, checks it against a pinned SHA-256 and installs nothing system-wide (or pass `-Python <path to python.exe>`). The script finds Python 3.12 from the python.org installer (with or without the `py` launcher), `winget install Python.Python.3.12`, or `uv python install 3.12`; it also needs the Microsoft Visual C++ Redistributable (x64) and says so if it is missing:

```powershell
powershell -ExecutionPolicy Bypass -File run.ps1
```

Linux x64 (Ubuntu 24.04 or another glibc 2.39+ distribution; Linux builds are attached to releases as they become available), with the Intel GPU compute runtime (`intel-opencl-icd`, Level Zero) and Python 3.12:

```sh
bash run.sh
```

Either script:

1. Downloads the latest release's wheels (OpenVINO, OpenVINO GenAI, OpenVINO Tokenizers) and checks them against `SHA256SUMS`.
2. Creates a Python 3.12 virtual environment in `work/` and installs the wheels for your OS there. Nothing is installed system-wide.
3. Downloads a Ternary Bonsai GGUF from Hugging Face and checks its SHA-256.
4. Loads the GGUF with `openvino_genai.LLMPipeline` on the GPU and generates 256 tokens greedily for four fixed prompts.
5. Writes `work/results/report-<time>.md` with time to first token, time per output token and tokens/s. Paste that file back to us.

The scripts download from this repository's [releases](https://github.com/bri-prism/bonsai-openvino-quickstart/releases). No GitHub login is needed; if the GitHub CLI is installed and logged in, the scripts use it instead.

## Options

| Windows | Linux | Default | Meaning |
|---|---|---|---|
| `-Model` | `MODEL=` | `2.5-27B-PQ2_0` | also `2-27B-PQ2_0`, `2-9B-PQ2_0`, `2-4B-PQ2_0` |
| `-Device` | `DEVICE=` | `GPU` | an OpenVINO device name such as `GPU.1` |
| `-Tag` | `TAG=` | `latest` | a release tag such as `prism-ov-20261202-13b8fb5` |
| `-MaxNewTokens` | `MAX_NEW_TOKENS=` | `256` | tokens generated per prompt |

The 27B models need about 8 GB of disk and should have 32 GB of RAM; the 4B model is a quick first check (1.2 GB).

## What to expect

On an Arc B390 laptop (Xe3, 64 GB, driver 32.0.101.8860) with this release: Ternary Bonsai 2.5 27B PQ2_0 decodes at 12.2 tokens/s (load 30 s, first token about 650 ms) and 2 4B PQ2_0 at 70 tokens/s. Other Intel GPUs have not been measured with this release; their numbers are what we most want.

## Reporting

Open an issue on this repository with the report file, and for a failure the `genai-*.err` file from `work/results/`. Include anything you changed: device, model, driver, environment variables.

## For coding agents

- Run `run.ps1` as written first; keep that run as the baseline and change one thing at a time.
- Keep downloads inside `work/`. Check free disk before downloading a 27B model.
- Do not install these wheels into a system Python; use the script's virtual environment.
- A failure is a result: keep the `.err` file and report it rather than trying flags until something passes.
- Do not post on openvinotoolkit repositories about this build. Report here (issues) or to PrismML.

Windows and Linux builds are published as separate releases: `run.ps1` picks the newest Windows release and `run.sh` the newest Linux one (tags ending in `-linux`). Linux builds are CI-built and not yet tested on Intel hardware.
