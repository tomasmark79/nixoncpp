#!/usr/bin/env bash
# Universal packaging script for all platforms
# Usage: ./package.sh [arch] [build_type] [prefix]

set -e

ARCH="${1:-native}"
BUILD_TYPE="${2:-release}"
INSTALL_PREFIX="${3:-/usr/local}"

# Get script directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

# Resolve project and library names (overridable via env)
get_project_name() {
    local name
    name=$(grep -m1 -E "project\(['\"][^'\"]+['\"]" "$PROJECT_ROOT/meson.build" 2>/dev/null \
        | sed -E "s/.*project\(['\"]([^'\"]+)['\"].*/\1/")
    if [[ -z "${name}" ]]; then
        name="nixoncpp"
    fi
    echo "$name"
}

get_lib_name() {
    local name
    name=$(grep -m1 -E "^lib_name[[:space:]]*=[[:space:]]*['\"][^'\"]+['\"]" "$PROJECT_ROOT/meson.build" 2>/dev/null \
        | sed -E "s/^lib_name[[:space:]]*=[[:space:]]*['\"]([^'\"]+)['\"].*/\1/")
    if [[ -n "${name}" ]]; then
        echo "$name"
        return
    fi
    local project_name
    project_name="$(get_project_name)"
    echo "${project_name}Lib"
}

APP_NAME="${NIXONCPP_APP_NAME:-$(get_project_name)}"
LIB_NAME="${NIXONCPP_LIB_NAME:-$(get_lib_name)}"

replace_tokens_in_file() {
    local file="$1"
    local app_name="$2"
    local lib_name="$3"
    local interp_primary="${4:-}"
    local interp_fallback="${5:-}"

    python3 - <<'PY' "$file" "$app_name" "$lib_name" "$interp_primary" "$interp_fallback"
import sys
from pathlib import Path

path = Path(sys.argv[1])
app = sys.argv[2]
lib = sys.argv[3]
interp_primary = sys.argv[4]
interp_fallback = sys.argv[5]

text = path.read_text(encoding="utf-8")
text = text.replace("__APP_NAME__", app)
text = text.replace("__LIB_NAME__", lib)
text = text.replace("__APP_SHARE__", app)
if interp_primary:
    text = text.replace("__INTERP_PRIMARY__", interp_primary)
if interp_fallback:
    text = text.replace("__INTERP_FALLBACK__", interp_fallback)
path.write_text(text, encoding="utf-8")
PY
}

run_meson_install() {
    local build_dir="$1"
    local destdir="$2"

    if command -v meson >/dev/null 2>&1; then
        meson install -C "$build_dir" --destdir "$destdir" --no-rebuild
    elif command -v nix >/dev/null 2>&1; then
        nix develop "$PROJECT_ROOT/nix" --command meson install -C "$build_dir" --destdir "$destdir" --no-rebuild
    else
        echo "❌ Neither 'meson' nor 'nix' found; cannot run meson install." >&2
        exit 1
    fi
}

get_meson_prefix() {
    local build_dir="$1"
    local options_file="$build_dir/meson-info/intro-buildoptions.json"

    python3 - <<'PY' "$options_file"
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
if not path.is_file():
    print("/usr/local")
    raise SystemExit(0)

options = json.loads(path.read_text(encoding="utf-8"))
for opt in options:
    if opt.get("name") == "prefix" and opt.get("value"):
        print(opt["value"])
        raise SystemExit(0)

print("/usr/local")
PY
}

