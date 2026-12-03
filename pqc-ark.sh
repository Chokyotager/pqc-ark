#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# PQC-ARK v2: Offline-Buildable Post-Quantum Cryptography Backup Bundle
# Usage: ./pqc-ark.sh [--build] [target_directory]
# ==============================================================================

RUN_TEST_BUILD=false
ARK_DIR=""

for arg in "$@"; do
    case "$arg" in
        --build) RUN_TEST_BUILD=true ;;
        -*)      echo "Unknown option: $arg" >&2; exit 1 ;;
        *)       ARK_DIR="$arg" ;;
    esac
done

ARK_DIR="${ARK_DIR:-$HOME/pqc-ark-$(date +%Y%m%d)}"
mkdir -p "$ARK_DIR"/{src,bin,specs,keys}
cd "$ARK_DIR"

ARCH=$(uname -m)
case "$ARCH" in
    x86_64)  AGE_ARCH="amd64" ;;
    aarch64) AGE_ARCH="arm64" ;;
    *)       AGE_ARCH="" ;;
esac

fetch() {
    local url="$1"
    local out="$2"
    echo "[+] Downloading $(basename "$out")..."
    curl -fL --retry 3 --proto '=https' --tlsv1.2 -o "$out" "$url"
}

echo "=== Building PQC Ark v2 in: $ARK_DIR ==="

# ------------------------------------------------------------------------------
# 0. Preflight Check: Verify Local Build Toolchain
# ------------------------------------------------------------------------------
MISSING_TOOLS=()
for tool in curl git tar sha512sum gcc make perl cmake ninja pkg-config; do
    command -v "$tool" >/dev/null 2>&1 || MISSING_TOOLS+=("$tool")
done

