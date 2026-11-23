"""Builds paper/words/en.txt, the swipe keyboard's word list: one word per line, most frequent first.

Words: SCOWL (english- and american-words up to size 50, lowercase a-z, 2+ letters) plus its common
contractions. Order: word counts from hermitdave/FrequencyWords en_50k (OpenSubtitles 2018, CC BY-SA 4.0).
Contractions are split into fragments there ("don" + "'t"), so each contraction gets its fragment's count and a
fragment that is also a word ("don", "won") keeps only a small share.

    python3 -I paperkit/swipe_words.py <scowl-2020.12.07 dir> <en_50k.txt> paperkit/paperkit.koplugin/paper/words/en.txt
"""
import os
import re
import sys

SIZE = 40000
NT = {"don": "don't", "didn": "didn't", "doesn": "doesn't", "isn": "isn't", "wasn": "wasn't", "couldn": "couldn't",
      "wouldn": "wouldn't", "shouldn": "shouldn't", "haven": "haven't", "hasn": "hasn't", "aren": "aren't",
      "weren": "weren't", "ain": "ain't"}
# Clitic groups: the clitic's count shared by the first word's counts ('s halved: it is also the possessive).
GROUPS = {
    "'m": (["i"], 1.0), "'re": (["you", "we", "they"], 1.0),
    "'ll": (["i", "you", "we", "he", "she", "it", "they", "that"], 1.0),
    "'ve": (["i", "you", "we", "they", "could", "would", "should"], 1.0),
    "'d": (["i", "you", "he", "she", "we", "they"], 1.0),
    "'s": (["it", "that", "he", "she", "what", "there", "let", "here", "who", "where"], 0.5),
}


def main(scowl, freq, out):
    level = {}
    for lv in (10, 20, 35, 40, 50):
        for kind in ("english-words", "american-words"):
            path = os.path.join(scowl, "final", f"{kind}.{lv}")
            if not os.path.exists(path):
                continue
            for w in open(path, encoding="latin-1"):
                w = w.strip()
                if re.fullmatch(r"[a-z]{2,}", w) and w not in level:
                    level[w] = lv
    count = {}
    for line in open(freq, encoding="utf-8"):
        w, c = line.split()
        count.setdefault(w, int(c))
    for frag, word in NT.items():
        count[word], level[word] = count.get(frag, 0), 10
        if frag in level:
            count[frag] = count.get(frag, 0) // 50
    rest = count["'t"] - sum(count[w] for w in NT.values())
    count["won't"], count["can't"], level["won't"], level["can't"] = count["won"] * 9 // 10, max(0, rest - count["won"]), 10, 10
    count["won"] //= 10
    for clitic, (firsts, share) in GROUPS.items():
        total = sum(count.get(f, 0) for f in firsts)
        for f in firsts:
            word = f + clitic
            count[word], level[word] = int(count[clitic] * share * count.get(f, 0) / total), 10
    words = sorted(level, key=lambda w: (-count.get(w, 0), level[w], w))[:SIZE]
    with open(out, "w") as f:
        f.write("\n".join(words) + "\n")


if __name__ == "__main__":
    main(*sys.argv[1:4])
