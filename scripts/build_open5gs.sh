#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
L=$(realpath -- "${1:?Usage: build_open5gs.sh CAMPAIGN [CONDA_PREFIX]}")
C="$ROOT/3rd-party/open5gs-core"
P=${2:-$HOME/miniforge3/envs/5ghoul}
export PATH="$P/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PKG_CONFIG_PATH="$L/mongo-driver-dist/lib/pkgconfig:$P/lib/pkgconfig:$P/share/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/share/pkgconfig"
export PKG_CONFIG=/usr/bin/pkg-config
unset LD_LIBRARY_PATH LD_PRELOAD CPPFLAGS CMAKE_ARGS CMAKE_OPTIONS
export CC="$P/bin/gcc" CXX="$P/bin/g++"
export CFLAGS="-idirafter /usr/include"
export CXXFLAGS="$CFLAGS"
# Preserve build.sh's exact relative rpath, adding the new local dependencies.
export LDFLAGS="-L/usr/lib/x86_64-linux-gnu -Wl,-rpath=\$ORIGIN:\$ORIGIN/../libs/x86_64-linux-gnu -Wl,-rpath,$L/mongo-driver-dist/lib:$P/lib"
cd "$C"
[[ $(git rev-parse HEAD) == 157f611a530e292e40ec50f9d23f0ef5d4fcd6a6 ]] || {
  echo 'Open5GS checkout is not the pinned v2.8.0 commit' >&2; exit 1;
}
CORE_PATCH="$ROOT/3rd-party/open5gs-core.patch"
if ! git apply -R --check "$CORE_PATCH" 2>/dev/null; then
  git apply --check "$CORE_PATCH"
  git apply "$CORE_PATCH"
fi
# Seed the exact wrap revisions explicitly; Meson itself stays nodownload.
# NOTE: libtins is intentionally NOT seeded here. It is satisfied from the
# conda env (libtins 4.5) via PKG_CONFIG_PATH as a system dependency:
# src/upf/meson.build uses dependency('libtins', version: '>=3.4',
# fallback: ['libtins', ...]), so with the .pc present Meson never falls
# back to the subproject. The libtins.wrap file is kept as offline fallback.
for PROJECT in freeDiameter prometheus-client-c usrsctp; do
  WRAP="$C/subprojects/$PROJECT.wrap"
  URL=$(sed -n 's/^url *= *//p' "$WRAP")
  REVISION=$(sed -n 's/^revision *= *//p' "$WRAP")
  DIR="$C/subprojects/$PROJECT"
  if [[ ! -e "$DIR/.git" ]]; then
    git clone --depth 1 --branch "$REVISION" "$URL" "$DIR" >> "$L/open5gs-subprojects-prepare.log" 2>&1
  fi
  [[ $(git -C "$DIR" rev-parse HEAD) == "$(git -C "$DIR" rev-parse "$REVISION^{commit}")" ]] || {
    echo "$PROJECT checkout does not match wrap revision $REVISION" >&2; exit 1;
  }
  printf '%s %s ' "$PROJECT" "$REVISION" >> "$L/open5gs-subprojects-prepare.log"
  git -C "$DIR" rev-parse HEAD >> "$L/open5gs-subprojects-prepare.log"
done
PATCH="$ROOT/patches/freeDiameter-r1.5.0.patch"
if ! git -C "$C/subprojects/freeDiameter" apply -R --check "$PATCH" 2>/dev/null; then
  git -C "$C/subprojects/freeDiameter" apply --check "$PATCH"
  git -C "$C/subprojects/freeDiameter" apply "$PATCH"
fi
# prometheus-client-c's CAS loops pass an _Atomic double as the expected
# pointer, which GCC 14+ rejects (incompatible pointer types); the C11 fix
# is compiler-neutral.
PROM_PATCH="$ROOT/patches/prometheus-client-c-c11-atomic.patch"
if ! git -C "$C/subprojects/prometheus-client-c" apply -R --check "$PROM_PATCH" 2>/dev/null; then
  git -C "$C/subprojects/prometheus-client-c" apply --check "$PROM_PATCH"
  git -C "$C/subprojects/prometheus-client-c" apply "$PROM_PATCH"
fi
ARGS=(meson setup build --wrap-mode=nodownload "--prefix=$C/install")
if [[ -f build/meson-private/coredata.dat ]]; then
  ARGS+=(--reconfigure --clearcache)
fi
{
  printf 'CC=%q CXX=%q CFLAGS=%q CXXFLAGS=%q LDFLAGS=%q PKG_CONFIG=%q PKG_CONFIG_PATH=%q ' "$CC" "$CXX" "$CFLAGS" "$CXXFLAGS" "$LDFLAGS" "$PKG_CONFIG" "$PKG_CONFIG_PATH"
  printf '%q ' "${ARGS[@]}"
  printf '\n'
} > "$L/open5gs-meson-fixed.command"
set +e
/usr/bin/time -f 'elapsed_seconds=%e' -o "$L/open5gs-meson-fixed.time" \
  "${ARGS[@]}" > "$L/open5gs-meson-fixed.log" 2>&1
RC=$?
printf '%s\n' "$RC" > "$L/open5gs-meson-fixed.exit"
set -e
if ((RC)); then cat "$L/open5gs-meson-fixed.log"; exit "$RC"; fi
set +e
/usr/bin/time -f 'elapsed_seconds=%e' -o "$L/open5gs-ninja-fixed.time" \
  ninja -C build -j8 > "$L/open5gs-ninja-fixed.log" 2>&1
RC=$?
printf '%s\n' "$RC" > "$L/open5gs-ninja-fixed.exit"
set -e
if ((RC)); then cat "$L/open5gs-ninja-fixed.log"; exit "$RC"; fi
printf 'Open5GS meson/ninja: 0/0; binary=%s/build/tests/app/5gc\n' "$C"
