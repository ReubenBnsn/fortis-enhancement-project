# Fortis Desktop setup script (Windows)"
# Usage:  right-click -> Run with PowerShell, or: from this folder, run "powershell -ExecutionPolicy Bypass -File setup.ps1"
$ErrorActionPreference = "Stop"

function Invoke-Native {
    param([scriptblock]$Command)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { & $Command } finally { $ErrorActionPreference = $prev }
}

function Test-LlamaGpuBackend {
    # Attempt to initialize the backend without loading a full model, so the 0xc000001d error can be caught before the app starts.
    $testCmd = "import llama_cpp; llama_cpp.llama_backend_init()"
    Invoke-Native { & $venvPy -c "$testCmd" 2>&1 } | Out-Null
    return ($LASTEXITCODE -eq 0)
}

Write-Host ""
Write-Host "  Fortis - Cybersecurity Advisor : setup" -ForegroundColor Cyan
Write-Host "  ----------------------------------------" -ForegroundColor DarkGray

# 1. Python check (that a version above 3.10 is available)
$py = $null
foreach ($c in @("python", "py")) {
    try {
        $v = & $c --version 2>$null
        if ($v -match "Python 3\.(1[0-4]|[0-9])") { $py = $c; break } #TODO this allows 3.9 - is 3.9 okay? check details in readme etc.
    } catch {}
}
if (-not $py) {
    Write-Host ""
    Write-Host "  [X] Python 3.10+ not found." -ForegroundColor Red
    Write-Host "      Install it from https://www.python.org/downloads/" -ForegroundColor Yellow
    Write-Host "      IMPORTANT: tick 'Add python.exe to PATH' in the installer." -ForegroundColor Yellow
    Read-Host "  Press Enter to exit"
    exit 1
}
Write-Host "  [ok] $(& $py --version)"

# 2. Virtual environment (venv) creation
Set-Location $PSScriptRoot
if (-not (Test-Path ".venv\Scripts\python.exe")) {
    Write-Host "  [..] Creating virtual environment (one-time)..."
    & $py -m venv .venv
    if ($LASTEXITCODE -ne 0) { Write-Host "  [X] venv creation failed" -ForegroundColor Red; Read-Host "  Press Enter to exit"; exit 1 }
} else {
    Write-Host "  [ok] Virtual environment exists"
}
$venvPy = ".\.venv\Scripts\python.exe"

# 3. GPU Detection
$hasNvidia = $false
try {
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($smi) { 
        & nvidia-smi -L | Out-Null
        
        if ($LASTEXITCODE -eq 0) { 
            $hasNvidia = $true  
            Write-Host "  [ok] NVIDIA GPU detected"       
        }
    }
} catch {
    Write-Host "  [X] NVIDIA GPU detection failed"
}

if (-not $hasNvidia) {
    Write-Host "  [..] No NVIDIA GPU detected - CPU backend will be used instead"
}

# if ($LASTEXITCODE -ne 0) {
#     try {
#         $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
#         if ($smi) { & nvidia-smi -L | Out-Null; if ($LASTEXITCODE -eq 0) { $hasNvidia = $true } }
#     } catch {}
# }

    # This detect the current CUDA version from 'nvidia-smi' output
if ($hasNvidia) {

    $llamaCudaVersion = "124" # This sets the default llama version (to the previous hardcoded version 12.4)
    $torchCudaVersion = "122" # This sets the default torch version (to a working hardcoded version 12.2)


    # if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    #     $smiOut = & nvidia-smi | Out-String

    #     if ($smiOut -match "CUDA Version: (\d+)\.(\d+)") {
    #         $majorVersion = $matches[1]
    #         $minorVersion = $matches[2]
    #         $llamaCudaVersion = "${majorVersion}${minorVersion}" # full version, e.g. 121 or 126
    #     }

        # Write-Host "  [..] Installing CUDA-enabled PyTorch for accelerated GPU operations..."
        # This uses the detected $llamaCudaVersion (12.4 by default) to pick the torch index
        $torchIndex = "https://download.pytorch.org/whl/cu${torchCudaVersion}"
        & $venvPy -m pip install --disable-pip-version-check --quiet torch --extra-index-url $torchIndex
    # }
}

# 4. dependencies (skipped when already present)
$probe = Invoke-Native { & $venvPy -c "import fastapi, chromadb, fitz, docx, pptx, openpyxl, reportlab, huggingface_hub, uvicorn, multipart, rank_bm25, matplotlib, webview, pytest" 2>$null }
if ($LASTEXITCODE -ne 0) {
    Write-Host "  [..] Installing dependencies (first run only, ~5 min)..."
    
    if ($hasNvidia) {
        & $venvPy -m pip install --disable-pip-version-check --extra-index-url $torchIndex -r requirements-dev.txt 2>&1
    } else {
        & $venvPy -m pip install --disable-pip-version-check -r requirements-dev.txt 2>&1
    }
    if ($LASTEXITCODE -ne 0) { 
        Write-Host "  [X] Dependency install failed - check internet connection" -ForegroundColor Red; Read-Host "  Press Enter to exit"; exit 1 
    }
    Write-Host "  [ok] Dependencies installed"
} else {
    Write-Host "  [ok] Dependencies present"
}

