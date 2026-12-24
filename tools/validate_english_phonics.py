"""Check bundled phonics pronunciations against a local CMUdict checkout.

No network requests are made. CMUdict's licence is bundled in the app NOTICE.
"""

import argparse
import json
import re
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cmudict', required=True, type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    course = json.loads((root / 'assets/data/english_phonics.json').read_text())
    dictionary = {}
    for line in args.cmudict.read_text().splitlines():
        parts = line.split('#', 1)[0].split()
        if len(parts) < 2:
            continue
        word = re.sub(r'\(\d+\)$', '', parts[0]).lower()
        phones = [re.sub(r'[012]$', '', phone) for phone in parts[1:]]
        dictionary.setdefault(word, []).append(phones)

    rules = {rule['id']: rule for rule in course['rules']}
    mismatches = []
    words = []
    for lesson in course['lessons']:
        for word in lesson['words']:
            words.append(word['text'])
            phones = [phone for segment in word['segments']
                      for phone in rules[segment]['phones']]
            if phones != word['pronunciation'] or phones not in dictionary.get(word['text'], []):
                mismatches.append({'lesson': lesson['id'], 'word': word['text'],
                                   'segments': phones, 'reference': dictionary.get(word['text'], [])})
    if not words:
        parser.error('Curriculum has no words to validate')
    print(json.dumps({'lessons': len(course['lessons']), 'wordEntries': len(words),
                      'uniqueWords': len(set(words)), 'rules': len(rules),
                      'pronunciationMismatches': mismatches}, ensure_ascii=False, indent=2))
    return 1 if mismatches else 0


if __name__ == '__main__':
    raise SystemExit(main())
