#!/usr/bin/env python3
"""Build books_manifest.csv: a fixed, duplicate-free list of PG-19 books (about 1 GB after cleaning).

Steps
1. Take every PG-19 training book of 20 KB - 5 MB and shuffle the list with seed 435.
2. Walk the list in that order. Clean each book with prepare_data.clean(); skip it if it is
   not mostly English, an exact copy, or if 10% or more of its text (8-word sequences,
   sampled by hash) already appears in a book kept earlier - or vice versa.
3. Stop when the kept books reach 1,000,000,000 bytes, and write only the kept books.
   Rejected books and the reason are written to rejected_books.csv.
"""
import csv, hashlib, random, re, sys, zlib, collections, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import prepare_data as p

SEED, MIN_B, MAX_B, TARGET, THRESH, SAMPLE = 435, 20_000, 5_000_000, 1_000_000_000, 0.10, 32
WORD = re.compile(r"[a-z]+")

def signature(text):
    w = WORD.findall(text.lower())
    return {h for h in (zlib.crc32(" ".join(w[i:i + 8]).encode()) for i in range(len(w) - 7)) if h % SAMPLE == 0}

def main(listing, metadata, cache, out_manifest, out_rejected):
    rows = []
    for line in open(listing):
        m = re.match(r"\s*(\d+)\s+\S+\s+gs://deepmind-gutenberg/train/(\d+)\.txt", line)
        if m: rows.append((m.group(2), int(m.group(1))))
    meta = {r[0]: r for r in csv.reader(open(metadata, encoding="utf-8")) if len(r) >= 4}
    rows.sort(key=lambda r: int(r[0]))
    random.Random(SEED).shuffle(rows)
    kept, rejected, total = [], [], 0
    inv = collections.defaultdict(set); sigs = {}; hashes = {}
    for book_id, raw_bytes in rows:
        if not (MIN_B <= raw_bytes <= MAX_B):
            continue
        body = p.clean(p.download(book_id, cache))
        if body is None:
            rejected.append((book_id, "not mostly English or empty", "", "")); continue
        digest = hashlib.sha256(body.encode()).hexdigest()
        if digest in hashes:
            rejected.append((book_id, "exact duplicate", hashes[digest], "1.00")); continue
        sig = signature(body)
        shared = collections.Counter(k for h in sig for k in inv[h])
        worst = None
        for other, n in shared.items():
            share = n / max(1, min(len(sig), len(sigs[other])))
            if share >= THRESH and (worst is None or share > worst[1]):
                worst = (other, share)
        if worst:
            rejected.append((book_id, "near duplicate", worst[0], f"{worst[1]:.2f}")); continue
        size = len(body.encode("utf-8"))
        kept.append((book_id, raw_bytes, size)); total += size
        sigs[book_id] = sig; hashes[digest] = book_id
        for h in sig: inv[h].add(book_id)
        if len(kept) % 250 == 0:
            print(f"  kept {len(kept)} books, {total / 1e6:.0f} MB, rejected {len(rejected)}", flush=True)
        if total >= TARGET:
            break
    with open(out_manifest, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f); w.writerow(["order", "book_id", "raw_bytes", "clean_bytes", "title", "publication_year", "gutenberg_url"])
        for i, (b, rb, cb) in enumerate(kept):
            m = meta.get(b, [b, "", "", ""])
            w.writerow([i, b, rb, cb, m[1], m[2], m[3]])
    with open(out_rejected, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f); w.writerow(["book_id", "reason", "matches_book_id", "shared_share"])
        w.writerows(rejected)
    print(f"Kept {len(kept)} books ({total / 1e6:.1f} MB); rejected {len(rejected)}.")

if __name__ == "__main__":
    main(*sys.argv[1:6])