# 5. llama-cpp-python: uses a prebuilt CUDA wheel if an NVIDIA GPU is present, else uses the prebuilt CPU wheel (only attempts to build from source as a last resort as this needs MSVC/CMake which cannot be assumed)
$marker = Join-Path $PSScriptRoot ".llama-cuda-ok"
Write-Host "  [..] Installing the local AI engine (llama.cpp, ~200 MB)..."
$ok = $false

if ($hasNvidia) {
    $cudaUrl = "https://abetlen.github.io/llama-cpp-python/whl/cu${llamaCudaVersion}"

    Write-Host "       NVIDIA GPU detected - trying the CUDA wheel first..."
    & $venvPy -m pip install --disable-pip-version-check --quiet --force-reinstall --only-binary :all: llama-cpp-python --extra-index-url $cudaUrl 2>&1
        # TODO - remove --force-reinstall and add proper check logic later

    if (Test-LlamaGpuBackend) { 
        $ok = $true 
        New-Item -ItemType File -Path $marker -Force | Out-Null
        Write-Host "  [ok] Engine installed (GPU-accelerated)"
    } else {
        Write-Host "       CUDA wheel failed to install or import - cleaning up and trying the CPU wheel..."
        Invoke-Native { & $venvPy -m pip uninstall --disable-pip-version-check --yes llama_cpp_python 2>&1 | Out-Null }
        $LASTEXITCODE = 0
    }
}
if (-not $ok) {
    Write-Host "       Trying the prebuilt CPU wheel (llama.cpp CPU index)..."
    & $venvPy -m pip install --disable-pip-version-check --quiet --force-reinstall --only-binary :all: llama-cpp-python --extra-index-url https://abetlen.github.io/llama-cpp-python/whl/cpu 2>&1
    # TODO if any existing version is installed, this may be satisfied (e.g. if a CPU version is installed, but a GPU is available, the GPU may not work
    # TODO - remove --force-reinstall and add proper check logic later

    if ((Test-LlamaGpuBackend)) { 
        $ok = $true
        Write-Host "  [ok] Engine installed (CPU)"
    } else {
        Write-Host "       CPU wheel unavailable - cleaning up and trying PyPI (may build from source)..."
        Invoke-Native { & $venvPy -m pip uninstall --disable-pip-version-check --yes llama_cpp_python 2>&1 | Out-Null }
        $LASTEXITCODE = 0
    }
}
if (-not $ok) {
    $hasMsvc = $false
    try {
        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
        if (Test-Path $vswhere) {
            $vs = Invoke-Native { & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null }
            if ($vs) { $hasMsvc = $true }
        }
        if (-not $hasMsvc -and (Get-Command cl.exe -ErrorAction SilentlyContinue)) { $hasMsvc = $true }
    } catch {}
    if ($hasMsvc) {
        Write-Host "       No prebuilt wheel - compiling from source with the detected MSVC toolchain (needs CMake+nmake)..."
        & $venvPy -m pip install --disable-pip-version-check --quiet llama-cpp-python 2>&1
        if ((Test-LlamaGpuBackend)) { $ok = $true }
    }
    if ($ok) {
        Write-Host "  [ok] Engine installed (CPU, built from source)"
    } else {
        Write-Host "  [X] No prebuilt llama-cpp-python wheel for $(& $py --version) on this system." -ForegroundColor Red
        Write-Host "      Options:" -ForegroundColor Yellow
        Write-Host "        1. Install Python 3.13 (has prebuilt wheels) and rerun setup." -ForegroundColor Yellow
        Write-Host "        2. Install Visual Studio Build Tools (Desktop development with C++) and rerun." -ForegroundColor Yellow
        Write-Host "        3. Use the community Windows wheel collection (cp314) from: llama-cpp-wheels on Hugging Face." -ForegroundColor Yellow
        Read-Host "  Press Enter to exit"
        exit 1
    }
} else {
    Write-Host "  [ok] AI engine present"
    if (-not (Test-Path $marker)) { New-Item -ItemType File -Path $marker -Force | Out-Null }
}

    # if (Test-Path "$venvPy") {
    #     Invoke-Native { & $venvPy -m pip uninstall --disable-pip-version-check --yes llama_cpp_python 2>&1 | Out-Null }
    #     $LASTEXITCODE = 0
    # }

# 5. offline self-test (fast, no model download)
Write-Host "  [..] Running offline sanity tests..."
$env:EMBEDDING_BACKEND = "hash-stub"
Invoke-Native { & $venvPy -m pytest desktop\tests\ -q --no-header 2>&1 } | Select-Object -Last 15
if ($LASTEXITCODE -ne 0) {
    Write-Host "  [X] Self-test failed - see output above" -ForegroundColor Red
    Read-Host "  Press Enter to exit"
    exit 1
}
Remove-Item Env:EMBEDDING_BACKEND -ErrorAction SilentlyContinue
Write-Host "  [ok] Self-tests passed"

Write-Host ""
Write-Host "  Setup complete. Starting Fortis..." -ForegroundColor Green
Write-Host "  (First chat message downloads the AI model - about 3.4 GB, one time.)"
Write-Host ""
& $venvPy desktop\app.py
