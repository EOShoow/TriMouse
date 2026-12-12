# 在项目根目录加载，仅影响当前构建进程。
export TMPDIR="$PWD/.build/tmp/" HOME="$PWD/.build/home"
export CFFIXED_USER_HOME="$HOME" CLANG_MODULE_CACHE_PATH="$PWD/.build/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-modules"
mkdir -p "$TMPDIR" "$HOME" "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"
