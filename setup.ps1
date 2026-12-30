# Fortis Desktop setup script (Windows)"
# Usage:  right-click -> Run with PowerShell, or: from this folder, run "powershell -ExecutionPolicy Bypass -File setup.ps1"
$ErrorActionPreference = "Stop"

function Invoke-Native {
    param([scriptblock]$Command)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { & $Command } finally { $ErrorActionPreference = $prev }
}

# Checks if llama.cpp can load without error (any build, CPU or GPU)
function Test-LlamaBackend {
    Invoke-Native { & $venvPy -c "import llama_cpp; llama_cpp.llama_backend_init()" 2>&1 } | Out-Host #ensuring error are output
    return ($LASTEXITCODE -eq 0)
}

# Checks if llama.cpp can load AND offload to a GPU, without error (initialises the backend without loading full model)
function Test-LlamaGpuBackend {
    $firstTest = "import llama_cpp, sys; llama_cpp.llama_backend_init(); "
    $secondTest = "sys.exit(0 if llama_cpp.llama_supports_gpu_offload() else 1)"

    Invoke-Native { & $venvPy -c "$firstTest $secondTest" 2>&1 } | Out-Host
    return ($LASTEXITCODE -eq 0)
}

Write-Host ""
Write-Host "  Fortis - Cybersecurity Advisor : setup" -ForegroundColor Cyan
Write-Host "  ----------------------------------------" -ForegroundColor DarkGray


