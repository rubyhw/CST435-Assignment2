#!/usr/bin/env python3
"""Build the CST435 Assignment 2 word-count datasets from PG-19.

PG-19 (DeepMind) is a set of Project Gutenberg books published before 1919,
with the Gutenberg licence text already removed (Apache 2.0 licence).
Source: https://github.com/google-deepmind/pg19
Files:  https://storage.googleapis.com/deepmind-gutenberg/train/<book_id>.txt

What this script does:
  1. Downloads the books listed in books_manifest.csv (fixed list, fixed order).
  2. Cleans each book: removes the "<DW>" placeholder token, trims spaces,
     removes empty lines, keeps only mostly-English (ASCII) books.
  3. Builds 4 nested datasets by size: 125mb, 250mb, 500mb, 1gb
     (each one is the first N books of the list, so a bigger set contains the smaller one).
  4. Splits each dataset into 16 files of about equal size: part-00.txt .. part-15.txt
  5. Writes stats.csv (books, lines, words, bytes per dataset) and SHA256SUMS.

Usage:
  python3 prepare_data.py --manifest books_manifest.csv --out data
  python3 prepare_data.py --manifest books_manifest.csv --out data --cache raw   # keep downloads

Only the Python standard library is used, so it runs on the VMs as they are.
"""
import argparse
import csv
import hashlib
import os
import re
import sys
import time
import urllib.request

BASE_URL = "https://storage.googleapis.com/deepmind-gutenberg/train/{}.txt"
SIZES = [("125mb", 125_000_000), ("250mb", 250_000_000),
         ("500mb", 500_000_000), ("1gb", 1_000_000_000)]
PARTS = 16
MIN_ASCII_LETTER_SHARE = 0.97   # below this, the book is treated as non-English and skipped
DW_TOKEN = re.compile(r"<DW>")
SPACES = re.compile(r"[ \t\f\v\u00a0]+")


def download(book_id, cache_dir):
    """Return the raw bytes of one book (from the cache folder if it is there)."""
    if cache_dir:
        path = os.path.join(cache_dir, f"{book_id}.txt")
        if os.path.exists(path):
            with open(path, "rb") as f:
                return f.read()
    url = BASE_URL.format(book_id)
    for attempt in range(5):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                data = r.read()
            break
        except Exception as e:  # network hiccup: wait and retry
            if attempt == 4:
                raise RuntimeError(f"download failed for {book_id}: {e}")
            time.sleep(2 * (attempt + 1))
    if cache_dir:
        with open(os.path.join(cache_dir, f"{book_id}.txt"), "wb") as f:
            f.write(data)
    return data


# Digitisation notes that are not part of the original books.
END_MARKER = re.compile(r"^\W*end of (the )?project gutenberg", re.I)
BOILERPLATE = re.compile(
    r"project gutenberg|gutenberg\.org|gutenberg\.net|pgdp\.net|distributed proofread"
    r"|internet archive|archive\.org|https?://|www\.|transcriber[\u2019\u02bc']?s?\s+note"
    r"|^\W*(produced by|e-?text prepared by|transcribed from)", re.I)


def clean(raw):
    """Clean one book. Returns the cleaned text, or None if the book is skipped."""
    text = raw.decode("utf-8", errors="replace").replace("\r\n", "\n").replace("\r", "\n")
    text = DW_TOKEN.sub(" ", text)
    paragraphs = re.split(r"\n[ \t]*\n", text)
    for i, para in enumerate(paragraphs):           # cut off "End of the Project Gutenberg ..."
        if END_MARKER.search(para):
            paragraphs = paragraphs[:i]
            break
    lines = []
    for para in paragraphs:
        if BOILERPLATE.search(para):                # credits, URLs, transcriber notes
            continue
        for line in para.split("\n"):
            line = SPACES.sub(" ", line).strip()
            if line:
                lines.append(line)
    if not lines:
        return None
    body = "\n".join(lines) + "\n"
    letters = [c for c in body if c.isalpha()]
    if not letters:
        return None
    ascii_share = sum(1 for c in letters if c.isascii()) / len(letters)
    if ascii_share < MIN_ASCII_LETTER_SHARE:
        return None
    return body