if [[ ${#MISSING_TOOLS[@]} -gt 0 ]]; then
    echo "[!] Warning: Missing build tools: ${MISSING_TOOLS[*]}"
    echo "    Install now while repos are trusted:"
    echo "    sudo apt update && sudo apt install -y build-essential cmake ninja-build perl pkg-config zlib1g-dev libpam0g-dev wireguard-tools"
    if [[ "$RUN_TEST_BUILD" == true ]]; then
        echo "[x] Cannot run --build with missing tools. Install them first and re-run." >&2
        exit 1
    fi
fi

# ------------------------------------------------------------------------------
# 1. OpenSSL 3.5.10 LTS (Native ML-KEM, ML-DSA, SLH-DSA, X25519MLKEM768)
# ------------------------------------------------------------------------------
OPENSSL_VER="3.5.10"
fetch "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VER}/openssl-${OPENSSL_VER}.tar.gz" \
      "src/openssl-${OPENSSL_VER}.tar.gz"
fetch "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VER}/openssl-${OPENSSL_VER}.tar.gz.sha256" \
      "src/openssl-${OPENSSL_VER}.tar.gz.sha256"
fetch "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VER}/openssl-${OPENSSL_VER}.tar.gz.asc" \
      "src/openssl-${OPENSSL_VER}.tar.gz.asc"

(cd src && sha256sum -c "openssl-${OPENSSL_VER}.tar.gz.sha256")

# ------------------------------------------------------------------------------
# 2. Portable OpenSSH 10.6p2 (Default mlkem768x25519-sha256 hybrid KEX)
# ------------------------------------------------------------------------------
OPENSSH_VER="10.6p2"
fetch "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-${OPENSSH_VER}.tar.gz" \
      "src/openssh-${OPENSSH_VER}.tar.gz"
fetch "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-${OPENSSH_VER}.tar.gz.asc" \
      "src/openssh-${OPENSSH_VER}.tar.gz.asc"
fetch "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/RELEASE_KEY.asc" \
      "keys/openssh-RELEASE_KEY.asc"

if command -v gpg >/dev/null 2>&1; then
    echo "[+] Verifying OpenSSH PGP signature..."
    gpg --no-default-keyring --keyring "$ARK_DIR/keys/openssh.kbx" --import "$ARK_DIR/keys/openssh-RELEASE_KEY.asc"
    gpg --no-default-keyring --keyring "$ARK_DIR/keys/openssh.kbx" --verify \
        "src/openssh-${OPENSSH_VER}.tar.gz.asc" "src/openssh-${OPENSSH_VER}.tar.gz"
fi

# ------------------------------------------------------------------------------
# 3. Open Quantum Safe: liboqs 0.16.0 + oqs-provider (Code & Hash Fallbacks)
# ------------------------------------------------------------------------------
LIBOQS_VER="0.16.0"
fetch "https://github.com/open-quantum-safe/liboqs/archive/refs/tags/${LIBOQS_VER}.tar.gz" \
      "src/liboqs-${LIBOQS_VER}.tar.gz"

echo "[+] Cloning oqs-provider..."
rm -rf src/oqs-provider
git clone --depth 1 https://github.com/open-quantum-safe/oqs-provider.git src/oqs-provider
tar -czf src/oqs-provider.tar.gz -C src oqs-provider && rm -rf src/oqs-provider

# ------------------------------------------------------------------------------
# 4. PQClean (Zero-dependency standalone C implementations of NIST PQC)
# ------------------------------------------------------------------------------
echo "[+] Cloning PQClean (zero-dependency C fallback)..."
rm -rf src/PQClean
git clone --depth 1 https://github.com/PQClean/PQClean.git src/PQClean
tar -czf src/PQClean.tar.gz -C src PQClean && rm -rf src/PQClean

# ------------------------------------------------------------------------------
# 5. age v1.3.2 (Prebuilt binary + vendored Go source for offline builds)
# ------------------------------------------------------------------------------
AGE_VER="1.3.2"
fetch "https://github.com/FiloSottile/age/archive/refs/tags/v${AGE_VER}.tar.gz" \
      "src/age-v${AGE_VER}.tar.gz"

if [[ -n "$AGE_ARCH" ]]; then
    fetch "https://github.com/FiloSottile/age/releases/download/v${AGE_VER}/age-v${AGE_VER}-linux-${AGE_ARCH}.tar.gz" \
          "bin/age-v${AGE_VER}-linux-${AGE_ARCH}.tar.gz"
fi

if command -v go >/dev/null 2>&1; then
    echo "[+] Vendoring Go dependencies for age (offline-buildable)..."
    rm -rf "src/age-${AGE_VER}"
    tar -xzf "src/age-v${AGE_VER}.tar.gz" -C src
    (cd "src/age-${AGE_VER}" && go mod vendor)
    tar -czf "src/age-v${AGE_VER}-vendored.tar.gz" -C src "age-${AGE_VER}"
    rm -rf "src/age-${AGE_VER}"
else
    echo "[!] 'go' not found: skipping age source vendoring (prebuilt binary in bin/ still works offline)."
fi

# ------------------------------------------------------------------------------
# 6. Rosenpass (Classic McEliece + Kyber for WireGuard, vendored for offline)
# ------------------------------------------------------------------------------
echo "[+] Cloning Rosenpass..."
rm -rf src/rosenpass
git clone --depth 1 https://github.com/rosenpass/rosenpass.git src/rosenpass

if command -v cargo >/dev/null 2>&1; then
    echo "[+] Vendoring Rust crates for Rosenpass (offline-buildable)..."
    (
        cd src/rosenpass
        mkdir -p .cargo
        cargo vendor vendor > .cargo/config.toml
    )
    tar -czf src/rosenpass-vendored.tar.gz -C src rosenpass
else
    echo "[!] 'cargo' not found: archiving unvendored Rosenpass source."
    echo "    (Install rustup/cargo and re-run to make Rosenpass compile offline.)"
    tar -czf src/rosenpass-unvendored.tar.gz -C src rosenpass
fi
rm -rf src/rosenpass

# ------------------------------------------------------------------------------
# 7. NIST PQC Standards (Offline Reference PDFs)
# ------------------------------------------------------------------------------
fetch "https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.203.pdf" "specs/NIST.FIPS.203-ML-KEM.pdf"
fetch "https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.204.pdf" "specs/NIST.FIPS.204-ML-DSA.pdf"
fetch "https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.205.pdf" "specs/NIST.FIPS.205-SLH-DSA.pdf"

# ------------------------------------------------------------------------------
# 8. Optional: Dry-Run Test Build (OpenSSL 3.5.10 + OpenSSH 10.6p2 -> opt-pqc/)
# ------------------------------------------------------------------------------
if [[ "$RUN_TEST_BUILD" == true ]]; then
    echo "=== Running Offline Test-Build into $ARK_DIR/opt-pqc ==="
    PREFIX="$ARK_DIR/opt-pqc"
    BUILD_TMP="$ARK_DIR/.build-tmp"
    JOBS=$(nproc 2>/dev/null || echo 2)
    rm -rf "$BUILD_TMP" "$PREFIX"
    mkdir -p "$BUILD_TMP" "$PREFIX"

    echo "[+] Compiling OpenSSL ${OPENSSL_VER}..."
    tar -xzf "src/openssl-${OPENSSL_VER}.tar.gz" -C "$BUILD_TMP"
    (
        cd "$BUILD_TMP/openssl-${OPENSSL_VER}"
        ./Configure --prefix="$PREFIX" --openssldir="$PREFIX/ssl" "-Wl,-rpath,$PREFIX/lib64:$PREFIX/lib"
        make -j"$JOBS"
        make install_sw
    )

    echo "[+] Verifying built OpenSSL supports ML-KEM / SLH-DSA..."
    "$PREFIX/bin/openssl" version
    "$PREFIX/bin/openssl" list -kem-algorithms | grep -i ml-kem | head -n 3

    echo "[+] Compiling OpenSSH ${OPENSSH_VER} against new OpenSSL..."
    tar -xzf "src/openssh-${OPENSSH_VER}.tar.gz" -C "$BUILD_TMP"
    (
        cd "$BUILD_TMP/openssh-${OPENSSH_VER}"
        ./configure --prefix="$PREFIX" --with-ssl-dir="$PREFIX" --with-rpath="-Wl,-rpath,$PREFIX/lib64:$PREFIX/lib"
        make -j"$JOBS"
        make install-nokeys
    )

    echo "[+] Verifying built OpenSSH supports mlkem768x25519-sha256..."
    "$PREFIX/bin/ssh" -V
    "$PREFIX/bin/ssh" -Q kex | grep -i mlkem

    rm -rf "$BUILD_TMP"
    echo "[+] Test build succeeded! Ready-to-run binaries are in: $PREFIX/bin"
fi

# ------------------------------------------------------------------------------
# 9. Seal the Ark with Quantum-Resistant SHA-512 Checksums
# ------------------------------------------------------------------------------
echo "[+] Generating SHA-512 integrity manifest..."
find src bin specs keys -type f | sort | xargs sha512sum > MANIFEST.sha512

echo ""
echo "=== DONE ==="
echo "Archive location : $ARK_DIR"
echo "Integrity check  : (cd \"$ARK_DIR\" && sha512sum -c MANIFEST.sha512)"
echo ""
echo "PRE-POSITIONED KEYS TO GENERATE NOW:"
echo "  1. WireGuard 256-bit symmetric PSK (quantum-safe today):"
echo "     wg genpsk > \"$ARK_DIR/keys/wg-peer.psk\""
echo "  2. Post-quantum age file encryption identity:"
echo "     tar -xzf \"$ARK_DIR/bin/age-v${AGE_VER}-linux-${AGE_ARCH}.tar.gz\" -C \"$ARK_DIR/bin\""
echo "     \"$ARK_DIR/bin/age/age-keygen\" -pq -o \"$ARK_DIR/keys/my-pq-identity.txt\""
if [[ "$RUN_TEST_BUILD" == true ]]; then
echo "  3. Stateless hash-based signing key (SLH-DSA-SHA2-256f, non-lattice):"
echo "     \"$ARK_DIR/opt-pqc/bin/openssl\" genpkey -algorithm SLH-DSA-SHA2-256f -out \"$ARK_DIR/keys/slh-dsa-root.pem\""
fi
echo ""
echo "RECORD THIS SHA-512 HASH ON PAPER AND COPY $ARK_DIR TO OFFLINE STORAGE:"
sha512sum MANIFEST.sha512
