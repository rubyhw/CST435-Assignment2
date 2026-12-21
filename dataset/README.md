# CST435 Assignment 2 – Dataset (Person 2)

Version 2 (21 Dec 2026). This replaces version 1. Version 1 had some duplicate books and leftover Gutenberg credit lines, so do not use its data.

## What this is
Word-count input data built from **PG-19**, DeepMind's public set of Project Gutenberg books published before 1919 (28,752 books in total; 28,602 in its train split). PG-19 already removes the Gutenberg licence text, and it is released under the Apache 2.0 licence. The books are public domain in the United States.

Every line in these files is real book text from PG-19. No text was written, generated or added by us. We only removed things (see "How the data was cleaned").

| Dataset | Books | Lines | Words | Size | Files |
|---|---|---|---|---|---|
| 125mb | 326 | 2,053,752 | 22,033,631 | 125.1 MB | 16 |
| 250mb | 627 | 4,146,374 | 44,026,227 | 250.3 MB | 16 |
| 500mb | 1,281 | 8,251,878 | 88,099,496 | 500.6 MB | 16 |
| 1gb | 2,513 | 16,453,513 | 176,208,729 | 1,000.9 MB | 16 |

The datasets are **nested**: each one is the first N books of the same fixed list, so 250mb contains all of 125mb, and so on.

## Files in this package
| File | Purpose |
|---|---|
| `prepare_data.py` | Downloads, cleans and splits the data. Standard Python only, no installs. |
| `books_manifest.csv` | The fixed list of 2,513 books, in order, with title, year and Gutenberg link. All 2,513 are used. |
| `rejected_books.csv` | The 41 books left out, and why (38 near-duplicates, 3 not English). |
| `build_manifest.py` | How the book list was chosen (only needed to check our method, not to run the project). |
| `stats.csv` | Book, line, word and byte counts for each dataset. |
| `SHA256SUMS` | Checksums of all 64 data files, used to check every copy is identical. |
| `sample_10mb.txt` | A small cleaned sample for P3 to test the code. |
| `reference_top20_125mb.csv` | The correct top-20 words for 125mb, for output validation (P3). |

## Folder layout produced
```
data/
  125mb/part-00.txt ... part-15.txt   (+ books.txt = book IDs used)
  250mb/...
  500mb/...
  1gb/...
  stats.csv  SHA256SUMS  skipped_books.txt
```

## Where these files go in the repository
Put this package in a `dataset/` folder at the top of the repository. Do not put it in `data-local/`: everything in `data-local/` is ignored by git, which is right for the 1.9 GB of generated data, but not for the script and manifest.

## How to create the data (about 3 minutes, 1 GB download)
The script downloads the books straight from Google's public storage, so **nobody needs to upload 1 GB**. The cluster has no shared storage, so **each VM needs its own copy at `/data`**. Whoever runs the cluster (each member uses their own Azure subscription) does this on **both** VMs.

**On each Azure VM:** copy the `dataset/` folder to the VM (`scp -i ~/.ssh/cst435_azure -r dataset azureuser@<VM public IP>:~`), SSH in, then:
```
cd ~/dataset
python3 prepare_data.py --manifest books_manifest.csv --out /data
cd /data && sha256sum -c SHA256SUMS --quiet && echo "ALL OK"
```
`/data` already belongs to `azureuser` (set up by `azure/cloud-init.yaml`), so `sudo` is not needed. The VM public IPs are in `config/nodes.txt`.

**For the single-computer Docker runs** (from the top of the repository):
```
python3 dataset/prepare_data.py --manifest dataset/books_manifest.csv --out data-local
```
`docker/docker-compose.yml` shows `data-local/` as `/data` inside the containers. On Windows, type `python` instead of `python3`.

If `ALL OK` is printed, the files are byte-for-byte identical to everyone else's.

## Tested with the group's Spark setup
Run on 21 Dec 2026 with the repository's `docker/docker-compose.yml` (Spark 4.1.3, 1 master + 2 workers, 1 core and 1 GB each), reading `/data/<size>/part-*.txt` with `sc.textFile`:

