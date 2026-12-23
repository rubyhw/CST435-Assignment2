# Word Count Implementation

## 1. Overview

This folder contains the Python baseline (plain Python) and PySpark MapReduce-style implementations for the Word Count algorithm.

- `wordcount_baseline.py`: Sequential implementation using Python's `collections.Counter`. It does not use Spark.
- **[FOCUS]** `wordcount_spark.py`: Distributed implementation using PySpark's MapReduce approach.

Both implementations use the same tokenisation pattern to ensure consistent word-count results.

## 2. MapReduce Algorithm

The PySpark implementation consists of three main stages:

1. **Map:** Reads the `part-*.txt` files, extracts individual words using `flatMap()`, and creates key-value pairs in the format `(word, 1)` using `map()`.
2. **Shuffle:** Brings key-value pairs with the same word together.
3. **Reduce:** Uses `reduceByKey()` to add up the counts of each word.

The implementation uses 32 partitions and caches the word counts because they are used several times. The timer starts only after all workers are ready, so Spark start-up time is not included.

## 3. Before Running

- Run all commands from the project root directory. On Windows, use WSL (Ubuntu).
- Available datasets: `125mb`, `250mb`, `500mb`, `1gb`.
- Pass the dataset **folder** (for example `/data/125mb`), not the file names.

## 4. Run Locally (WSL + Docker)

All containers run on one PC. Docker Desktop must be open, with WSL integration turned on.

### 4.1 Create the dataset (first time only)

```bash
python3 dataset/prepare_data.py --manifest dataset/books_manifest.csv --out data-local
(cd data-local && sha256sum -c SHA256SUMS --quiet && echo "ALL OK")
```

The `data-local/` folder appears as `/data` inside the containers.

### 4.2 Start Spark

Two workers:

```bash
docker compose -f docker/docker-compose.yml up -d --scale spark-worker=2
```

For one worker, use `--scale spark-worker=1`.

### 4.3 Run the PySpark word count

```bash
docker compose -f docker/docker-compose.yml exec -T spark-master \
  /opt/spark/bin/spark-submit \
  --master spark://spark-master:7077 \
  --conf spark.driver.host=spark-master \
  /workspace/jobs/wordcount_spark.py /data/125mb
```

### 4.4 Run the Python baseline

```bash
docker compose -f docker/docker-compose.yml exec -T spark-master \
  python3 /workspace/jobs/wordcount_baseline.py /data/125mb
```

### 4.5 Stop Spark

```bash
docker compose -f docker/docker-compose.yml down
```

## 5. Run on Azure (2 VMs)

The Azure VMs must already be created (see the main `README.md`), and the dataset must be in `/data` on **both** VMs (see `dataset/README.md`).

### 5.1 Start the VMs and Spark

```bash
./azure/vm_power.sh start
./tests/check_network.sh
./cluster/cluster.sh up
```

If the VMs cannot be reached, run `./azure/update_my_ip.sh` and try again.

### 5.2 Run the PySpark word count

Two workers (one on each VM):

```bash
./cluster/cluster.sh workers 2
./cluster/cluster.sh submit jobs/wordcount_spark.py /data/125mb
```

One worker (on `spark-node-2`):

```bash
./cluster/cluster.sh workers 1
./cluster/cluster.sh submit jobs/wordcount_spark.py /data/125mb
```

The `submit` command copies the program to `spark-node-1` and runs it there.

### 5.3 Stop the VMs

```bash
./azure/vm_power.sh stop
```

Always stop the VMs after use to save Azure credit.

## 6. Expected Output

```text
===== PySpark Word Count Results =====
Dataset: /data/125mb
Worker nodes: 2
Input partitions: 32
Partitions per worker: {'spark-node-2': 16, 'spark-node-1': 16}
Total tokens: 22160957
Distinct words: 180642

Top 20 words:
the: 1507379
of: 823689
and: 717243
...

Execution time: <execution_time> seconds
```

- For `125mb`, the top 20 should match `dataset/reference_top20_125mb.csv`.