# Determine build directory and package name based on architecture
case "$ARCH" in
    native|x86_64)
        BUILD_DIR="build/builddir-${BUILD_TYPE}"
        PACKAGE_NAME="${APP_NAME}-x86_64-${BUILD_TYPE}"
        PACKAGE_DIR="build/package-x86_64-${BUILD_TYPE}"
        ARCH_DISPLAY="x86_64 (Native)"
        ;;
    aarch64|arm64)
        BUILD_DIR="build/builddir-aarch64-${BUILD_TYPE}"
        PACKAGE_NAME="${APP_NAME}-aarch64-${BUILD_TYPE}"
        PACKAGE_DIR="build/package-aarch64-${BUILD_TYPE}"
        ARCH_DISPLAY="ARM64 (aarch64)"
        ;;
    windows|win64)
        BUILD_DIR="build/builddir-windows-${BUILD_TYPE}"
        PACKAGE_NAME="${APP_NAME}-windows-${BUILD_TYPE}"
        PACKAGE_DIR="build/package-windows-${BUILD_TYPE}"
        ARCH_DISPLAY="Windows (x86_64)"
        ;;
    wasm|emscripten)
        BUILD_DIR="build/builddir-wasm-${BUILD_TYPE}"
        PACKAGE_NAME="${APP_NAME}-wasm-${BUILD_TYPE}"
        PACKAGE_DIR="build/package-wasm-${BUILD_TYPE}"
        ARCH_DISPLAY="WebAssembly"
        ;;
    *)
        echo "❌ Unknown architecture: $ARCH"
        echo "Usage: $0 [native|aarch64|windows|wasm] [debug|release|debugoptimized|minsize] [prefix]"
        exit 1
        ;;
esac

echo "📦 Creating $ARCH_DISPLAY deployment package..."
echo "   Build directory: $BUILD_DIR"
echo "   Install prefix: $INSTALL_PREFIX"
echo ""

# Check if build exists
if [ ! -f "$BUILD_DIR/${APP_NAME}" ] && [ ! -f "$BUILD_DIR/${APP_NAME}.exe" ] && [ ! -f "$BUILD_DIR/${APP_NAME}.js" ]; then
    echo "❌ Build not found for $ARCH ($BUILD_TYPE). Please run: make build-$ARCH-$BUILD_TYPE"
    exit 1
fi

# Create package directory structure
rm -rf "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR"

echo "📋 Copying files..."

