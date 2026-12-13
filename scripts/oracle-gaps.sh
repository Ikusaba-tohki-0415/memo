#!/bin/bash
# Finds what an oracle does not judge: mutates the production files it owns, one small change at a time, in a throwaway
# copy of the tree, and lists every mutant its memo-check run still passes. Never touches this checkout.
#
#   scripts/oracle-gaps.sh ID [ID...]                       mutate what the oracles own, judge with memo-check --oracle ID
#   scripts/oracle-gaps.sh --all --file PATH                judge with the whole memo-check instead
#   scripts/oracle-gaps.sh --ref main --all --file PATH     the same against another commit, which needs no oracles
#
#   --file PATH     mutate PATH instead of what the oracles own (repeatable)
#   --ref REF       copy the tree at commit REF instead of this working tree
#   --max N         judge at most N mutants, sampled with --seed (default: all)
#   --seed S        the sample's seed (default 1)
#   --timeout SEC   a mutant whose run takes longer is killed and counted as caught (default 60, or 600 with --all)
#   --keep          keep the copy and print its path
#
# Mutations: < and <=, > and >=, == and !=, && and || swapped; true and false swapped; "+ 1" and "- 1" dropped; an
# if, guard, where or ?: condition, and each clause of it, forced true. A mutant that does not build is not counted.
# One line per survivor, "oracle-gaps: gap FILE:LINE MUTATION", then a summary. Exits 1 when any mutant survives.
set -uo pipefail

# A run takes an hour or more; bash reads a brace group whole, so an edit to this file meanwhile cannot derail it.
{
root="$(cd "$(dirname "$0")/.." && pwd)"
oracles=() files=() ref="" all=false max=0 seed=1 timeout="" keep=false
while (($#)); do
  case "$1" in
    --all) all=true ;;
    --file) files+=("${2#"$root"/}"); shift ;;
    --ref) ref="$2"; shift ;;
    --max) max="$2"; shift ;;
    --seed) seed="$2"; shift ;;
    --timeout) timeout="$2"; shift ;;
    --keep) keep=true ;;
    -*) sed -n '2,/^set /p' "$0" | sed '$d' >&2; exit 2 ;;
    *) oracles+=("$1") ;;
  esac
  shift
