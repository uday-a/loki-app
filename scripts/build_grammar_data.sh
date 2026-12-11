#!/bin/zsh
# Rebuilds Resources/Grammar (the grammar files Loki.app ships) from
# LanguageTool's English data and Loki's idiom rules. Run only when
# the sources change; the output is committed, so app builds need no Java.
# Needs: brew install languagetool openjdk@17
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LT="$(brew --prefix languagetool)/libexec"
JAVA="$(brew --prefix openjdk@17)/bin/java"
OUT="$ROOT_DIR/Resources/Grammar"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

RULES="$LT/org/languagetool/rules/en"
RES="$LT/org/languagetool/resource/en"
cp "$RULES/grammar.xml" "$RULES/style.xml" "$RULES/det_a.txt" "$RULES/det_an.txt" "$WORK/"
cp "$RES/disambiguation.xml" "$RES/added.txt" "$RES/removed.txt" "$RES/do-not-synthesize.txt" "$WORK/"
cp "$ROOT_DIR/Resources/GrammarSource/idiom-rules.xml" "$ROOT_DIR/Resources/GrammarSource/idiom-phrases.json" "$WORK/"
# The tag and word-form dictionaries, as text (lemma+word+tag lines).
unzip -q -o -j "$LT/libs/english-pos-dict.jar" "org/languagetool/resource/en/english*" -d "$WORK/dict"
for d in english english_synth; do
    "$JAVA" -cp "$LT/libs/*" morfologik.tools.DictDecompile -i "$WORK/dict/$d.dict" -o "$WORK/$d.txt" --overwrite >/dev/null
done
mv "$WORK/english.txt" "$WORK/english-tags.txt"; mv "$WORK/english_synth.txt" "$WORK/english-synth.txt"

swift build --package-path "$ROOT_DIR" --product GrammarDataBuilder -c release
"$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)/GrammarDataBuilder" "$WORK" "$OUT"
cp "$ROOT_DIR/Resources/GrammarSource/NOTICE" "$OUT/NOTICE"
ls -l "$OUT"
