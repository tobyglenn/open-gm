# Finds the Android tools for the build and test scripts. Sourced, not run.
# To point at other places, set ANDROID_HOME, ANDROID_STUDIO or JAVA_HOME, or put them in local.env beside the README (git ignores it).
_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -f "$_root/local.env" ]; then set -a; . "$_root/local.env"; set +a; fi
SDK="${ANDROID_HOME:-}"
for _d in "$_root/../sdk" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
  if [ -z "$SDK" ] && [ -d "$_d/platform-tools" ]; then SDK="$(cd "$_d" && pwd)"; fi
done
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
AS="$STUDIO/Contents"
[ -d "$AS" ] || AS="$STUDIO"  # Linux has no Contents folder
if [ -z "${JAVA_HOME:-}" ]; then JAVA_HOME="$AS/jbr/Contents/Home"; [ -d "$JAVA_HOME" ] || JAVA_HOME="$AS/jbr"; fi
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"
KOTLINC="$AS/plugins/Kotlin/kotlinc/bin/kotlinc"
KOTLIN_STDLIB="$AS/plugins/Kotlin/kotlinc/lib/kotlin-stdlib.jar"
[ -x "$KOTLINC" ] || { echo "Android Studio not found. Set ANDROID_STUDIO to where it is, for example in local.env." >&2; exit 1; }