done
for file in ${files[@]+"${files[@]}"}; do
  [[ "$file" != /* ]] || { echo "oracle-gaps: --file $file is outside this repository; give a path relative to it" >&2; exit 2; }
done
if ((${#oracles[@]} == 0)) && { ! $all || ((${#files[@]} == 0)); }; then
  echo "oracle-gaps: name an oracle (memo-check --oracle list), or pass --all with --file" >&2
  exit 2
fi
$all && : "${timeout:=600}" || : "${timeout:=60}"

work="$(mktemp -d "${TMPDIR:-/tmp}/oracle-gaps.XXXXXX")"
tree="$work/tree"
if $keep; then echo "oracle-gaps: copy at $tree"; else trap 'rm -rf "$work"' EXIT; fi

commit="$(git -C "$root" rev-parse --verify -q "${ref:-HEAD}^{commit}")" || { echo "oracle-gaps: no commit ${ref:-HEAD}" >&2; exit 2; }
git clone -q --shared --no-checkout "$root" "$tree" && git -C "$tree" checkout -q --detach "$commit" || exit 2
if [[ -z "$ref" ]]; then
  git -C "$root" ls-files -mo --exclude-standard -z | rsync -a --from0 --files-from=- "$root/" "$tree/"
  git -C "$root" ls-files -d -z | (cd "$tree" && xargs -0 rm -f)
fi

build() { swift build --package-path "$tree" --product memo-check < /dev/null > "$work/build.txt" 2>&1; }
# The exit code of a run cut off by the timeout is 142 (SIGALRM).
judge() {
  local id
  if $all; then
    perl -e 'alarm shift; exec @ARGV' "$timeout" "$tree/.build/debug/memo-check" < /dev/null > "$work/run.txt" 2>&1
    return
  fi
  for id in "${oracles[@]}"; do
    perl -e 'alarm shift; exec @ARGV' "$timeout" "$tree/.build/debug/memo-check" --oracle "$id" < /dev/null > "$work/run.txt" 2>&1 || return
  done
}

echo "oracle-gaps: building the unmutated copy of $(git -C "$tree" rev-parse --short HEAD)${ref:+ ($ref)}"
build || { tail -20 "$work/build.txt"; echo "oracle-gaps: the unmutated copy does not build" >&2; exit 2; }
if ((${#files[@]} == 0)); then
  for id in "${oracles[@]}"; do
    owned="$("$tree/.build/debug/memo-check" --oracle list | awk -F'\t' -v id="$id" '$1 == id { print $2 }')"
    [[ -n "$owned" ]] || { echo "oracle-gaps: no oracle $id, or it owns nothing" >&2; exit 2; }
    read -ra more <<< "$owned"
    for file in "${more[@]}"; do
      [[ " ${files[*]-} " == *" $file "* ]] || files+=("$file")
    done
  done
fi
if ! judge; then
  tail -20 "$work/run.txt"
  echo "oracle-gaps: the unmutated copy already fails, so no mutant can be judged" >&2
  exit 2
fi

cat > "$work/mutants.py" << 'EOF'
import random, re, sys

SWAPS = [(" <= ", " < "), (" < ", " <= "), (" >= ", " > "), (" > ", " >= "), (" == ", " != "), (" != ", " == "),
         (" && ", " || "), (" || ", " && ")]
WORDS = [("true", "false"), ("false", "true")]
DROPS = [r" \+ 1(?![\w.])", r" - 1(?![\w.])"]
CONDITION = re.compile(r"^(\s*(?:\}\s*else\s+)?(?:if|guard|while)\s+)(.+?)(\s+else\s*\{.*|\s*\{.*)$")
WHERE = re.compile(r"(\bwhere\s+)(.+?)(:\s*$|:\s)")
TERNARY = re.compile(r"(?<![\w.])([A-Za-z_][\w.]*) \? ")


def code_mask(line):
    """The line with string literals and comments blanked, so mutations land only in code."""
    out, i, quoted = [], 0, False
    while i < len(line):
        c = line[i]
        if quoted:
            out.append(" ")
            if c == "\\":
                out.append(" ")
                i += 1
            elif c == '"':
                quoted = False
        elif c == '"':
            quoted = True
            out.append(" ")
        elif line.startswith("//", i):
            out.extend(" " * (len(line) - i))
            break
        else:
            out.append(c)
        i += 1
    return "".join(out)


def clauses(start, text):
    """Each top-level comma-separated clause of a condition, as (start, end) columns."""
    spans, depth, begin = [], 0, 0
    for i, c in enumerate(text):
        depth += c in "([{"
        depth -= c in ")]}"
        if c == "," and depth == 0:
            spans.append((begin, i))
            begin = i + 1
    spans.append((begin, len(text)))
    found = []
    for a, b in spans:
        while a < b and text[a] == " ":
            a += 1
        found.append((start + a, start + b))
    return found if len(found) > 1 else []


def mutants(path):
    for number, line in enumerate(open(path, encoding="utf-8").read().split("\n"), 1):
        code = code_mask(line)
        if not code.strip():
            continue
        for old, new in SWAPS:
            for m in re.finditer(re.escape(old), code):
                yield number, m.start(), m.end(), new, f"{old.strip()} -> {new.strip()}"
        for old, new in WORDS:
            for m in re.finditer(rf"\b{old}\b", code):
                yield number, m.start(), m.end(), new, f"{old} -> {new}"
        for pattern in DROPS:
            for m in re.finditer(pattern, code):
                yield number, m.start(), m.end(), "", f"drop '{m.group().strip()}'"
        for pattern in (CONDITION, WHERE):
            m = pattern.search(code)
            if not m or m.group(2).strip() == "true":
                continue
            whole = (m.start(2), m.end(2))
            for a, b in [whole] + clauses(*whole[:1], code[whole[0]:whole[1]]):
                yield number, a, b, "true", f"force '{line[a:b].strip()}' true"
        for m in TERNARY.finditer(code):
            if m.group(1) not in ("true", "false"):
                yield number, m.start(1), m.end(1), "true", f"force '{m.group(1)}' true"


if sys.argv[1] == "list":
    limit, seed, paths = int(sys.argv[2]), int(sys.argv[3]), sys.argv[4:]
    found = [(path,) + m for path in paths for m in mutants(path)]
    if 0 < limit < len(found):
        found = sorted(random.Random(seed).sample(found, limit), key=lambda m: (m[0], m[1], m[2]))
    for path, number, a, b, new, label in found:
        print(f"{path}\t{number}\t{a}\t{b}\t{new}\t{label}")
else:
    path, number, a, b, new = sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]), sys.argv[6]
    lines = open(path, encoding="utf-8").read().split("\n")
    lines[number - 1] = lines[number - 1][:a] + new + lines[number - 1][b:]
    open(path, "w", encoding="utf-8").write("\n".join(lines))
EOF

cd "$tree" || exit 2
python3 -I "$work/mutants.py" list "$max" "$seed" "${files[@]}" > "$work/mutants.tsv"
total="$(wc -l < "$work/mutants.tsv" | tr -d ' ')"
echo "oracle-gaps: $total mutants of ${files[*]}, judged by $($all && echo "the whole memo-check" || echo "memo-check --oracle ${oracles[*]}")"
killed=0 survived=0 stillborn=0 timedout=0 index=0
while IFS=$'\t' read -r file line a b new label; do
  index=$((index + 1))
  cp "$file" "$work/pristine"
  python3 -I "$work/mutants.py" apply "$file" "$line" "$a" "$b" "$new"
  if ! build; then
    stillborn=$((stillborn + 1))
    verdict="does not build"
  elif judge; then
    survived=$((survived + 1))
    verdict="survived"
    echo "oracle-gaps: gap $file:$line $label"
  elif (($? == 142)); then
    timedout=$((timedout + 1))
    verdict="caught (timed out)"
  else
    killed=$((killed + 1))
    verdict="caught"
  fi
  echo "  [$index/$total] $file:$line $label: $verdict" >&2
  cp "$work/pristine" "$file"
done < "$work/mutants.tsv"

echo "oracle-gaps: $total mutants, $((killed + timedout)) caught ($timedout by timeout), $survived survived, $stillborn did not build"
exit $((survived > 0))
}