| Dataset | Input partitions | Tokens | Different words | Time |
|---|---|---|---|---|
| 125mb | 16 | 22,160,957 | 180,642 | 23 s |
| 1gb | 32 | 176,645,507 | 597,705 | 94 s |

The 125mb top 20 matched `reference_top20_125mb.csv` exactly. No memory errors at 1gb. Times are from a 2-core test machine, not the Azure VMs, so use them only as a rough guide.

## How the lecturer can check the data
1. **See the original books.** Each book is public at `https://storage.googleapis.com/deepmind-gutenberg/train/<book_id>.txt`. The `gutenberg_url` column in `books_manifest.csv` links to the same book on Project Gutenberg.
2. **Rebuild the exact same files.** Run the command above, then `sha256sum -c SHA256SUMS`. Every file should say OK.
3. **See what was left out.** `rejected_books.csv` lists each removed book, the reason, and which kept book it overlaps with.

## Notes for P3 (algorithm)
- Read the files with a pattern such as `/data/125mb/part-*.txt` (the `books.txt` file in each folder is not text data).
- `reference_top20_125mb.csv` was counted with this tokenizer, on lowercased text:
  `re.findall(r"[a-z]+(?:'[a-z]+)*", line.lower())`
  Use the same tokenizer in both the Spark and the plain-Python versions, and the top-20 counts for 125mb should match exactly (22,160,957 tokens, 180,642 different words).
- Plain Python with `collections.Counter` took about 6 s for 125mb on a 2-core cloud machine.

## Notes for P4 (benchmark)
- Every dataset has 16 files. With `sc.textFile`, Spark makes one partition per file up to 500mb, but splits each 1gb file in two (32 partitions), because its files are over 32 MB. That is normal Spark behaviour. Mention it when explaining the results, or pass a fixed number, e.g. `sc.textFile(path, 32)`, so every size uses the same count.
- Plain Python handles about 20 MB/s here, so 1gb takes roughly 50 s. Spark with 1 worker may not beat it on small sizes, because of start-up overhead. That is a finding to discuss, not a bug.
- The Azure B2als_v2 VMs are "burstable": they slow down when their CPU credits run out. Check "CPU Credits Remaining" in the Azure portal before each benchmark run.

## How the books were chosen
1. Took all PG-19 train books between 20 KB and 5 MB, and shuffled them with a fixed seed (435), so anyone gets the same order.
2. Went down the list and kept a book only if it passed all checks:
   - mostly English (at least 97% of its letters are plain A–Z);
   - not an exact copy of a kept book (same SHA-256);
   - not a near-duplicate: it shares less than 10% of its 8-word phrases with any kept book. This removes other editions, single volumes of a book that is already in full, and collections that contain a kept book.
3. Stopped once the kept books reached 1 GB. Result: 2,513 kept, 41 left out.

## How the data was cleaned
1. Removed the `<DW>` placeholder token that PG-19 uses for certain offensive words.
2. Removed everything after a leftover "End of the Project Gutenberg" line.
3. Removed paragraphs that are digitisation notes, not book text: Gutenberg mentions, web links, "Produced by …" credits, Distributed Proofreading and Internet Archive credits, and transcriber's notes.
4. Collapsed repeated spaces and tabs, and removed empty lines.
5. Split each dataset on line boundaries into 16 files of nearly equal size.

## Checks done (all passed)
| Check | Result |
|---|---|
| Near-duplicate books in 1gb (separate pair-by-pair scan, 10% threshold) | 0 pairs |
| Every output line found word-for-word in the original PG-19 files | 16,453,513 of 16,453,513 |
| Raw downloads match Google's stored MD5 (30 random books) | 30 of 30 |
| Gutenberg / URL / proofreading / transcriber text left in 1gb | 0 lines |
| `<DW>` tokens left | 0 |
| Publication years | 1530 to 1918, all before 1919 |
| Two separate builds give identical checksums | Yes |

## Source
J. W. Rae, A. Potapenko, S. M. Jayakumar, C. Hillier and T. P. Lillicrap, "Compressive Transformers for Long-Range Sequence Modelling," arXiv:1911.05507, 2019. Data: gs://deepmind-gutenberg (PG-19), https://github.com/google-deepmind/pg19