# Platform-specific packaging
case "$ARCH" in
    wasm|emscripten)
        # WebAssembly runtime files
        cp "$BUILD_DIR/${APP_NAME}.js" "$PACKAGE_DIR/"
        cp "$BUILD_DIR/${APP_NAME}.wasm" "$PACKAGE_DIR/"
        if [[ -f "$BUILD_DIR/${APP_NAME}.html" ]]; then
            cp "$BUILD_DIR/${APP_NAME}.html" "$PACKAGE_DIR/"
            echo "   ✓ WebAssembly: ${APP_NAME}.js + .wasm + .html"
        else
            echo "   ✓ WebAssembly: ${APP_NAME}.js + .wasm"
        fi

        # Debug source maps refer to the staged debug-src tree. Keep both
        # artifacts together so the extracted directory is directly deployable.
        case "$BUILD_TYPE" in
            debug|debugoptimized)
                if [[ ! -f "$BUILD_DIR/${APP_NAME}.wasm.map" ]]; then
                    echo "❌ WebAssembly source map not found: $BUILD_DIR/${APP_NAME}.wasm.map" >&2
                    exit 1
                fi
                if [[ ! -d "$BUILD_DIR/debug-src" ]]; then
                    echo "❌ Staged WebAssembly sources not found: $BUILD_DIR/debug-src" >&2
                    exit 1
                fi
                cp "$BUILD_DIR/${APP_NAME}.wasm.map" "$PACKAGE_DIR/"
                cp -R "$BUILD_DIR/debug-src" "$PACKAGE_DIR/"
                echo "   ✓ Debug support: ${APP_NAME}.wasm.map + debug-src/"
                ;;
        esac
        ;;

    *)
        STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nixoncpp-stage.XXXXXX")"
        trap 'rm -rf -- "$STAGE_DIR"' EXIT

        echo "   Using meson install --destdir..."
        run_meson_install "$BUILD_DIR" "$STAGE_DIR"

        MESON_PREFIX="$(get_meson_prefix "$BUILD_DIR")"
        STAGE_ROOT="$STAGE_DIR/${MESON_PREFIX#/}"
        if [[ ! -d "$STAGE_ROOT" ]]; then
            echo "❌ Staged Meson install root not found: $STAGE_ROOT" >&2
            exit 1
        fi

        cp -a "$STAGE_ROOT/." "$PACKAGE_DIR/"
        rm -rf -- "$STAGE_DIR"
        trap - EXIT

        if [[ "$ARCH" == "windows" || "$ARCH" == "win64" ]]; then
            # Copy extra DLL files if present in the build directory and not yet staged
            if ls "$BUILD_DIR"/*.dll 1> /dev/null 2>&1; then
                mkdir -p "$PACKAGE_DIR/bin"
                for dll in "$BUILD_DIR"/*.dll; do
                    dll_name="$(basename "$dll")"
                    if [[ ! -e "$PACKAGE_DIR/bin/$dll_name" ]]; then
                        cp -a "$dll" "$PACKAGE_DIR/bin/"
                    fi
                done
            fi
            echo "   ✓ Staged Windows package via meson install"
        else
            # Fix dynamic linker path for non-Nix ARM64 targets
            if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
                if command -v patchelf &> /dev/null; then
                    echo "   🔧 Patching interpreter path..."
                    patchelf --set-interpreter /lib/ld-linux-aarch64.so.1 "$PACKAGE_DIR/bin/${APP_NAME}" 2>/dev/null || \
                    patchelf --set-interpreter /lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 "$PACKAGE_DIR/bin/${APP_NAME}" 2>/dev/null || \
                    echo "   ⚠️  Could not patch interpreter (may need manual fix on target system)"
                else
                    echo "   ⚠️  patchelf not found; interpreter may still point to /nix/store"
                fi
            fi

            # Fix RPATH to use standard system paths
            if [ -f "$PACKAGE_DIR/lib/lib${LIB_NAME}.so" ] && command -v patchelf &> /dev/null; then
                patchelf --set-rpath "\$ORIGIN/../lib:/usr/local/lib:/usr/lib:/lib" "$PACKAGE_DIR/bin/${APP_NAME}" 2>/dev/null || true
                real_so="$(readlink -f "$PACKAGE_DIR/lib/lib${LIB_NAME}.so")"
                patchelf --set-rpath "\$ORIGIN:/usr/local/lib:/usr/lib:/lib" "$real_so" 2>/dev/null || true
            fi

            echo "   ✓ Staged Unix package via meson install"
        fi
        ;;
esac

# Create installation script for Unix-like systems only (not Windows or WASM)
if [ "$ARCH" != "wasm" ] && [ "$ARCH" != "emscripten" ] && [ "$ARCH" != "windows" ] && [ "$ARCH" != "win64" ]; then
    if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
        INTERP_PRIMARY="/lib/ld-linux-aarch64.so.1"
        INTERP_FALLBACK="/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"
    else
        INTERP_PRIMARY="/lib64/ld-linux-x86-64.so.2"
        INTERP_FALLBACK="/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2"
    fi

    cat > "$PACKAGE_DIR/install.sh" << 'EOF'
#!/usr/bin/env bash
# Installation Script

set -e

INSTALL_PREFIX="${1:-/usr/local}"

echo "🚀 Installing __APP_NAME__ to $INSTALL_PREFIX..."
echo ""

# Check if running as root for system-wide installation
if [ "$INSTALL_PREFIX" = "/usr/local" ] || [ "$INSTALL_PREFIX" = "/usr" ]; then
    if [ "$EUID" -ne 0 ]; then 
        echo "❌ Please run with sudo for system-wide installation:"
        echo "   sudo ./install.sh"
        exit 1
    fi
fi

# Create directories
mkdir -p "$INSTALL_PREFIX"/{bin,lib,share/__APP_SHARE__,include}

# Install files
echo "📋 Installing files..."
cp -v "bin/__APP_NAME__" "$INSTALL_PREFIX/bin/"
if [ -d "lib" ]; then
    for lib_file in lib/lib__LIB_NAME__.so* lib/lib__LIB_NAME__.a; do
        [ -e "$lib_file" ] || [ -L "$lib_file" ] || continue
        cp -av "$lib_file" "$INSTALL_PREFIX/lib/"
    done
    for lib_file in lib/*; do
        [ -e "$lib_file" ] || [ -L "$lib_file" ] || continue
        base="$(basename "$lib_file")"
        case "$base" in
            lib__LIB_NAME__.so*|lib__LIB_NAME__.a|pkgconfig) continue ;;
        esac
        if [ ! -e "$INSTALL_PREFIX/lib/$base" ] && [ ! -L "$INSTALL_PREFIX/lib/$base" ]; then
            cp -av "$lib_file" "$INSTALL_PREFIX/lib/"
        fi
    done
    if [ -d "lib/pkgconfig" ]; then
        mkdir -p "$INSTALL_PREFIX/lib/pkgconfig"
        for pc_file in lib/pkgconfig/*.pc; do
            [ -f "$pc_file" ] || continue
            pc_dst="$INSTALL_PREFIX/lib/pkgconfig/$(basename "$pc_file")"
            cp -v "$pc_file" "$pc_dst"
            sed -i "s|^prefix=.*|prefix=$INSTALL_PREFIX|" "$pc_dst"
        done
    fi
fi
[ -d "include/__LIB_NAME__" ] && cp -rv "include/__LIB_NAME__" "$INSTALL_PREFIX/include/"
[ -d "share/__APP_SHARE__" ] && cp -rv "share/__APP_SHARE__" "$INSTALL_PREFIX/share/"

# Fix interpreter/RPATH if needed (e.g., when built in Nix)
if command -v patchelf &> /dev/null; then
    if [ -f "$INSTALL_PREFIX/bin/__APP_NAME__" ]; then
        if [ -e "__INTERP_PRIMARY__" ]; then
            patchelf --set-interpreter "__INTERP_PRIMARY__" "$INSTALL_PREFIX/bin/__APP_NAME__" 2>/dev/null || true
        elif [ -e "__INTERP_FALLBACK__" ]; then
            patchelf --set-interpreter "__INTERP_FALLBACK__" "$INSTALL_PREFIX/bin/__APP_NAME__" 2>/dev/null || true
        fi
        patchelf --set-rpath '$ORIGIN/../lib:/usr/local/lib:/usr/lib:/lib' "$INSTALL_PREFIX/bin/__APP_NAME__" 2>/dev/null || true
    fi
    if [ -f "$INSTALL_PREFIX/lib/lib__LIB_NAME__.so" ]; then
        patchelf --set-rpath '$ORIGIN:/usr/local/lib:/usr/lib:/lib' "$INSTALL_PREFIX/lib/lib__LIB_NAME__.so" 2>/dev/null || true
    fi
else
    if command -v readelf &> /dev/null && [ -f "$INSTALL_PREFIX/bin/__APP_NAME__" ]; then
        if readelf -l "$INSTALL_PREFIX/bin/__APP_NAME__" | grep -q "/nix/store/"; then
            echo ""
            echo "❌ patchelf not found and binary uses /nix/store interpreter."
            echo "   Install patchelf (e.g., sudo apt install patchelf) and rerun install.sh."
            exit 1
        fi
    fi
fi

# Update library cache (system-wide installations only)
if [ "$EUID" -eq 0 ] && { [ "$INSTALL_PREFIX" = "/usr/local" ] || [ "$INSTALL_PREFIX" = "/usr" ]; } && command -v ldconfig &> /dev/null; then
    echo ""
    echo "📚 Updating library cache..."
    ldconfig || true
fi

echo ""
echo "✅ Installation complete!"
echo ""
echo "Run the application:"
echo "   $INSTALL_PREFIX/bin/__APP_NAME__"
EOF

    chmod +x "$PACKAGE_DIR/install.sh"
    replace_tokens_in_file "$PACKAGE_DIR/install.sh" "$APP_NAME" "$LIB_NAME" "$INTERP_PRIMARY" "$INTERP_FALLBACK"

    # Create uninstall script
    cat > "$PACKAGE_DIR/uninstall.sh" << 'EOF'
#!/usr/bin/env bash
# Uninstallation Script

set -e

INSTALL_PREFIX="${1:-/usr/local}"

echo "🗑️  Uninstalling __APP_NAME__ from $INSTALL_PREFIX..."
echo ""

# Check if running as root for system-wide uninstallation
if [ "$INSTALL_PREFIX" = "/usr/local" ] || [ "$INSTALL_PREFIX" = "/usr" ]; then
    if [ "$EUID" -ne 0 ]; then 
        echo "❌ Please run with sudo for system-wide uninstallation:"
        echo "   sudo ./uninstall.sh"
        exit 1
    fi
fi

# Remove files
echo "📋 Removing files..."
rm -vf "$INSTALL_PREFIX/bin/__APP_NAME__"
rm -vf "$INSTALL_PREFIX/lib/lib__LIB_NAME__.so"*
rm -vf "$INSTALL_PREFIX/lib/lib__LIB_NAME__.a"
rm -vf "$INSTALL_PREFIX/lib/pkgconfig/__LIB_NAME__.pc"
rm -rvf "$INSTALL_PREFIX/include/__LIB_NAME__"
rm -rvf "$INSTALL_PREFIX/share/__APP_SHARE__"

# Update library cache (system-wide installations only)
if [ "$EUID" -eq 0 ] && { [ "$INSTALL_PREFIX" = "/usr/local" ] || [ "$INSTALL_PREFIX" = "/usr" ]; } && command -v ldconfig &> /dev/null; then
    echo ""
    echo "📚 Updating library cache..."
    ldconfig || true
fi

echo ""
echo "✅ Uninstallation complete!"
EOF

    chmod +x "$PACKAGE_DIR/uninstall.sh"
    replace_tokens_in_file "$PACKAGE_DIR/uninstall.sh" "$APP_NAME" "$LIB_NAME"
fi

# Create README
cat > "$PACKAGE_DIR/README.txt" << EOF
${APP_NAME} $ARCH_DISPLAY Package
$(printf '=%.0s' {1..60})

EOF

case "$ARCH" in
    wasm|emscripten)
        cat >> "$PACKAGE_DIR/README.txt" << 'EOF'
Running WebAssembly:
--------------------

With Node.js:
    node __APP_NAME__.js

In a web browser:
    <script src="__APP_NAME__.js"></script>

Notes:
------
- Assets are embedded in the WebAssembly binary
- Requires JavaScript runtime (Node.js or browser)
EOF
        case "$BUILD_TYPE" in
            debug|debugoptimized)
                cat >> "$PACKAGE_DIR/README.txt" << 'EOF'
- Debug builds include the source map and staged C/C++ sources
- Deploy the complete directory so DevTools can resolve debug-src URLs
EOF
                ;;
        esac
        ;;
        
    windows|win64)
        cat >> "$PACKAGE_DIR/README.txt" << 'EOF'
Installation Instructions:
--------------------------

1. Copy the entire directory to your desired location
2. Run bin\__APP_NAME__.exe

Dependencies:
-------------
All required DLL files should be included in the bin/ directory.
If any are missing, they can be obtained from the MinGW toolchain.

Running:
--------
    bin\__APP_NAME__.exe

Or add bin\ to your PATH to run from anywhere:
    __APP_NAME__
EOF
        ;;
        
    *)
        cat >> "$PACKAGE_DIR/README.txt" << 'EOF'
Installation Instructions:
--------------------------

1. System-wide installation (requires root):
   sudo ./install.sh

2. Custom location installation:
   ./install.sh /opt/myapp

3. Manual installation:
    - Copy bin/__APP_NAME__ to /usr/local/bin/
    - Copy lib/lib__LIB_NAME__.so* and bundled lib/*.so* (preserving symlinks, e.g. cp -a) to /usr/local/lib/
    - Copy share/__APP_SHARE__ to /usr/local/share/
    - Run: sudo ldconfig
    - Note: On non-Nix Linux systems, prefer ./install.sh (or run patchelf --set-interpreter
      on bin/__APP_NAME__) so the ELF dynamic linker points to the system loader instead of /nix/store.

File Structure:
---------------
bin/__APP_NAME__                  - Main executable
lib/lib__LIB_NAME__.so*           - Application shared library and SONAME symlinks
lib/lib__LIB_NAME__.a             - Static library (optional)
lib/pkgconfig/__LIB_NAME__.pc     - pkg-config metadata
include/__LIB_NAME__/             - Public library and Utils headers (optional)
share/__APP_SHARE__/assets/       - Application assets

Dependencies:
-------------
Third-party runtime libraries (such as libfmt on native builds) are bundled in lib/.
Cross-compiled builds link libfmt header-only and require no external third-party libraries.
Standard system libraries (libstdc++, libgcc_s, glibc) are pre-installed on Linux systems.

EOF

        if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
            cat >> "$PACKAGE_DIR/README.txt" << 'EOF'
Dynamic linker (interpreter):
- /lib/ld-linux-aarch64.so.1 (standard location)
- Or /lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 (Debian/Ubuntu)

If you get "cannot execute: required file not found", create symlink:
  sudo ln -s /lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 /lib/ld-linux-aarch64.so.1

EOF
        fi

        cat >> "$PACKAGE_DIR/README.txt" << 'EOF'
To check what dependencies are needed:
    ldd bin/__APP_NAME__

If libraries are missing (shown as "not found"), install them using your
package manager as described in the Dependencies section above.

Running:
--------
After installation (recommended on non-Nix Linux, as install.sh patches the ELF loader):
    __APP_NAME__

Or directly from this directory (on systems with matching ELF loader):
    LD_LIBRARY_PATH=./lib ./bin/__APP_NAME__

Uninstallation:
---------------
  sudo ./uninstall.sh
EOF
        ;;
esac

replace_tokens_in_file "$PACKAGE_DIR/README.txt" "$APP_NAME" "$LIB_NAME"

# Create tarball
echo ""
echo "📦 Creating tarball..."
tar -czf "build/$PACKAGE_NAME.tar.gz" -C build "$(basename "$PACKAGE_DIR")"

echo ""
echo "✅ Package created successfully!"
echo ""
echo "Package contents:"
echo "   Directory: $PACKAGE_DIR/"
echo "   Tarball: build/$PACKAGE_NAME.tar.gz"
echo ""

PACKAGE_BASENAME="$(basename "$PACKAGE_DIR")"

case "$ARCH" in
    wasm|emscripten)
        echo "To use WebAssembly package:"
        echo "   node $PACKAGE_DIR/${APP_NAME}.js"
        echo "   or deploy the complete $PACKAGE_DIR directory to a web server"
        ;;
    windows|win64)
        echo "To deploy on Windows:"
        echo "   1. Extract: tar -xzf build/$PACKAGE_NAME.tar.gz"
        echo "   2. Copy $PACKAGE_BASENAME to Windows machine"
        printf '%s\n' "   3. Run: $PACKAGE_BASENAME\\bin\\${APP_NAME}.exe"
        ;;
    *)
        echo "To deploy on $ARCH_DISPLAY device:"
        echo "   1. Transfer: scp build/$PACKAGE_NAME.tar.gz user@device:~/"
        echo "   2. Extract: tar -xzf $PACKAGE_NAME.tar.gz"
        echo "   3. Install: cd $PACKAGE_BASENAME && sudo ./install.sh"
        ;;
esac

echo ""
echo "Package structure:"
tree "$PACKAGE_DIR" 2>/dev/null || find "$PACKAGE_DIR" -print | sed -e "s;$PACKAGE_DIR;.;g;s;[^/]*\/;|____;g;s;____|; |;g"