# 1. Python check (that a version above 3.11 is available - required for matplotlib 3.11.2)
$py = $null
foreach ($c in @("python", "py")) {
    try {
        $v = & $c --version 2>$null
        if ($v -match "Python 3\.(1[1-4])\.") { $py = $c; break }
    } catch {}
}
if (-not $py) {
    Write-Host ""
    Write-Host "  [X] Python 3.11+ not found." -ForegroundColor Red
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

    # This detect the current CUDA version from 'nvidia-smi' output
if ($hasNvidia) {

    # This sets a list of most likely functional CUDA wheel versions & a stable pytorch version (TODO - check that a torch version is needed)
    $llamaCudaVersions = @("130","124","122","121") # adding more versions - can add more later?? TODO
    $torchCudaVersion = "122"

    Write-Host "  [..] Installing CUDA-enabled PyTorch for accelerated GPU operations..."
    $torchIndex = "https://download.pytorch.org/whl/cu${torchCudaVersion}"
    & $venvPy -m pip install --disable-pip-version-check --quiet torch --extra-index-url $torchIndex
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

# Creating a temporary constraints file to prevent ResolutionImpossible errors (so pip uses versions compatible with the prebuilt wheels)
$constraintsFile = Join-Path $PSScriptRoot "constraints.txt"
"numpy<2.0.0`ntyping-extensions<4.12.0" | Out-File -FilePath $constraintsFile -Encoding utf8

# 5. llama-cpp-python installation: uses a prebuilt CUDA wheel if an NVIDIA GPU is present, else uses the prebuilt CPU wheel (only attempts to build from source as a last resort as this needs MSVC/CMake which cannot be assumed)
$marker = Join-Path $PSScriptRoot ".llama-cuda-ok"
Remove-Item $marker -Force -ErrorAction SilentlyContinue ## clearing the marker after cuda is confirmed as working.
Write-Host "  [..] Installing the local AI engine (llama.cpp, ~200 MB)..."
$ok = $false

# Step 5A - trying the CUDA Wheel
if ($hasNvidia) {
    Write-Host "       NVIDIA GPU detected..."
    
    foreach ($cudaVersion in $llamaCudaVersions) {
        $cudaUrl = "https://abetlen.github.io/llama-cpp-python/whl/cu${cudaVersion}"
        Write-Host "       Trying CUDA wheel version ${cudaVersion}..."
        
        #TODO is this the best version to pin? Is pinning the right choice when attempting to make it widely accessible.
        Invoke-Native { & $venvPy -m pip install --disable-pip-version-check --quiet --force-reinstall --only-binary :all: llama-cpp-python==0.3.38 -c $constraintsFile --index-url $cudaUrl 2>&1 } #Pinning version and using constraints file
        # TODO - remove --force-reinstall and add proper check logic before install later
        if ($LASTEXITCODE -ne 0) {
            Write-Host "       pip could not install the CUDA version cu${cudaVersion} wheel" -ForegroundColor Yellow # adding logging for if CUDA is incompatible
            continue
        }

        if (Test-LlamaGpuBackend) { 
            $ok = $true 
            New-Item -ItemType File -Path $marker -Force | Out-Null
            Write-Host "  [ok] Engine installed (GPU-accelerated, CUDA version ${cudaVersion})"
            break # Exiting the loop as the CUDA wheel version works

        } else {
            Write-Host "       CUDA ${cudaVersion} wheel failed validation - cleaning up and trying next..."
            Invoke-Native { & $venvPy -m pip uninstall --disable-pip-version-check --yes llama_cpp_python 2>&1 | Out-Null }
        }
    }
}

# Step 5B - trying the CPU wheel (if the GPU was not validated)
if (-not $ok) {
    Write-Host "       Trying the prebuilt CPU wheel..."
    #TODO is this the best version to pin? Is pinning the right choice when attempting to make it widely accessible.
    Invoke-Native { & $venvPy -m pip install --disable-pip-version-check --quiet --force-reinstall --only-binary :all: llama-cpp-python==0.3.38 -c $constraintsFile --index-url https://abetlen.github.io/llama-cpp-python/whl/cpu 2>&1 } #Pinning version and using constraints file
    # TODO if any existing version is installed, this may be satisfied (e.g. if a CPU version is installed, but a GPU is available, the GPU may not work
    # TODO - remove --force-reinstall and add proper check logic later

    if ((Test-LlamaBackend)) { 
        $ok = $true
        Write-Host "  [ok] Engine installed (CPU)"
    } else {
        Write-Host "       CPU wheel unavailable - cleaning up..."
        Invoke-Native { & $venvPy -m pip uninstall --disable-pip-version-check --yes llama_cpp_python 2>&1 | Out-Null }
    }
}

#TODO below may just for troubleshooting, review later.
if (-not $ok) {
    Write-Host "        Unable to use prebuilt wheel." -ForegroundColor Yellow
        Read-Host "  Press Enter to exit"
        exit 1
}

# Step 5C - Builds from source as a last resort (CPU Build)
# TODO - review the following, is a source build something wanted at all?
# if (-not $ok) {
#     $hasMsvc = $false
#     try {
#         $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
#         if (Test-Path $vswhere) {
#             $vs = Invoke-Native { & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null }
#             if ($vs) { $hasMsvc = $true }
#         }
#         if (-not $hasMsvc -and (Get-Command cl.exe -ErrorAction SilentlyContinue)) { $hasMsvc = $true }
#     } catch {}
#     if ($hasMsvc) {
#         Write-Host "       No prebuilt wheel - compiling from source with the detected MSVC toolchain (needs CMake+nmake)..."
#         Invoke-Native {& $venvPy -m pip install --disable-pip-version-check --quiet llama-cpp-python 2>&1 }
#         if ((Test-LlamaBackend)) { $ok = $true }
#     }
#     if ($ok) {
#         Write-Host "  [ok] Engine installed (CPU, built from source)"
#     } else {
#         Write-Host "  [X] No prebuilt llama-cpp-python wheel for $(& $py --version) on this system." -ForegroundColor Red
#         Write-Host "      Options:" -ForegroundColor Yellow
#         Write-Host "        1. Install Python 3.13 (has prebuilt wheels) and rerun setup." -ForegroundColor Yellow
#         Write-Host "        2. Install Visual Studio Build Tools (Desktop development with C++) and rerun." -ForegroundColor Yellow
#         Write-Host "        3. Use the community Windows wheel collection (cp314) from: llama-cpp-wheels on Hugging Face." -ForegroundColor Yellow
#         Read-Host "  Press Enter to exit"
#         exit 1
#     }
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


if (Test-Path $constraintsFile) { Remove-Item $constraintsFile } # clearing costraionts file after it has been used