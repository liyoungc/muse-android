#!/usr/bin/env bash
# Rebuild scrcpy-server.jar (NetrisTV fork 1.19-ws8) with the Android 17 clipboard fix.
#
# Only ONE class is changed (wrappers/ClipboardManager.java). Instead of rebuilding the
# whole server (which needs the Android SDK), we:
#   1. compile the new ClipboardManager against tiny stubs (javac) and dex it (d8)
#   2. baksmali the original jar's classes.dex
#   3. swap in the new class's smali and assemble it back (smali)
#   4. repack the jar UNCOMPRESSED (a deflated classes.dex -> ClassNotFoundException on device)
#
# Needs: JDK 17+ (set JAVA_HOME or have java/javac on PATH), curl, unzip, zip, shasum.
# Usage: ./build.sh [path/to/original/scrcpy-server.jar]   (output: ./out/scrcpy-server.jar)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ORIG_JAR="${1:-$HERE/scrcpy-server.1.19-ws8.orig.jar}"
ORIG_SHA=752773d862915f3c6f8a14419aa7ea91b8778c16d26eac7bfeb2acd49fe4b17b
WORK="$HERE/work"
OUT="$HERE/out"
JAVA="${JAVA_HOME:+$JAVA_HOME/bin/}java"
JAVAC="${JAVA_HOME:+$JAVA_HOME/bin/}javac"

G=https://dl.google.com/android/maven2
M=https://repo1.maven.org/maven2
TOOLS=(
  "$G/com/android/tools/r8/8.13.25/r8-8.13.25.jar"
  "$G/com/android/tools/smali/smali-baksmali/3.0.7/smali-baksmali-3.0.7.jar"
  "$G/com/android/tools/smali/smali/3.0.7/smali-3.0.7.jar"
  "$G/com/android/tools/smali/smali-dexlib2/3.0.7/smali-dexlib2-3.0.7.jar"
  "$G/com/android/tools/smali/smali-util/3.0.7/smali-util-3.0.7.jar"
  "$M/com/google/guava/guava/32.1.3-jre/guava-32.1.3-jre.jar"
  "$M/com/google/guava/failureaccess/1.0.1/failureaccess-1.0.1.jar"
  "$M/com/beust/jcommander/1.82/jcommander-1.82.jar"
  "$M/org/antlr/antlr-runtime/3.5.3/antlr-runtime-3.5.3.jar"
  "$M/org/antlr/stringtemplate/3.2.1/stringtemplate-3.2.1.jar"
  "$M/antlr/antlr/2.7.7/antlr-2.7.7.jar"
)

[ -f "$ORIG_JAR" ] || { echo "original jar not found: $ORIG_JAR" >&2; exit 1; }
got=$(shasum -a 256 "$ORIG_JAR" | cut -d' ' -f1)
[ "$got" = "$ORIG_SHA" ] || { echo "original jar sha256 mismatch: $got" >&2; exit 1; }

if [ -e "$WORK" ]; then echo "remove $WORK first" >&2; exit 1; fi
mkdir -p "$WORK/tools" "$OUT"
for u in "${TOOLS[@]}"; do (cd "$WORK/tools" && curl -sfLO "$u"); done
SMALI_CP=$(ls "$WORK"/tools/*.jar | grep -v /r8- | tr '\n' ':')

# 1. stubs + compile + dex the new class
S="$WORK/stubs"
mkdir -p "$S/android/content" "$S/android/os" "$S/com/genymobile/scrcpy/wrappers"
cat > "$S/android/content/ClipData.java" <<'EOF'
package android.content;
public class ClipData {
  public static class Item { public CharSequence getText() { return null; } }
  public static ClipData newPlainText(CharSequence label, CharSequence text) { return null; }
  public int getItemCount() { return 0; }
  public Item getItemAt(int i) { return null; }
}
EOF
echo 'package android.content; public interface IOnPrimaryClipChangedListener {}' > "$S/android/content/IOnPrimaryClipChangedListener.java"
echo 'package android.os; public interface IInterface {}' > "$S/android/os/IInterface.java"
echo 'package com.genymobile.scrcpy; public final class Ln { public static void e(String m, Throwable t) {} }' > "$S/com/genymobile/scrcpy/Ln.java"
echo 'package com.genymobile.scrcpy.wrappers; public final class ServiceManager { public static final String PACKAGE_NAME = "com.android.shell"; public static final int USER_ID = 0; }' > "$S/com/genymobile/scrcpy/wrappers/ServiceManager.java"
"$JAVAC" --release 8 -nowarn -d "$WORK/stubclasses" $(find "$S" -name '*.java')
"$JAVAC" --release 8 -cp "$WORK/stubclasses" -d "$WORK/classes" "$HERE/ClipboardManager.java"
mkdir -p "$WORK/newdex"
"$JAVA" -cp "$WORK/tools/r8-8.13.25.jar" com.android.tools.r8.D8 --release --min-api 21 \
  --output "$WORK/newdex" --classpath "$WORK/stubclasses" "$WORK"/classes/com/genymobile/scrcpy/wrappers/*.class
"$JAVA" -cp "$SMALI_CP" com.android.tools.smali.baksmali.Main d "$WORK/newdex/classes.dex" -o "$WORK/newsmali"

# 2-3. disassemble original, swap class, reassemble
mkdir -p "$WORK/orig"
(cd "$WORK/orig" && unzip -q "$ORIG_JAR")
"$JAVA" -cp "$SMALI_CP" com.android.tools.smali.baksmali.Main d "$WORK/orig/classes.dex" -o "$WORK/smali"
cp "$WORK/newsmali/com/genymobile/scrcpy/wrappers/ClipboardManager.smali" \
   "$WORK/smali/com/genymobile/scrcpy/wrappers/ClipboardManager.smali"
mkdir -p "$WORK/jar/META-INF"
"$JAVA" -cp "$SMALI_CP" com.android.tools.smali.smali.Main a --api 21 -o "$WORK/jar/classes.dex" "$WORK/smali"

# 4. repack uncompressed, fixed timestamps
cp "$WORK/orig/AndroidManifest.xml" "$WORK/orig/resources.arsc" "$WORK/jar/"
cp "$WORK/orig/META-INF/MANIFEST.MF" "$WORK/jar/META-INF/"
find "$WORK/jar" -exec touch -t 198001010000 {} +
rm -f "$OUT/scrcpy-server.jar"
(cd "$WORK/jar" && zip -qX0 "$OUT/scrcpy-server.jar" AndroidManifest.xml META-INF/MANIFEST.MF classes.dex resources.arsc)
echo "classes.dex sha256: $(shasum -a 256 "$WORK/jar/classes.dex" | cut -d' ' -f1)"
echo "built: $OUT/scrcpy-server.jar  sha256: $(shasum -a 256 "$OUT/scrcpy-server.jar" | cut -d' ' -f1)"