def cut_points(path, length, parts):
    """Byte offsets that split the first `length` bytes of `path` into `parts`
    pieces of about equal size, each cut moved forward to the next line end."""
    cuts = [0]
    with open(path, "rb") as f:
        for i in range(1, parts):
            pos = max(int(round(i * length / parts)), cuts[-1])
            f.seek(pos)
            if pos > 0:
                f.seek(pos - 1)
                if f.read(1) != b"\n":          # not already at a line start
                    f.readline()
            cuts.append(min(f.tell(), length))
    cuts.append(length)
    return cuts


def copy_range(src, dst, start, end, block=1 << 20):
    with open(src, "rb") as f, open(dst, "wb") as out:
        f.seek(start)
        left = end - start
        while left > 0:
            chunk = f.read(min(block, left))
            if not chunk:
                break
            out.write(chunk)
            left -= len(chunk)


def count_lines_words(path, length):
    lines = words = 0
    with open(path, "rb") as f:
        read = 0
        for line in f:
            if read >= length:
                break
            read += len(line)
            lines += 1
            words += len(line.split())
    return lines, words


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--manifest", default="books_manifest.csv")
    ap.add_argument("--out", default="data")
    ap.add_argument("--cache", default="", help="optional folder to keep raw downloads")
    args = ap.parse_args()

    with open(args.manifest, newline="", encoding="utf-8") as f:
        manifest = list(csv.DictReader(f))
    if args.cache:
        os.makedirs(args.cache, exist_ok=True)

    # 1-2. download and clean books in manifest order; append them to one stream file,
    #      so memory use stays small (the VMs have only 4 GB of RAM)
    os.makedirs(args.out, exist_ok=True)
    stream_path = os.path.join(args.out, "_all_clean.tmp")
    largest = SIZES[-1][1]
    kept, skipped, total = [], [], 0          # kept: (book_id, end offset in stream file)
    with open(stream_path, "wb") as stream:
        for n, row in enumerate(manifest, 1):
            book_id = row["book_id"]
            body = clean(download(book_id, args.cache))
            if body is None:
                skipped.append(book_id)
            else:
                data = body.encode("utf-8")
                stream.write(data)
                total += len(data)
                kept.append((book_id, total))
            if n % 200 == 0:
                print(f"  {n} books read, {total / 1e6:.0f} MB kept", flush=True)
            if total >= largest:
                break
    if total < largest:
        sys.exit(f"Not enough text: {total} bytes. Add more books to the manifest.")
    print(f"Kept {len(kept)} books, skipped {len(skipped)} (not mostly English or empty).")

    # 3-4. nested datasets: first N books until each size is reached, then 16 parts each
    stats, checksums = [], []
    for name, target in SIZES:
        count = next(i for i, (_, end) in enumerate(kept, 1) if end >= target)
        length = kept[count - 1][1]
        folder = os.path.join(args.out, name)
        os.makedirs(folder, exist_ok=True)
        cuts = cut_points(stream_path, length, PARTS)
        for i in range(PARTS):
            path = os.path.join(folder, f"part-{i:02d}.txt")
            copy_range(stream_path, path, cuts[i], cuts[i + 1])
            checksums.append((sha256(path), f"{name}/part-{i:02d}.txt"))
        with open(os.path.join(folder, "books.txt"), "w", encoding="utf-8") as f:
            f.write("\n".join(book_id for book_id, _ in kept[:count]) + "\n")
        lines, words = count_lines_words(stream_path, length)
        stats.append({"dataset": name, "books": count, "lines": lines, "words": words,
                      "bytes": length, "files": PARTS})
        print(f"{name}: {count} books, {length / 1e6:.1f} MB", flush=True)
    os.remove(stream_path)

    # 5. stats and checksums
    with open(os.path.join(args.out, "stats.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(stats[0]))
        w.writeheader()
        w.writerows(stats)
    with open(os.path.join(args.out, "SHA256SUMS"), "w", encoding="utf-8") as f:
        for digest, rel in checksums:
            f.write(f"{digest}  {rel}\n")
    with open(os.path.join(args.out, "skipped_books.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(skipped) + ("\n" if skipped else ""))
    print("Done. Check the files with:  cd", args.out, "&& sha256sum -c SHA256SUMS")


if __name__ == "__main__":
    main()
